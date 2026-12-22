import BigInt
import EarthCore
import Foundation
import Observation
#if os(iOS)
import WebKit
#endif

/// Origin-scoped permission & recent-site persistence for Earth Wallet's in-wallet dApp browser.
@Observable
@MainActor
final class WebAppPermissions {
    static let shared = WebAppPermissions()

    struct SiteGrant: Identifiable, Codable, Equatable {
        let origin: String
        var title: String
        var scope: WalletLinkBridge.Scope
        let grantedAt: Date

        var id: String { origin }
        var host: String { URL(string: origin)?.host ?? origin }
    }

    struct RecentSite: Identifiable, Codable, Equatable {
        let urlString: String
        var title: String
        var visitedAt: Date

        var id: String { urlString }
        var host: String { URL(string: urlString)?.host ?? urlString }
    }

    private(set) var grants: [SiteGrant] = []
    private(set) var recents: [RecentSite] = []

    private static let grantsKey = "earth.wallet.webapp.grants.v1"
    private static let recentsKey = "earth.wallet.webapp.recents.v1"

    private init() {
        if let d = UserDefaults.standard.data(forKey: Self.grantsKey),
           let decoded = try? JSONDecoder().decode([SiteGrant].self, from: d) {
            grants = decoded
        }
        if let d = UserDefaults.standard.data(forKey: Self.recentsKey),
           let decoded = try? JSONDecoder().decode([RecentSite].self, from: d) {
            recents = decoded
        }
    }

    func grant(for origin: String) -> SiteGrant? {
        grants.first { $0.origin == origin }
    }

    func isCovered(origin: String, requested: WalletLinkBridge.Scope) -> Bool {
        guard let existing = grant(for: origin) else { return false }
        switch (existing.scope, requested) {
        case (.fvk, _), (.ivk, .ivk), (.ivk, .identity), (.identity, .identity):
            return true
        default:
            return false
        }
    }

    func approve(origin: String, title: String, scope: WalletLinkBridge.Scope) {
        if let idx = grants.firstIndex(where: { $0.origin == origin }) {
            grants[idx].title = title
            grants[idx].scope = scope
        } else {
            grants.insert(SiteGrant(origin: origin, title: title, scope: scope, grantedAt: Date()), at: 0)
        }
        saveGrants()
    }

    func revoke(origin: String) {
        grants.removeAll { $0.origin == origin }
        saveGrants()
    }

    func revokeAll() {
        grants.removeAll()
        saveGrants()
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
}

#if os(iOS)
/// Native `window.earth` provider injected into Earth Wallet's in-wallet `WKWebView`.
///
/// Mirrors `earth-wallet-extension`'s `window.earth` API bit-for-bit so any web app
/// (starting with `https://zoo.casino` and `https://erth.network`) works identically
/// across Desktop Extension, Earth Wallet iOS, and Earth Wallet Android.
enum EarthWebProviderScript {
    static let handlerName = "earthWallet"

    static let source = #"""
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
        chainId: "earth-3",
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
    let onConnectPrompt: (WebConnectPrompt) -> Void
    let onVoteCaretaker: () -> Void

