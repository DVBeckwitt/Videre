package com.github.dvbeckwitt.videre.proxy

import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.Assert.*
import org.junit.Test

class NerdVpnAccessManagerTest {
    private val onionHost = "nerdvpneaggggfdiurknszkbmhvjndks5z5k3g5yp4nhphflh3n3boad.onion"
    private val origin = "https://invidious.nerdvpn.de".toHttpUrl()
    private val account = GatewayContext("0247ed8b-e84e-5b9e-9ab6-aa534f64c031", origin)
    private val secondAccount = GatewayContext("0247ed8b-e84e-5b9e-9ab6-aa534f64c032", origin)
    private val video = "https://invidious.nerdvpn.de/api/v1/videos/fixture".toHttpUrl()
    private val originalKey = "nvpn_" + "A".repeat(32)
    private val replacementKey = "nvpn_" + "b".repeat(32)
    private val token = "fixture-account-token"
    private val initialTime = 1_800_000_000_000L

    @Test fun `credentials resolve only for exact approved HTTPS origin`() {
        val store = MemoryStore()
        val manager = manager(store)
        manager.setKey(account, originalKey)
        assertTrue(isNerdVpnOrigin(origin))
        assertEquals(originalKey, manager.resolve(account, video).apiKey)
        assertEquals(originalKey, manager.resolve(account, origin.resolve("/vi/fixture/default.jpg")!!).apiKey)
        for (address in listOf(
            "http://invidious.nerdvpn.de/api/v1/stats",
            "https://invidious.nerdvpn.de:8443/api/v1/stats",
            "https://invidious.nerdvpn.de.attacker.example/api/v1/stats",
            "https://www.invidious.nerdvpn.de/api/v1/stats",
            "https://user@invidious.nerdvpn.de/api/v1/stats",
            "https://cdn.example/segment.ts",
        )) {
            val url = address.toHttpUrl()
            assertFalse(address, isNerdVpnOrigin(url))
            assertNull(address, manager.resolve(account, url).apiKey)
        }
        assertThrows(IllegalArgumentException::class.java) {
            manager.setKey(account.copy(origin = "https://other.example".toHttpUrl()), originalKey)
        }
    }

    @Test fun `onion manual keys stay isolated from other origins and accounts`() {
        for (scheme in listOf("http", "https")) {
            val onionOrigin = "$scheme://$onionHost".toHttpUrl()
            val onionAccount = GatewayContext("0247ed8b-e84e-5b9e-9ab6-aa534f64c033", onionOrigin)
            val otherOnionAccount = onionAccount.copy(key = "0247ed8b-e84e-5b9e-9ab6-aa534f64c034")
            val manager = manager(MemoryStore())
            manager.setKey(account, originalKey)
            manager.setKey(onionAccount, replacementKey)
            val onionVideo = onionOrigin.resolve("/api/v1/videos/fixture")!!
            assertEquals(replacementKey, manager.resolve(onionAccount, onionVideo).apiKey)
            assertEquals("ready", manager.check(onionAccount)["state"])
            assertEquals("missing", manager.resolve(otherOnionAccount, onionVideo).error)
            assertNull(manager.resolve(onionAccount, video).apiKey)
            assertNull(manager.resolve(account, onionVideo).apiKey)
            for (url in listOf("$scheme://sub.$onionHost/api/v1/stats", "$scheme://$onionHost:8443/api/v1/stats",
                "$scheme://user@$onionHost/api/v1/stats", "$scheme://$onionHost.attacker.example/api/v1/stats",
                "${if (scheme == "http") "https" else "http"}://$onionHost/api/v1/stats")) {
                assertNull(url, manager.resolve(onionAccount, url.toHttpUrl()).apiKey)
            }
            manager.clear(onionAccount)
            assertEquals("missing", manager.resolve(onionAccount, onionVideo).error)
            assertEquals(originalKey, manager.resolve(account, video).apiKey)
        }
    }

    @Test fun `onion managed access bootstraps and recovers using its own origin`() {
        val onionOrigin = "http://$onionHost".toHttpUrl()
        val onionAccount = GatewayContext("0247ed8b-e84e-5b9e-9ab6-aa534f64c033", onionOrigin)
        val store = MemoryStore()
        var fetches = 0
        val manager = manager(store) { context, suppliedToken ->
            assertEquals(onionOrigin, context.origin)
            assertEquals(token, suppliedToken)
            fetches++
            NerdVpnKeyResult(200, key = if (fetches == 1) originalKey else replacementKey)
        }
        val intent = manager.beginAuth(onionAccount)["intent"] as Long
        assertEquals("ready", manager.authorize(onionAccount, token, intent)["state"])
        val onionVideo = onionOrigin.resolve("/api/v1/videos/fixture")!!
        val first = manager.resolve(onionAccount, onionVideo)
        assertEquals(originalKey, first.apiKey)
        for (path in listOf("/api/v1/token", "/api/v1/auth/api_key")) {
            val bootstrap = manager.resolve(onionAccount, onionOrigin.resolve(path)!!)
            assertNull(bootstrap.apiKey)
            assertNull(bootstrap.error)
        }
        assertEquals(true, manager.recover(onionAccount, "invalid_credentials", 401, null,
            first.apiKey, first.revision, failedIntent = first.intent)["retryAllowed"])
        assertEquals(replacementKey, manager.resolve(onionAccount, onionVideo).apiKey)
        assertEquals(token, store.read(onionAccount)?.token)
        assertEquals(2, fetches)
        manager.recover(onionAccount, "access_denied", 403, null,
            replacementKey, store.read(onionAccount)?.revision, failedIntent = first.intent)
        assertEquals("denied", manager.resolve(onionAccount, onionVideo).error)
        assertEquals(2, fetches)
    }

    @Test fun `bootstrap endpoints remain available while API access is waiting`() {
        val store = MemoryStore()
        val manager = manager(store) { _, _ ->
            NerdVpnKeyResult(403, error = "not_yet_eligible", availableAt = initialTime + 60_000)
        }
        manager.authorize(account, token)
        assertEquals("waiting", manager.resolve(account, video).error)
        for (path in listOf("/api/v1/token", "/api/v1/auth/api_key")) {
            val resolved = manager.resolve(account, origin.resolve(path)!!)
            assertNull(resolved.apiKey)
            assertNull(resolved.error)
        }
        assertEquals("waiting", manager.resolve(account, origin.resolve("/api/v1/token/other")!!).error)
    }

