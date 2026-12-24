package network.erth.wallet.ui.apps

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Base64
import android.webkit.JavascriptInterface
import android.webkit.WebView
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import network.erth.wallet.Constants
import network.erth.wallet.crypto.EarthWallet
import network.erth.wallet.privacy.PrivacySession
import network.erth.wallet.privacy.PrivacyWallet
import network.erth.wallet.privacy.tx.PrivateMsgs
import network.erth.wallet.ui.components.formatUerth
import network.erth.wallet.ui.privacy.PersonalState
import network.erth.wallet.ui.tx.TxConfirmDetails
import network.erth.wallet.ui.tx.TxController
import network.erth.wallet.ui.wallet.WalletUiState
import org.json.JSONArray
import org.json.JSONObject

data class WebConnectPrompt(
    val origin: String,
    val siteTitle: String,
    val scope: WebScope,
    val resolve: (Boolean) -> Unit,
)

/**
 * Native `window.earth` provider injected into Earth Wallet Android's in-wallet WebView.
 * Mirrors iOS `EarthWebProviderScript` and `earth-wallet-extension` bit-for-bit.
 */
object EarthWebProviderScript {
    const val JS_INTERFACE = "earthWalletAndroid"

    val source: String = """
        (function () {
          if (window.earth && window.earth.isEarthWallet) return;

          var nextId = 1;
          var pending = new Map();
          var listeners = new Map();

          window.__earthBridgeResolve = function (id, payload) {
            var entry = pending.get(id);
            if (!entry) return;
            pending.delete(id);
            entry.resolve(payload);
          };

          window.__earthBridgeReject = function (id, message) {
            var entry = pending.get(id);
            if (!entry) return;
            pending.delete(id);
            entry.reject(new Error(message || "Earth Wallet request rejected"));
          };

          window.__earthBridgeEmit = function (eventName, payload) {
            var set = listeners.get(eventName);
            if (!set) return;
            set.forEach(function (fn) {
              try { fn(payload); } catch (_) {}
            });
          };

          function request(method, params) {
            var id = nextId++;
            return new Promise(function (resolve, reject) {
              pending.set(id, { resolve: resolve, reject: reject });
              try {
                window.$JS_INTERFACE.postMessage(JSON.stringify({
                  id: id,
                  method: String(method || ""),
                  params: params || {}
                }));
              } catch (err) {
                pending.delete(id);
                reject(err);
              }
            });
          }

          var provider = {
            isEarthWallet: true,
            isInWalletBrowser: true,
            version: "1.0.0",
            chainId: "${Constants.EARTH_CHAIN_ID}",
            request: request,
            connect: function (options) { return request("connect", options || {}); },
            disconnect: function () { return request("disconnect", {}); },
            getAccount: function () { return request("getAccount", {}); },
            getViewingKeys: function () { return request("getViewingKeys", {}); },
            getBalances: function () { return request("getBalances", {}); },
            sync: function () { return request("sync", {}); },
            executeContractPrivate: function (params) { return request("executeContractPrivate", params || {}); },
            voteCaretaker: function (params) { return request("voteCaretaker", params || {}); },
            on: function (eventName, fn) {
              if (typeof fn !== "function") return;
              var set = listeners.get(eventName);
              if (!set) { set = new Set(); listeners.set(eventName, set); }
              set.add(fn);
            },
            off: function (eventName, fn) {
              var set = listeners.get(eventName);
              if (set) set.delete(fn);
            }
          };

          Object.defineProperty(window, "earth", {
            value: Object.freeze(provider),
            writable: false,
            configurable: false
          });

          try {
            window.dispatchEvent(new Event("earth#initialized"));
          } catch (_) {}
        })();
    """.trimIndent()