    init(
        model: AppModel,
        tx: TxController,
        onConnectPrompt: @escaping (WebConnectPrompt) -> Void,
        onVoteCaretaker: @escaping () -> Void
    ) {
        self.model = model
        self.tx = tx
        self.onConnectPrompt = onConnectPrompt
        self.onVoteCaretaker = onVoteCaretaker
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == EarthWebProviderScript.handlerName,
              let body = message.body as? [String: Any],
              let callID = body["id"] as? Int,
              let method = body["method"] as? String else {
            return
        }
        let params = (body["params"] as? [String: Any]) ?? [:]
        guard let url = message.frameInfo.request.url ?? webView?.url,
              let origin = Self.safeOrigin(of: url) else {
            reject(callID, "Only HTTPS sites can connect to Earth Wallet.")
            return
        }
        // Only allow top-level frame requests to touch wallet methods (blocks cross-origin iframes).
        guard message.frameInfo.isMainFrame else {
            reject(callID, "Wallet requests are only allowed from the top-level page.")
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
                    origin: origin,
                    siteTitle: siteTitle
                )
                self.resolve(callID, result)
            } catch {
                self.reject(callID, error.localizedDescription)
            }
        }
    }

    private func dispatch(
        method: String,
        params: [String: Any],
        origin: String,
        siteTitle: String
    ) async throws -> Any {
        let perms = WebAppPermissions.shared

        switch method {
        case "connect":
            let rawScope = (params["scope"] as? String)?.lowercased() ?? "fvk"
            let requested = WalletLinkBridge.Scope(rawValue: rawScope) ?? .fvk
            if !perms.isCovered(origin: origin, requested: requested) {
                let approved = await withCheckedContinuation { cont in
                    onConnectPrompt(WebConnectPrompt(origin: origin, siteTitle: siteTitle, scope: requested) { ok in
                        cont.resume(returning: ok)
                    })
                }
                guard approved else { throw PrivacyError("Connection declined.") }
                perms.approve(origin: origin, title: siteTitle, scope: requested)
            }
            await model.refresh()
            return accountPayload(scope: perms.grant(for: origin)?.scope ?? requested)

        case "disconnect":
            perms.revoke(origin: origin)
            return ["disconnected": true]

        case "getAccount":
            guard let grant = perms.grant(for: origin) else { return NSNull() }
            return accountPayload(scope: grant.scope)

        case "getViewingKeys":
            guard let grant = perms.grant(for: origin) else {
                throw PrivacyError("Site not connected. Call window.earth.connect() first.")
            }
            guard grant.scope == .fvk || grant.scope == .ivk else {
                throw PrivacyError("Viewing keys not granted for this site.")
            }
            guard let privacy = model.privacy else {
                throw PrivacyError("Wallet is locked.")
            }
            var out: [String: Any] = [
                "chainId": Constants.chainID,
                "scope": grant.scope.rawValue,
                "shieldedAddress": model.shieldedAddress,
                "ivk": privacy.incomingViewingKey.encode(),
            ]
            if grant.scope == .fvk {
                out["fvk"] = privacy.fullViewingKey.encode()
            }
            return out

        case "getBalances":
            guard let grant = perms.grant(for: origin) else {
                throw PrivacyError("Site not connected.")
            }
            return accountPayload(scope: grant.scope)

        case "sync":
            guard let grant = perms.grant(for: origin) else {
                throw PrivacyError("Site not connected.")
            }
            await model.refresh()
            return accountPayload(scope: grant.scope)

        case "voteCaretaker":
            onVoteCaretaker()
            return ["opened": true]

        case "executeContractPrivate":
            guard perms.grant(for: origin) != nil else {
                throw PrivacyError("Site not connected. Call window.earth.connect() first.")
            }
            return try await handleExecuteContractPrivate(params: params, origin: origin, siteTitle: siteTitle)

        default:
            throw PrivacyError("Unsupported Earth Wallet method '\(method)'.")
        }
    }

    private func handleExecuteContractPrivate(
        params: [String: Any],
        origin: String,
        siteTitle: String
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

        let denom = ((params["denom"] as? String) ?? "uanml").trimmingCharacters(in: .whitespacesAndNewlines)
        let amount: UInt64 = {
            if let u = params["amount"] as? UInt64 { return u }
            if let i = params["amount"] as? Int, i >= 0 { return UInt64(i) }
            if let s = params["amount"] as? String, let u = UInt64(s) { return u }
            return 0
        }()
        guard amount <= UInt64(Int64.max), amount == 0 || Denoms.valid(denom) else {
            throw PrivacyError("Invalid shielded deposit amount or denom.")
        }

        let wasmGasLimit: UInt64 = {
            if let u = params["wasmGasLimit"] as? UInt64 { return u }
            if let i = params["wasmGasLimit"] as? Int, i > 0 { return UInt64(i) }
            if let s = params["wasmGasLimit"] as? String, let u = UInt64(s) { return u }
            return 1_500_000
        }()
        guard (1 ... WalletLinkBridge.maxWasmGasLimit).contains(wasmGasLimit) else {
            throw PrivacyError("Invalid wasmGasLimit.")
        }

        var membershipRequests: [PrivacyWallet.AppMembershipRequest] = []
        if let rawProofs = params["membershipProofs"] as? [[String: Any]] {
            guard rawProofs.count <= WalletLinkBridge.maxMembershipRequests else {
                throw PrivacyError("Too many membership proof requests.")
            }
            for item in rawProofs {
                let scopeB64 = (item["appScopeB64"] as? String) ?? (item["app_scope_b64"] as? String) ?? ""
                let signalB64 = (item["signalB64"] as? String) ?? (item["signal_b64"] as? String) ?? ""
                guard let scope = Data(base64Encoded: scopeB64), (1 ... 256).contains(scope.count),
                      let signal = Data(base64Encoded: signalB64), signal.count <= 4096 else {
                    throw PrivacyError("Invalid membership proof request bytes.")
                }
                let maxAct = Self.parseUInt64(item["maxActivation"] ?? item["max_activation"]) ?? 0
                let maxPred = Self.parseUInt64(item["maxPredecessor"] ?? item["max_predecessor"]) ?? 0
                membershipRequests.append(PrivacyWallet.AppMembershipRequest(
                    appScope: scope,
                    signal: signal,
                    maxActivation: maxAct,
                    maxPredecessor: maxPred
                ))
            }
        }

        let host = URL(string: origin)?.host ?? siteTitle
        let token = Token.named(denom)
        var rows: [(String, String)] = [
            ("Site", host),
            ("Action", title),
            ("Contract", "\(contract.prefix(12))…\(contract.suffix(6))"),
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
        rows.append(("Privacy", "Anonymous (Zero-Knowledge)"))

        let details = TxController.Details.private(action: "\(host) · \(title)", rows: rows)
        let funds: [String: UInt64] = amount > 0 ? [denom: amount] : [:]

        let txHash = try await tx.requestPrivateAwait(details) { privacy in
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

        return [
            "txHash": txHash,
            "shieldedErthUerth": String(model.shieldedErth),
            "shieldedAnmlUanml": String(model.shielded["uanml"] ?? 0),
        ]
    }

    private func accountPayload(scope: WalletLinkBridge.Scope) -> [String: Any] {
        var out: [String: Any] = [
            "chainId": Constants.chainID,
            "scope": scope.rawValue,
            "handle": model.handle,
            "registered": model.isRegistered,
            "address": model.address,
            "shieldedAddress": model.shieldedAddress,
            "shieldedErthUerth": String(model.shieldedErth),
            "shieldedAnmlUanml": String(model.shielded["uanml"] ?? 0),
        ]
        if let privacy = model.privacy {
            switch scope {
            case .fvk:
                out["fvk"] = privacy.fullViewingKey.encode()
                out["ivk"] = privacy.incomingViewingKey.encode()
            case .ivk:
                out["ivk"] = privacy.incomingViewingKey.encode()
            case .identity:
                break
            }
        }
        return out
    }

    private func resolve(_ id: Int, _ value: Any) {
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

    private func reject(_ id: Int, _ message: String) {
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
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }

    private static func parseUInt64(_ val: Any?) -> UInt64? {
        if let u = val as? UInt64 { return u }
        if let i = val as? Int, i >= 0 { return UInt64(i) }
        if let n = val as? NSNumber {
            let v = n.int64Value
            return v >= 0 ? UInt64(v) : nil
        }
        if let s = val as? String { return UInt64(s) }
        return nil
    }
}
#endif