    @Test fun `eligibility uses saved server time and requires a successful key fetch`() {
        val store = MemoryStore()
        var time = initialTime
        val availableAt = time + 123_000
        var requests = 0
        val fetch = { _: GatewayContext, _: String ->
            requests++
            if (requests == 1) NerdVpnKeyResult(403, error = "not_yet_eligible", availableAt = availableAt)
            else NerdVpnKeyResult(200, key = replacementKey)
        }
        val manager = NerdVpnAccessManager(store, fetch) { time }
        val waiting = manager.authorize(account, token)
        assertEquals("waiting", waiting["state"])
        assertEquals(nerdVpnTimestamp(availableAt), waiting["availableAt"])

        val restarted = NerdVpnAccessManager(store, fetch) { time }
        assertEquals("waiting", restarted.resolve(account, video).error)
        assertEquals(1, requests)
        time = availableAt
        assertEquals(replacementKey, restarted.resolve(account, video).apiKey)
        assertEquals(2, requests)
        assertEquals("ready", restarted.status(account)["state"])
    }

    @Test fun `explicit pending approval without a usable date waits for a manual check`() {
        for (rawDate in listOf<String?>(null, "invalid-date")) {
            for (server in listOf(origin, "http://$onionHost".toHttpUrl(), "https://$onionHost".toHttpUrl())) {
                val context = account.copy(origin = server)
                val resource = server.resolve("/api/v1/videos/fixture")!!
                val store = MemoryStore()
                var requests = 0
                val fetch = { _: GatewayContext, _: String ->
                    requests++
                    if (requests == 1) NerdVpnKeyResult(403, error = "not_yet_eligible",
                        availableAt = rawDate?.let(::parseNerdVpnTimestamp))
                    else NerdVpnKeyResult(200, key = replacementKey)
                }
                val manager = NerdVpnAccessManager(store, fetch) { initialTime }
                val waiting = manager.authorize(context, token)
                assertEquals("waiting", waiting["state"])
                assertNull(waiting["availableAt"])
                assertEquals(token, store.read(context)?.token)
                val restarted = NerdVpnAccessManager(store, fetch) { initialTime + 86_400_000 }
                repeat(3) { assertEquals("waiting", restarted.resolve(context, resource).error) }
                assertEquals(1, requests)
                assertEquals("ready", restarted.check(context)["state"])
                assertEquals(replacementKey, restarted.resolve(context, resource).apiKey)
                assertEquals(2, requests)
            }
        }
    }

    @Test fun `a failed eligibility refresh retains pending approval and its saved date`() {
        for (failureCode in listOf(0, 503, 200)) {
            val store = MemoryStore()
            var time = initialTime
            val availableAt = initialTime + 86_400_000
            var requests = 0
            val manager = NerdVpnAccessManager(store, { _, _ ->
                requests++
                when (requests) {
                    1 -> NerdVpnKeyResult(403, error = "not_yet_eligible", availableAt = availableAt)
                    2 -> if (failureCode == 0) throw IOException("fixture offline")
                        else NerdVpnKeyResult(failureCode, retryAfterSeconds = 120)
                    else -> NerdVpnKeyResult(200, key = replacementKey)
                }
            }) { time }
            manager.authorize(account, token)
            val refreshed = manager.check(account)
            assertEquals("waiting", refreshed["state"])
            assertEquals(nerdVpnTimestamp(availableAt), refreshed["availableAt"])
            assertEquals(token, store.read(account)?.token)
            assertTrue(store.read(account)!!.retryAt!! > time)
            assertEquals("waiting", manager.check(account)["state"])
            assertEquals("waiting", manager.resolve(account, video).error)
            assertEquals(2, requests)
            time = store.read(account)!!.retryAt!! + 1
            assertEquals("ready", manager.check(account)["state"])
            assertEquals(replacementKey, manager.resolve(account, video).apiKey)
            assertEquals(3, requests)
        }
    }

    @Test fun `reaching eligibility waits for a longer service outage before requesting a key`() {
        val store = MemoryStore()
        var time = initialTime
        var fetches = 0
        val manager = NerdVpnAccessManager(store, { _, _ ->
            fetches++
            if (fetches == 1) NerdVpnKeyResult(403, error = "not_yet_eligible", availableAt = initialTime + 10_000)
            else NerdVpnKeyResult(200, key = replacementKey)
        }) { time }
        manager.authorize(account, token)
        val pending = manager.resolve(account, video)
        manager.recover(account, "unavailable", 503, 30, pending.apiKey,
            pending.revision, failedIntent = pending.intent)
        time = initialTime + 10_000
        assertEquals("waiting", manager.resolve(account, video).error)
        assertEquals(1, fetches)
        time = initialTime + 29_999
        assertEquals("waiting", manager.resolve(account, video).error)
        assertEquals(1, fetches)
        time = initialTime + 30_000
        assertEquals(replacementKey, manager.resolve(account, video).apiKey)
        assertEquals(2, fetches)
    }

    @Test fun `disabled and denied access stop automatic recovery until explicit check`() {
        for ((serverError, state) in listOf("access_disabled" to "disabled", "access_denied" to "denied")) {
            val store = MemoryStore()
            var requests = 0
            val manager = manager(store) { _, _ ->
                requests++
                if (requests == 1) NerdVpnKeyResult(403, error = serverError)
                else NerdVpnKeyResult(200, key = replacementKey)
            }
            manager.authorize(account, token)
            val blocked = manager.resolve(account, video)
            assertEquals(state, blocked.error)
            assertEquals(false, manager.recover(account, "invalid_credentials", 401, null,
                null, blocked.revision)["retryAllowed"])
            assertEquals(1, requests)
            assertEquals("ready", manager.check(account)["state"])
            assertEquals(replacementKey, manager.resolve(account, video).apiKey)
            assertEquals(2, requests)
        }
    }

