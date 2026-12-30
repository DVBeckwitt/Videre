package com.github.dvbeckwitt.videre.proxy

import java.io.File
import java.io.IOException
import java.net.InetAddress
import java.net.ServerSocket
import java.security.KeyStore
import java.security.cert.CertificateFactory
import java.util.Base64
import java.util.UUID
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLHandshakeException
import javax.net.ssl.SSLPeerUnverifiedException
import kotlin.concurrent.thread
import okhttp3.Request
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class InstanceCertificateTest {
    @get:Rule val temp = TemporaryFolder()
    private val password = UUID.randomUUID().toString()
    private val factory = PolicyCallFactory()
    private val servers = mutableListOf<ServerSocket>()

    @After fun close() {
        factory.block()
        servers.forEach { it.close() }
    }

    @Test fun `self signed trust follows the exact origin for API and media until removed`() {
        val keys = generate("leaf", "-ext", "SAN=ip:127.0.0.1")
        val otherPort = serve(keys)
        val origin = serve(keys, redirect = otherPort)
        val media = factory.forSource("$origin/manifest.mpd", emptySet())
        val segment = Request.Builder().url("$origin/videoplayback").build()
        factory.configure(ProxyPolicy())
        assertThrows(SSLHandshakeException::class.java) { api(origin) }

        val pem = keys.pem("leaf")
        factory.configure(ProxyPolicy(), mapOf(origin.replace("127.0.0.1", "localhost") to pem))
        assertThrows(SSLHandshakeException::class.java) { api(origin) }

        factory.configure(ProxyPolicy(), mapOf(origin to pem))
        assertEquals("ok", api("$origin/login", "POST"))
        media.newCall(segment).execute().use { assertEquals("ok", it.body!!.string()) }
        assertThrows(SSLHandshakeException::class.java) { factory.newPodcastFeedCall(origin).execute() }
        assertThrows(SSLHandshakeException::class.java) { factory.forPodcastSource(origin).newCall(segment).execute() }
        assertThrows(SSLHandshakeException::class.java) { api(otherPort) }
        assertThrows(SSLHandshakeException::class.java) { api("$origin/redirect") }

        val pending = media.newCall(segment)
        assertThrows(IOException::class.java) {
            factory.configure(ProxyPolicy(), emptyMap()) { throw IOException("Persistence failed.") }
        }
        assertEquals("ok", api(origin))
        factory.configure(ProxyPolicy(), emptyMap())
        assertTrue(pending.isCanceled())
        assertThrows(SSLHandshakeException::class.java) { api(origin) }
        assertThrows(SSLHandshakeException::class.java) { media.newCall(segment).execute() }
    }

    @Test fun `a private CA can sign a server certificate but cannot bypass hostname checks`() {
        val ca = generate("ca", "-ext", "BC=ca:true").pem("ca")
        val selfSigned = generate("leaf", "-ext", "SAN=ip:127.0.0.1").pem("leaf")
        keytool("leaf", "-certreq", "-file", "request.csr")
        fun signedServer(san: String): String {
            keytool("ca", "-gencert", "-infile", "request.csr", "-outfile", "signed.der", "-ext", "SAN=$san")
            val signed = File(temp.root, "signed.der").inputStream().use {
                CertificateFactory.getInstance("X.509").generateCertificate(it)
            }
            val keys = loadStore()
            val pass = password.toCharArray()
            keys.setKeyEntry("leaf", keys.getKey("leaf", pass), pass, arrayOf(signed, keys.getCertificate("ca")))
            keys.deleteEntry("ca")
            return serve(keys)
        }
        val valid = signedServer("ip:127.0.0.1")
        val wrongHost = signedServer("dns:other.invalid")
        factory.configure(ProxyPolicy(), mapOf(valid to ca, wrongHost to ca))
        assertEquals("ok", api(valid))
        assertThrows(SSLPeerUnverifiedException::class.java) { api(wrongHost) }
        factory.configure(ProxyPolicy(), mapOf(valid to selfSigned))
        assertThrows(SSLHandshakeException::class.java) { api(valid) }
    }

    @Test fun `only a single valid public certificate can be imported for an HTTPS instance`() {
        val origin = "https://127.0.0.1"
        val keys = generate("leaf", "-ext", "SAN=ip:127.0.0.1")
        val pem = keys.pem("leaf")
        assertEquals(keys.getCertificate("leaf"), InstanceCertificates.parse(origin, pem))
        val normalized = InstanceCertificates.normalize(origin, pem)
        assertTrue(normalized.endsWith("-----END CERTIFICATE-----\n"))
        assertEquals(64, normalized.lines()[1].length)
        assertEquals(normalized, InstanceCertificates.normalize(origin, normalized))
        val expired = generate("expired", "-startdate", "-2d", "-validity", "1", "-ext", "SAN=ip:127.0.0.1")
        for (invalid in listOf(expired.pem("expired"), "invalid", "$pem\n$pem", "$pem\n-----BEGIN PRIVATE KEY-----")) {
            assertThrows(IllegalArgumentException::class.java) { InstanceCertificates.parse(origin, invalid) }
        }
        for (invalid in listOf("http://127.0.0.1", "$origin/path", "$origin?query", "$origin#fragment",
            "https://user@127.0.0.1", "https://invidious.nerdvpn.de", "https://$NERDVPN_ONION_HOST",
            "https://www.youtube.com")) {
            assertThrows(IllegalArgumentException::class.java) { InstanceCertificates.parse(invalid, pem) }
        }
        val live = serve(keys)
        factory.configure(ProxyPolicy(), mapOf(origin to expired.pem("expired"), live to pem))
        assertEquals("ok", api(live))
    }

    private fun api(url: String, method: String = "GET"): String {
        val request = buildApiRequest(mapOf("url" to url, "method" to method))
        return factory.newApiCall(request, ApiRedirectOptions()).execute().use { it.body!!.string() }
    }

    private fun serve(keys: KeyStore, redirect: String? = null): String {
        val managers = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm())
        managers.init(keys, password.toCharArray())
        val tls = SSLContext.getInstance("TLS").apply { init(managers.keyManagers, null, null) }
        val server = tls.serverSocketFactory.createServerSocket(0, 10, InetAddress.getByName("127.0.0.1"))
        servers.add(server)
        thread(isDaemon = true) {
            while (!server.isClosed) {
                try {
                    server.accept().use { socket ->
                        socket.soTimeout = 5000
                        val headers = socket.getInputStream().bufferedReader().lineSequence()
                            .takeWhile { it.isNotEmpty() }.toList()
                        val response = if (redirect != null && headers.firstOrNull()?.startsWith("GET /redirect ") == true)
                            "302 Found\r\nLocation: $redirect\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
                        else "200 OK\r\nConnection: close\r\nContent-Length: 2\r\n\r\nok"
                        socket.getOutputStream().write("HTTP/1.1 $response".toByteArray())
                    }
                } catch (_: IOException) {
                    // Rejected TLS handshakes and teardown both close a socket.
                }
            }
        }
        return "https://127.0.0.1:${server.localPort}"
    }

    private fun KeyStore.pem(alias: String): String {
        val body = Base64.getMimeEncoder().encodeToString(getCertificate(alias).encoded)
        return "-----BEGIN CERTIFICATE-----\n$body\n-----END CERTIFICATE-----"
    }

    private fun generate(alias: String, vararg options: String): KeyStore {
        keytool(alias, "-genkeypair", "-keyalg", "EC", "-dname", "CN=$alias", *options)
        return loadStore()
    }

    private fun loadStore() = KeyStore.getInstance("PKCS12").apply {
        File(temp.root, "test.p12").inputStream().use { load(it, password.toCharArray()) }
    }

    private fun keytool(alias: String, vararg options: String) {
        val bin = File(System.getProperty("java.home"), "bin")
        val tool = File(bin, "keytool.exe").takeIf { it.exists() } ?: File(bin, "keytool")
        val process = ProcessBuilder(tool.path, *options, "-alias", alias, "-keystore", "test.p12",
            "-storetype", "PKCS12", "-storepass:env", "TEST_STORE_PASSWORD")
            .directory(temp.root).redirectErrorStream(true).apply { environment()["TEST_STORE_PASSWORD"] = password }
            .start()
        val output = process.inputStream.bufferedReader().use { it.readText() }
        assertEquals(output, 0, process.waitFor())
    }
}
