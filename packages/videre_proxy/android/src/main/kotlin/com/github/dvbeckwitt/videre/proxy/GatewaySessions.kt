package com.github.dvbeckwitt.videre.proxy

import android.content.Context
import android.content.SharedPreferences
import android.os.Handler
import android.os.Looper
import android.webkit.CookieManager
import androidx.webkit.CookieManagerCompat
import androidx.webkit.ProfileStore
import androidx.webkit.Profile
import androidx.webkit.ServiceWorkerControllerCompat
import androidx.webkit.WebViewFeature
import java.text.ParsePosition
import java.text.SimpleDateFormat
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/**
 * Chromium's app-private, account-isolated profile owns cookie scope and expiry.
 * Preferences store only origin, revision and status; no copied cookie headers.
 * The app excludes WebView data and this status file from backup/transfer.
 */
object GatewaySessions : GatewayCookieAccess {
    private val main = Handler(Looper.getMainLooper())
    private var preferences: SharedPreferences? = null

    @Synchronized fun initialize(context: Context) {
        if (preferences == null) {
            onMain {
                if (supported()) ServiceWorkerControllerCompat.getInstance()
                    .serviceWorkerWebSettings.blockNetworkLoads = true
            }
            val stored = context.applicationContext
                .getSharedPreferences("videre_gateway_sessions", Context.MODE_PRIVATE)
            val abandonedProfiles = recoverInterruptedGatewaySignIns(stored)
            preferences = stored
            if (abandonedProfiles.isNotEmpty()) main.post {
                if (supported()) abandonedProfiles.forEach { name ->
                    runCatching { clearProfile(name) }
                }
            }
        }
        GatewayCookieAccessRegistry.provider = this
    }