    @Test fun `simultaneous key failures share recovery even when returned key is unchanged`() {
        val store = MemoryStore()
        store.write(account, NerdVpnRecord(token = token, key = originalKey, state = "ready",
            revision = 7, credentialIntent = 11))
        val fetches = AtomicInteger()
        val recovering = CountDownLatch(1)
        val release = CountDownLatch(1)
        val manager = manager(store) { _, _ ->
            fetches.incrementAndGet()
            recovering.countDown()
            assertTrue(release.await(5, TimeUnit.SECONDS))
            NerdVpnKeyResult(200, key = originalKey)
        }
        val executor = Executors.newFixedThreadPool(8)
        try {
            val failures = (1..8).map {
                executor.submit<Map<String, Any>> {
                    manager.recover(account, "invalid_credentials", 401, null, originalKey, 7,
                        failedIntent = 11)
                }
            }
            assertTrue(recovering.await(5, TimeUnit.SECONDS))
            release.countDown()
            failures.forEach { assertEquals(true, it.get(5, TimeUnit.SECONDS)["retryAllowed"]) }
            assertEquals(1, fetches.get())
            assertEquals(11L, store.read(account)?.credentialIntent)
        } finally {
            release.countDown()
            executor.shutdownNow()
        }
    }

    @Test fun `a failed retry stops recovery while retaining the account token`() {
        val store = MemoryStore()
        var fetches = 0
        val manager = manager(store) { _, _ ->
            fetches++
            NerdVpnKeyResult(200, key = originalKey)
        }
        manager.authorize(account, token)
        val first = manager.resolve(account, video)
        assertEquals(true, manager.recover(account, "invalid_credentials", 401, null,
            first.apiKey, first.revision)["retryAllowed"])
        val retried = manager.resolve(account, video)
        assertEquals(false, manager.recover(account, "invalid_credentials", 401, null,
            retried.apiKey, retried.revision, retry = false)["retryAllowed"])
        assertEquals("signInRequired", manager.resolve(account, video).error)
        assertEquals(token, store.read(account)?.token)
        assertEquals(2, fetches)
    }

    @Test fun `rate limit leaves access and revision unchanged across restart`() {
        for (delay in listOf(null, 0L, 17L)) {
            val store = MemoryStore()
            val manager = manager(store)
            manager.setKey(account, originalKey)
            val before = store.read(account)!!
            val result = manager.recover(account, "rate_limited", 429, delay, originalKey, before.revision)
            assertEquals(delay?.let { nerdVpnTimestamp(initialTime + it * 1000) }, result["retryAt"])
            assertEquals(false, result["retryAllowed"])
            assertEquals(before, store.read(account))
            assertEquals(originalKey, manager(store).resolve(account, video, readOnly = true).apiKey)
            assertEquals(originalKey, manager(store).resolve(account, video).apiKey)
        }
    }

    @Test fun `throttled manual check cannot supersede an in-flight credential rejection`() {
        val store = MemoryStore()
        var fetches = 0
        val manager = manager(store) { _, _ ->
            when (++fetches) {
                1 -> NerdVpnKeyResult(200, key = originalKey)
                2 -> NerdVpnKeyResult(429, retryAfterSeconds = 15)
                else -> NerdVpnKeyResult(200, key = replacementKey)
            }
        }
        manager.authorize(account, token)
        val attempt = manager.resolve(account, video)
        val before = store.read(account)
        val checked = manager.check(account)
        assertEquals("rateLimited", checked["state"])
        assertEquals(nerdVpnTimestamp(initialTime + 15_000), checked["retryAt"])
        assertEquals(before, store.read(account))
        manager.recover(account, "invalid_credentials", 401, null, attempt.apiKey, attempt.revision,
            failedIntent = attempt.intent)
        assertEquals(replacementKey, manager.resolve(account, video).apiKey)
        assertEquals(3, fetches)
    }

    @Test fun `concurrent outage cannot restore a rejected key when the outage expires`() {
        val store = MemoryStore()
        var time = initialTime
        var fetches = 0
        val manager = NerdVpnAccessManager(store, { _, _ ->
            when (++fetches) {
                1 -> NerdVpnKeyResult(200, key = originalKey)
                2 -> NerdVpnKeyResult(503, retryAfterSeconds = 60)
                else -> NerdVpnKeyResult(200, key = replacementKey)
            }
        }) { time }
        manager.authorize(account, token)
        val attempt = manager.resolve(account, video)
        assertEquals("unavailable", manager.check(account)["state"])
        manager.recover(account, "invalid_credentials", 401, null, attempt.apiKey, attempt.revision, failedIntent = attempt.intent)
        assertNull(store.read(account)?.key)
        assertEquals(2, fetches)
        time += 60_000
        assertEquals(replacementKey, manager.resolve(account, video).apiKey)
        assertEquals(3, fetches)
    }

    @Test fun `rejected key stays discarded across a failed refresh and restart`() {
        for (code in listOf(429, 503)) {
            val store = MemoryStore()
            val initial = manager(store) { _, _ -> NerdVpnKeyResult(200, key = originalKey) }
            initial.authorize(account, token)
            val attempt = initial.resolve(account, video)
            var time = initialTime
            val failed = NerdVpnAccessManager(store, { _, _ ->
                assertNull(store.read(account)?.key)
                NerdVpnKeyResult(code, retryAfterSeconds = 60)
            }) { time }
            val result = failed.recover(account, "invalid_credentials", 401, null, attempt.apiKey, attempt.revision)
            assertEquals(if (code == 429) "rateLimited" else "unavailable", result["state"])
            assertNull(store.read(account)?.key)
            val restarted = NerdVpnAccessManager(store, { _, savedToken ->
                assertEquals(token, savedToken)
                NerdVpnKeyResult(200, key = replacementKey)
            }) { time }
            if (code == 503) {
                assertEquals("unavailable", restarted.resolve(account, video).error)
                time += 60_000
            }
            assertEquals(replacementKey, restarted.resolve(account, video).apiKey)
        }
    }

    @Test fun `rate limited eligibility check retains real approval date and permits explicit recheck`() {
        val store = MemoryStore()
        var fetches = 0
        val manager = manager(store) { _, _ ->
            when (++fetches) {
                1 -> NerdVpnKeyResult(403, "not_yet_eligible", availableAt = initialTime + 60_000)
                2 -> NerdVpnKeyResult(429, retryAfterSeconds = 120)
                else -> NerdVpnKeyResult(200, key = replacementKey)
            }
        }
        manager.authorize(account, token)
        assertEquals("rateLimited", manager.check(account)["state"])
        assertEquals("waiting", manager.resolve(account, video).error)
        assertNull(manager.status(account)["retryAt"])
        assertEquals(2, fetches)
        assertEquals("ready", manager.check(account)["state"])
        assertEquals(3, fetches)
    }