    /** Lightweight theme-luminance detector so Whisper Hairline chrome adapts to dark pages. */
    val themeProbeJs: String = """
        (function () {
          try {
            var meta = document.querySelector('meta[name="theme-color"]');
            var raw = meta ? meta.getAttribute('content') : '';
            if (!raw) {
              raw = getComputedStyle(document.body || document.documentElement).backgroundColor || '';
            }
            var m = raw.match(/rgba?\((\d+),\s*(\d+),\s*(\d+)/i);
            var r, g, b;
            if (m) {
              r = parseInt(m[1], 10); g = parseInt(m[2], 10); b = parseInt(m[3], 10);
            } else if (/^#[0-9a-f]{6}$/i.test(raw.trim())) {
              var h = raw.trim().slice(1);
              r = parseInt(h.slice(0, 2), 16);
              g = parseInt(h.slice(2, 4), 16);
              b = parseInt(h.slice(4, 6), 16);
            } else {
              return false;
            }
            var lum = (0.299 * r + 0.587 * g + 0.114 * b) / 255.0;
            return lum < 0.35;
          } catch (_) {
            return false;
          }
        })();
    """.trimIndent()
}

/** Handles `window.earth` calls from one active WebView session. */
class WebAppBridge(
    private val context: Context,
    private val scope: CoroutineScope,
    private val tx: TxController,
    private val walletState: () -> WalletUiState?,
    private val personalState: () -> PersonalState?,
    private val onRefreshWallet: () -> Unit,
    private val onConnectPrompt: (WebConnectPrompt) -> Unit,
    private val onVoteCaretaker: () -> Unit,
) {
    private val mainHandler = Handler(Looper.getMainLooper())
    @Volatile var webView: WebView? = null

    @JavascriptInterface
    fun postMessage(rawJson: String) {
        val parsed = runCatching { JSONObject(rawJson) }.getOrNull() ?: return
        val callId = parsed.optInt("id", -1)
        val method = parsed.optString("method", "")
        val params = parsed.optJSONObject("params") ?: JSONObject()
        if (callId < 0 || method.isEmpty()) return

        mainHandler.post {
            val wv = webView ?: return@post
            val url = wv.url
            val origin = WebAppPermissions.safeOrigin(url)
            if (origin == null) {
                reject(callId, "Only HTTPS sites can connect to Earth Wallet.")
                return@post
            }
            val siteTitle = wv.title?.trim()?.takeIf { it.isNotEmpty() }?.take(48)
                ?: (runCatching { Uri.parse(origin).host }.getOrNull() ?: origin)

            scope.launch {
                try {
                    val result = dispatch(method, params, origin, siteTitle)
                    resolve(callId, result)
                } catch (e: Throwable) {
                    reject(callId, e.message ?: "Earth Wallet request failed.")
                }
            }
        }
    }

    private suspend fun dispatch(
        method: String,
        params: JSONObject,
        origin: String,
        siteTitle: String,
    ): Any? {
        WebAppPermissions.init(context)
        return when (method) {
            "connect" -> {
                val requested = WebScope.fromRaw(params.optString("scope", "fvk"))
                if (!WebAppPermissions.isCovered(origin, requested)) {
                    val decision = CompletableDeferred<Boolean>()
                    mainHandler.post {
                        onConnectPrompt(
                            WebConnectPrompt(origin, siteTitle, requested) { ok ->
                                decision.complete(ok)
                            }
                        )
                    }
                    if (!decision.await()) throw IllegalStateException("Connection declined.")
                    WebAppPermissions.approve(context, origin, siteTitle, requested)
                }
                onRefreshWallet()
                accountPayload(WebAppPermissions.grant(origin)?.scope ?: requested)
            }

            "disconnect" -> {
                WebAppPermissions.revoke(context, origin)
                JSONObject().put("disconnected", true)
            }

            "getAccount" -> {
                val grant = WebAppPermissions.grant(origin) ?: return null
                accountPayload(grant.scope)
            }

            "getViewingKeys" -> {
                val grant = WebAppPermissions.grant(origin)
                    ?: throw IllegalStateException("Site not connected. Call window.earth.connect() first.")
                if (grant.scope != WebScope.FVK && grant.scope != WebScope.IVK) {
                    throw IllegalStateException("Viewing keys not granted for this site.")
                }
                val keys = withContext(Dispatchers.IO) { PrivacySession.wallet(context).keys }
                val out = JSONObject()
                    .put("chainId", Constants.EARTH_CHAIN_ID)
                    .put("scope", grant.scope.rawValue)
                    .put("shieldedAddress", walletState()?.shieldedAddress.orEmpty())
                    .put("ivk", keys.incomingViewingKey.encode())
                if (grant.scope == WebScope.FVK) {
                    out.put("fvk", keys.fullViewingKey.encode())
                }
                out
            }

            "getBalances" -> {
                val grant = WebAppPermissions.grant(origin)
                    ?: throw IllegalStateException("Site not connected.")
                accountPayload(grant.scope)
            }

            "sync" -> {
                val grant = WebAppPermissions.grant(origin)
                    ?: throw IllegalStateException("Site not connected.")
                withContext(Dispatchers.IO) { runCatching { PrivacySession.wallet(context).sync() } }
                onRefreshWallet()
                accountPayload(grant.scope)
            }

            "voteCaretaker" -> {
                mainHandler.post { onVoteCaretaker() }
                JSONObject().put("opened", true)
            }

            "executeContractPrivate" -> {
                if (WebAppPermissions.grant(origin) == null) {
                    throw IllegalStateException("Site not connected. Call window.earth.connect() first.")
                }
                handleExecuteContractPrivate(params, origin, siteTitle)
            }

            else -> throw IllegalArgumentException("Unsupported Earth Wallet method '$method'.")
        }
    }

    private suspend fun handleExecuteContractPrivate(
        params: JSONObject,
        origin: String,
        siteTitle: String,
    ): JSONObject {
        val contract = params.optString("contract", "").trim()
        require(EarthWallet.isValidContractAddress(contract)) { "Invalid contract address." }

        val msgJson = when (val raw = params.opt("msg")) {
            is String -> raw.trim()
            is JSONObject -> raw.toString()
            else -> throw IllegalArgumentException("Missing contract msg payload.")
        }
        require(msgJson.toByteArray(Charsets.UTF_8).size <= 64 * 1024) { "Contract msg exceeds 64 KB." }
        runCatching { JSONObject(msgJson) }.getOrElse {
            throw IllegalArgumentException("Contract msg must be a valid JSON object.")
        }

        val title = params.optString("title", "").trim().takeIf { it.isNotEmpty() }?.take(64)
            ?: "Private Contract Call"
        val denom = params.optString("denom", "uanml").trim().ifEmpty { "uanml" }
        val amount = parseLongParam(params.opt("amount")) ?: 0L
        require(amount >= 0L) { "Invalid shielded deposit amount." }

        val wasmGasLimit = parseLongParam(params.opt("wasmGasLimit"))?.takeIf { it > 0L } ?: 1_500_000L
        require(wasmGasLimit in 1L..20_000_000L) { "Invalid wasmGasLimit." }

        val membershipRequests = mutableListOf<PrivacyWallet.AppMembershipRequest>()
        val rawProofs: JSONArray? = params.optJSONArray("membershipProofs")
        if (rawProofs != null) {
            require(rawProofs.length() <= 16) { "Too many membership proof requests." }
            for (i in 0 until rawProofs.length()) {
                val item = rawProofs.getJSONObject(i)
                val scopeB64 = item.optString("appScopeB64", "").ifEmpty { item.optString("app_scope_b64", "") }
                val signalB64 = item.optString("signalB64", "").ifEmpty { item.optString("signal_b64", "") }
                val scopeBytes = Base64.decode(scopeB64, Base64.DEFAULT)
                val signalBytes = Base64.decode(signalB64, Base64.DEFAULT)
                require(scopeBytes.size in 1..256 && signalBytes.size <= 4096) {
                    "Invalid membership proof request bytes."
                }
                val maxAct = parseLongParam(item.opt("maxActivation") ?: item.opt("max_activation")) ?: 0L
                val maxPred = parseLongParam(item.opt("maxPredecessor") ?: item.opt("max_predecessor")) ?: 0L
                membershipRequests.add(
                    PrivacyWallet.AppMembershipRequest(
                        appScope = scopeBytes,
                        signal = signalBytes,
                        maxActivation = maxAct,
                        maxPredecessor = maxPred,
                    )
                )
            }
        }

        val host = runCatching { Uri.parse(origin).host }.getOrNull() ?: siteTitle
        val symbol = when (denom) {
            "uerth" -> "ERTH"
            "uanml" -> "ANML"
            else -> denom
        }
        val rows = mutableListOf(
            "Site" to host,
            "Action" to title,
            "Contract" to "${contract.take(12)}…${contract.takeLast(6)}",
            "Shielded Deposit" to if (amount > 0L) "${formatUerth(amount)} $symbol" else "None (gas only)",
        )
        if (membershipRequests.isNotEmpty()) {
            val n = membershipRequests.size
            rows.add("Identity Proof" to "$n Anonymous ZK Proof${if (n == 1) "" else "s"}")
        }
        rows.add("Privacy" to "Anonymous (Zero-Knowledge)")

        val details = TxConfirmDetails(
            action = "$host · $title",
            msgTypeUrl = PrivateMsgs.EXECUTE_CONTRACT_PRIVATE,
            balanceUerth = 0L,
            rows = rows,
        )
        val funds = if (amount > 0L) mapOf(denom to amount) else emptyMap()
        val shieldedErth = walletState()?.shieldedErthUerth ?: 0L

        val txHash = tx.requestPrivateAwait(
            details = details,
            shieldedErth = shieldedErth,
            run = { ctx ->
                val pw = PrivacySession.wallet(ctx)
                if (membershipRequests.isEmpty()) {
                    pw.executeContractPrivate(
                        contract = contract,
                        msg = msgJson.toByteArray(Charsets.UTF_8),
                        funds = funds,
                        wasmGasLimit = wasmGasLimit,
                        counterparty = host,
                    ).hash
                } else {
                    pw.executeContractPrivate(
                        contract = contract,
                        msgTemplate = msgJson,
                        membershipRequests = membershipRequests,
                        funds = funds,
                        wasmGasLimit = wasmGasLimit,
                        counterparty = host,
                    ).hash
                }
            },
        )

        val ws = walletState()
        return JSONObject()
            .put("txHash", txHash)
            .put("shieldedErthUerth", (ws?.shieldedErthUerth ?: 0L).toString())
            .put("shieldedAnmlUanml", (ws?.shielded?.get("uanml") ?: 0L).toString())
    }

    private suspend fun accountPayload(scope: WebScope): JSONObject {
        val ws = walletState()
        val handle = personalState()?.handle.orEmpty()
        val out = JSONObject()
            .put("chainId", Constants.EARTH_CHAIN_ID)
            .put("scope", scope.rawValue)
            .put("handle", handle)
            .put("registered", ws?.registered == true)
            .put("address", ws?.address.orEmpty())
            .put("shieldedAddress", ws?.shieldedAddress.orEmpty())
            .put("shieldedErthUerth", (ws?.shieldedErthUerth ?: 0L).toString())
            .put("shieldedAnmlUanml", (ws?.shielded?.get("uanml") ?: 0L).toString())

        if (scope == WebScope.FVK || scope == WebScope.IVK) {
            val keys = withContext(Dispatchers.IO) { runCatching { PrivacySession.wallet(context).keys }.getOrNull() }
            if (keys != null) {
                out.put("ivk", keys.incomingViewingKey.encode())
                if (scope == WebScope.FVK) {
                    out.put("fvk", keys.fullViewingKey.encode())
                }
            }
        }
        return out
    }

    private fun resolve(callId: Int, value: Any?) {
        val jsVal = when (value) {
            null -> "null"
            is JSONObject -> value.toString()
            is JSONArray -> value.toString()
            else -> JSONObject.quote(value.toString())
        }
        mainHandler.post {
            webView?.evaluateJavascript("window.__earthBridgeResolve($callId, $jsVal);", null)
        }
    }

    private fun reject(callId: Int, message: String) {
        val quoted = JSONObject.quote(message)
        mainHandler.post {
            webView?.evaluateJavascript("window.__earthBridgeReject($callId, $quoted);", null)
        }
    }

    private fun parseLongParam(v: Any?): Long? = when (v) {
        is Number -> v.toLong()
        is String -> v.trim().toLongOrNull()
        else -> null
    }
}
