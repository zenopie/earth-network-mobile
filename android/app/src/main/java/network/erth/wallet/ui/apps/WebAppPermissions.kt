package network.erth.wallet.ui.apps

import android.content.Context
import android.net.Uri
import android.webkit.CookieManager
import android.webkit.WebStorage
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
    val walletId: String,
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

data class ContractAutoApprove(
    val walletId: String,
    val origin: String,
    val contract: String,
    val grantedAt: Long,
    val expiresAt: Long,
) {
    val host: String get() = runCatching { Uri.parse(origin).host }.getOrNull() ?: origin
    val shortContract: String
        get() = if (contract.length > 16) "${contract.take(10)}…${contract.takeLast(6)}" else contract
}

/** Wallet- and origin-scoped permission & recent-site persistence for Earth Wallet's in-wallet dApp browser. */
object WebAppPermissions {
    private const val PREFS = "earth_wallet_webapp_v1"
    // v2 keys grants by (walletId, origin); legacy v1 unscoped grants are intentionally not migrated.
    private const val KEY_GRANTS = "grants_v2"
    private const val KEY_RECENTS = "recents"
    private const val KEY_AUTO_APPROVE = "auto_approve_v1"
    const val AUTO_APPROVE_DURATION_MS = 24L * 60L * 60L * 1000L

    private var loaded = false

    var grants: List<SiteGrant> by mutableStateOf(emptyList())
        private set

    var recents: List<RecentSite> by mutableStateOf(emptyList())
        private set

    var contractAutoApprovals: List<ContractAutoApprove> by mutableStateOf(emptyList())
        private set

    private fun normalizeWalletId(walletId: String): String = walletId.trim().lowercase()