    @Test fun `service outage retains credentials across restart and honors Retry-After`() {
        val store = MemoryStore()
        store.write(account, NerdVpnRecord(token = token, key = originalKey, state = "ready", revision = 9))
        var time = initialTime
        val manager = NerdVpnAccessManager(store, { _, _ -> NerdVpnKeyResult(503, retryAfterSeconds = 17) }) { time }
        val response = manager.check(account)
        assertEquals(nerdVpnTimestamp(time + 17_000), response["retryAt"])
        assertEquals(token, store.read(account)?.token)
        val saved = store.read(account)!!
        val restarted = NerdVpnAccessManager(store, { _, _ -> error("A usable key is already stored") }) { time }
        time += 16_999
        assertEquals("unavailable", restarted.resolve(account, video).error)
        assertEquals("unavailable", restarted.check(account)["state"])
        val held = restarted.resolve(account, video, readOnly = true)
        assertNull(held.apiKey)
        assertEquals("unavailable", held.error)
        assertEquals(saved.revision, held.revision)
        time++
        val eligible = restarted.resolve(account, video, readOnly = true)
        assertEquals(originalKey, eligible.apiKey)
        assertNull(eligible.error)
        assertEquals(saved.revision, eligible.revision)
        assertSame(saved, store.read(account))
        assertEquals(originalKey, restarted.resolve(account, video).apiKey)
    }

    @Test fun `ambiguous token rejection preserves login and pauses requests for sign-in`() {
        val responses = listOf(
            NerdVpnKeyResult(401, error = "Unrecognized upstream response"),
            NerdVpnKeyResult(403, error = "Some unexpected refusal"),
        )
        for (response in responses) {
            val store = MemoryStore()
            var fetches = 0
            val manager = manager(store) { _, _ -> fetches++; response }
            assertEquals("signInRequired", manager.authorize(account, token)["state"])
            assertEquals(token, store.read(account)?.token)
            assertNull(store.read(account)?.key)
            assertEquals("signInRequired", manager.resolve(account, video).error)
            manager.recover(account, "invalid_credentials", 401, null, null, store.read(account)!!.revision)
            assertEquals(1, fetches)
        }
    }

    @Test fun `malformed key response and transport failure preserve login during cooldown`() {
        val malformedStore = MemoryStore()
        val malformed = manager(malformedStore) { _, _ -> NerdVpnKeyResult(200, key = "malformed") }
        assertEquals("unavailable", malformed.authorize(account, token)["state"])
        assertEquals(token, malformedStore.read(account)?.token)
        assertNull(malformedStore.read(account)?.key)
        assertEquals("unavailable", malformed.resolve(account, video).error)

        val store = MemoryStore()
        val manager = manager(store) { _, _ -> throw IOException("Fixture connection failure") }
        assertEquals("unavailable", manager.authorize(account, token)["state"])
        assertEquals(token, store.read(account)?.token)
        assertEquals(initialTime + 30_000, store.read(account)?.retryAt)
    }

    @Test fun `onion authorization reports missing proxy and retries immediately after configuration`() {
        val onionAccount = account.copy(origin = "http://$onionHost".toHttpUrl())
        val onionVideo = onionAccount.origin.resolve("/api/v1/videos/fixture")!!
        val store = MemoryStore()
        var proxyEnabled = false
        var fetches = 0
        val manager = manager(store) { context, suppliedToken ->
            assertEquals(onionAccount, context)
            assertEquals(token, suppliedToken)
            fetches++
            if (!proxyEnabled) throw NerdVpnAccessRequired("proxyRequired")
            NerdVpnKeyResult(200, key = originalKey)
        }
        val blocked = manager.authorize(onionAccount, token)
        assertEquals("proxyRequired", blocked["state"])
        assertNull(blocked["retryAt"])
        assertEquals(token, store.read(onionAccount)?.token)
        assertNull(store.read(onionAccount)?.key)
        assertEquals("proxyRequired", manager.resolve(onionAccount, onionVideo).error)
        proxyEnabled = true
        assertEquals(originalKey, manager.resolve(onionAccount, onionVideo).apiKey)
        assertEquals(3, fetches)
        assertEquals("ready", manager.status(onionAccount)["state"])
    }

    @Test fun `onion check and recovery retain credentials while proxy configuration is missing`() {
        for (recover in listOf(false, true)) {
            val onionAccount = account.copy(origin = "http://$onionHost".toHttpUrl())
            val onionVideo = onionAccount.origin.resolve("/api/v1/videos/fixture")!!
            val store = MemoryStore()
            store.write(onionAccount, NerdVpnRecord(token = token, key = originalKey,
                state = "ready", revision = 7, credentialIntent = 3))
            var proxyEnabled = false
            val manager = manager(store) { _, suppliedToken ->
                assertEquals(token, suppliedToken)
                if (!proxyEnabled) throw NerdVpnAccessRequired("proxyRequired")
                NerdVpnKeyResult(200, key = replacementKey)
            }
            val blocked = if (recover) manager.recover(onionAccount, "invalid_credentials", 401,
                null, originalKey, 7, failedIntent = 3) else manager.check(onionAccount)
            assertEquals("proxyRequired", blocked["state"])
            assertNull(blocked["retryAt"])
            if (recover) assertEquals(false, blocked["retryAllowed"])
            assertEquals(token, store.read(onionAccount)?.token)
            assertEquals(if (recover) null else originalKey, store.read(onionAccount)?.key)
            assertEquals(3L, store.read(onionAccount)?.credentialIntent)
            proxyEnabled = true
            assertEquals(replacementKey, manager.resolve(onionAccount, onionVideo).apiKey)
            assertEquals("ready", manager.status(onionAccount)["state"])
        }
    }

