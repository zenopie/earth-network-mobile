import BigInt
import EarthCore
import Observation
import SwiftUI
import UIKit

/// External app deep-link bridge (`earthwallet://v1/...`).
///
/// Allows third-party apps on the same device to request:
/// - `connect?scope=fvk|ivk|identity` — grants read-only identity plus an optional
///   Orchard-grade viewing key (`erthfvk1...` or `erthivk1...`) so the app can
///   scan live shielded balances directly against the privacy indexer with zero
///   app switches and zero spending capability.
/// - `execute_contract_private` — anonymous shielded CosmWasm contract execution
///   (`MsgExecuteContractPrivate`) with shielded ANML/ERTH funds and automatic
///   shielded refund on revert.
/// - `execute_contract` — standard CosmWasm contract execution (e.g. settle round).
/// - `vote_caretaker` — jump to Caretaker Fund allocation voting.
///
/// Nothing ever executes silently: every approval and every transaction surfaces
/// an explicit confirmation sheet inside Earth Wallet.
@Observable
@MainActor
public final class WalletLinkBridge {
    public static let shared = WalletLinkBridge()

    public enum Scope: String, Codable, Equatable {
        case identity
        case ivk
        case fvk

        public var label: String {
            switch self {
            case .identity: "Identity Only"
            case .ivk: "Incoming View (IVK)"
            case .fvk: "Full View (FVK)"
            }
        }
    }

    public enum Action: Equatable {
        case connect(scope: Scope)
        case sync
        case executeContractPrivate(PrivateContractCall)
        case executeContract(ContractCall)
        case voteCaretaker(optionID: UInt64?)
    }

    public struct ContractCall: Equatable {
        public let contract: String
        public let title: String
        public let msgJSON: String
    }

    public struct PrivateContractCall: Equatable {
        public let contract: String
        public let title: String
        public let msgJSON: String
        public let denom: String
        public let amount: UInt64
        public let wasmGasLimit: UInt64
        public let membershipRequests: [PrivacyWallet.AppMembershipRequest]
    }

    public struct ConnectedApp: Identifiable, Codable, Equatable {
        public let id: String
        public let walletID: String
        public var appName: String
        public let callbackBase: String
        public let scheme: String
        public var scope: Scope
        public let connectedAt: Date
        public var lastSyncedAt: Date?

        public var callbackURL: URL? { URL(string: callbackBase) }

        enum CodingKeys: String, CodingKey {
            case id, walletID, appName, callbackBase, scheme, scope, connectedAt, lastSyncedAt
        }

        public init(id: String, walletID: String, appName: String, callbackBase: String, scheme: String,
                    scope: Scope, connectedAt: Date, lastSyncedAt: Date?) {
            self.id = id; self.walletID = walletID; self.appName = appName; self.callbackBase = callbackBase
            self.scheme = scheme; self.scope = scope
            self.connectedAt = connectedAt; self.lastSyncedAt = lastSyncedAt
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            walletID = try c.decode(String.self, forKey: .walletID)
            appName = try c.decode(String.self, forKey: .appName)
            callbackBase = try c.decode(String.self, forKey: .callbackBase)
            scheme = try c.decode(String.self, forKey: .scheme)
            scope = try c.decodeIfPresent(Scope.self, forKey: .scope) ?? .identity
            connectedAt = try c.decode(Date.self, forKey: .connectedAt)
            lastSyncedAt = try c.decodeIfPresent(Date.self, forKey: .lastSyncedAt)
        }
    }

    public struct Request: Identifiable, Equatable {
        public let id = UUID()
        public let appName: String
        public let callbackBase: URL
        public let state: String
        public let action: Action
    }

    /// Pending request waiting for the wallet to unlock and the user to respond.
    public var pending: Request?
    /// Approved external apps persisted across launches (managed in Settings -> Connections).
    public private(set) var connections: [ConnectedApp] = []
    /// Active contract tx request waiting for `TxController.outcome` to bounce back to caller.
    var activeTxCallback: (request: Request, actionTitle: String)?

    // v3 keys connections by (walletID, callbackBase); legacy v2 unscoped grants are intentionally not migrated.
    private static let connectionsStorageKey = "earth.wallet.approvedConnections.v3"

    private init() {
        loadConnections()
    }