    fun supported(): Boolean = onMain {
        runCatching {
            WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE) &&
                WebViewFeature.isFeatureSupported(WebViewFeature.SERVICE_WORKER_BASIC_USAGE) &&
                WebViewFeature.isFeatureSupported(WebViewFeature.SERVICE_WORKER_BLOCK_NETWORK_LOADS)
        }.getOrDefault(false)
    }

    private fun store(): SharedPreferences = preferences ?: throw GatewaySessionUnavailable()
    private fun enabled(context: GatewayContext) = store().getString(context.originPreference, null) == context.origin.toString()
    private fun revision(context: GatewayContext) = store().getLong(context.revisionPreference, 0)

    /** Local-only cache admission: never loads cookies or starts a WebView. */
    internal fun cacheAdmissionRevision(context: GatewayContext): Long {
        if (store().getBoolean(context.pendingPreference, false) ||
            (enabled(context) && store().getBoolean(context.expiredPreference, false))) {
            throw GatewayAuthenticationRequired()
        }
        return revision(context)
    }

    internal fun allowsAnonymousMediaOpening(context: GatewayContext): Boolean =
        !enabled(context) && !store().getBoolean(context.pendingPreference, false)

    fun status(context: GatewayContext): Map<String, Any> = onMain {
        val available = supported()
        val pending = store().getBoolean(context.pendingPreference, false)
        val active = enabled(context) || pending
        mapOf("supported" to available, "enabled" to active,
            "revision" to revision(context),
            "needsSignIn" to (active && (!available || pending || store().getBoolean(context.expiredPreference, false))))
    }

    /** Called on the UI thread before attaching a WebView to this profile. */
    fun beginSignIn(context: GatewayContext): Long = onMain {
        if (!supported()) throw GatewaySessionUnavailable()
        val next = revision(context) + 1
        val profileName = "${context.profileName}_$next"
        check(store().edit().putLong(context.revisionPreference, next)
            .remove("cancelledRevision_${context.key}")
            .putBoolean(context.pendingPreference, true)
            .putString("pendingProfile_${context.key}", profileName).commit())
        protectedProfile(profileName)
        next
    }

    fun signInProfileName(context: GatewayContext, expectedRevision: Long): String = onMain {
        check(revision(context) == expectedRevision && store().getBoolean(context.pendingPreference, false))
        store().getString("pendingProfile_${context.key}", null) ?: throw GatewaySessionUnavailable()
    }

    fun completeSignIn(context: GatewayContext, expectedRevision: Long): Boolean = onMain {
        if (!supported() || revision(context) != expectedRevision) return@onMain false
        val profileName = signInProfileName(context, expectedRevision)
        val previous = store().getString("profile_${context.key}", null)
        val manager = protectedProfile(profileName).cookieManager
        manager.flush()
        val saved = store().edit().putString(context.originPreference, context.origin.toString())
            .remove("cancelledRevision_${context.key}")
            .putString("profile_${context.key}", profileName)
            .remove(context.pendingPreference).remove("pendingProfile_${context.key}")
            .putBoolean(context.expiredPreference, false).commit()
        if (saved && previous != null && previous != profileName) clearProfile(previous)
        saved
    }

    fun cancelSignIn(context: GatewayContext, expectedRevision: Long) = onMain {
        if (revision(context) == expectedRevision) {
            val pendingProfile = store().getString("pendingProfile_${context.key}", null)
            check(store().edit().remove(context.pendingPreference)
                .remove("pendingProfile_${context.key}")
                .putLong("cancelledRevision_${context.key}", expectedRevision)
                .putLong(context.revisionPreference, expectedRevision + 1).commit())
            if (pendingProfile != null) clearProfile(pendingProfile)
        }
        Unit
    }

    fun signOut(context: GatewayContext, expectedRevision: Long? = null) {
        val clearing = onMain {
            if (expectedRevision != null && revision(context) != expectedRevision &&
                !(revision(context) == expectedRevision + 1 &&
                    store().getLong("cancelledRevision_${context.key}", -1) == expectedRevision)) {
                return@onMain emptyList<CountDownLatch>()
            }
            val names = listOfNotNull(store().getString("profile_${context.key}", null),
                store().getString("pendingProfile_${context.key}", null)).distinct()
            check(store().edit().remove(context.originPreference)
                .remove(context.expiredPreference).remove("profile_${context.key}")
                .remove("cancelledRevision_${context.key}")
                .remove(context.pendingPreference).remove("pendingProfile_${context.key}")
                .putLong(context.revisionPreference, revision(context) + 1).commit())
            if (supported()) names.map { clearProfile(it) } else emptyList()
        }
        // Never block the UI thread on a CookieManager callback to that thread.
        if (Looper.myLooper() != Looper.getMainLooper()) clearing.forEach {
            if (!it.await(10, TimeUnit.SECONDS)) throw GatewaySessionUnavailable()
        }
    }

    // Only the completed, account-owned profile can contribute to a backup.
    // Chromium exposes cookies by URL, so query the instance and its API paths.
    fun exportBackup(context: GatewayContext, serverUrl: String): List<String> = onMain {
        if (!enabled(context) || store().getBoolean(context.pendingPreference, false) ||
            store().getBoolean(context.expiredPreference, false) || !supported() ||
            !WebViewFeature.isFeatureSupported(WebViewFeature.GET_COOKIE_INFO)) return@onMain emptyList()
        val url = serverUrl.toHttpUrlOrNull()?.takeIf(context::allows) ?: return@onMain emptyList()
        val instance = url.newBuilder().query(null).fragment(null).build()
        val instanceRoot = instance.newBuilder().encodedPath(instance.encodedPath.trimEnd('/') + "/").build()
        val paths = listOfNotNull(context.origin, instance,
            instanceRoot.resolve("api/v1/"), instanceRoot.resolve("api/v1/auth/api_key"),
            context.origin.resolve("api/v1/"), context.origin.resolve("api/v1/auth/api_key"),
            context.origin.resolve("outpost.goauthentik.io/")).distinct()
        val manager = cookieManager(context)
        val selected = linkedMapOf<String, String>()
        val now = System.currentTimeMillis()
        for (path in paths) {
            for (cookie in CookieManagerCompat.getCookieInfo(manager, path.toString())) {
                val parsed = gatewayBackupCookie(cookie, context.origin.host, now) ?: continue
                selected.putIfAbsent(parsed.identity, cookie)
                if (selected.size == MAX_BACKUP_GATEWAY_COOKIES) return@onMain selected.values.toList()
            }
        }
        selected.values.toList()
    }

    /** Install into a fresh profile without replacing any existing sign-in. */
    fun restoreBackup(context: GatewayContext, cookies: List<String>): Boolean {
        if (Looper.myLooper() == Looper.getMainLooper() || cookies.size !in 1..MAX_BACKUP_GATEWAY_COOKIES) {
            return false
        }
        val now = System.currentTimeMillis()
        val valid = cookies.mapNotNull { gatewayBackupCookie(it, context.origin.host, now) }
            .distinctBy { it.identity }
        if (valid.isEmpty()) return false

        val settled = CountDownLatch(1)
        val installed = AtomicBoolean(false)
        val stagedRevision = onMain {
            if (!supported() || enabled(context) || store().getBoolean(context.pendingPreference, false)) {
                return@onMain null
            }
            val next = revision(context) + 1
            fun current() = revision(context) == next && store().getBoolean(context.pendingPreference, false)
            fun finish(accepted: Boolean) {
                try {
                    if (current() && accepted) {
                        installed.set(runCatching { completeSignIn(context, next) }.getOrDefault(false))
                    }
                    if (!installed.get() && current()) runCatching { cancelSignIn(context, next) }
                } finally {
                    settled.countDown()
                }
            }
            try {
                beginSignIn(context)
                val manager = protectedProfile(signInProfileName(context, next)).cookieManager
                var pending = valid.size
                var accepted = true
                valid.forEach { cookie ->
                    manager.setCookie(context.origin.toString(), cookie.setCookieValue) { success ->
                        accepted = accepted && success
                        if (--pending == 0) finish(accepted)
                    }
                }
            } catch (_: Exception) {
                finish(false)
            }
            next
        } ?: return false
        if (!runCatching { settled.await(10, TimeUnit.SECONDS) }.getOrDefault(false)) onMain {
            if (revision(context) == stagedRevision && store().getBoolean(context.pendingPreference, false)) {
                cancelSignIn(context, stagedRevision)
            }
        }
        return installed.get()
    }

    override fun resolve(context: GatewayContext, url: HttpUrl): GatewayCookies = onMain {
        if (!context.allows(url)) return@onMain GatewayCookies(false, false)
        if (store().getBoolean(context.pendingPreference, false)) {
            return@onMain GatewayCookies(true, true, revision = revision(context))
        }
        if (!enabled(context)) return@onMain GatewayCookies(false, false)
        if (!supported() || store().getBoolean(context.expiredPreference, false)) {
            return@onMain GatewayCookies(true, true, revision = revision(context))
        }
        GatewayCookies(true, false, cookieManager(context).getCookie(url.toString()), revision(context))
    }

    override fun ingest(context: GatewayContext, url: HttpUrl, cookies: List<String>,
        statusCode: Int, contentType: String?, location: String?, revision: Long?): Boolean = onMain {
        if (!context.allows(url) || !enabled(context) || revision == null ||
            revision != revision(context)) return@onMain false
        if (!supported()) return@onMain true
        require(cookies.size <= 100 && cookies.all { it.length <= 16384 }) { "Invalid server cookies." }
        val manager = cookieManager(context)
        cookies.forEach { manager.setCookie(url.toString(), it) }
        if (cookies.isNotEmpty()) manager.flush()
        val required = gatewayRequiresSignIn(url, statusCode, contentType, location)
        if (required) check(store().edit().putBoolean(context.expiredPreference, true).commit())
        required
    }

    private fun cookieManager(context: GatewayContext): CookieManager =
        protectedProfile(
            store().getString("profile_${context.key}", null) ?: throw GatewaySessionUnavailable()).cookieManager

    /** Worker settings are process-local, so restore them for saved profiles too. */
    private fun protectedProfile(name: String): Profile {
        if (!supported()) throw GatewaySessionUnavailable()
        return ProfileStore.getInstance().getOrCreateProfile(name).also {
            it.serviceWorkerController.serviceWorkerWebSettings.blockNetworkLoads = true
        }
    }

    /** Loaded profiles cannot be deleted until a later WebView process. Clear
     * their data instead, and report completion before returning a login token. */
    fun clearTemporaryBrowserProfile(name: String, completed: (Boolean) -> Unit) = onMain {
        clearProfile(name, completed)
        Unit
    }

    /** A fresh profile per login prevents asynchronous clear/relogin races. */
    private fun clearProfile(name: String, completed: ((Boolean) -> Unit)? = null): CountDownLatch {
        val cleared = CountDownLatch(1)
        var finished = false
        fun finish(success: Boolean) {
            if (finished) return
            finished = true
            // Existing blocking sign-out callers require a successful clear;
            // failure retains their bounded timeout instead of reporting success.
            if (success) cleared.countDown()
            completed?.invoke(success)
        }
        try {
            val profiles = ProfileStore.getInstance()
            // Some Chromium versions return an unusable profile for an unknown
            // name. An unused pending profile may not survive a restart.
            if (name !in profiles.allProfileNames) finish(true)
            else {
                val profile = protectedProfile(name)
                profile.webStorage.deleteAllData()
                profile.cookieManager.removeAllCookies {
                    finish(runCatching { profile.cookieManager.flush() }.isSuccess)
                }
            }
        } catch (error: Exception) {
            if (completed == null) throw error
            finish(false)
        }
        return cleared
    }

    private fun <T> onMain(action: () -> T): T {
        if (Looper.myLooper() == Looper.getMainLooper()) return action()
        val result = AtomicReference<Result<T>>()
        val ready = CountDownLatch(1)
        main.post { result.set(runCatching(action)); ready.countDown() }
        if (!ready.await(10, TimeUnit.SECONDS)) throw GatewaySessionUnavailable()
        return result.get().getOrThrow()
    }
}