    @Test fun `automatic onion key retrieval exposes proxy configuration failure without cooldown`() {
        for (state in listOf("waiting", "unavailable")) {
            val onionAccount = account.copy(origin = "http://$onionHost".toHttpUrl())
            val onionVideo = onionAccount.origin.resolve("/api/v1/videos/fixture")!!
            val store = MemoryStore()
            store.write(onionAccount, NerdVpnRecord(token = token, state = state,
                availableAt = initialTime, retryAt = initialTime, revision = 5))
            var proxyEnabled = false
            val manager = manager(store) { _, _ ->
                if (!proxyEnabled) throw NerdVpnAccessRequired("proxyRequired")
                NerdVpnKeyResult(200, key = replacementKey)
            }
            val blocked = manager.resolve(onionAccount, onionVideo)
            assertEquals("proxyRequired", blocked.error)
            assertNull(blocked.apiKey)
            assertNull(store.read(onionAccount)?.retryAt)
            assertNull(store.read(onionAccount)?.availableAt)
            assertEquals(token, store.read(onionAccount)?.token)
            proxyEnabled = true
            assertEquals("ready", manager.check(onionAccount)["state"])
            assertEquals(replacementKey, manager.resolve(onionAccount, onionVideo).apiKey)
        }
    }

    @Test fun `authentication intents reject callbacks superseded by logout or newer sign-in`() {
        for (supersededByClear in listOf(true, false)) {
            val store = MemoryStore()
            val manager = manager(store)
            manager.setKey(account, originalKey)
            val intent = manager.beginAuth(account)["intent"] as Long
            if (supersededByClear) manager.clear(account) else manager.beginAuth(account)
            val before = store.read(account)
            val result = manager.authorize(account, token, intent)
            assertEquals(true, result["superseded"])
            assertEquals(before, store.read(account))
            assertNull(store.read(account)?.token)
        }
    }

    @Test fun `media key recovery does not supersede a pending authentication intent`() {
        val store = MemoryStore()
        store.write(account, NerdVpnRecord(token = token, key = originalKey, state = "ready", revision = 3))
        val fetchedTokens = mutableListOf<String>()
        val manager = manager(store) { _, currentToken ->
            fetchedTokens.add(currentToken)
            NerdVpnKeyResult(200, key = replacementKey)
        }
        val intent = manager.beginAuth(account)["intent"] as Long
        val attempt = manager.resolve(account, video)
        assertEquals(true, manager.recover(account, "invalid_credentials", 401, null,
            attempt.apiKey, attempt.revision)["retryAllowed"])
        assertEquals(intent, store.read(account)?.intent)
        val authorized = manager.authorize(account, "new-fixture-token", intent)
        assertEquals("ready", authorized["state"])
        assertNull(authorized["superseded"])
        assertEquals(listOf(token, "new-fixture-token"), fetchedTokens)
        assertEquals("new-fixture-token", store.read(account)?.token)
    }

    @Test fun `old account response cannot retry or pause credentials committed by a newer sign-in`() {
        val store = MemoryStore()
        var fetches = 0
        val manager = manager(store) { _, _ ->
            fetches++
            NerdVpnKeyResult(200, key = if (fetches == 1) originalKey else replacementKey)
        }
        manager.authorize(account, token)
        val previousIdentity = manager.resolve(account, video).intent
        val pendingIntent = manager.beginAuth(account)["intent"] as Long
        val pendingRequest = manager.resolve(account, video)
        assertEquals(previousIdentity, pendingRequest.intent)
        manager.authorize(account, "new-fixture-token", pendingIntent)
        val newCredentials = store.read(account)
        assertNotEquals(pendingRequest.intent, newCredentials?.credentialIntent)
        val lateKeyFailure = manager.recover(account, "invalid_credentials", 401, null,
            pendingRequest.apiKey, pendingRequest.revision, failedIntent = pendingRequest.intent)
        assertEquals(false, lateKeyFailure["retryAllowed"])
        manager.recover(account, "rate_limited", 429, 120,
            pendingRequest.apiKey, pendingRequest.revision, failedIntent = pendingRequest.intent)
        assertEquals(newCredentials, store.read(account))
        assertEquals("new-fixture-token", store.read(account)?.token)
        assertEquals(2, fetches)
    }

    @Test fun `late content errors cannot pause a rotated key`() {
        val store = MemoryStore()
        store.write(account, NerdVpnRecord(token = token, key = originalKey, state = "ready",
            revision = 9, credentialIntent = 7))
        val manager = manager(store) { _, _ -> NerdVpnKeyResult(200, key = replacementKey) }
        val attempt = manager.resolve(account, video)
        manager.recover(account, "invalid_credentials", 401, null, attempt.apiKey,
            attempt.revision, failedIntent = attempt.intent)
        assertEquals(replacementKey, manager.resolve(account, video).apiKey)
        manager.recover(account, "rate_limited", 429, 20, attempt.apiKey,
            attempt.revision, failedIntent = attempt.intent)
        assertEquals("ready", store.read(account)?.state)
        assertNull(store.read(account)?.retryAt)
        manager.recover(account, "rate_limited", 429, 5, attempt.apiKey,
            attempt.revision, failedIntent = attempt.intent)
        assertNull(store.read(account)?.retryAt)
        manager.recover(account, "unavailable", 503, 40, attempt.apiKey,
            attempt.revision, failedIntent = attempt.intent)
        assertNull(store.read(account)?.retryAt)
        assertEquals(replacementKey, manager.resolve(account, video, readOnly = true).apiKey)
        assertEquals(replacementKey, manager.resolve(account, video).apiKey)
        assertEquals(replacementKey, store.read(account)?.key)
        assertEquals(token, store.read(account)?.token)
        assertEquals(7L, store.read(account)?.credentialIntent)
    }

    @Test fun `late cooldown preserves terminal access states`() {
        for (state in listOf("waiting", "disabled", "denied", "signInRequired", "missing")) {
            val store = MemoryStore()
            store.write(account, NerdVpnRecord(token = token, state = state,
                revision = 5, credentialIntent = 7))
            val manager = manager(store)
            manager.recover(account, "rate_limited", 429, 20, originalKey, 3,
                failedIntent = 7)
            assertEquals(state, store.read(account)?.state)
            assertNull(store.read(account)?.retryAt)
            assertEquals(token, store.read(account)?.token)
        }
    }

    @Test fun `legacy missing scope requests sign-in without erasing the token`() {
        val store = MemoryStore()
        val manager = manager(store) { _, _ -> NerdVpnKeyResult(403, error = "Invalid scope") }
        assertEquals("signInRequired", manager.authorize(account, token)["state"])
        assertEquals(token, store.read(account)?.token)
    }

