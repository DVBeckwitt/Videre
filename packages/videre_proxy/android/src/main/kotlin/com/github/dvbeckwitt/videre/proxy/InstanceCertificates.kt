package com.github.dvbeckwitt.videre.proxy

import android.content.Context
import android.util.AtomicFile
import java.io.File
import java.net.InetAddress
import java.net.Socket
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.security.cert.CertificateException
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocketFactory
import javax.net.ssl.TrustManagerFactory
import javax.net.ssl.X509TrustManager
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okio.ByteString.Companion.decodeBase64
import okio.ByteString.Companion.toByteString
import org.json.JSONObject

internal object InstanceCertificates {
    private const val BEGIN = "-----BEGIN CERTIFICATE-----"
    private const val END = "-----END CERTIFICATE-----"
    private lateinit var file: AtomicFile

    fun load(context: Context): Map<String, String> {
        file = AtomicFile(File(context.noBackupFilesDir, "instance-certificates.json"))
        val saved = try {
            JSONObject(file.readFully().decodeToString())
        } catch (_: Exception) {
            // A missing or corrupt trust store must never disable the SOCKS policy.
            return emptyMap()
        }
        return saved.keys().asSequence().mapNotNull { origin ->
            try {
                origin to normalize(origin, saved.optString(origin))
            } catch (_: IllegalArgumentException) {
                null
            }
        }.toMap()
    }

    fun save(certificates: Map<String, String>) {
        val bytes = JSONObject(certificates).toString().toByteArray()
        val output = file.startWrite()
        try {
            output.write(bytes)
            file.finishWrite(output)
        } catch (error: Exception) {
            file.failWrite(output)
            throw error
        }
        check(file.readFully().contentEquals(bytes)) { "Could not save the instance certificates." }
    }

    fun requireOrigin(origin: String) {
        val url = origin.toHttpUrlOrNull()
        require(url != null && url.isHttps && url.username.isEmpty() && url.password.isEmpty() &&
            url.encodedPath == "/" && url.query == null && url.fragment == null &&
            url.toString() == "$origin/" && !isNerdVpnOrigin(url) && !isOfficialYoutubeUrl(url)) {
            "Select a supported HTTPS instance."
        }
    }

    fun normalize(origin: String, pem: String): String {
        val encoded = parse(origin, pem).encoded.toByteString().base64().chunked(64).joinToString("\n")
        return "$BEGIN\n$encoded\n$END\n"
    }

    fun parse(origin: String, pem: String): X509Certificate {
        requireOrigin(origin)
        require(pem.length <= 64 * 1024) { "The certificate is too large." }
        val text = pem.trim()
        require(text.startsWith(BEGIN) && text.endsWith(END)) { "Import one PEM certificate." }
        val body = text.removePrefix(BEGIN).removeSuffix(END).filterNot { it in " \t\r\n" }
        val bytes = body.decodeBase64()
        require(bytes != null && bytes.base64() == body) { "Import one PEM certificate." }
        try {
            val cert = CertificateFactory.getInstance("X.509")
                .generateCertificate(bytes.toByteArray().inputStream()) as X509Certificate
            require(cert.encoded.toByteString() == bytes) { "Import one PEM certificate." }
            cert.checkValidity()
            if (cert.basicConstraints >= 0) {
                require(cert.keyUsage?.let { it.getOrNull(5) == true } != false) { "This CA cannot sign certificates." }
            } else {
                require(cert.subjectX500Principal == cert.issuerX500Principal) {
                    "Import a CA or a self-signed server certificate."
                }
                cert.verify(cert.publicKey)
                require(cert.extendedKeyUsage?.any { it == "1.3.6.1.5.5.7.3.1" || it == "2.5.29.37.0" } != false) {
                    "The certificate does not permit server authentication."
                }
            }
            return cert
        } catch (error: GeneralSecurityException) {
            throw IllegalArgumentException("Import a valid, current CA or self-signed server certificate.", error)
        }
    }

    fun client(platform: OkHttpClient, certificates: Map<String, String>): OkHttpClient {
        if (certificates.isEmpty()) return platform
        val roots = requireNotNull(platform.x509TrustManager)
        val sockets = certificates.mapNotNull { (origin, pem) ->
            val certificate = try {
                parse(origin, pem)
            } catch (_: IllegalArgumentException) {
                // An entry can expire between loading and a proxy settings change.
                return@mapNotNull null
            }
            val url = origin.toHttpUrl()
            (url.host to url.port) to socketFactory(roots, certificate)
        }.toMap()
        if (sockets.isEmpty()) return platform
        return platform.newBuilder()
            .sslSocketFactory(OriginSocketFactory(platform.sslSocketFactory, sockets), roots)
            // OkHttp coalesces HTTP/2 connections across hostnames only with its
            // built-in verifier. Delegate unchanged but require a separate socket.
            .hostnameVerifier { host, session -> platform.hostnameVerifier.verify(host, session) }
            .build()
    }

    private fun socketFactory(platform: X509TrustManager, certificate: X509Certificate): SSLSocketFactory {
        val store = KeyStore.getInstance(KeyStore.getDefaultType()).apply {
            load(null, null)
            setCertificateEntry("instance", certificate)
        }
        val extra = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm())
            .apply { init(store) }.trustManagers.filterIsInstance<X509TrustManager>().single()
        val combined = object : X509TrustManager by platform {
            override fun checkServerTrusted(chain: Array<out X509Certificate>, authType: String) {
                val leaf = chain.firstOrNull() ?: throw CertificateException("Empty server certificate chain.")
                leaf.checkValidity()
                try {
                    platform.checkServerTrusted(chain, authType)
                } catch (untrusted: CertificateException) {
                    // Trust anchors can bypass date checks. A directly trusted
                    // leaf must also match exactly, even if its key is reused.
                    certificate.checkValidity()
                    if (certificate.basicConstraints < 0 && leaf != certificate) throw untrusted
                    extra.checkServerTrusted(chain, authType)
                }
            }
        }
        return SSLContext.getInstance("TLS").apply { init(null, arrayOf(combined), null) }.socketFactory
    }
}

/** OkHttp supplies the target origin here on each TLS connection, including
 * redirected and SOCKS requests. Never infer the origin from the remote IP. */
private class OriginSocketFactory(
    private val standard: SSLSocketFactory,
    private val sockets: Map<Pair<String, Int>, SSLSocketFactory>,
) : SSLSocketFactory() {
    override fun createSocket(socket: Socket, host: String, port: Int, autoClose: Boolean): Socket =
        (sockets[host to port] ?: standard).createSocket(socket, host, port, autoClose)

    override fun getDefaultCipherSuites() = standard.defaultCipherSuites
    override fun getSupportedCipherSuites() = standard.supportedCipherSuites
    override fun createSocket(host: String, port: Int) = standard.createSocket(host, port)
    override fun createSocket(host: String, port: Int, address: InetAddress, localPort: Int) =
        standard.createSocket(host, port, address, localPort)
    override fun createSocket(address: InetAddress, port: Int) = standard.createSocket(address, port)
    override fun createSocket(address: InetAddress, port: Int, local: InetAddress, localPort: Int) =
        standard.createSocket(address, port, local, localPort)
}