private const val MAX_BACKUP_GATEWAY_COOKIES = 100

internal class GatewayBackupCookie(val identity: String, val setCookieValue: String)
private val backupCookieToken = Regex("[!#$%&'*+.^_`|~0-9a-zA-Z-]+")

/** Narrow Chromium's attribute output to the matching account origin. Session,
 * expired, parent-domain, partitioned, and unrecognized cookies stay behind. */
internal fun gatewayBackupCookie(line: String, host: String, now: Long): GatewayBackupCookie? {
    if (line.length !in 1..16384 || line.any { it !in ' '..'~' }) return null
    val parts = line.split(';').map(String::trim)
    val token = parts.first()
    val separator = token.indexOf('=')
    if (separator <= 0 || !backupCookieToken.matches(token.substring(0, separator))) return null
    val attributes = linkedMapOf<String, String?>()
    for (attribute in parts.drop(1)) {
        val index = attribute.indexOf('=')
        val name = (if (index >= 0) attribute.substring(0, index) else attribute)
            .trim().lowercase(Locale.US)
        val value = if (index >= 0) attribute.substring(index + 1).trim() else null
        if (attributes.containsKey(name)) return null
        when (name) {
            "domain", "path", "expires" -> if (value.isNullOrEmpty()) return null
            "samesite" -> if (value?.lowercase(Locale.US) !in setOf("strict", "lax", "none")) return null
            "secure", "httponly" -> if (value != null) return null
            else -> return null
        }
        attributes[name] = value
    }
    val domain = attributes["domain"]?.lowercase(Locale.US) ?: return null
    if (domain != host && domain != ".$host") return null
    val path = attributes["path"]?.takeIf { it.startsWith('/') } ?: return null
    val expires = attributes["expires"] ?: return null
    val format = SimpleDateFormat("EEE, dd MMM yyyy HH:mm:ss 'GMT'", Locale.US).apply {
        isLenient = false
        timeZone = TimeZone.getTimeZone("GMT")
    }
    val position = ParsePosition(0)
    val expiration = format.parse(expires, position) ?: return null
    if (position.index != expires.length || expiration.time <= now) return null

    // Chromium writes the exact host without a dot for host-only cookies. A
    // Domain attribute on replay would widen one to matching subdomains.
    if (domain == host) attributes.remove("domain")
    val value = buildString {
        append(token)
        attributes.forEach { (name, value) ->
            append("; ")
            append(name)
            if (value != null) {
                append('=')
                append(value)
            }
        }
    }
    return GatewayBackupCookie("${token.substring(0, separator)}|$domain|$path", value)
}