    @Test fun `clear supersedes late failures and leaves other accounts usable`() {
        val store = MemoryStore()
        val manager = manager(store)
        manager.setKey(account, originalKey)
        manager.setKey(secondAccount, replacementKey)
        val old = manager.resolve(account, video)
        manager.clear(account)
        val late = manager.recover(account, "invalid_credentials", 401, null, old.apiKey, old.revision)
        assertEquals(false, late["retryAllowed"])
        assertEquals("missing", late["state"])
        assertNull(store.read(account)?.key)
        assertNull(store.read(account)?.token)
        assertEquals(replacementKey, manager.resolve(secondAccount, video).apiKey)
    }

    @Test fun `clear during recovery wins after the bounded pending request`() {
        val store = MemoryStore()
        store.write(account, NerdVpnRecord(token = token, key = originalKey, state = "ready", revision = 4))
        val recovering = CountDownLatch(1)
        val release = CountDownLatch(1)
        val manager = manager(store) { _, _ ->
            recovering.countDown()
            assertTrue(release.await(5, TimeUnit.SECONDS))
            NerdVpnKeyResult(200, key = replacementKey)
        }
        val executor = Executors.newFixedThreadPool(2)
        try {
            val recovery = executor.submit<Map<String, Any>> {
                manager.recover(account, "invalid_credentials", 401, null, originalKey, 4)
            }
            assertTrue(recovering.await(5, TimeUnit.SECONDS))
            val clearing = executor.submit<Map<String, Any>> { manager.clear(account) }
            release.countDown()
            recovery.get(5, TimeUnit.SECONDS)
            assertEquals("missing", clearing.get(5, TimeUnit.SECONDS)["state"])
            assertNull(store.read(account)?.token)
            assertNull(store.read(account)?.key)
        } finally {
            release.countDown()
            executor.shutdownNow()
        }
    }

    @Test fun `status and diagnostic strings exclude keys and account tokens`() {
        val store = MemoryStore()
        val manager = manager(store) { _, _ -> NerdVpnKeyResult(200, key = originalKey) }
        val status = manager.authorize(account, token)
        for (text in listOf(status.toString(), store.read(account).toString(),
            manager.resolve(account, video).toString(), NerdVpnKeyResult(200, key = originalKey).toString())) {
            assertFalse(text.contains(originalKey))
            assertFalse(text.contains(token))
        }
    }

    @Test fun `keys retain case and reject malformed values`() {
        val manager = manager(MemoryStore())
        for (key in listOf("nvpn_" + "A".repeat(31), "nvpn_" + "A".repeat(33),
            "NVPN_" + "A".repeat(32), originalKey + "\n", "nvpn_" + "-".repeat(32))) {
            assertThrows(IllegalArgumentException::class.java) { manager.setKey(account, key) }
        }
        manager.setKey(account, originalKey)
        assertEquals(originalKey, manager.resolve(account, video).apiKey)
        manager.setKey(account, originalKey.lowercase())
        assertEquals(originalKey.lowercase(), manager.resolve(account, video).apiKey)
    }

    @Test fun `legacy manual key is imported once and a stale header cannot replace its rotation`() {
        val store = MemoryStore()
        val manager = manager(store)
        assertEquals(originalKey, manager.resolve(account, video, originalKey).apiKey)
        assertEquals(originalKey, store.read(account)?.key)
        assertNull(store.read(account)?.token)
        manager.setKey(account, replacementKey)
        assertEquals(replacementKey, manager.resolve(account, video, originalKey).apiKey)
        assertNull(manager.resolve(secondAccount, video).apiKey)
    }

    @Test fun `a stale manual header cannot resurrect access after clear`() {
        val store = MemoryStore()
        val manager = manager(store)
        manager.resolve(account, video, originalKey)
        manager.clear(account)
        val cleared = store.read(account)
        val stale = manager.resolve(account, video, originalKey)
        assertNull(stale.apiKey)
        assertEquals("missing", stale.error)
        assertEquals(cleared, store.read(account))
    }

    @Test fun `stale manual key migration cannot replace a logout tombstone`() {
        val store = MemoryStore()
        val manager = manager(store)
        manager.clear(account)
        val cleared = store.read(account)
        val migrated = manager.setKey(account, originalKey, expectedRevision = 0)
        assertEquals(true, migrated["superseded"])
        assertEquals("missing", migrated["state"])
        assertEquals(cleared, store.read(account))
        assertNull(manager.resolve(account, video).apiKey)
    }

    @Test fun `manual key entry supersedes browser sign-in while transparent migration preserves it`() {
        for (transparentMigration in listOf(false, true)) {
            val store = MemoryStore()
            var fetches = 0
            val manager = manager(store) { _, _ ->
                fetches++
                NerdVpnKeyResult(200, key = replacementKey)
            }
            val intent = manager.beginAuth(account)["intent"] as Long
            if (transparentMigration) manager.setKey(account, originalKey, expectedRevision = 0)
            else manager.setKey(account, originalKey)
            val beforeAuthorization = store.read(account)
            val authorized = manager.authorize(account, token, intent)
            if (transparentMigration) {
                assertNull(authorized["superseded"])
                assertEquals("ready", authorized["state"])
                assertEquals(token, store.read(account)?.token)
                assertEquals(replacementKey, manager.resolve(account, video).apiKey)
                assertEquals(1, fetches)
            } else {
                assertEquals(true, authorized["superseded"])
                assertEquals(beforeAuthorization, store.read(account))
                assertNull(store.read(account)?.token)
                assertEquals(originalKey, manager.resolve(account, video).apiKey)
                assertEquals(0, fetches)
            }
        }
    }

    @Test fun `checking a ready manual key preserves access without a bearer token`() {
        val store = MemoryStore()
        val manager = manager(store)
        manager.setKey(account, originalKey)
        val before = store.read(account)
        assertEquals("ready", manager.check(account)["state"])
        assertEquals(before, store.read(account))
        assertEquals(originalKey, manager.resolve(account, video).apiKey)
    }

