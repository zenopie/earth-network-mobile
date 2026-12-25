import BigInt
import EarthCore
import Foundation
import Observation
#if os(iOS)
import WebKit
#endif

/// Wallet- and origin-scoped permission & recent-site persistence for Earth Wallet's in-wallet dApp browser.
@Observable
@MainActor
final class WebAppPermissions {
    static let shared = WebAppPermissions()

    struct SiteGrant: Identifiable, Codable, Equatable {
        let walletID: String
        let origin: String
        var title: String
        var scope: WalletLinkBridge.Scope
        let grantedAt: Date

        var id: String { "\(walletID)|\(origin)" }
        var host: String { URL(string: origin)?.host ?? origin }
    }

    struct RecentSite: Identifiable, Codable, Equatable {
        let urlString: String
        var title: String
        var visitedAt: Date

        var id: String { urlString }
        var host: String { URL(string: urlString)?.host ?? urlString }
    }

    struct ContractAutoApprove: Identifiable, Codable, Equatable {
        let walletID: String
        let origin: String
        let contract: String
        let grantedAt: Date
        let expiresAt: Date

        var id: String { "\(walletID)|\(origin)|\(contract)" }
        var host: String { URL(string: origin)?.host ?? origin }
        var isActive: Bool { expiresAt > Date() }
        var shortContract: String {
            guard contract.count > 16 else { return contract }
            return "\(contract.prefix(10))…\(contract.suffix(6))"
        }
    }

    static let autoApproveDuration: TimeInterval = 24 * 60 * 60

    private(set) var grants: [SiteGrant] = []
    private(set) var recents: [RecentSite] = []
    private(set) var contractAutoApprovals: [ContractAutoApprove] = []

    // v2 keys grants by (walletID, origin); legacy v1 unscoped grants are intentionally not migrated.
    private static let grantsKey = "earth.wallet.webapp.grants.v2"
    private static let recentsKey = "earth.wallet.webapp.recents.v1"
    private static let autoApprovalsKey = "earth.wallet.webapp.autoapprove.v1"

    private init() {
        if let d = UserDefaults.standard.data(forKey: Self.grantsKey),
           let decoded = try? JSONDecoder().decode([SiteGrant].self, from: d) {
            grants = decoded.filter { !$0.walletID.isEmpty && !$0.origin.isEmpty }
        }
        if let d = UserDefaults.standard.data(forKey: Self.recentsKey),
           let decoded = try? JSONDecoder().decode([RecentSite].self, from: d) {
            recents = decoded
        }
        if let d = UserDefaults.standard.data(forKey: Self.autoApprovalsKey),
           let decoded = try? JSONDecoder().decode([ContractAutoApprove].self, from: d) {
            let now = Date()
            contractAutoApprovals = decoded.filter {
                !$0.walletID.isEmpty && !$0.origin.isEmpty && !$0.contract.isEmpty && $0.expiresAt > now
            }
        }
    }

