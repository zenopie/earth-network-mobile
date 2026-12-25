package network.erth.wallet.ui.apps

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Base64
import android.webkit.WebView
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.WebMessageCompat
import androidx.webkit.WebViewCompat
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import network.erth.wallet.Constants
import network.erth.wallet.crypto.EarthWallet
import network.erth.wallet.privacy.PrivacySession
import network.erth.wallet.privacy.PrivacyWallet
import network.erth.wallet.privacy.note.Denoms
import network.erth.wallet.privacy.tx.PrivateMsgs
import network.erth.wallet.ui.components.formatUerth
import network.erth.wallet.ui.privacy.PersonalState
import network.erth.wallet.ui.tx.TxConfirmDetails
import network.erth.wallet.ui.tx.TxController
import network.erth.wallet.ui.wallet.WalletUiState
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicLong

data class WebConnectPrompt(
    val origin: String,
    val siteTitle: String,
    val scope: WebScope,
    val resolve: (Boolean) -> Unit,
)

/**
 * Native `window.earth` provider injected into Earth Wallet Android's in-wallet WebView.
 *
 * Transport uses `androidx.webkit` `WebViewCompat.addWebMessageListener` +
 * `JavaScriptReplyProxy` (main-frame only, verified `sourceOrigin`), never
 * `WebView.addJavascriptInterface`, so cross-origin `<iframe>`s cannot reach the bridge.
 */
object EarthWebProviderScript {
    const val JS_INTERFACE = "earthWalletAndroid"