    @Test fun `read-only resolution returns a retained key without fetching or mutating access`() {
        val store = MemoryStore()
        val manager = manager(store)
        val saved = NerdVpnRecord(token = token, key = originalKey, state = "unavailable",
            revision = 4, intent = 7, credentialIntent = 11)
        store.write(account, saved)

        val result = manager.resolve(account, video, replacementKey, readOnly = true)
        assertEquals(originalKey, result.apiKey)
        assertEquals(4L, result.revision)
        assertEquals(11L, result.intent)
        assertNull(result.error)
        assertSame(saved, store.read(account))
        for (target in listOf("https://other.example/api/v1/stats".toHttpUrl(),
            origin.resolve("/api/v1/auth/api_key")!!)) {
            assertNull(manager.resolve(account, target, readOnly = true).apiKey)
        }
        val missing = manager.resolve(secondAccount, video, replacementKey, readOnly = true)
        assertEquals("missing", missing.error)
        assertNull(missing.apiKey)
        assertNull(store.read(secondAccount))
    }

    @Test fun `verified replacement must match the current authorization intent and revision`() {
        val store = MemoryStore()
        val manager = manager(store)
        val saved = NerdVpnRecord(token = token, key = originalKey, state = "unavailable",
            retryAt = initialTime + 10_000, revision = 4, intent = 7, credentialIntent = 11)
        store.write(account, saved)
        val status = manager.status(account)
        val revision = status["revision"] as Long
        val oldIntent = status["authIntent"] as Long
        assertEquals(true, status["hasKey"])
        assertEquals(11L, status["apiKeyIntent"])

        val signIn = manager.beginAuth(account)["intent"] as Long
        val pendingSignIn = store.read(account)
        assertEquals(true, manager.replaceKey(account, replacementKey, revision, oldIntent)["superseded"])
        assertEquals(true, manager.replaceKey(account, replacementKey, revision - 1, signIn)["superseded"])
        assertSame(pendingSignIn, store.read(account))

        val replaced = manager.replaceKey(account, replacementKey, revision, signIn)
        assertEquals("ready", replaced["state"])
        assertEquals(revision + 1, replaced["revision"])
        assertEquals(signIn + 1, replaced["authIntent"])
        assertEquals(12L, replaced["apiKeyIntent"])
        assertNull(replaced["retryAt"])
        assertEquals(token, store.read(account)?.token)
        assertEquals(replacementKey, store.read(account)?.key)
        assertEquals(true, manager.authorize(account, token, signIn)["superseded"])
        assertEquals(true, manager.replaceKey(account, originalKey, revision, signIn)["superseded"])
        assertEquals(replacementKey, store.read(account)?.key)
    }

    @Test fun `successful saved-key validation restores ready access without changing credential intent`() {
        val store = MemoryStore()
        val manager = manager(store)
        val saved = NerdVpnRecord(token = token, key = originalKey, state = "unavailable",
            availableAt = initialTime, retryAt = initialTime + 10_000,
            revision = 4, intent = 7, credentialIntent = 11)
        store.write(account, saved)

        assertEquals(true, manager.markKeyChecked(account, 3, 7)["superseded"])
        assertEquals(true, manager.markKeyChecked(account, 4, 6)["superseded"])
        assertSame(saved, store.read(account))
        assertEquals("ready", manager.markKeyChecked(account, 4, 7)["state"])
        val ready = store.read(account)
        assertEquals(saved.copy(state = "ready", revision = 5, availableAt = null, retryAt = null), ready)
        assertEquals("ready", manager.markKeyChecked(account, 5, 7)["state"])
        assertSame(ready, store.read(account))

        manager.clear(account)
        val tombstone = store.read(account)!!
        assertEquals(false, manager.status(account)["hasKey"])
        assertEquals(true, manager.markKeyChecked(account, 5, 7)["superseded"])
        assertEquals(true, manager.markKeyChecked(account, tombstone.revision, tombstone.intent)["superseded"])
        assertSame(tombstone, store.read(account))
    }

    @Test fun `ordinary upstream failures do not change gateway access state`() {
        val store = MemoryStore()
        val manager = manager(store)
        manager.setKey(account, originalKey)
        val before = store.read(account)
        manager.recover(account, "Upstream video failure", 503, null, originalKey, before!!.revision)
        manager.recover(account, "Unknown 403", 403, null, originalKey, before.revision)
        assertEquals(before, store.read(account))
        assertEquals(originalKey, manager.resolve(account, video).apiKey)
    }

    @Test fun `UTC eligibility timestamps accept valid fractional precision and reject invalid dates`() {
        val seconds = parseNerdVpnTimestamp("2026-11-14T09:30:00Z")!!
        assertEquals(seconds + 100, parseNerdVpnTimestamp("2026-11-14T09:30:00.1Z"))
        assertEquals(seconds + 120, parseNerdVpnTimestamp("2026-11-14T09:30:00.12Z"))
        assertEquals(seconds + 123, parseNerdVpnTimestamp("2026-11-14T09:30:00.123456Z"))
        assertNull(parseNerdVpnTimestamp("2026-02-30T09:30:00Z"))
        assertNull(parseNerdVpnTimestamp("2026-11-14T09:30:00+01:00"))
    }

    @Test fun `HTTP-date cooldown preserves the server deadline`() {
        val receivedAt = parseNerdVpnTimestamp("2026-11-19T19:30:00.250Z")!!
        val store = MemoryStore()
        var clock = receivedAt
        val header = "Thu, 19 Nov 2026 19:32:00 GMT"
        val manager = NerdVpnAccessManager(store, { _, _ ->
            NerdVpnKeyResult(503, retryAfterSeconds = nerdVpnRetryAfterSeconds(header, clock))
        }) { clock }
        store.write(account, NerdVpnRecord(token = token, key = originalKey, state = "ready"))
        assertEquals("unavailable", manager.check(account)["state"])
        clock += 119_000
        assertEquals("unavailable", manager.resolve(account, video).error)
        clock += 1000
        assertEquals(originalKey, manager.resolve(account, video).apiKey)
    }

