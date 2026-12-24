package network.erth.wallet.ui.apps

import android.content.Context
import android.net.Uri
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import network.erth.wallet.BuildConfig
import org.json.JSONArray
import org.json.JSONObject

enum class WebScope(val rawValue: String, val label: String, val detail: String) {
    FVK("fvk", "Full Viewing Key", "Can scan incoming and outgoing shielded activity, balances, and handle."),
    IVK("ivk", "Incoming Viewing Key", "Can scan incoming shielded notes, balances, and handle."),
    IDENTITY("identity", "Identity Only", "Can read your handle and verification status without viewing keys.");

    companion object {
        fun fromRaw(raw: String?): WebScope =
            entries.firstOrNull { it.rawValue.equals(raw, ignoreCase = true) } ?: FVK
    }
}

data class SiteGrant(
    val origin: String,
    val title: String,
    val scope: WebScope,
    val grantedAt: Long,
) {
    val host: String get() = runCatching { Uri.parse(origin).host }.getOrNull() ?: origin
}

data class RecentSite(
    val urlString: String,
    val title: String,
    val visitedAt: Long,
) {
    val host: String get() = runCatching { Uri.parse(urlString).host }.getOrNull() ?: urlString
}

/** Origin-scoped permission & recent-site persistence for Earth Wallet's in-wallet dApp browser. */
object WebAppPermissions {
    private const val PREFS = "earth_wallet_webapp_v1"
    private const val KEY_GRANTS = "grants"
    private const val KEY_RECENTS = "recents"

    private var loaded = false

    var grants: List<SiteGrant> by mutableStateOf(emptyList())
        private set

    var recents: List<RecentSite> by mutableStateOf(emptyList())
        private set

    fun init(context: Context) {
        if (loaded) return
        loaded = true
        val prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        grants = runCatching {
            val arr = JSONArray(prefs.getString(KEY_GRANTS, "[]") ?: "[]")
            (0 until arr.length()).map { i ->
                val o = arr.getJSONObject(i)
                SiteGrant(
                    origin = o.getString("origin"),
                    title = o.optString("title", ""),
                    scope = WebScope.fromRaw(o.optString("scope", "fvk")),
                    grantedAt = o.optLong("grantedAt", 0L),
                )
            }
        }.getOrDefault(emptyList())

        recents = runCatching {
            val arr = JSONArray(prefs.getString(KEY_RECENTS, "[]") ?: "[]")
            (0 until arr.length()).map { i ->
                val o = arr.getJSONObject(i)
                RecentSite(
                    urlString = o.getString("urlString"),
                    title = o.optString("title", ""),
                    visitedAt = o.optLong("visitedAt", 0L),
                )
            }
        }.getOrDefault(emptyList())
    }

    fun grant(origin: String): SiteGrant? = grants.firstOrNull { it.origin == origin }

    fun isCovered(origin: String, requested: WebScope): Boolean {
        val existing = grant(origin) ?: return false
        return when (existing.scope) {
            WebScope.FVK -> true
            WebScope.IVK -> requested == WebScope.IVK || requested == WebScope.IDENTITY
            WebScope.IDENTITY -> requested == WebScope.IDENTITY
        }
    }

    fun approve(context: Context, origin: String, title: String, scope: WebScope) {
        init(context)
        val now = System.currentTimeMillis()
        val updated = grants.toMutableList()
        val idx = updated.indexOfFirst { it.origin == origin }
        if (idx >= 0) {
            updated[idx] = updated[idx].copy(title = title, scope = scope)
        } else {
            updated.add(0, SiteGrant(origin = origin, title = title, scope = scope, grantedAt = now))
        }
        grants = updated
        saveGrants(context)
    }

    fun revoke(context: Context, origin: String) {
        init(context)
        grants = grants.filterNot { it.origin == origin }
        saveGrants(context)
    }

    fun recordVisit(context: Context, urlString: String, title: String?) {
        init(context)
        val uri = runCatching { Uri.parse(urlString) }.getOrNull() ?: return
        val host = uri.host ?: urlString
        val cleanTitle = title?.trim()?.takeIf { it.isNotEmpty() }?.take(64) ?: host
        val isRoot = uri.path.isNullOrEmpty() || uri.path == "/"
        val updated = recents.filterNot {
            it.urlString == urlString || (isRoot && it.host == host)
        }.toMutableList()
        updated.add(0, RecentSite(urlString = urlString, title = cleanTitle, visitedAt = System.currentTimeMillis()))
        recents = updated.take(12)
        saveRecents(context)
    }

    fun removeRecent(context: Context, urlString: String) {
        init(context)
        recents = recents.filterNot { it.urlString == urlString }
        saveRecents(context)
    }

    fun safeOrigin(urlString: String?): String? {
        val uri = runCatching { Uri.parse(urlString ?: return null) }.getOrNull() ?: return null
        val scheme = uri.scheme?.lowercase() ?: return null
        val host = uri.host?.lowercase()?.takeIf { it.isNotEmpty() } ?: return null
        val allowed = scheme == "https" ||
            (BuildConfig.DEBUG && scheme == "http" && (host == "localhost" || host == "127.0.0.1"))
        if (!allowed) return null
        return if (uri.port != -1) "$scheme://$host:${uri.port}" else "$scheme://$host"
    }

    fun normalizeUrl(raw: String): String? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty() || trimmed.contains(' ')) return null
        val lower = trimmed.lowercase()
        val candidate = when {
            lower.startsWith("https://") -> trimmed
            lower.startsWith("http://") -> {
                if (BuildConfig.DEBUG && (lower.startsWith("http://localhost") || lower.startsWith("http://127.0.0.1"))) {
                    trimmed
                } else {
                    "https://" + trimmed.removeRange(0, "http://".length)
                }
            }
            else -> "https://$trimmed"
        }
        val uri = runCatching { Uri.parse(candidate) }.getOrNull() ?: return null
        val host = uri.host ?: return null
        if (!host.contains('.') && host != "localhost") return null
        return candidate
    }

    private fun saveGrants(context: Context) {
        val arr = JSONArray()
        grants.forEach { g ->
            arr.put(
                JSONObject()
                    .put("origin", g.origin)
                    .put("title", g.title)
                    .put("scope", g.scope.rawValue)
                    .put("grantedAt", g.grantedAt)
            )
        }
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putString(KEY_GRANTS, arr.toString()).apply()
    }

    private fun saveRecents(context: Context) {
        val arr = JSONArray()
        recents.forEach { r ->
            arr.put(
                JSONObject()
                    .put("urlString", r.urlString)
                    .put("title", r.title)
                    .put("visitedAt", r.visitedAt)
            )
        }
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putString(KEY_RECENTS, arr.toString()).apply()
    }
}