    fun init(context: Context) {
        if (loaded) return
        loaded = true
        val prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        grants = runCatching {
            val arr = JSONArray(prefs.getString(KEY_GRANTS, "[]") ?: "[]")
            (0 until arr.length()).mapNotNull { i ->
                val o = arr.getJSONObject(i)
                val wid = normalizeWalletId(o.optString("walletId", ""))
                val origin = o.optString("origin", "")
                if (wid.isEmpty() || origin.isEmpty()) return@mapNotNull null
                SiteGrant(
                    walletId = wid,
                    origin = origin,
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

        val now = System.currentTimeMillis()
        contractAutoApprovals = runCatching {
            val arr = JSONArray(prefs.getString(KEY_AUTO_APPROVE, "[]") ?: "[]")
            (0 until arr.length()).mapNotNull { i ->
                val o = arr.getJSONObject(i)
                val wid = normalizeWalletId(o.optString("walletId", ""))
                val origin = o.optString("origin", "")
                val contract = o.optString("contract", "")
                val expiresAt = o.optLong("expiresAt", 0L)
                if (wid.isEmpty() || origin.isEmpty() || contract.isEmpty() || expiresAt <= now) {
                    return@mapNotNull null
                }
                ContractAutoApprove(
                    walletId = wid,
                    origin = origin,
                    contract = contract,
                    grantedAt = o.optLong("grantedAt", 0L),
                    expiresAt = expiresAt,
                )
            }
        }.getOrDefault(emptyList())
    }

    fun grantsFor(walletId: String): List<SiteGrant> {
        val wid = normalizeWalletId(walletId)
        if (wid.isEmpty()) return emptyList()
        return grants.filter { it.walletId == wid }
    }

    fun grant(walletId: String, origin: String): SiteGrant? {
        val wid = normalizeWalletId(walletId)
        if (wid.isEmpty()) return null
        return grants.firstOrNull { it.walletId == wid && it.origin == origin }
    }

    fun isCovered(walletId: String, origin: String, requested: WebScope): Boolean {
        val existing = grant(walletId, origin) ?: return false
        return when (existing.scope) {
            WebScope.FVK -> true
            WebScope.IVK -> requested == WebScope.IVK || requested == WebScope.IDENTITY
            WebScope.IDENTITY -> requested == WebScope.IDENTITY
        }
    }

    fun approve(context: Context, walletId: String, origin: String, title: String, scope: WebScope) {
        init(context)
        val wid = normalizeWalletId(walletId)
        if (wid.isEmpty()) return
        val now = System.currentTimeMillis()
        val updated = grants.toMutableList()
        val idx = updated.indexOfFirst { it.walletId == wid && it.origin == origin }
        if (idx >= 0) {
            updated[idx] = updated[idx].copy(title = title, scope = scope)
        } else {
            updated.add(0, SiteGrant(walletId = wid, origin = origin, title = title, scope = scope, grantedAt = now))
        }
        grants = updated
        saveGrants(context)
    }

    fun revoke(context: Context, walletId: String, origin: String) {
        init(context)
        val wid = normalizeWalletId(walletId)
        if (wid.isEmpty()) return
        grants = grants.filterNot { it.walletId == wid && it.origin == origin }
        contractAutoApprovals = contractAutoApprovals.filterNot { it.walletId == wid && it.origin == origin }
        saveGrants(context)
        saveAutoApprovals(context)
    }

    fun revokeWallet(context: Context, walletId: String) {
        init(context)
        val wid = normalizeWalletId(walletId)
        if (wid.isEmpty()) return
        grants = grants.filterNot { it.walletId == wid }
        contractAutoApprovals = contractAutoApprovals.filterNot { it.walletId == wid }
        saveGrants(context)
        saveAutoApprovals(context)
    }

    fun revokeAll(context: Context) {
        init(context)
        grants = emptyList()
        contractAutoApprovals = emptyList()
        saveGrants(context)
        saveAutoApprovals(context)
    }

    fun activeAutoApprovals(walletId: String, origin: String? = null): List<ContractAutoApprove> {
        val wid = normalizeWalletId(walletId)
        if (wid.isEmpty()) return emptyList()
        val now = System.currentTimeMillis()
        return contractAutoApprovals.filter { item ->
            item.walletId == wid && item.expiresAt > now && (origin == null || item.origin == origin)
        }
    }

    fun isContractAutoApproved(context: Context, walletId: String, origin: String, contract: String): Boolean {
        init(context)
        val wid = normalizeWalletId(walletId)
        if (wid.isEmpty() || origin.isEmpty() || contract.isEmpty()) return false
        val now = System.currentTimeMillis()
        val pruned = contractAutoApprovals.filter { it.expiresAt > now }
        if (pruned.size != contractAutoApprovals.size) {
            contractAutoApprovals = pruned
            saveAutoApprovals(context)
        }
        return contractAutoApprovals.any {
            it.walletId == wid && it.origin == origin && it.contract == contract && it.expiresAt > now
        }
    }

    fun approveContractForDay(context: Context, walletId: String, origin: String, contract: String) {
        init(context)
        val wid = normalizeWalletId(walletId)
        if (wid.isEmpty() || origin.isEmpty() || contract.isEmpty()) return
        val now = System.currentTimeMillis()
        val entry = ContractAutoApprove(
            walletId = wid,
            origin = origin,
            contract = contract,
            grantedAt = now,
            expiresAt = now + AUTO_APPROVE_DURATION_MS,
        )
        val filtered = contractAutoApprovals.filterNot {
            it.expiresAt <= now || (it.walletId == wid && it.origin == origin && it.contract == contract)
        }.toMutableList()
        filtered.add(0, entry)
        contractAutoApprovals = filtered
        saveAutoApprovals(context)
    }

    fun revokeContractAutoApprove(context: Context, walletId: String, origin: String, contract: String? = null) {
        init(context)
        val wid = normalizeWalletId(walletId)
        if (wid.isEmpty()) return
        contractAutoApprovals = contractAutoApprovals.filterNot { item ->
            item.walletId == wid && item.origin == origin && (contract == null || item.contract == contract)
        }
        saveAutoApprovals(context)
    }

    /** Clears WebView cookies and HTML5 storage (localStorage / IndexedDB) on wallet deletion or forget. */
    fun clearWebViewData() {
        runCatching {
            val cm = CookieManager.getInstance()
            cm.removeAllCookies(null)
            cm.flush()
        }
        runCatching {
            WebStorage.getInstance().deleteAllData()
        }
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

    fun clearRecents(context: Context) {
        init(context)
        recents = emptyList()
        saveRecents(context)
    }

    fun safeOrigin(urlString: String?): String? {
        val uri = runCatching { Uri.parse(urlString ?: return null) }.getOrNull() ?: return null
        val scheme = uri.scheme?.lowercase() ?: return null
        val host = uri.host?.lowercase()?.takeIf { it.isNotEmpty() } ?: return null
        val allowed = scheme == "https" ||
            (BuildConfig.DEBUG && scheme == "http" && (host == "localhost" || host == "127.0.0.1"))
        if (!allowed) return null
        val port = uri.port
        val isDefaultPort = (scheme == "https" && port == 443) || (scheme == "http" && port == 80)
        return if (port != -1 && !isDefaultPort) "$scheme://$host:$port" else "$scheme://$host"
    }

    fun normalizeUrl(raw: String): String? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty() || trimmed.any { it.isWhitespace() }) return null
        val lower = trimmed.lowercase()
        val candidate = when {
            lower.startsWith("https://") -> trimmed
            lower.startsWith("http://") -> {
                val parsed = runCatching { Uri.parse(trimmed) }.getOrNull() ?: return null
                val host = parsed.host?.lowercase() ?: return null
                if (BuildConfig.DEBUG && (host == "localhost" || host == "127.0.0.1")) {
                    trimmed
                } else {
                    "https://" + trimmed.removeRange(0, "http://".length)
                }
            }
            trimmed.contains("://") -> return null
            else -> "https://$trimmed"
        }
        val uri = runCatching { Uri.parse(candidate) }.getOrNull() ?: return null
        val host = uri.host?.lowercase() ?: return null
        if (safeOrigin(candidate) == null) return null
        if (!host.contains('.') && host != "localhost") return null
        return candidate
    }

    private fun saveGrants(context: Context) {
        val arr = JSONArray()
        grants.forEach { g ->
            arr.put(
                JSONObject()
                    .put("walletId", g.walletId)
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

    private fun saveAutoApprovals(context: Context) {
        val arr = JSONArray()
        contractAutoApprovals.forEach { item ->
            arr.put(
                JSONObject()
                    .put("walletId", item.walletId)
                    .put("origin", item.origin)
                    .put("contract", item.contract)
                    .put("grantedAt", item.grantedAt)
                    .put("expiresAt", item.expiresAt)
            )
        }
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putString(KEY_AUTO_APPROVE, arr.toString()).apply()
    }
}