    @Test fun `retry header parser accepts numeric and HTTP date forms`() {
        val receivedAt = parseNerdVpnTimestamp("2026-11-19T19:30:00.250Z")!!
        assertEquals(60L, nerdVpnRetryAfterSeconds("60", receivedAt))
        assertEquals(0L, nerdVpnRetryAfterSeconds("0", receivedAt))
        assertEquals(120L, nerdVpnRetryAfterSeconds("Thu, 19 Nov 2026 19:32:00 GMT", receivedAt))
        assertEquals(120L, nerdVpnRetryAfterSeconds("Thursday, 19-Nov-26 19:32:00 GMT", receivedAt))
        assertEquals(120L, nerdVpnRetryAfterSeconds("Thu Nov 19 19:32:00 2026", receivedAt))
        assertEquals(0L, nerdVpnRetryAfterSeconds("Thu, 19 Nov 2026 19:30:00 GMT", receivedAt))
        assertNull(nerdVpnRetryAfterSeconds("Thu, 19 Nov 2026 19:32:00 GMT trailing", receivedAt))
        assertNull(nerdVpnRetryAfterSeconds("Thu, 99 Nov 2026 19:32:00 GMT", receivedAt))
        assertNull(nerdVpnRetryAfterSeconds("999999999999999999999", receivedAt))
        assertNull(nerdVpnRetryAfterSeconds("Thu, 19 Nov 2026 19:32:00 GMT", Long.MIN_VALUE))
    }

    @Test fun `backup restores an approved saved key into a new account without network access`() {
        val source = manager(MemoryStore())
        source.setKey(account, originalKey)
        val backedUp = source.exportBackup(account).getValue("nerdVpnKey")
        val destinationStore = MemoryStore()
        val destination = manager(destinationStore)
        assertTrue(destination.restoreBackup(secondAccount, backedUp))
        assertEquals(originalKey, manager(destinationStore).resolve(secondAccount, video).apiKey)
        assertNull(destination.resolve(account, video).apiKey)
        assertNull(destination.resolve(secondAccount, "https://other.example/api/v1/stats".toHttpUrl()).apiKey)
    }

    @Test fun `backed-up key can renew from the restored recovery token`() {
        val source = manager(MemoryStore()) { _, _ -> NerdVpnKeyResult(200, key = originalKey) }
        source.authorize(account, token)
        val backup = source.exportBackup(account)
        assertEquals(setOf("nerdVpnKey", "nerdVpnToken"), backup.keys)
        var requests = 0
        val destination = manager(MemoryStore()) { context, suppliedToken ->
            assertEquals(secondAccount, context)
            assertEquals(token, suppliedToken)
            requests++
            NerdVpnKeyResult(200, key = replacementKey)
        }
        assertTrue(destination.restoreBackup(secondAccount, backup["nerdVpnKey"], backup["nerdVpnToken"]))
        val restored = destination.resolve(secondAccount, video)
        assertEquals(originalKey, restored.apiKey)
        assertEquals(0, requests)
        destination.recover(secondAccount, "invalid_credentials", 401, null, restored.apiKey, restored.revision,
            failedIntent = restored.intent)
        assertEquals(replacementKey, destination.resolve(secondAccount, video).apiKey)
        assertEquals(1, requests)
    }

    @Test fun `a pending recovery token restores without fetching until a normal request`() {
        val source = manager(MemoryStore()) { _, _ ->
            NerdVpnKeyResult(403, error = "not_yet_eligible")
        }
        source.authorize(account, token)
        val backup = source.exportBackup(account)
        assertEquals(setOf("nerdVpnToken"), backup.keys)

        var requests = 0
        val destination = manager(MemoryStore()) { _, suppliedToken ->
            assertEquals(token, suppliedToken)
            requests++
            NerdVpnKeyResult(200, key = replacementKey)
        }
        assertTrue(destination.restoreBackup(secondAccount, null, backup["nerdVpnToken"]))
        assertEquals(0, requests)
        assertEquals(replacementKey, destination.resolve(secondAccount, video).apiKey)
        assertEquals(1, requests)
    }

    @Test fun `backup skips a recovery token after a rejected sign-in`() {
        val manager = manager(MemoryStore()) { _, _ -> NerdVpnKeyResult(401) }
        assertEquals("signInRequired", manager.authorize(account, token)["state"])
        assertTrue(manager.exportBackup(account).isEmpty())
    }

    @Test fun `backup preserves existing accounts and rejects bad keys and unsupported origins`() {
        val store = MemoryStore()
        val manager = manager(store)
        val unsupported = account.copy(origin = "https://other.example".toHttpUrl())
        manager.setKey(account, replacementKey)
        val before = store.read(account)
        assertTrue(manager.exportBackup(unsupported).isEmpty())
        assertFalse(manager.restoreBackup(unsupported, originalKey))
        assertFalse(manager.restoreBackup(secondAccount, "invalid-key"))
        assertFalse(manager.restoreBackup(secondAccount, null, "bad\r\ntoken"))
        assertFalse(manager.restoreBackup(secondAccount, originalKey, ""))
        assertFalse(manager.restoreBackup(secondAccount, null, "t".repeat(65537)))
        assertFalse(manager.restoreBackup(account, originalKey))
        assertEquals(before, store.read(account))
        assertNull(store.read(secondAccount))

        manager.beginAuth(secondAccount)
        val pending = store.read(secondAccount)
        assertFalse(manager.restoreBackup(secondAccount, originalKey))
        assertEquals(pending, store.read(secondAccount))

        manager.clear(account)
        val cleared = store.read(account)
        assertFalse(manager.restoreBackup(account, originalKey))
        assertEquals(cleared, store.read(account))
    }

    @Test fun `backup skips a saved key after the server denied access`() {
        val manager = manager(MemoryStore())
        manager.setKey(account, originalKey)
        val resolved = manager.resolve(account, video)
        manager.recover(account, "access_denied", 403, null,
            resolved.apiKey, resolved.revision, failedIntent = resolved.intent)
        assertEquals("denied", manager.resolve(account, video).error)
        assertTrue(manager.exportBackup(account).isEmpty())
    }

    private fun manager(store: NerdVpnStore,
        fetch: (GatewayContext, String) -> NerdVpnKeyResult = { _, _ -> error("Unexpected key retrieval") }) =
        NerdVpnAccessManager(store, fetch) { initialTime }

    private class MemoryStore : NerdVpnStore {
        private val records = ConcurrentHashMap<String, NerdVpnRecord>()
        override fun read(context: GatewayContext): NerdVpnRecord? = records[context.key]
        override fun write(context: GatewayContext, record: NerdVpnRecord) { records[context.key] = record }
    }
}
