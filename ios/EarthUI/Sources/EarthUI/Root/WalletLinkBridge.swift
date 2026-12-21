import BigInt
import EarthCore
import Observation
import Security
import SwiftUI
import UIKit

/// External app deep-link bridge (`earthwallet://v1/...`).
///
/// Allows companion apps on the same device (such as Zoo Casino) to request
/// read-only wallet identity, CosmWasm ticket execution, or a direct jump to
/// Caretaker voting. Nothing ever executes silently: every request surfaces an
/// explicit confirmation screen inside Earth Wallet and routes broadcasts
/// through `TxController`.
@Observable
@MainActor
public final class WalletLinkBridge {
    public static let shared = WalletLinkBridge()

    public enum Action: Equatable {
        case connect
        case sync
        case enterLottery(LotteryEntry)
        case executeContract(ContractCall)
        case voteCaretaker(optionID: UInt64?)
    }

    public struct ContractCall: Equatable {
        public let contract: String
        public let title: String
        public let msgJSON: String
    }

    public struct ConnectedApp: Identifiable, Codable, Equatable {
        public let id: String
        public var appName: String
        public let callbackBase: String
        public let scheme: String
        public let connectedAt: Date
        public var lastSyncedAt: Date?

        public var callbackURL: URL? { URL(string: callbackBase) }
    }

    public struct SharedWalletSnapshot: Codable, Equatable {
        public let handle: String
        public let registered: Bool
        public let address: String
        public let shieldedAddress: String
        public let shieldedErthUerth: UInt64
        public let shieldedAnmlUanml: UInt64
        public var approvedSchemes: [String]
        public let updatedAt: Date
    }

    public static let sharedKeychainGroup = "XD8VH8WKVX.network.erth.shared"
    public static let sharedKeychainService = "network.erth.shared.snapshot"
    public static let sharedKeychainAccount = "v1"

    public struct LotteryEntry: Equatable {
        public let contract: String
        public let roundID: UInt64
        public let ticketIndex: UInt32
        /// ANML multiple in basis points (10_000 = 1.00 ANML, 15_000 = 1.50 ANML).
        public let anmlMultipleBps: UInt64
        public let amountUerth: UInt64
        public let burnUerth: UInt64
        public let handle: String

        var anmlLabel: String {
            let v = Double(anmlMultipleBps) / 10_000.0
            return v.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", v) : String(format: "%.2g", v)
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

    private static let connectionsStorageKey = "earth.wallet.approvedConnections.v1"

    private init() {
        loadConnections()
    }

    public func isApproved(callbackBase: URL) -> Bool {
        let key = Self.connectionKey(for: callbackBase)
        return connections.contains(where: { $0.id == key })
    }

    public func requiresSheet(_ request: Request) -> Bool {
        switch request.action {
        case .sync:
            return false
        case .connect:
            return !isApproved(callbackBase: request.callbackBase)
        case .enterLottery, .executeContract, .voteCaretaker:
            return true
        }
    }

    public func recordApproval(for request: Request) {
        let key = Self.connectionKey(for: request.callbackBase)
        let now = Date()
        if let idx = connections.firstIndex(where: { $0.id == key }) {
            connections[idx].appName = request.appName
            connections[idx].lastSyncedAt = now
        } else {
            let entry = ConnectedApp(
                id: key,
                appName: request.appName,
                callbackBase: request.callbackBase.absoluteString,
                scheme: request.callbackBase.scheme?.lowercased() ?? "app",
                connectedAt: now,
                lastSyncedAt: now
            )
            connections.insert(entry, at: 0)
        }
        saveConnections()
    }

    public func recordSync(for callbackBase: URL) {
        let key = Self.connectionKey(for: callbackBase)
        if let idx = connections.firstIndex(where: { $0.id == key }) {
            connections[idx].lastSyncedAt = Date()
            saveConnections()
        }
    }

    public func disconnect(id: String) {
        connections.removeAll(where: { $0.id == id })
        saveConnections()
        updateSharedApprovedSchemes()
    }

    public func disconnectAll() {
        connections.removeAll()
        saveConnections()
        updateSharedApprovedSchemes()
    }

    /// Publishes read-only shielded balances into the shared Keychain access group
    /// so approved companion apps (e.g. Zoo Casino) refresh balances silently without
    /// popping open Earth Wallet.
    public func publishSharedSnapshot(model: AppModel) {
        let schemes = Array(Set(connections.map { $0.scheme.lowercased() })).sorted()
        guard !schemes.isEmpty else {
            let empty = SharedWalletSnapshot(
                handle: "",
                registered: false,
                address: "",
                shieldedAddress: "",
                shieldedErthUerth: 0,
                shieldedAnmlUanml: 0,
                approvedSchemes: [],
                updatedAt: Date()
            )
            if let data = try? JSONEncoder().encode(empty) {
                Self.writeSharedKeychain(data)
            }
            return
        }
        let snap = SharedWalletSnapshot(
            handle: model.handle,
            registered: model.isRegistered,
            address: model.address,
            shieldedAddress: model.shieldedAddress,
            shieldedErthUerth: model.shieldedErth,
            shieldedAnmlUanml: model.shielded["uanml"] ?? 0,
            approvedSchemes: schemes,
            updatedAt: Date()
        )
        if let data = try? JSONEncoder().encode(snap) {
            Self.writeSharedKeychain(data)
        }
        let now = Date()
        for i in connections.indices {
            connections[i].lastSyncedAt = now
        }
        saveConnections()
    }

    private func updateSharedApprovedSchemes() {
        let schemes = Array(Set(connections.map { $0.scheme.lowercased() })).sorted()
        if let data = Self.readSharedKeychain(),
           var snap = try? JSONDecoder().decode(SharedWalletSnapshot.self, from: data) {
            snap.approvedSchemes = schemes
            if schemes.isEmpty {
                let cleared = SharedWalletSnapshot(
                    handle: "",
                    registered: false,
                    address: "",
                    shieldedAddress: "",
                    shieldedErthUerth: 0,
                    shieldedAnmlUanml: 0,
                    approvedSchemes: [],
                    updatedAt: Date()
                )
                if let encoded = try? JSONEncoder().encode(cleared) {
                    Self.writeSharedKeychain(encoded)
                }
            } else if let encoded = try? JSONEncoder().encode(snap) {
                Self.writeSharedKeychain(encoded)
            }
        }
    }

    private static func writeSharedKeychain(_ data: Data) {
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: sharedKeychainService,
            kSecAttrAccount as String: sharedKeychainAccount,
            kSecAttrAccessGroup as String: sharedKeychainGroup,
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(baseQuery as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            _ = SecItemAdd(addQuery as CFDictionary, nil)
        }
    }

    private static func readSharedKeychain() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: sharedKeychainService,
            kSecAttrAccount as String: sharedKeychainAccount,
            kSecAttrAccessGroup as String: sharedKeychainGroup,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return status == errSecSuccess ? result as? Data : nil
    }