    private static func normalizeWalletID(_ walletID: String) -> String {
        walletID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public func connections(for walletID: String) -> [ConnectedApp] {
        let wid = Self.normalizeWalletID(walletID)
        guard !wid.isEmpty else { return [] }
        return connections.filter { $0.walletID == wid }
    }

    public func connection(walletID: String, for callbackBase: URL) -> ConnectedApp? {
        let wid = Self.normalizeWalletID(walletID)
        guard !wid.isEmpty else { return nil }
        let key = Self.connectionKey(walletID: wid, for: callbackBase)
        return connections.first(where: { $0.id == key })
    }

    public func isApproved(walletID: String, callbackBase: URL) -> Bool {
        connection(walletID: walletID, for: callbackBase) != nil
    }

    public func requiresSheet(_ request: Request, walletID: String) -> Bool {
        switch request.action {
        case .sync:
            return false
        case let .connect(requestedScope):
            // R2-H1: always require explicit user approval before returning viewing keys (ivk/fvk).
            if requestedScope == .fvk || requestedScope == .ivk { return true }
            guard let existing = connection(walletID: walletID, for: request.callbackBase) else { return true }
            return existing.scope != .fvk && existing.scope != .ivk && existing.scope != .identity
        case .executeContractPrivate, .executeContract, .voteCaretaker:
            return true
        }
    }

    public func recordApproval(for request: Request, walletID: String, scope: Scope) {
        let wid = Self.normalizeWalletID(walletID)
        guard !wid.isEmpty else { return }
        let key = Self.connectionKey(walletID: wid, for: request.callbackBase)
        let now = Date()
        if let idx = connections.firstIndex(where: { $0.id == key }) {
            connections[idx].appName = request.appName
            connections[idx].scope = scope
            connections[idx].lastSyncedAt = now
        } else {
            let entry = ConnectedApp(
                id: key,
                walletID: wid,
                appName: request.appName,
                callbackBase: request.callbackBase.absoluteString,
                scheme: request.callbackBase.scheme?.lowercased() ?? "app",
                scope: scope,
                connectedAt: now,
                lastSyncedAt: now
            )
            connections.insert(entry, at: 0)
        }
        saveConnections()
    }

    public func recordSync(walletID: String, for callbackBase: URL) {
        let wid = Self.normalizeWalletID(walletID)
        guard !wid.isEmpty else { return }
        let key = Self.connectionKey(walletID: wid, for: callbackBase)
        if let idx = connections.firstIndex(where: { $0.id == key }) {
            connections[idx].lastSyncedAt = Date()
            saveConnections()
        }
    }

    public func disconnect(id: String) {
        connections.removeAll(where: { $0.id == id })
        saveConnections()
    }

    public func disconnectWallet(_ walletID: String) {
        let wid = Self.normalizeWalletID(walletID)
        guard !wid.isEmpty else { return }
        connections.removeAll(where: { $0.walletID == wid })
        saveConnections()
    }

    public func disconnectAll() {
        connections.removeAll()
        saveConnections()
    }

    /// M-5: notifies & clears `activeTxCallback` when `TxConfirmSheet` is cancelled or interrupted.
    func cancelActiveTxIfPending() {
        guard let active = activeTxCallback else { return }
        activeTxCallback = nil
        let actionName: String = switch active.request.action {
        case .executeContractPrivate: "execute_contract_private"
        case .executeContract: "execute_contract"
        case .voteCaretaker: "vote_caretaker"
        case .connect: "connect"
        case .sync: "sync"
        }
        respond(to: active.request, query: [
            "status": "cancelled",
            "action": actionName,
        ])
    }

    func connectQuery(
        model: AppModel,
        action: String,
        scope: Scope,
        includeViewingKeys: Bool = false,
        extra: [String: String] = [:]
    ) -> [String: String] {
        // R2-H1 & R2-H2: omit transparent address & balances under `identity`,
        // and only include viewing keys during explicit `connect` approval.
        var query: [String: String] = [
            "status": "ok",
            "action": action,
            "scope": scope.rawValue,
            "chain_id": Constants.chainID,
            "handle": model.handle,
            "registered": model.isRegistered ? "1" : "0",
            "shielded_address": model.shieldedAddress,
        ]
        if scope == .fvk || scope == .ivk {
            query["address"] = model.address
            query["shielded_erth_uerth"] = String(model.shieldedErth)
            query["shielded_anml_uanml"] = String(model.shielded["uanml"] ?? 0)
            if includeViewingKeys, let privacy = model.privacy {
                switch scope {
                case .fvk:
                    query["fvk"] = privacy.fullViewingKey.encode()
                case .ivk:
                    query["ivk"] = privacy.incomingViewingKey.encode()
                case .identity:
                    break
                }
            }
        }
        for (k, v) in extra {
            query[k] = v
        }
        return query
    }

    private static func connectionKey(walletID: String, for callbackBase: URL) -> String {
        let scheme = (callbackBase.scheme ?? "").lowercased()
        let host = (callbackBase.host ?? "").lowercased()
        let path = callbackBase.path
        return "\(walletID)|\(scheme)://\(host)\(path)"
    }

    private func loadConnections() {
        guard let data = UserDefaults.standard.data(forKey: Self.connectionsStorageKey),
              let decoded = try? JSONDecoder().decode([ConnectedApp].self, from: data) else {
            return
        }
        connections = decoded.filter { !$0.walletID.isEmpty }
    }

    private func saveConnections() {
        if let data = try? JSONEncoder().encode(connections) {
            UserDefaults.standard.set(data, forKey: Self.connectionsStorageKey)
        }
    }

    /// Parses and queues an `earthwallet://v1/...` deep link. Returns true if recognized.
    @discardableResult
    public func capture(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "earthwallet" else { return false }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }

        let params = Dictionary(
            (components.queryItems ?? []).compactMap { item -> (String, String)? in
                guard let v = item.value else { return nil }
                return (item.name, v)
            },
            uniquingKeysWith: { _, latest in latest }
        )

        guard let rawCallback = params["callback"],
              let callbackURL = URL(string: rawCallback),
              Self.isSafeCallback(callbackURL) else {
            return false
        }

        let appName = (params["app"]?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : String($0.prefix(48))
        } ?? "External App"
        let state = params["state"] ?? ""

        let pathParts = url.pathComponents.filter { $0 != "/" }
        let host = (url.host ?? "").lowercased()
        let actionName: String
        if host == "v1", let first = pathParts.first?.lowercased() {
            actionName = first
        } else {
            actionName = host
        }

        switch actionName {
        case "connect":
            let scope = Scope(rawValue: (params["scope"] ?? "identity").lowercased()) ?? .identity
            pending = Request(appName: appName, callbackBase: callbackURL, state: state, action: .connect(scope: scope))
            return true

        case "sync":
            pending = Request(appName: appName, callbackBase: callbackURL, state: state, action: .sync)
            return true

        case "execute_contract_private":
            guard let contract = params["contract"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let msgJSON = params["msg"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  EarthKey.isValidContractAddress(contract),
                  Self.isValidContractJSON(msgJSON) else {
                return false
            }
            let title = (params["title"]?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
                $0.isEmpty ? nil : String($0.prefix(64))
            } ?? "Private Contract Call"
            let denom = (params["denom"] ?? "uanml").trimmingCharacters(in: .whitespacesAndNewlines)
            let amount: UInt64
            if let rawAmount = params["amount"]?.trimmingCharacters(in: .whitespacesAndNewlines), !rawAmount.isEmpty {
                guard let parsed = UInt64(rawAmount), parsed <= UInt64(Int64.max) else { return false }
                amount = parsed
            } else {
                amount = 0
            }
            if amount > 0 && !Denoms.valid(denom) { return false }
            let wasmGas: UInt64
            if let rawGas = params["wasm_gas_limit"]?.trimmingCharacters(in: .whitespacesAndNewlines), !rawGas.isEmpty {
                guard let parsed = UInt64(rawGas), (Self.minWasmGasLimit ... Self.maxWasmGasLimit).contains(parsed) else { return false }
                wasmGas = parsed
            } else {
                wasmGas = 1_000_000
            }
            let membershipRequests: [PrivacyWallet.AppMembershipRequest]
            if let rawProofs = params["membership_proofs"]?.trimmingCharacters(in: .whitespacesAndNewlines), !rawProofs.isEmpty {
                guard let parsed = Self.parseMembershipRequests(rawProofs) else { return false }
                membershipRequests = parsed
            } else {
                membershipRequests = []
            }
            pending = Request(
                appName: appName,
                callbackBase: callbackURL,
                state: state,
                action: .executeContractPrivate(PrivateContractCall(
                    contract: contract,
                    title: title,
                    msgJSON: msgJSON,
                    denom: denom,
                    amount: amount,
                    wasmGasLimit: wasmGas,
                    membershipRequests: membershipRequests
                ))
            )
            return true

        case "execute_contract":
            guard let contract = params["contract"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let msgJSON = params["msg"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  EarthKey.isValidContractAddress(contract),
                  Self.isValidContractJSON(msgJSON) else {
                return false
            }
            let title = (params["title"]?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
                $0.isEmpty ? nil : String($0.prefix(64))
            } ?? "Execute Contract"
            pending = Request(
                appName: appName,
                callbackBase: callbackURL,
                state: state,
                action: .executeContract(ContractCall(contract: contract, title: title, msgJSON: msgJSON))
            )
            return true

        case "vote_caretaker":
            let optID = params["option_id"].flatMap(UInt64.init)
            pending = Request(appName: appName, callbackBase: callbackURL, state: state, action: .voteCaretaker(optionID: optID))
            return true

        default:
            return false
        }
    }

    static let maxContractMsgBytes = 64 * 1024
    static let minWasmGasLimit: UInt64 = 10_000
    static let maxWasmGasLimit: UInt64 = 10_000_000
    static let maxMembershipRequests = 16

    private struct WireMembershipRequest: Decodable {
        let app_scope_b64: String
        let signal_b64: String
        let max_activation: UInt64?
        let max_predecessor: UInt64?
    }

    static func parseMembershipRequests(_ json: String) -> [PrivacyWallet.AppMembershipRequest]? {
        guard json.utf8.count <= maxContractMsgBytes,
              let data = json.data(using: .utf8),
              let wire = try? JSONDecoder().decode([WireMembershipRequest].self, from: data),
              wire.count <= maxMembershipRequests else {
            return nil
        }
        var out: [PrivacyWallet.AppMembershipRequest] = []
        out.reserveCapacity(wire.count)
        for item in wire {
            guard let scope = Data(base64Encoded: item.app_scope_b64),
                  (1 ... 256).contains(scope.count),
                  let signal = Data(base64Encoded: item.signal_b64),
                  signal.count <= PrivacyWallet.AppMembershipRequest.maxSignalBytes else {
                return nil
            }
            if let act = item.max_activation, act > UInt64(Int64.max) { return nil }
            if let pred = item.max_predecessor, pred > UInt64(Int64.max) { return nil }
            out.append(PrivacyWallet.AppMembershipRequest(
                appScope: scope,
                signal: signal,
                maxActivation: item.max_activation,
                maxPredecessor: item.max_predecessor
            ))
        }
        return out
    }

    /// CosmWasm execute messages must be a bounded JSON object (`{ ... }`).
    static func isValidContractJSON(_ msgJSON: String) -> Bool {
        guard !msgJSON.isEmpty, msgJSON.utf8.count <= maxContractMsgBytes,
              let data = msgJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              !obj.isEmpty else {
            return false
        }
        return true
    }

    /// Top-level JSON method name(s) for clear user confirmation.
    static func contractMethodSummary(_ msgJSON: String) -> String {
        guard let data = msgJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return "Unknown"
        }
        let keys = obj.keys.sorted()
        return keys.isEmpty ? "Unknown" : keys.joined(separator: ", ")
    }

    /// Only allow custom app callback schemes with a valid host and no credentials/fragments.
    private static func isSafeCallback(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), (2 ... 64).contains(scheme.count) else { return false }
        let scalars = scheme.unicodeScalars
        guard let first = scalars.first, ("a" ... "z").contains(first) else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789+.-")
        guard scalars.allSatisfy(allowed.contains) else { return false }
        let forbidden: Set<String> = [
            "http", "https", "javascript", "data", "file", "tel", "mailto", "sms",
            "facetime", "facetime-audio", "itms", "itms-apps", "itms-services",
            "shortcuts", "prefs", "app-settings", "about", "blob", "ftp", "ws", "wss",
            "earthwallet",
        ]
        guard !forbidden.contains(scheme) else { return false }
        guard let host = url.host, !host.isEmpty, url.user == nil, url.password == nil, url.fragment == nil else {
            return false
        }
        return true
    }

    func respond(to request: Request, query: [String: String]) {
        guard var comps = URLComponents(url: request.callbackBase, resolvingAgainstBaseURL: false) else { return }
        var items = comps.queryItems ?? []
        if !request.state.isEmpty {
            items.append(URLQueryItem(name: "state", value: request.state))
        }
        for (k, v) in query.sorted(by: { $0.key < $1.key }) {
            items.append(URLQueryItem(name: k, value: v))
        }
        comps.queryItems = items
        if let dest = comps.url {
            UIApplication.shared.open(dest)
        }
    }
}

/// Native Earth Wallet approval sheet for incoming `earthwallet://v1/...` requests.
struct WalletLinkSheet: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Environment(TxController.self) private var tx

    let request: WalletLinkBridge.Request
    let onDismiss: () -> Void

    @State private var localError: String?
    @State private var approvingConnection = false
    @State private var approveTask: Task<Void, Never>?
    @State private var declined = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: theme.space.x16) {
                    switch request.action {
                    case let .connect(scope):
                        connectContent(scope: scope)
                    case .sync:
                        connectContent(scope: .identity)
                    case let .executeContractPrivate(call):
                        privateContractCallContent(call)
                    case let .executeContract(call):
                        contractCallContent(call)
                    case let .voteCaretaker(optionID):
                        caretakerContent(optionID: optionID)
                    }

                    if let localError {
                        Text(localError)
                            .font(EarthType.bodySmall)
                            .foregroundStyle(theme.colors.textError)
                            .padding(theme.space.x12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(theme.colors.warnTint, in: .rect(cornerRadius: theme.space.radiusMd))
                    }
                }
                .padding(.horizontal, theme.space.gutter)
                .padding(.vertical, theme.space.x20)
            }
            .background(theme.colors.bgPrimary)
            .navigationTitle(request.appName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Decline") {
                        declined = true
                        approveTask?.cancel()
                        approveTask = nil
                        approvingConnection = false
                        WalletLinkBridge.shared.respond(to: request, query: [
                            "status": "cancelled",
                            "action": actionTag,
                        ])
                        onDismiss()
                    }
                }
            }
            .onDisappear {
                declined = true
                approveTask?.cancel()
                approveTask = nil
            }
        }
    }

    private var actionTag: String {
        switch request.action {
        case .connect: "connect"
        case .sync: "sync"
        case .executeContractPrivate: "execute_contract_private"
        case .executeContract: "execute_contract"
        case .voteCaretaker: "vote_caretaker"
        }
    }

    // MARK: - Connect (with Orchard Viewing Key scope)

    private func connectContent(scope: WalletLinkBridge.Scope) -> some View {
        VStack(alignment: .leading, spacing: theme.space.x16) {
            Text("Connect to \(request.appName)")
                .font(EarthType.headline)
                .foregroundStyle(theme.colors.textPrimary)

            Text(scopeDescription(scope))
                .font(EarthType.body)
                .foregroundStyle(theme.colors.textSecondary)

            EarthCard {
                EarthDetailRow(label: "Permission", value: scope.label)
                EarthDetailRow(
                    label: "Handle",
                    value: model.handle.isEmpty ? "None claimed yet" : "@\(model.handle)"
                )
                EarthDetailRow(
                    label: "Shielded ANML",
                    value: "\(Token.anml.format(BigInt(model.shielded["uanml"] ?? 0))) ANML"
                )
                EarthDetailRow(
                    label: "Shielded ERTH",
                    value: "\(Token.erth.format(BigInt(model.shieldedErth))) ERTH"
                )
            }

            if scope == .fvk {
                Text("Read-only access: \(request.appName) receives your Full Viewing Key (erthfvk1…) to scan live balances directly without opening Earth Wallet. It can never spend your funds.")
                    .font(EarthType.bodySmall)
                    .foregroundStyle(theme.colors.textTertiary)
            }

            EarthButton(title: approvingConnection ? "Approving…" : "Approve Connection") {
                guard !approvingConnection, !declined else { return }
                let walletID = model.address
                guard model.phase == .ready, !walletID.isEmpty else { return }
                approvingConnection = true
                approveTask = Task {
                    await model.refresh()
                    // R3-M2: abort if cancelled, declined, locked, or wallet switched while refreshing.
                    guard !Task.isCancelled, !declined, model.phase == .ready, !walletID.isEmpty, model.address == walletID else {
                        approvingConnection = false
                        return
                    }
                    WalletLinkBridge.shared.recordApproval(for: request, walletID: walletID, scope: scope)
                    WalletLinkBridge.shared.respond(
                        to: request,
                        query: WalletLinkBridge.shared.connectQuery(
                            model: model,
                            action: "connect",
                            scope: scope,
                            includeViewingKeys: true
                        )
                    )
                    approvingConnection = false
                    approveTask = nil
                    onDismiss()
                }
            }
            .disabled(approvingConnection)
        }
    }

    private func scopeDescription(_ scope: WalletLinkBridge.Scope) -> String {
        switch scope {
        case .fvk:
            "\(request.appName) is requesting your Full Viewing Key so it can display live shielded balances and history automatically."
        case .ivk:
            "\(request.appName) is requesting your Incoming Viewing Key to see incoming shielded payments."
        case .identity:
            "\(request.appName) is requesting your handle and shielded address."
        }
    }

    // MARK: - Private Shielded Contract Execution (MsgExecuteContractPrivate)

    private func privateContractCallContent(_ call: WalletLinkBridge.PrivateContractCall) -> some View {
        let token = Token.named(call.denom)
        let amountText = call.amount > 0
            ? "\(token?.format(BigInt(call.amount)) ?? String(call.amount)) \(PrivateActivity.symbol(call.denom))"
            : "None (gas only)"
        return VStack(alignment: .leading, spacing: theme.space.x16) {
            Text(call.title)
                .font(EarthType.headline)
                .foregroundStyle(theme.colors.textPrimary)

            Text("Review this anonymous shielded contract call requested by \(request.appName). If execution fails on chain, your shielded deposit is automatically refunded.")
                .font(EarthType.body)
                .foregroundStyle(theme.colors.textSecondary)

            EarthCard {
                EarthDetailRow(label: "App", value: request.appName)
                EarthDetailRow(label: "Action", value: call.title)
                EarthDetailRow(label: "Method", value: WalletLinkBridge.contractMethodSummary(call.msgJSON))
                EarthDetailRow(label: "Shielded Funds", value: amountText)
                if !call.membershipRequests.isEmpty {
                    let n = call.membershipRequests.count
                    EarthDetailRow(label: "Identity Proof", value: "\(n) Anonymous ZK Proof\(n == 1 ? "" : "s")")
                }
                EarthDetailRow(label: "Contract", value: call.contract)
                EarthDetailRow(label: "Privacy", value: "Anonymous (Zero-Knowledge)")
            }

            Text(String(call.msgJSON.prefix(240)))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(theme.colors.textSecondary)
                .padding(theme.space.x12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.colors.bgSecondary, in: .rect(cornerRadius: theme.space.radiusMd))

            EarthButton(title: "Review & Prove Privately") {
                submitPrivateContractCall(call)
            }
        }
    }

    private func submitPrivateContractCall(_ call: WalletLinkBridge.PrivateContractCall) {
        guard EarthKey.isValidContractAddress(call.contract) else {
            localError = "Invalid contract address from \(request.appName)."
            return
        }
        guard WalletLinkBridge.isValidContractJSON(call.msgJSON),
              let payloadData = call.msgJSON.data(using: .utf8) else {
            localError = "Invalid contract payload from \(request.appName)."
            return
        }
        guard call.amount <= UInt64(Int64.max), call.amount == 0 || Denoms.valid(call.denom) else {
            localError = "Invalid deposit amount or denomination from \(request.appName)."
            return
        }
        guard (WalletLinkBridge.minWasmGasLimit ... WalletLinkBridge.maxWasmGasLimit).contains(call.wasmGasLimit) else {
            localError = "Invalid gas limit from \(request.appName)."
            return
        }

        let actionTitle = "\(request.appName) · \(call.title)"
        let token = Token.named(call.denom)
        let estimatedGas = PrivacyWallet.privateGasEstimate + call.wasmGasLimit
        var rows: [(String, String)] = [
            ("App", request.appName),
            ("Action", call.title),
            ("Method", WalletLinkBridge.contractMethodSummary(call.msgJSON)),
            ("Contract", call.contract),
        ]
        if call.amount > 0 {
            rows.append(("Shielded Deposit", "\(token?.format(BigInt(call.amount)) ?? String(call.amount)) \(PrivateActivity.symbol(call.denom))"))
        }
        if !call.membershipRequests.isEmpty {
            let n = call.membershipRequests.count
            rows.append(("Identity Proof", "\(n) Anonymous ZK Proof\(n == 1 ? "" : "s")"))
        }
        rows.append(("Fee (estimate)", "\(Token.erth.format(Fees.forGas(estimatedGas))) ERTH, shielded"))
        let details = TxController.Details.private(action: actionTitle, rows: rows, gas: estimatedGas)

        WalletLinkBridge.shared.activeTxCallback = (request, actionTitle)
        onDismiss()

        let funds: [String: UInt64] = call.amount > 0 ? [call.denom: call.amount] : [:]
        if call.membershipRequests.isEmpty {
            tx.requestPrivate(details) { privacy in
                try await privacy.executeContractPrivate(
                    contract: call.contract,
                    msg: payloadData,
                    funds: funds,
                    wasmGasLimit: call.wasmGasLimit,
                    counterparty: request.appName
                )
            }
        } else {
            tx.requestPrivate(details) { privacy in
                try await privacy.executeContractPrivate(
                    contract: call.contract,
                    msgTemplate: call.msgJSON,
                    membershipRequests: call.membershipRequests,
                    funds: funds,
                    wasmGasLimit: call.wasmGasLimit,
                    counterparty: request.appName
                )
            }
        }
    }

    // MARK: - Public Contract Execution (e.g. Settle Round)

    private func contractCallContent(_ call: WalletLinkBridge.ContractCall) -> some View {
        VStack(alignment: .leading, spacing: theme.space.x16) {
            Text(call.title)
                .font(EarthType.headline)
                .foregroundStyle(theme.colors.textPrimary)

            Text("Review this contract call requested by \(request.appName). Only gas is spent from your wallet.")
                .font(EarthType.body)
                .foregroundStyle(theme.colors.textSecondary)

            EarthCard {
                EarthDetailRow(label: "App", value: request.appName)
                EarthDetailRow(label: "Action", value: call.title)
                EarthDetailRow(label: "Method", value: WalletLinkBridge.contractMethodSummary(call.msgJSON))
                EarthDetailRow(label: "Contract", value: call.contract)
            }

            Text(String(call.msgJSON.prefix(240)))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(theme.colors.textSecondary)
                .padding(theme.space.x12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.colors.bgSecondary, in: .rect(cornerRadius: theme.space.radiusMd))

            EarthButton(title: "Review & Sign") {
                submitContractCall(call)
            }
        }
    }

    private func submitContractCall(_ call: WalletLinkBridge.ContractCall) {
        guard EarthKey.isValidContractAddress(call.contract) else {
            localError = "Invalid contract address from \(request.appName)."
            return
        }
        guard WalletLinkBridge.isValidContractJSON(call.msgJSON),
              let payloadData = call.msgJSON.data(using: .utf8) else {
            localError = "Invalid contract payload from \(request.appName)."
            return
        }

        let actionTitle = "\(request.appName) · \(call.title)"
        let details = TxController.Details(
            action: actionTitle,
            rows: [
                ("App", request.appName),
                ("Action", call.title),
                ("Method", WalletLinkBridge.contractMethodSummary(call.msgJSON)),
                ("Contract", call.contract),
            ],
            gasLimit: 500_000
        )

        WalletLinkBridge.shared.activeTxCallback = (request, actionTitle)
        onDismiss()

        tx.request(details) { key in
            let exec = Msg.ExecuteContract(
                sender: key.address,
                contract: call.contract,
                msg: payloadData,
                funds: []
            )
            return [ProtoAny(typeURL: Msg.ExecuteContract.typeURL, value: exec.encoded())]
        }
    }

    // MARK: - Caretaker Jump

    private func caretakerContent(optionID: UInt64?) -> some View {
        VStack(alignment: .leading, spacing: theme.space.x16) {
            Text("Support \(request.appName) via Caretaker")
                .font(EarthType.headline)
                .foregroundStyle(theme.colors.textPrimary)

            Text("Caretaker votes are free and anonymous — 1 ERTH/sec flows continuously to the options humans choose. Allocate any percentage to support \(request.appName).")
                .font(EarthType.body)
                .foregroundStyle(theme.colors.textSecondary)

            if let optionID {
                EarthCard {
                    EarthDetailRow(label: "Caretaker Option", value: "#\(optionID)")
                    EarthDetailRow(label: "Cost to Vote", value: "Free (protocol issuance)")
                }
            }

            EarthButton(title: "Open Caretaker Fund") {
                model.tab = .govern
                model.governLink = .caretaker
                onDismiss()
            }
        }
    }
}