/** Only run on first initialization: another Flutter engine must not cancel a live sign-in. */
internal fun recoverInterruptedGatewaySignIns(preferences: SharedPreferences): List<String> {
    val stored = preferences.all
    val interrupted = stored.filter { (name, value) -> name.startsWith("pending_") && value == true }
        .keys.map { it.removePrefix("pending_") }.filter { key ->
            !((stored["origin_$key"] as? String).isNullOrEmpty()) &&
                !((stored["profile_$key"] as? String).isNullOrEmpty())
        }
    if (interrupted.isEmpty()) return emptyList()
    val editor = preferences.edit()
    val abandonedProfiles = mutableListOf<String>()
    for (key in interrupted) {
        // The previous completed profile remains authoritative, including its expiration state.
        // Advance the revision so neither a late login nor an old response can replace it.
        editor.remove("pending_$key").remove("pendingProfile_$key")
            .remove("cancelledRevision_$key")
            .putLong("revision_$key", (stored["revision_$key"] as? Long ?: 0L) + 1)
        val pendingProfile = stored["pendingProfile_$key"] as? String
        if (pendingProfile != null && pendingProfile != stored["profile_$key"]) {
            abandonedProfiles.add(pendingProfile)
        }
    }
    check(editor.commit())
    return abandonedProfiles.distinct()
}

internal fun gatewayRequiresSignIn(url: HttpUrl, statusCode: Int, contentType: String?, location: String?): Boolean {
    if (statusCode in 500..599 || (statusCode == 429 && isNerdVpnOrigin(url))) return false
    val html = contentType?.substringBefore(';')?.trim()?.equals("text/html", ignoreCase = true) == true
    val loginPath = location?.let { url.resolve(it)?.encodedPath }.orEmpty()
    val authRedirect = statusCode in 300..399 &&
        (loginPath.startsWith("/outpost.goauthentik.io/") || loginPath.startsWith("/application/o/authorize") ||
            loginPath.startsWith("/if/flow/") || loginPath == "/login")
    return (statusCode in setOf(401, 403) && html) || authRedirect ||
        (html && (url.encodedPath.contains("/api/") || url.encodedPath.endsWith("/videoplayback")))
}