    func balanceQuery(model: AppModel, action: String, extra: [String: String] = [:]) -> [String: String] {
        var query: [String: String] = [
            "status": "ok",
            "action": action,
            "handle": model.handle,
            "registered": model.isRegistered ? "1" : "0",
            "address": model.address,
            "shielded_address": model.shieldedAddress,
            "shielded_erth_uerth": String(model.shieldedErth),
            "shielded_anml_uanml": String(model.shielded["uanml"] ?? 0),
        ]
        for (k, v) in extra {
            query[k] = v
        }
        return query
    }

    func pushBalances(to app: ConnectedApp, model: AppModel) {
        guard let url = app.callbackURL else { return }
        recordSync(for: url)
        let req = Request(appName: app.appName, callbackBase: url, state: "", action: .sync)
        respond(to: req, query: balanceQuery(model: model, action: "sync"))
    }

    private static func connectionKey(for callbackBase: URL) -> String {
        let scheme = (callbackBase.scheme ?? "").lowercased()
        let host = (callbackBase.host ?? "").lowercased()
        let path = callbackBase.path
        return "\(scheme)://\(host)\(path)"
    }

    private func loadConnections() {
        guard let data = UserDefaults.standard.data(forKey: Self.connectionsStorageKey),
              let decoded = try? JSONDecoder().decode([ConnectedApp].self, from: data) else {
            return
        }
        connections = decoded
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
            pending = Request(appName: appName, callbackBase: callbackURL, state: state, action: .connect)
            return true

        case "sync":
            pending = Request(appName: appName, callbackBase: callbackURL, state: state, action: .sync)
            return true

        case "execute_contract":
            guard let contract = params["contract"],
                  let msgJSON = params["msg"],
                  !contract.isEmpty,
                  !msgJSON.isEmpty else {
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

        case "enter_lottery":
            guard let contract = params["contract"],
                  let roundID = params["round_id"].flatMap(UInt64.init),
                  let ticketIndex = params["ticket_index"].flatMap(UInt32.init),
                  let amountUerth = params["amount_uerth"].flatMap(UInt64.init),
                  amountUerth > 0 else {
                return false
            }
            let anmlMultipleBps = params["anml_multiple_bps"].flatMap(UInt64.init)
                ?? params["anml_multiple"].flatMap(UInt64.init).map { $0 * 10_000 }
                ?? 10_000
            let burnUerth = params["burn_uerth"].flatMap(UInt64.init) ?? 0
            let handle = params["handle"] ?? ""
            pending = Request(
                appName: appName,
                callbackBase: callbackURL,
                state: state,
                action: .enterLottery(LotteryEntry(
                    contract: contract,
                    roundID: roundID,
                    ticketIndex: ticketIndex,
                    anmlMultipleBps: anmlMultipleBps,
                    amountUerth: amountUerth,
                    burnUerth: burnUerth,
                    handle: handle
                ))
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

    /// Only allow custom app callback schemes (never javascript/file/tel/http).
    private static func isSafeCallback(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return false }
        let forbidden: Set<String> = ["http", "https", "javascript", "data", "file", "tel", "mailto", "sms", "earthwallet"]
        return !forbidden.contains(scheme)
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

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: theme.space.x16) {
                    switch request.action {
                    case .connect, .sync:
                        connectContent
                    case let .enterLottery(entry):
                        lotteryContent(entry)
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
                        WalletLinkBridge.shared.respond(to: request, query: [
                            "status": "cancelled",
                            "action": actionTag,
                        ])
                        onDismiss()
                    }
                }
            }
        }
    }