    private static func normalizeWalletID(_ walletID: String) -> String {
        walletID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    func grants(for walletID: String) -> [SiteGrant] {
        let wid = Self.normalizeWalletID(walletID)
        guard !wid.isEmpty else { return [] }
        return grants.filter { $0.walletID == wid }
    }

    func grant(walletID: String, origin: String) -> SiteGrant? {
        let wid = Self.normalizeWalletID(walletID)
        guard !wid.isEmpty else { return nil }
        return grants.first { $0.walletID == wid && $0.origin == origin }
    }

    func isCovered(walletID: String, origin: String, requested: WalletLinkBridge.Scope) -> Bool {
        guard let existing = grant(walletID: walletID, origin: origin) else { return false }
        switch (existing.scope, requested) {
        case (.fvk, _), (.ivk, .ivk), (.ivk, .identity), (.identity, .identity):
            return true
        default:
            return false
        }
    }

    func approve(walletID: String, origin: String, title: String, scope: WalletLinkBridge.Scope) {
        let wid = Self.normalizeWalletID(walletID)
        guard !wid.isEmpty else { return }
        if let idx = grants.firstIndex(where: { $0.walletID == wid && $0.origin == origin }) {
            grants[idx].title = title
            grants[idx].scope = scope
        } else {
            grants.insert(SiteGrant(walletID: wid, origin: origin, title: title, scope: scope, grantedAt: Date()), at: 0)
        }
        saveGrants()
    }

    func revoke(walletID: String, origin: String) {
        let wid = Self.normalizeWalletID(walletID)
        guard !wid.isEmpty else { return }
        grants.removeAll { $0.walletID == wid && $0.origin == origin }
        contractAutoApprovals.removeAll { $0.walletID == wid && $0.origin == origin }
        saveGrants()
        saveAutoApprovals()
    }

    func revokeWallet(_ walletID: String) {
        let wid = Self.normalizeWalletID(walletID)
        guard !wid.isEmpty else { return }
        grants.removeAll { $0.walletID == wid }
        contractAutoApprovals.removeAll { $0.walletID == wid }
        saveGrants()
        saveAutoApprovals()
    }

    func revokeAll() {
        grants.removeAll()
        contractAutoApprovals.removeAll()
        saveGrants()
        saveAutoApprovals()
    }

    func activeAutoApprovals(for walletID: String, origin: String? = nil) -> [ContractAutoApprove] {
        let wid = Self.normalizeWalletID(walletID)
        guard !wid.isEmpty else { return [] }
        let now = Date()
        return contractAutoApprovals.filter { item in
            item.walletID == wid && item.expiresAt > now && (origin == nil || item.origin == origin)
        }
    }

    func isContractAutoApproved(walletID: String, origin: String, contract: String) -> Bool {
        let wid = Self.normalizeWalletID(walletID)
        guard !wid.isEmpty, !origin.isEmpty, !contract.isEmpty else { return false }
        let now = Date()
        let before = contractAutoApprovals.count
        contractAutoApprovals.removeAll { $0.expiresAt <= now }
        if contractAutoApprovals.count != before { saveAutoApprovals() }
        return contractAutoApprovals.contains {
            $0.walletID == wid && $0.origin == origin && $0.contract == contract && $0.expiresAt > now
        }
    }

    func approveContractForDay(walletID: String, origin: String, contract: String) {
        let wid = Self.normalizeWalletID(walletID)
        guard !wid.isEmpty, !origin.isEmpty, !contract.isEmpty else { return }
        let now = Date()
        let entry = ContractAutoApprove(
            walletID: wid,
            origin: origin,
            contract: contract,
            grantedAt: now,
            expiresAt: now.addingTimeInterval(Self.autoApproveDuration)
        )
        contractAutoApprovals.removeAll {
            $0.expiresAt <= now || ($0.walletID == wid && $0.origin == origin && $0.contract == contract)
        }
        contractAutoApprovals.insert(entry, at: 0)
        saveAutoApprovals()
    }

    func revokeContractAutoApprove(walletID: String, origin: String, contract: String? = nil) {
        let wid = Self.normalizeWalletID(walletID)
        guard !wid.isEmpty else { return }
        contractAutoApprovals.removeAll { item in
            item.walletID == wid && item.origin == origin && (contract == nil || item.contract == contract)
        }
        saveAutoApprovals()
    }

    /// Clears WKWebView cookies, caches, and site storage (localStorage / IndexedDB) on wallet deletion or forget.
    func clearWebsiteData() {
        #if os(iOS)
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) {}
        #endif
    }

    func recordVisit(url: URL, title: String?) {
        let normalized = url.absoluteString
        let cleanTitle = (title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : String($0.prefix(64))
        } ?? (url.host ?? normalized)
        recents.removeAll { $0.urlString == normalized || ($0.host == url.host && url.path == "/") }
        recents.insert(RecentSite(urlString: normalized, title: cleanTitle, visitedAt: Date()), at: 0)
        if recents.count > 12 { recents = Array(recents.prefix(12)) }
        saveRecents()
    }