    val source: String = """
        (function () {
          if (window.top !== window.self) return;
          if (window.earth && window.earth.isEarthWallet) return;
          var port = window.$JS_INTERFACE;
          if (!port || typeof port.postMessage !== "function") return;

          var nextId = 1;
          var pending = new Map();
          var listeners = new Map();

          function emit(eventName, payload) {
            var set = listeners.get(eventName);
            if (!set) return;
            set.forEach(function (fn) {
              try { fn(payload); } catch (_) {}
            });
          }

          window.__earthBridgeEmit = emit;

          port.onmessage = function (ev) {
            try {
              var msg = typeof ev.data === "string" ? JSON.parse(ev.data) : ev.data;
              if (!msg) return;
              if (msg.event) {
                emit(msg.event, msg.payload);
                return;
              }
              var entry = pending.get(msg.id);
              if (!entry) return;
              pending.delete(msg.id);
              if (msg.ok) {
                entry.resolve(msg.result);
              } else {
                entry.reject(new Error(msg.error || "Earth Wallet request rejected"));
              }
            } catch (_) {}
          };

          function request(method, params) {
            var id = nextId++;
            return new Promise(function (resolve, reject) {
              pending.set(id, { resolve: resolve, reject: reject });
              try {
                port.postMessage(JSON.stringify({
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

/** Handles `window.earth` calls from one active WebView session over `WebMessageListener`. */
class WebAppBridge(
    private val context: Context,
    private val scope: CoroutineScope,
    private val tx: TxController,
    private val walletState: () -> WalletUiState?,
    private val personalState: () -> PersonalState?,
    private val isUnlocked: () -> Boolean,
    private val isVisible: () -> Boolean,
    private val onRefreshWallet: () -> Unit,
    private val onConnectPrompt: (WebConnectPrompt?) -> Unit,
    private val onVoteCaretaker: () -> Unit,
) : WebViewCompat.WebMessageListener {

    private val mainHandler = Handler(Looper.getMainLooper())
    private val navigationEpoch = AtomicLong(0L)
    @Volatile var webView: WebView? = null
    @Volatile private var lastReplyProxy: JavaScriptReplyProxy? = null
    @Volatile private var pendingConnectDecision: CompletableDeferred<Boolean>? = null
    @Volatile private var lastNavOrigin: String? = null

    fun onMainFrameNavigationStart(url: String?) {
        navigationEpoch.incrementAndGet()
        lastNavOrigin = WebAppPermissions.safeOrigin(url)
        lastReplyProxy = null
        cancelPendingConnect()
    }

    fun onMainFrameOriginCheck(url: String?) {
        val origin = WebAppPermissions.safeOrigin(url)
        if (origin != lastNavOrigin) {
            navigationEpoch.incrementAndGet()
            lastNavOrigin = origin
            lastReplyProxy = null
            cancelPendingConnect()
        }
    }

    fun emitAccountsChanged(payload: JSONObject? = null) {
        val msg = JSONObject()
            .put("event", "accountsChanged")
            .put("payload", payload ?: JSONObject.NULL)
            .toString()
        mainHandler.post {
            // R2-L3: deliver once via replyProxy when available; fallback to evaluateJavascript only if absent.
            val proxy = lastReplyProxy
            if (proxy != null) {
                runCatching { proxy.postMessage(msg) }
            } else {
                val jsVal = payload?.toString() ?: "null"
                webView?.evaluateJavascript(
                    "window.__earthBridgeEmit && window.__earthBridgeEmit('accountsChanged', $jsVal);",
                    null,
                )
            }
        }
    }

    fun detach() {
        navigationEpoch.incrementAndGet()
        lastReplyProxy = null
        cancelPendingConnect()
        webView = null
    }

    private fun cancelPendingConnect() {
        val pending = pendingConnectDecision
        pendingConnectDecision = null
        if (pending != null) {
            pending.complete(false)
            mainHandler.post { onConnectPrompt(null) }
        }
    }

    private fun currentWalletId(): String = walletState()?.address?.trim()?.lowercase().orEmpty()

    override fun onPostMessage(
        view: WebView,
        message: WebMessageCompat,
        sourceOrigin: Uri,
        isMainFrame: Boolean,
        replyProxy: JavaScriptReplyProxy,
    ) {
        // C-1: strictly reject any subframe / cross-origin iframe message.
        if (!isMainFrame) return

        val rawJson = message.data ?: return
        val parsed = runCatching { JSONObject(rawJson) }.getOrNull() ?: return
        val callId = parsed.optInt("id", -1)
        val method = parsed.optString("method", "")
        val params = parsed.optJSONObject("params") ?: JSONObject()
        if (callId < 0 || method.isEmpty()) return

        val capturedEpoch = navigationEpoch.get()
        val origin = WebAppPermissions.safeOrigin(sourceOrigin.toString())
        val topOrigin = WebAppPermissions.safeOrigin(view.url)
        if (origin == null || topOrigin == null || origin != topOrigin) {
            replyError(replyProxy, callId, "Only HTTPS top-level pages can connect to Earth Wallet.", origin, capturedEpoch, currentWalletId())
            return
        }

        // H-4: reject bridge calls whenever the wallet is locked or browser is minimized.
        if (!isUnlocked() || !isVisible()) {
            replyError(replyProxy, callId, "Wallet is locked or browser is not active.", origin, capturedEpoch, currentWalletId())
            return
        }

        val walletId = currentWalletId()
        if (walletId.isEmpty()) {
            replyError(replyProxy, callId, "Wallet is not ready.", origin, capturedEpoch, walletId)
            return
        }

        lastReplyProxy = replyProxy

        val siteTitle = view.title?.trim()?.takeIf { it.isNotEmpty() }?.take(48)
            ?: (runCatching { Uri.parse(origin).host }.getOrNull() ?: origin)

        scope.launch {
            try {
                val result = dispatch(method, params, walletId, origin, siteTitle, capturedEpoch)
                replySuccess(replyProxy, callId, result, origin, capturedEpoch, walletId)
            } catch (e: Throwable) {
                replyError(replyProxy, callId, e.message ?: "Earth Wallet request failed.", origin, capturedEpoch, walletId)
            }
        }
    }

    private fun ensureStillActive(expectedWalletId: String, expectedOrigin: String, expectedEpoch: Long) {
        if (!isUnlocked() || !isVisible()) {
            throw IllegalStateException("Wallet is locked or browser is not active.")
        }
        if (navigationEpoch.get() != expectedEpoch) {
            throw IllegalStateException("Page navigated away.")
        }
        if (currentWalletId() != expectedWalletId) {
            throw IllegalStateException("Active wallet changed.")
        }
        val curOrigin = WebAppPermissions.safeOrigin(webView?.url)
        if (curOrigin != expectedOrigin) {
            throw IllegalStateException("Page origin changed.")
        }
    }

    private suspend fun dispatch(
        method: String,
        params: JSONObject,
        walletId: String,
        origin: String,
        siteTitle: String,
        expectedEpoch: Long,
    ): Any? {
        WebAppPermissions.init(context)
        return when (method) {
            "connect" -> {
                val requested = WebScope.fromRaw(params.optString("scope", "fvk"))
                if (!WebAppPermissions.isCovered(walletId, origin, requested)) {
                    // M-1: reject concurrent connect() prompts cleanly instead of overwriting continuation.
                    if (pendingConnectDecision != null) {
                        throw IllegalStateException("Another connection prompt is already open.")
                    }
                    val decision = CompletableDeferred<Boolean>()
                    pendingConnectDecision = decision
                    try {
                        mainHandler.post {
                            if (navigationEpoch.get() != expectedEpoch || !isUnlocked() || !isVisible()) {
                                decision.complete(false)
                                return@post
                            }
                            onConnectPrompt(
                                WebConnectPrompt(origin, siteTitle, requested) { ok ->
                                    decision.complete(ok)
                                }
                            )
                        }
                        if (!decision.await()) throw IllegalStateException("Connection declined.")
                        ensureStillActive(walletId, origin, expectedEpoch)
                        WebAppPermissions.approve(context, walletId, origin, siteTitle, requested)
                    } finally {
                        if (pendingConnectDecision === decision) {
                            pendingConnectDecision = null
                        }
                    }
                }
                onRefreshWallet()
                val payload = accountPayload(WebAppPermissions.grant(walletId, origin)?.scope ?: requested)
                // R2-M7: re-verify unlocked/visible/origin/epoch/wallet after async key/payload reads.
                ensureStillActive(walletId, origin, expectedEpoch)
                payload
            }

            "disconnect" -> {
                WebAppPermissions.revoke(context, walletId, origin)
                JSONObject().put("disconnected", true)
            }

            "getAccount" -> {
                val grant = WebAppPermissions.grant(walletId, origin) ?: return null
                val payload = accountPayload(grant.scope)
                ensureStillActive(walletId, origin, expectedEpoch)
                payload
            }

            "getViewingKeys" -> {
                val grant = WebAppPermissions.grant(walletId, origin)
                    ?: throw IllegalStateException("Site not connected. Call window.earth.connect() first.")
                if (grant.scope != WebScope.FVK && grant.scope != WebScope.IVK) {
                    throw IllegalStateException("Viewing keys not granted for this site.")
                }
                val keys = withContext(Dispatchers.IO) { PrivacySession.wallet(context).keys }
                // R2-M7: re-verify session/origin/epoch after IO key derivation.
                ensureStillActive(walletId, origin, expectedEpoch)
                val ivk = keys.incomingViewingKey.encode()
                val out = JSONObject()
                    .put("chainId", Constants.EARTH_CHAIN_ID)
                    .put("scope", grant.scope.rawValue)
                    .put("address", walletState()?.address.orEmpty())
                    .put("shieldedAddress", walletState()?.shieldedAddress.orEmpty())
                    .put("ivk", ivk)
                    .put("incomingViewingKey", ivk)
                if (grant.scope == WebScope.FVK) {
                    val fvk = keys.fullViewingKey.encode()
                    val ovk = keys.outgoingViewingKey.encode()
                    out.put("fvk", fvk)
                    out.put("fullViewingKey", fvk)
                    out.put("ovk", ovk)
                    out.put("outgoingViewingKey", ovk)
                }
                out
            }

            "getBalances" -> {
                val grant = WebAppPermissions.grant(walletId, origin)
                    ?: throw IllegalStateException("Site not connected.")
                // R2-H2: IDENTITY scope does not grant access to balances.
                if (grant.scope != WebScope.FVK && grant.scope != WebScope.IVK) {
                    throw IllegalStateException("Balance access not granted for this site.")
                }
                val payload = accountPayload(grant.scope)
                ensureStillActive(walletId, origin, expectedEpoch)
                payload
            }

            "sync" -> {
                val grant = WebAppPermissions.grant(walletId, origin)
                    ?: throw IllegalStateException("Site not connected.")
                withContext(Dispatchers.IO) { runCatching { PrivacySession.wallet(context).sync() } }
                ensureStillActive(walletId, origin, expectedEpoch)
                onRefreshWallet()
                val payload = accountPayload(grant.scope)
                ensureStillActive(walletId, origin, expectedEpoch)
                payload
            }

            "voteCaretaker" -> {
                // H-4: require connected site grant.
                if (WebAppPermissions.grant(walletId, origin) == null) {
                    throw IllegalStateException("Site not connected. Call window.earth.connect() first.")
                }
                mainHandler.post { onVoteCaretaker() }
                JSONObject().put("opened", true)
            }

            "executeContractPrivate" -> {
                if (WebAppPermissions.grant(walletId, origin) == null) {
                    throw IllegalStateException("Site not connected. Call window.earth.connect() first.")
                }
                handleExecuteContractPrivate(params, walletId, origin, siteTitle, expectedEpoch)
            }

            else -> throw IllegalArgumentException("Unsupported Earth Wallet method '$method'.")
        }
    }

    private suspend fun handleExecuteContractPrivate(
        params: JSONObject,
        walletId: String,
        origin: String,
        siteTitle: String,
        expectedEpoch: Long,
    ): JSONObject {
        val contract = params.optString("contract", "").trim()
        require(EarthWallet.isValidContractAddress(contract)) { "Invalid contract address." }

        val msgJson = when (val raw = params.opt("msg")) {
            is String -> raw.trim()
            is JSONObject -> raw.toString()
            else -> throw IllegalArgumentException("Missing contract msg payload.")
        }
        require(msgJson.toByteArray(Charsets.UTF_8).size <= 64 * 1024) { "Contract msg exceeds 64 KB." }
        val parsedMsg = runCatching { JSONObject(msgJson) }.getOrElse {
            throw IllegalArgumentException("Contract msg must be a valid JSON object.")
        }
        require(parsedMsg.length() > 0) { "Contract msg must be a non-empty JSON object." }

        val methodSummary = parsedMsg.keys().asSequence().toList().sorted()
            .joinToString(", ").ifEmpty { "Unknown" }

        val title = params.optString("title", "").trim().takeIf { it.isNotEmpty() }?.take(64)
            ?: "Private Contract Call"

        // M-2: strictly validate amount, denom, wasmGasLimit, maxActivation, maxPredecessor.
        val amount = if (params.has("amount") && !params.isNull("amount")) {
            parseStrictNonNegativeLong(params.opt("amount"))
                ?: throw IllegalArgumentException("Invalid shielded deposit amount.")
        } else {
            0L
        }

        val rawDenom = if (params.has("denom") && !params.isNull("denom")) {
            params.optString("denom", "").trim()
        } else {
            "uanml"
        }
        val denom = rawDenom.ifEmpty { "uanml" }
        if (amount > 0L || rawDenom.isNotEmpty()) {
            require(Denoms.valid(denom)) { "Invalid shielded deposit denom." }
        }

        val wasmGasLimit = if (params.has("wasmGasLimit") && !params.isNull("wasmGasLimit")) {
            parseStrictNonNegativeLong(params.opt("wasmGasLimit"))
                ?.takeIf { it in MIN_WASM_GAS_LIMIT..MAX_WASM_GAS_LIMIT }
                ?: throw IllegalArgumentException("Invalid wasmGasLimit.")
        } else {
            1_500_000L
        }

        val membershipRequests = mutableListOf<PrivacyWallet.AppMembershipRequest>()
        val rawProofs: JSONArray? = params.optJSONArray("membershipProofs")
        if (rawProofs != null) {
            require(rawProofs.length() <= 16) { "Too many membership proof requests." }
            for (i in 0 until rawProofs.length()) {
                val item = rawProofs.optJSONObject(i)
                    ?: throw IllegalArgumentException("Invalid membership proof request item.")
                val scopeB64 = item.optString("appScopeB64", "").ifEmpty { item.optString("app_scope_b64", "") }
                val signalB64 = item.optString("signalB64", "").ifEmpty { item.optString("signal_b64", "") }
                val scopeBytes = runCatching { Base64.decode(scopeB64, Base64.DEFAULT) }.getOrElse {
                    throw IllegalArgumentException("Invalid appScopeB64 encoding.")
                }
                val signalBytes = runCatching { Base64.decode(signalB64, Base64.DEFAULT) }.getOrElse {
                    throw IllegalArgumentException("Invalid signalB64 encoding.")
                }
                // R2-H3: match chain maxAppSignalBytes = 1024.
                require(scopeBytes.size in 1..256 && signalBytes.size <= MAX_APP_SIGNAL_BYTES) {
                    "Invalid membership proof request bytes."
                }
                val maxAct = parseOptionalNonNegativeLong(item, "maxActivation", "max_activation")
                val maxPred = parseOptionalNonNegativeLong(item, "maxPredecessor", "max_predecessor")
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

        ensureStillActive(walletId, origin, expectedEpoch)

        val host = runCatching { Uri.parse(origin).host }.getOrNull() ?: siteTitle
        val symbol = when (denom) {
            "uerth" -> "ERTH"
            "uanml" -> "ANML"
            else -> denom
        }
        // M-6: show parsed contract method & full contract address (via recipient) and include wasmGasLimit in gas estimate.
        val rows = mutableListOf(
            "Site" to host,
            "Action" to title,
            "Method" to methodSummary,
            "Shielded Deposit" to if (amount > 0L) "${formatUerth(amount)} $symbol" else "None (gas only)",
        )
        if (membershipRequests.isNotEmpty()) {
            val n = membershipRequests.size
            rows.add("Identity Proof" to "$n Anonymous ZK Proof${if (n == 1) "" else "s"}")
        }
        rows.add("Privacy" to "Anonymous (Zero-Knowledge)")

        val payloadPreview = if (msgJson.length > 240) "${msgJson.take(240)}…" else msgJson
        val alreadyAutoApproved = WebAppPermissions.isContractAutoApproved(context, walletId, origin, contract)
        val details = TxConfirmDetails(
            action = "$host · $title",
            msgTypeUrl = PrivateMsgs.EXECUTE_CONTRACT_PRIVATE,
            balanceUerth = 0L,
            recipient = contract,
            recipientLabel = "Contract",
            rows = rows,
            notes = listOf("Payload: $payloadPreview"),
            autoApproveTitle = if (!alreadyAutoApproved) "Skip confirmation for 24 hours" else null,
            autoApproveSubtitle = if (!alreadyAutoApproved) {
                "Auto-approve transactions from $host to this contract. Revoke anytime in Connected Sites."
            } else {
                null
            },
            onEnableAutoApprove = if (!alreadyAutoApproved) {
                { WebAppPermissions.approveContractForDay(context, walletId, origin, contract) }
            } else {
                null
            },
        )
        val estimatedGas = TxController.PRIVATE_GAS_ESTIMATE + wasmGasLimit
        val funds = if (amount > 0L) mapOf(denom to amount) else emptyMap()
        val shieldedErth = walletState()?.shieldedErthUerth ?: 0L
        val runContract: (Context) -> String = { ctx ->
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
        }

        val txHash = if (alreadyAutoApproved) {
            tx.executePrivateAutoApproved(
                context = context,
                estimatedFee = TxController.feeFor(estimatedGas),
                run = runContract,
            )
        } else {
            tx.requestPrivateAwait(
                details = details,
                estimatedFee = TxController.feeFor(estimatedGas),
                shieldedErth = shieldedErth,
                run = runContract,
            )
        }

        val ws = walletState()
        val grantScope = WebAppPermissions.grant(walletId, origin)?.scope
        val resp = JSONObject().put("txHash", txHash)
        if (grantScope == WebScope.FVK || grantScope == WebScope.IVK) {
            resp.put("shieldedErthUerth", (ws?.shieldedErthUerth ?: 0L).toString())
            resp.put("shieldedAnmlUanml", (ws?.shielded?.get("uanml") ?: 0L).toString())
            resp.put("shieldedBalances", shieldedBalancesJson(ws))
        }
        return resp
    }

    /** Liquid shielded balances (excludes validator-identifying `derth/` staking notes). */
    private fun shieldedBalancesJson(ws: WalletUiState?): JSONObject {
        val obj = JSONObject()
        obj.put("uerth", (ws?.shieldedErthUerth ?: 0L).toString())
        obj.put("uanml", (ws?.shielded?.get("uanml") ?: 0L).toString())
        ws?.shielded?.forEach { (k, v) ->
            if (!k.startsWith(PrivacyWallet.DERTH_PREFIX)) {
                obj.put(k, v.toString())
            }
        }
        return obj
    }

    /** H-12 & R2-H2: unified superset payload (extension camelCase + mobile fields), strictly respecting scopes. */
    private suspend fun accountPayload(scope: WebScope): JSONObject {
        val ws = walletState()
        val handle = personalState()?.handle.orEmpty()
        val registered = ws?.registered == true
        val out = JSONObject()
            .put("chainId", Constants.EARTH_CHAIN_ID)
            .put("scope", scope.rawValue)
            .put("handle", handle)
            .put("registered", registered)
            .put("isRegistered", registered)
            .put("shieldedAddress", ws?.shieldedAddress.orEmpty())

        if (scope == WebScope.FVK || scope == WebScope.IVK) {
            out.put("address", ws?.address.orEmpty())
            out.put("shieldedErthUerth", (ws?.shieldedErthUerth ?: 0L).toString())
            out.put("shieldedAnmlUanml", (ws?.shielded?.get("uanml") ?: 0L).toString())
            out.put("shieldedBalances", shieldedBalancesJson(ws))

            val keys = withContext(Dispatchers.IO) { runCatching { PrivacySession.wallet(context).keys }.getOrNull() }
            if (keys != null) {
                val ivk = keys.incomingViewingKey.encode()
                out.put("ivk", ivk)
                out.put("incomingViewingKey", ivk)
                if (scope == WebScope.FVK) {
                    val fvk = keys.fullViewingKey.encode()
                    val ovk = keys.outgoingViewingKey.encode()
                    out.put("fvk", fvk)
                    out.put("fullViewingKey", fvk)
                    out.put("ovk", ovk)
                    out.put("outgoingViewingKey", ovk)
                }
            }
        }
        return out
    }

    private fun replySuccess(
        replyProxy: JavaScriptReplyProxy,
        callId: Int,
        value: Any?,
        expectedOrigin: String,
        expectedEpoch: Long,
        expectedWalletId: String,
    ) {
        val payload = JSONObject()
            .put("id", callId)
            .put("ok", true)
            .put("result", value ?: JSONObject.NULL)
            .toString()
        postGuardedReply(replyProxy, payload, expectedOrigin, expectedEpoch, expectedWalletId, requireActiveBrowser = true)
    }

    private fun replyError(
        replyProxy: JavaScriptReplyProxy,
        callId: Int,
        message: String,
        expectedOrigin: String?,
        expectedEpoch: Long,
        expectedWalletId: String,
    ) {
        val payload = JSONObject()
            .put("id", callId)
            .put("ok", false)
            .put("error", message)
            .toString()
        postGuardedReply(replyProxy, payload, expectedOrigin, expectedEpoch, expectedWalletId, requireActiveBrowser = false)
    }

    /** H-1 & R2-M7: drop reply unless navigationEpoch, top-level origin, wallet, and (for success) unlocked+visible state still match. */
    private fun postGuardedReply(
        replyProxy: JavaScriptReplyProxy,
        jsonPayload: String,
        expectedOrigin: String?,
        expectedEpoch: Long,
        expectedWalletId: String,
        requireActiveBrowser: Boolean,
    ) {
        mainHandler.post {
            if (requireActiveBrowser && (!isUnlocked() || !isVisible())) return@post
            if (navigationEpoch.get() != expectedEpoch) return@post
            if (expectedWalletId.isNotEmpty() && currentWalletId() != expectedWalletId) return@post
            if (expectedOrigin != null) {
                val curOrigin = WebAppPermissions.safeOrigin(webView?.url)
                if (curOrigin != expectedOrigin) return@post
            }
            runCatching { replyProxy.postMessage(jsonPayload) }
        }
    }

    /** R2-H3: returns null when omitted/JSONObject.NULL; preserves explicit 0L instead of coercing to NO_BOUND. */
    private fun parseOptionalNonNegativeLong(obj: JSONObject, camelKey: String, snakeKey: String): Long? {
        val key = when {
            obj.has(camelKey) && !obj.isNull(camelKey) -> camelKey
            obj.has(snakeKey) && !obj.isNull(snakeKey) -> snakeKey
            else -> return null
        }
        return parseStrictNonNegativeLong(obj.opt(key))
            ?: throw IllegalArgumentException("Invalid $key.")
    }

    private fun parseStrictNonNegativeLong(v: Any?): Long? = when (v) {
        is Int -> if (v >= 0) v.toLong() else null
        is Long -> if (v >= 0L) v else null
        is Double -> {
            if (!v.isFinite() || v < 0.0 || v > Long.MAX_VALUE.toDouble() || v != kotlin.math.floor(v)) null
            else v.toLong()
        }
        is String -> {
            val s = v.trim()
            if (s.isEmpty() || !s.all { it in '0'..'9' }) null else s.toLongOrNull()
        }
        else -> null
    }

    companion object {
        const val MIN_WASM_GAS_LIMIT = 10_000L
        const val MAX_WASM_GAS_LIMIT = 10_000_000L
        const val MAX_APP_SIGNAL_BYTES = 1024
    }
}