    private var actionTag: String {
        switch request.action {
        case .connect: "connect"
        case .sync: "sync"
        case .enterLottery: "enter_lottery"
        case .executeContract: "execute_contract"
        case .voteCaretaker: "vote_caretaker"
        }
    }

    // MARK: - Connect

    private var connectContent: some View {
        VStack(alignment: .leading, spacing: theme.space.x16) {
            Text("Connect to \(request.appName)")
                .font(EarthType.headline)
                .foregroundStyle(theme.colors.textPrimary)

            Text("\(request.appName) is asking to view your handle and shielded balances. Once approved, it can refresh your balances automatically. You can disconnect anytime in Settings → Connections.")
                .font(EarthType.body)
                .foregroundStyle(theme.colors.textSecondary)

            EarthCard {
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

            if !model.isRegistered {
                Text("Tip: Register your passport and claim a @handle in Earth Wallet to enter human-unique games.")
                    .font(EarthType.bodySmall)
                    .foregroundStyle(theme.colors.textSecondary)
            }

            EarthButton(title: approvingConnection ? "Syncing Balances…" : "Approve Connection") {
                guard !approvingConnection else { return }
                approvingConnection = true
                Task {
                    await model.refresh()
                    WalletLinkBridge.shared.recordApproval(for: request)
                    WalletLinkBridge.shared.publishSharedSnapshot(model: model)
                    WalletLinkBridge.shared.respond(
                        to: request,
                        query: WalletLinkBridge.shared.balanceQuery(model: model, action: "connect")
                    )
                    approvingConnection = false
                    onDismiss()
                }
            }
            .disabled(approvingConnection)
        }
    }

    // MARK: - Generic Contract Execution (e.g. Claim Caretaker Rewards, Settle Round)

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
                EarthDetailRow(label: "Contract", value: "\(call.contract.prefix(12))…\(call.contract.suffix(6))")
            }