    func removeRecent(urlString: String) {
        recents.removeAll { $0.urlString == urlString }
        saveRecents()
    }

    func clearRecents() {
        recents.removeAll()
        saveRecents()
    }

    private func saveGrants() {
        if let d = try? JSONEncoder().encode(grants) {
            UserDefaults.standard.set(d, forKey: Self.grantsKey)
        }
    }

    private func saveRecents() {
        if let d = try? JSONEncoder().encode(recents) {
            UserDefaults.standard.set(d, forKey: Self.recentsKey)
        }
    }

    private func saveAutoApprovals() {
        if let d = try? JSONEncoder().encode(contractAutoApprovals) {
            UserDefaults.standard.set(d, forKey: Self.autoApprovalsKey)
        }
    }
}

#if os(iOS)
/// Native `window.earth` provider injected into Earth Wallet's in-wallet `WKWebView`.
///
/// Mirrors `earth-wallet-extension`'s `window.earth` API bit-for-bit so any
/// Earth Network web app works identically across Desktop Extension,
/// Earth Wallet iOS, and Earth Wallet Android.
enum EarthWebProviderScript {
    static let handlerName = "earthWallet"

    static let source = #"""
    (function () {
      if (window.top !== window.self) return;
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
            window.webkit.messageHandlers.earthWallet.postMessage({
              id: id,
              method: String(method || ""),
              params: params || {}
            });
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
        chainId: "earth-4",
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
    """#
}

/// Pending `window.earth.connect(...)` prompt shown as a sleek bottom sheet over the WebView.
struct WebConnectPrompt: Identifiable {
    let id = UUID()
    let origin: String
    let siteTitle: String
    let scope: WalletLinkBridge.Scope
    let resolve: (Bool) -> Void
}

/// Handles `window.earth` JS bridge calls for one active `WKWebView` session.
@MainActor
final class WebAppBridgeHandler: NSObject, WKScriptMessageHandler {
    weak var webView: WKWebView?
    let model: AppModel
    let tx: TxController
    let onConnectPrompt: (WebConnectPrompt?) -> Void
    let onVoteCaretaker: () -> Void

    /// H-1: bumped on every main-frame navigation start/commit so async replies never leak across navigations.
    private(set) var navigationEpoch: UInt64 = 0
    /// M-1: prevent overlapping `connect()` prompts from clobbering a live continuation.
    private var pendingConnectResolver: ((Bool) -> Void)?

    init(
        model: AppModel,
        tx: TxController,
        onConnectPrompt: @escaping (WebConnectPrompt?) -> Void,
        onVoteCaretaker: @escaping () -> Void
    ) {
        self.model = model
        self.tx = tx
        self.onConnectPrompt = onConnectPrompt
        self.onVoteCaretaker = onVoteCaretaker
    }

    func bumpNavigationEpoch() {
        navigationEpoch &+= 1
        cancelPendingConnect()
    }

    func cancelPendingConnect() {
        if let resolver = pendingConnectResolver {
            pendingConnectResolver = nil
            onConnectPrompt(nil)
            resolver(false)
        }
    }

    func emitAccountsChanged(_ payload: Any? = nil) {
        let jsVal: String
        if let payload,
           JSONSerialization.isValidJSONObject(payload),
           let data = try? JSONSerialization.data(withJSONObject: payload),
           let str = String(data: data, encoding: .utf8) {
            jsVal = str
        } else {
            jsVal = "null"
        }
        webView?.evaluateJavaScript(
            "window.__earthBridgeEmit && window.__earthBridgeEmit('accountsChanged', \(jsVal));",
            completionHandler: nil
        )
    }

    private func currentWalletID() -> String {
        model.address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == EarthWebProviderScript.handlerName,
              let body = message.body as? [String: Any],
              let callID = body["id"] as? Int,
              let method = body["method"] as? String else {
            return
        }
        let params = (body["params"] as? [String: Any]) ?? [:]
        let capturedEpoch = navigationEpoch
        let capturedWalletID = currentWalletID()

        guard let url = message.frameInfo.request.url ?? webView?.url,
              let origin = Self.safeOrigin(of: url) else {
            reject(callID, "Only HTTPS sites can connect to Earth Wallet.", expectedOrigin: nil, expectedEpoch: capturedEpoch, expectedWalletID: capturedWalletID)
            return
        }
        // Only allow top-level frame requests to touch wallet methods (blocks cross-origin iframes).
        guard message.frameInfo.isMainFrame else {
            reject(callID, "Wallet requests are only allowed from the top-level page.", expectedOrigin: origin, expectedEpoch: capturedEpoch, expectedWalletID: capturedWalletID)
            return
        }
        // H-4: gate every bridge call on unlocked & actively visible browser state.
        guard model.phase == .ready, model.isWebAppPresented, !capturedWalletID.isEmpty else {
            reject(callID, "Wallet is locked or browser is not active.", expectedOrigin: origin, expectedEpoch: capturedEpoch, expectedWalletID: capturedWalletID)
            return
        }
        // Verify frame origin agrees with top-level webView URL.
        guard let topURL = webView?.url, Self.safeOrigin(of: topURL) == origin else {
            reject(callID, "Page origin mismatch.", expectedOrigin: origin, expectedEpoch: capturedEpoch, expectedWalletID: capturedWalletID)
            return
        }

        let siteTitle = (webView?.title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : String($0.prefix(48))
        } ?? (url.host ?? origin)

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let result = try await self.dispatch(
                    method: method,
                    params: params,
                    walletID: capturedWalletID,
                    origin: origin,
                    siteTitle: siteTitle,
                    expectedEpoch: capturedEpoch
                )
                self.resolve(callID, result, expectedOrigin: origin, expectedEpoch: capturedEpoch, expectedWalletID: capturedWalletID)
            } catch {
                self.reject(callID, error.localizedDescription, expectedOrigin: origin, expectedEpoch: capturedEpoch, expectedWalletID: capturedWalletID)
            }
        }
    }

    private func ensureStillActive(walletID: String, origin: String, epoch: UInt64) throws {
        guard model.phase == .ready, model.isWebAppPresented else {
            throw PrivacyError("Wallet is locked or browser is not active.")
        }
        guard navigationEpoch == epoch else {
            throw PrivacyError("Page navigated away.")
        }
        guard currentWalletID() == walletID else {
            throw PrivacyError("Active wallet changed.")
        }
        guard let curURL = webView?.url, Self.safeOrigin(of: curURL) == origin else {
            throw PrivacyError("Page origin changed.")
        }
    }

    private func dispatch(
        method: String,
        params: [String: Any],
        walletID: String,
        origin: String,
        siteTitle: String,
        expectedEpoch: UInt64
    ) async throws -> Any {
        let perms = WebAppPermissions.shared

        switch method {
        case "connect":
            let rawScope = (params["scope"] as? String)?.lowercased() ?? "fvk"
            let requested = WalletLinkBridge.Scope(rawValue: rawScope) ?? .fvk
            if !perms.isCovered(walletID: walletID, origin: origin, requested: requested) {
                // M-1: reject concurrent connect() prompts cleanly.
                guard pendingConnectResolver == nil else {
                    throw PrivacyError("Another connection prompt is already open.")
                }
                let approved: Bool = await withCheckedContinuation { cont in
                    var resumed = false
                    let finish: (Bool) -> Void = { [weak self] ok in
                        guard !resumed else { return }
                        resumed = true
                        self?.pendingConnectResolver = nil
                        cont.resume(returning: ok)
                    }
                    self.pendingConnectResolver = finish
                    self.onConnectPrompt(WebConnectPrompt(origin: origin, siteTitle: siteTitle, scope: requested, resolve: finish))
                }
                guard approved else { throw PrivacyError("Connection declined.") }
                try ensureStillActive(walletID: walletID, origin: origin, epoch: expectedEpoch)
                perms.approve(walletID: walletID, origin: origin, title: siteTitle, scope: requested)
            }
            await model.refresh()
            try ensureStillActive(walletID: walletID, origin: origin, epoch: expectedEpoch)
            return accountPayload(scope: perms.grant(walletID: walletID, origin: origin)?.scope ?? requested)

        case "disconnect":
            perms.revoke(walletID: walletID, origin: origin)
            return ["disconnected": true]

        case "getAccount":
            guard let grant = perms.grant(walletID: walletID, origin: origin) else { return NSNull() }
            return accountPayload(scope: grant.scope)

        case "getViewingKeys":
            guard let grant = perms.grant(walletID: walletID, origin: origin) else {
                throw PrivacyError("Site not connected. Call window.earth.connect() first.")
            }
            guard grant.scope == .fvk || grant.scope == .ivk else {
                throw PrivacyError("Viewing keys not granted for this site.")
            }
            guard let privacy = model.privacy else {
                throw PrivacyError("Wallet is locked.")
            }
            let ivk = privacy.incomingViewingKey.encode()
            var out: [String: Any] = [
                "chainId": Constants.chainID,
                "scope": grant.scope.rawValue,
                "address": model.address,
                "shieldedAddress": model.shieldedAddress,
                "ivk": ivk,
                "incomingViewingKey": ivk,
            ]
            if grant.scope == .fvk {
                let fvk = privacy.fullViewingKey.encode()
                let ovk = privacy.outgoingViewingKey.encode()
                out["fvk"] = fvk
                out["fullViewingKey"] = fvk
                out["ovk"] = ovk
                out["outgoingViewingKey"] = ovk
            }
            return out

        case "getBalances":
            guard let grant = perms.grant(walletID: walletID, origin: origin) else {
                throw PrivacyError("Site not connected.")
            }
            // R2-H2: IDENTITY scope does not grant access to balances.
            guard grant.scope == .fvk || grant.scope == .ivk else {
                throw PrivacyError("Balance access not granted for this site.")
            }
            return accountPayload(scope: grant.scope)

        case "sync":
            guard let grant = perms.grant(walletID: walletID, origin: origin) else {
                throw PrivacyError("Site not connected.")
            }
            await model.refresh()
            try ensureStillActive(walletID: walletID, origin: origin, epoch: expectedEpoch)
            return accountPayload(scope: grant.scope)

        case "voteCaretaker":
            // H-4: require connected site grant.
            guard perms.grant(walletID: walletID, origin: origin) != nil else {
                throw PrivacyError("Site not connected. Call window.earth.connect() first.")
            }
            onVoteCaretaker()
            return ["opened": true]

        case "executeContractPrivate":
            guard perms.grant(walletID: walletID, origin: origin) != nil else {
                throw PrivacyError("Site not connected. Call window.earth.connect() first.")
            }
            return try await handleExecuteContractPrivate(
                params: params,
                walletID: walletID,
                origin: origin,
                siteTitle: siteTitle,
                expectedEpoch: expectedEpoch
            )

        default:
            throw PrivacyError("Unsupported Earth Wallet method '\(method)'.")
        }
    }

    private func handleExecuteContractPrivate(
        params: [String: Any],
        walletID: String,
        origin: String,
        siteTitle: String,
        expectedEpoch: UInt64
    ) async throws -> [String: Any] {
        guard let contract = (params["contract"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              EarthKey.isValidContractAddress(contract) else {
            throw PrivacyError("Invalid contract address.")
        }

        let msgJSON: String
        if let str = params["msg"] as? String {
            msgJSON = str.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let obj = params["msg"] as? [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
                  let str = String(data: data, encoding: .utf8) {
            msgJSON = str
        } else {
            throw PrivacyError("Missing contract msg payload.")
        }
        guard WalletLinkBridge.isValidContractJSON(msgJSON),
              let msgData = msgJSON.data(using: .utf8) else {
            throw PrivacyError("Contract msg must be a valid JSON object.")
        }

        let title = ((params["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : String($0.prefix(64))
        } ?? "Private Contract Call"

        // M-2: strictly validate amount, denom, wasmGasLimit, maxActivation, maxPredecessor.
        let amount: UInt64
        if let rawAmount = params["amount"], !(rawAmount is NSNull) {
            guard let parsed = Self.parseStrictUInt64(rawAmount), parsed <= UInt64(Int64.max) else {
                throw PrivacyError("Invalid shielded deposit amount.")
            }
            amount = parsed
        } else {
            amount = 0
        }

        let rawDenom = (params["denom"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let denom = (rawDenom?.isEmpty == false ? rawDenom! : "uanml")
        if amount > 0 || (rawDenom?.isEmpty == false) {
            guard Denoms.valid(denom) else {
                throw PrivacyError("Invalid shielded deposit denom.")
            }
        }

        let wasmGasLimit: UInt64
        if let rawGas = params["wasmGasLimit"], !(rawGas is NSNull) {
            guard let parsed = Self.parseStrictUInt64(rawGas),
                  (WalletLinkBridge.minWasmGasLimit ... WalletLinkBridge.maxWasmGasLimit).contains(parsed) else {
                throw PrivacyError("Invalid wasmGasLimit.")
            }
            wasmGasLimit = parsed
        } else {
            wasmGasLimit = 1_500_000
        }

        var membershipRequests: [PrivacyWallet.AppMembershipRequest] = []
        if let rawProofsAny = params["membershipProofs"], !(rawProofsAny is NSNull) {
            guard let rawProofs = rawProofsAny as? [[String: Any]],
                  rawProofs.count <= WalletLinkBridge.maxMembershipRequests else {
                throw PrivacyError("Invalid or too many membership proof requests.")
            }
            for item in rawProofs {
                let scopeB64 = (item["appScopeB64"] as? String) ?? (item["app_scope_b64"] as? String) ?? ""
                let signalB64 = (item["signalB64"] as? String) ?? (item["signal_b64"] as? String) ?? ""
                // R2-H3: match chain maxAppSignalBytes = 1024.
                guard let scope = Data(base64Encoded: scopeB64), (1 ... 256).contains(scope.count),
                      let signal = Data(base64Encoded: signalB64), signal.count <= PrivacyWallet.AppMembershipRequest.maxSignalBytes else {
                    throw PrivacyError("Invalid membership proof request bytes.")
                }
                let maxAct = try Self.parseOptionalStrictUInt64(item, camelKey: "maxActivation", snakeKey: "max_activation")
                let maxPred = try Self.parseOptionalStrictUInt64(item, camelKey: "maxPredecessor", snakeKey: "max_predecessor")
                membershipRequests.append(PrivacyWallet.AppMembershipRequest(
                    appScope: scope,
                    signal: signal,
                    maxActivation: maxAct,
                    maxPredecessor: maxPred
                ))
            }
        }

        try ensureStillActive(walletID: walletID, origin: origin, epoch: expectedEpoch)

        let host = URL(string: origin)?.host ?? siteTitle
        let token = Token.named(denom)
        let methodSummary = WalletLinkBridge.contractMethodSummary(msgJSON)
        // M-6: include wasmGasLimit in gas estimate (`base + wasmGasLimit`) and show parsed method + full contract address.
        let estimatedGas = PrivacyWallet.privateGasEstimate + wasmGasLimit
        var rows: [(String, String)] = [
            ("Site", host),
            ("Action", title),
            ("Method", methodSummary),
            ("Contract", contract),
        ]
        if amount > 0 {
            rows.append(("Shielded Deposit", "\(token?.format(BigInt(amount)) ?? String(amount)) \(PrivateActivity.symbol(denom))"))
        } else {
            rows.append(("Shielded Deposit", "None (gas only)"))
        }
        if !membershipRequests.isEmpty {
            let n = membershipRequests.count
            rows.append(("Identity Proof", "\(n) Anonymous ZK Proof\(n == 1 ? "" : "s")"))
        }
        rows.append(("Fee (estimate)", "\(Token.erth.format(Fees.forGas(estimatedGas))) ERTH, shielded"))
        rows.append(("Privacy", "Anonymous (Zero-Knowledge)"))

        let payloadPreview = msgJSON.count > 240 ? "\(msgJSON.prefix(240))…" : msgJSON
        let perms = WebAppPermissions.shared
        let alreadyAutoApproved = perms.isContractAutoApproved(walletID: walletID, origin: origin, contract: contract)

        var details = TxController.Details.private(
            action: "\(host) · \(title)",
            rows: rows,
            notes: ["Payload: \(payloadPreview)"],
            gas: estimatedGas
        )
        if !alreadyAutoApproved {
            details.autoApproveOption = TxController.Details.AutoApproveOption(
                title: "Skip confirmation for 24 hours",
                subtitle: "Auto-approve transactions from \(host) to this contract. Revoke anytime in Connected Sites.",
                onEnable: {
                    WebAppPermissions.shared.approveContractForDay(
                        walletID: walletID,
                        origin: origin,
                        contract: contract
                    )
                }
            )
        }
        let funds: [String: UInt64] = amount > 0 ? [denom: amount] : [:]

        let runContract: (PrivacyWallet) async throws -> TxResult = { privacy in
            if membershipRequests.isEmpty {
                return try await privacy.executeContractPrivate(
                    contract: contract,
                    msg: msgData,
                    funds: funds,
                    wasmGasLimit: wasmGasLimit,
                    counterparty: host
                )
            } else {
                return try await privacy.executeContractPrivate(
                    contract: contract,
                    msgTemplate: msgJSON,
                    membershipRequests: membershipRequests,
                    funds: funds,
                    wasmGasLimit: wasmGasLimit,
                    counterparty: host
                )
            }
        }

        let txHash: String
        if alreadyAutoApproved {
            txHash = try await tx.executePrivateAutoApproved(details, in: model, run: runContract)
        } else {
            txHash = try await tx.requestPrivateAwait(details, run: runContract)
        }

        var out: [String: Any] = ["txHash": txHash]
        if let scope = WebAppPermissions.shared.grant(walletID: walletID, origin: origin)?.scope,
           scope == .fvk || scope == .ivk {
            out["shieldedErthUerth"] = String(model.shieldedErth)
            out["shieldedAnmlUanml"] = String(model.shielded["uanml"] ?? 0)
            out["shieldedBalances"] = shieldedBalancesDict()
        }
        return out
    }

    /// Liquid shielded balances (excludes validator-identifying `derth/` staking notes).
    private func shieldedBalancesDict() -> [String: String] {
        var out: [String: String] = [
            "uerth": String(model.shieldedErth),
            "uanml": String(model.shielded["uanml"] ?? 0),
        ]
        for (k, v) in model.shielded where !k.hasPrefix(PrivacyWallet.derthPrefix) {
            out[k] = String(v)
        }
        return out
    }

    /// H-12 & R2-H2: unified superset payload (extension camelCase + mobile fields), strictly respecting scopes.
    private func accountPayload(scope: WalletLinkBridge.Scope) -> [String: Any] {
        var out: [String: Any] = [
            "chainId": Constants.chainID,
            "scope": scope.rawValue,
            "handle": model.handle,
            "registered": model.isRegistered,
            "isRegistered": model.isRegistered,
            "shieldedAddress": model.shieldedAddress,
        ]
        if scope == .fvk || scope == .ivk {
            out["address"] = model.address
            out["shieldedErthUerth"] = String(model.shieldedErth)
            out["shieldedAnmlUanml"] = String(model.shielded["uanml"] ?? 0)
            out["shieldedBalances"] = shieldedBalancesDict()
        }
        if let privacy = model.privacy {
            switch scope {
            case .fvk:
                let fvk = privacy.fullViewingKey.encode()
                let ivk = privacy.incomingViewingKey.encode()
                let ovk = privacy.outgoingViewingKey.encode()
                out["fvk"] = fvk
                out["fullViewingKey"] = fvk
                out["ivk"] = ivk
                out["incomingViewingKey"] = ivk
                out["ovk"] = ovk
                out["outgoingViewingKey"] = ovk
            case .ivk:
                let ivk = privacy.incomingViewingKey.encode()
                out["ivk"] = ivk
                out["incomingViewingKey"] = ivk
            case .identity:
                break
            }
        }
        return out
    }

    /// H-1: drop reply unless navigationEpoch, origin, wallet, and unlocked state still match.
    private func canDeliverReply(expectedOrigin: String?, expectedEpoch: UInt64, expectedWalletID: String) -> Bool {
        guard navigationEpoch == expectedEpoch else { return false }
        if !expectedWalletID.isEmpty, currentWalletID() != expectedWalletID { return false }
        if let expectedOrigin {
            guard let curURL = webView?.url, Self.safeOrigin(of: curURL) == expectedOrigin else { return false }
        }
        return true
    }

    private func resolve(_ id: Int, _ value: Any, expectedOrigin: String, expectedEpoch: UInt64, expectedWalletID: String) {
        guard model.phase == .ready,
              canDeliverReply(expectedOrigin: expectedOrigin, expectedEpoch: expectedEpoch, expectedWalletID: expectedWalletID) else {
            return
        }
        let jsonString: String
        if value is NSNull {
            jsonString = "null"
        } else if JSONSerialization.isValidJSONObject(value),
                  let data = try? JSONSerialization.data(withJSONObject: value),
                  let str = String(data: data, encoding: .utf8) {
            jsonString = str
        } else {
            jsonString = "null"
        }
        webView?.evaluateJavaScript("window.__earthBridgeResolve(\(id), \(jsonString));", completionHandler: nil)
    }

    private func reject(_ id: Int, _ message: String, expectedOrigin: String?, expectedEpoch: UInt64, expectedWalletID: String) {
        guard canDeliverReply(expectedOrigin: expectedOrigin, expectedEpoch: expectedEpoch, expectedWalletID: expectedWalletID) else {
            return
        }
        let escaped = (try? JSONSerialization.data(withJSONObject: [message]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[\"Request rejected\"]"
        webView?.evaluateJavaScript("window.__earthBridgeReject(\(id), (\(escaped))[0]);", completionHandler: nil)
    }

    static func safeOrigin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        #if DEBUG
        let allowed = scheme == "https" || (scheme == "http" && (host == "localhost" || host == "127.0.0.1"))
        #else
        let allowed = scheme == "https"
        #endif
        guard allowed else { return nil }
        if let port = url.port {
            let isDefaultPort = (scheme == "https" && port == 443) || (scheme == "http" && port == 80)
            if !isDefaultPort {
                return "\(scheme)://\(host):\(port)"
            }
        }
        return "\(scheme)://\(host)"
    }

    /// R2-H3: returns nil when omitted/NSNull; preserves explicit 0 instead of coercing to noBound.
    private static func parseOptionalStrictUInt64(_ dict: [String: Any], camelKey: String, snakeKey: String) throws -> UInt64? {
        let raw: Any?
        let name: String
        if let v = dict[camelKey], !(v is NSNull) {
            raw = v; name = camelKey
        } else if let v = dict[snakeKey], !(v is NSNull) {
            raw = v; name = snakeKey
        } else {
            return nil
        }
        guard let parsed = parseStrictUInt64(raw), parsed <= UInt64(Int64.max) else {
            throw PrivacyError("Invalid \(name).")
        }
        return parsed
    }

    private static func parseStrictUInt64(_ val: Any?) -> UInt64? {
        guard let val else { return nil }
        if val is Bool { return nil }
        if let n = val as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            let d = n.doubleValue
            if !d.isFinite || d < 0 || d > Double(Int64.max) || d != floor(d) { return nil }
            return UInt64(n.uint64Value)
        }
        if let s = val as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return UInt64(trimmed)
        }
        return nil
    }
}
#endif