            EarthButton(title: "Review & Sign") {
                submitContractCall(call)
            }
        }
    }

    private func submitContractCall(_ call: WalletLinkBridge.ContractCall) {
        guard EarthKey.isValidAddress(call.contract) else {
            localError = "Invalid contract address from \(request.appName)."
            return
        }
        guard let payloadData = call.msgJSON.data(using: .utf8),
              (try? JSONSerialization.jsonObject(with: payloadData)) != nil else {
            localError = "Invalid contract payload from \(request.appName)."
            return
        }

        let actionTitle = "\(request.appName) · \(call.title)"
        let details = TxController.Details(
            action: actionTitle,
            rows: [
                ("App", request.appName),
                ("Action", call.title),
                ("Contract", "\(call.contract.prefix(12))…\(call.contract.suffix(6))"),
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

    // MARK: - Enter Lottery

    private func lotteryContent(_ entry: WalletLinkBridge.LotteryEntry) -> some View {
        let activeHandle = entry.handle.isEmpty ? model.handle : entry.handle
        let feeNeeded = BigInt(Fees.forGas(450_000)) ?? 0
        let totalPublicNeeded = BigInt(entry.amountUerth) + feeNeeded
        let publicHave = model.balance(.erth)
        let shortfall = totalPublicNeeded > publicHave ? totalPublicNeeded - publicHave : BigInt(0)
        let shieldedHave = BigInt(model.shieldedErth)

        return VStack(alignment: .leading, spacing: theme.space.x16) {
            Text("Acquire Ticket #\(entry.ticketIndex)")
                .font(EarthType.headline)
                .foregroundStyle(theme.colors.textPrimary)

            Text("Review your \(request.appName) entry. Any winnings are minted automatically as a private shielded ERTH note to your wallet.")
                .font(EarthType.body)
                .foregroundStyle(theme.colors.textSecondary)

            EarthCard {
                EarthDetailRow(label: "Round", value: "#\(entry.roundID)")
                EarthDetailRow(label: "Handle", value: activeHandle.isEmpty ? "Missing" : "@\(activeHandle)")
                EarthDetailRow(label: "Tier", value: "Ticket #\(entry.ticketIndex) (\(entry.anmlLabel) ANML equiv.)")
                EarthDetailRow(label: "Ticket Price", value: "\(Token.erth.format(BigInt(entry.amountUerth))) ERTH")
                if entry.burnUerth > 0 {
                    EarthDetailRow(label: "ERTH Burned", value: "\(Token.erth.format(BigInt(entry.burnUerth))) ERTH")
                }
                EarthDetailRow(label: "Payout", value: "Shielded ERTH (automatic)")
            }

            if activeHandle.isEmpty {
                Text("You need a live @handle in Earth Wallet before entering. Open your Wallet tab to claim one.")
                    .font(EarthType.bodySmall)
                    .foregroundStyle(theme.colors.textError)
            } else if shortfall > 0 {
                VStack(alignment: .leading, spacing: theme.space.x8) {
                    Text("Contract tickets spend from your public ERTH balance (needs \(Token.erth.format(shortfall)) more public ERTH).")
                        .font(EarthType.bodySmall)
                        .foregroundStyle(theme.colors.textSecondary)

                    if shieldedHave >= shortfall + (BigInt(Fees.forGas(PrivacyWallet.privateGasEstimate)) ?? 50_000) {
                        EarthButton(title: "Unshield \(Token.erth.format(shortfall)) ERTH First", role: .secondary) {
                            requestUnshield(amount: UInt64(shortfall))
                        }
                    }
                }
            } else {
                EarthButton(title: "Review & Sign Ticket") {
                    submitLotteryTicket(entry, handle: activeHandle)
                }
            }
        }
    }

    private func requestUnshield(amount: UInt64) {
        let receiver = model.address
        let details = TxController.Details.private(
            action: "Unshield ERTH",
            rows: [
                ("Amount", "\(Token.erth.format(BigInt(amount))) ERTH"),
                ("To", "Your public account"),
                ("Purpose", "\(request.appName) ticket"),
            ]
        )
        tx.requestPrivate(details) { privacy in
            try await privacy.unshield(receiver: receiver, denom: Constants.gasDenom, amount: amount)
        }
    }

    private func submitLotteryTicket(_ entry: WalletLinkBridge.LotteryEntry, handle: String) {
        guard EarthKey.isValidAddress(entry.contract) else {
            localError = "Invalid contract address from \(request.appName)."
            return
        }
        guard let privacy = model.privacy else {
            localError = "Shielded wallet is still initializing. Try again in a moment."
            return
        }

        let payoutNote: NoteOut
        do {
            payoutNote = try privacy.shieldOutput(denom: Constants.gasDenom, amount: 0)
        } catch {
            localError = "Could not prepare shielded payout note: \(error.localizedDescription)"
            return
        }
        guard let plaintext = payoutNote.note else {
            localError = "Could not derive blind payout opening."
            return
        }

        let payloadObj: [String: Any] = [
            "enter_round": [
                "handle": handle,
                "payout_rho_hex": plaintext.rho.hex,
                "payout_rcm_hex": plaintext.rcm.hex,
                "payout_ciphertext_hex": payoutNote.ciphertext.hexString,
            ]
        ]
        guard let payloadData = try? JSONSerialization.data(withJSONObject: payloadObj, options: [.sortedKeys]) else {
            localError = "Failed to encode contract message."
            return
        }

        let actionTitle = "\(request.appName) · Ticket #\(entry.ticketIndex)"
        var details = TxController.Details(
            action: actionTitle,
            rows: [
                ("Round", "#\(entry.roundID)"),
                ("Handle", "@\(handle)"),
                ("Amount", "\(Token.erth.format(BigInt(entry.amountUerth))) ERTH"),
                ("ERTH Burn", "\(Token.erth.format(BigInt(entry.burnUerth))) ERTH"),
                ("Prize Delivery", "Shielded ERTH note"),
            ],
            gasLimit: 450_000
        )
        details.notes = [
            "Your ERTH payment enters the \(request.appName) contract publicly; any prize you win is automatically shielded back into your private balance."
        ]

        WalletLinkBridge.shared.activeTxCallback = (request, actionTitle)
        onDismiss()

        tx.request(details) { key in
            let exec = Msg.ExecuteContract(
                sender: key.address,
                contract: entry.contract,
                msg: payloadData,
                funds: [Coin(denom: Constants.gasDenom, amount: String(entry.amountUerth))]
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

            Text("Caretaker votes are free and anonymous — 1 ERTH/sec flows continuously to the options humans choose. Allocate any percentage to feed the \(request.appName) jackpot.")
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
