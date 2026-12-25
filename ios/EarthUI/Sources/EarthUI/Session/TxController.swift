import BigInt
import EarthCore
import Observation
import SwiftUI

/// One path for every transaction: confirm, broadcast, report.
///
/// Ports `ui/tx/TxController.kt`, and exists for the reason that one does:
/// before it, each screen broadcast on its own and reported the outcome in a
/// pair of toasts, so nobody could see what they were about to sign or read why
/// it failed. Keeping it in one place is also what will make the gas gate
/// universal — any transaction from an underfunded account can offer free
/// gas, not only registration.
///
/// Screens never broadcast. A screen raises an intent ("stake 100"), hands the
/// messages here, and the sheets are driven by this state — so a caller who
/// forgets to show them cannot skip the confirmation.
@Observable
@MainActor
public final class TxController {

    public struct Details: Identifiable {
        public let id = UUID()
        /// What the sheet is titled: "Send", "Swap", "Stake".
        public let action: String
        /// Label/value lines, in the order they should be read.
        public let rows: [(String, String)]
        /// Sentences the user must read before confirming: a slash's cut of
        /// moved stake this tx settles, when moved stake can move again.
        public var notes: [String] = []
        public var gasLimit: UInt64 = TransactionSigner.defaultGasLimit

        /// Always `Fees.forGas(gasLimit)`. Derived rather than passed so the
        /// fee shown on the sheet and the fee broadcast cannot diverge.
        public var feeUerth: String { feeOverride.map(String.init) ?? Fees.forGas(gasLimit) }

        /// A private tx's fee as the chain priced it, when that was more than
        /// the estimate first shown: the sheet asks again at it.
        public var feeOverride: UInt64?

        /// Set when the sheet is shown again at `feeOverride`: says nothing
        /// was sent and why it is back, so a re-ask does not read as the same
        /// request popping up a second time (build 21's registration).
        public var reask: String?

        /// A private tx: unsigned, proven on the phone, its fee paid from a
        /// shielded ERTH note. The fee shown is an estimate (the exact figure
        /// comes from simulating at confirm time), and the balance it is
        /// checked against is shielded ERTH, not the account's.
        public var shielded = false
        /// The shielded ERTH that pays, when not this wallet's (a move after a
        /// switch is paid by the identity it replaced); nil: this wallet's.
        public var payerErth: UInt64?

        /// Set only for registration, whose free gas is a shielded note (pc and
        /// its required 177-byte v2 ciphertext) paid
        /// against the registration itself: the backend checks this exact
        /// message the way the chain will, and shields the gas to `pcGas`.
        public var registration: (msg: MsgRegisterPrivate, pcGas: Data, ciphertextGas: Data)?

        public struct AutoApproveOption {
            public let title: String
            public let subtitle: String
            public let onEnable: @MainActor () -> Void

            public init(title: String, subtitle: String, onEnable: @escaping @MainActor () -> Void) {
                self.title = title
                self.subtitle = subtitle
                self.onEnable = onEnable
            }
        }

        /// Optional optimistic UI effect applied immediately once broadcast succeeds.
        public var optimistic: OptimisticEffect?

        /// Optional per-contract auto-approval toggle offered on the confirmation sheet (e.g., 24h dApp session).
        public var autoApproveOption: AutoApproveOption?

        public init(
            action: String,
            rows: [(String, String)],
            gasLimit: UInt64 = TransactionSigner.defaultGasLimit,
            shielded: Bool = false,
            registration: (msg: MsgRegisterPrivate, pcGas: Data, ciphertextGas: Data)? = nil,
            optimistic: OptimisticEffect? = nil
        ) {
            self.action = action
            self.rows = rows
            self.gasLimit = gasLimit
            self.shielded = shielded
            self.registration = registration
            self.optimistic = optimistic
        }

        /// A private action's sheet: its fee estimated from the private gas estimate.
        public static func `private`(action: String, rows: [(String, String)], notes: [String] = [], gas: UInt64 = PrivacyWallet.privateGasEstimate,
                                     registration: (msg: MsgRegisterPrivate, pcGas: Data, ciphertextGas: Data)? = nil,
                                     optimistic: OptimisticEffect? = nil) -> Details {
            var d = Details(action: action, rows: rows, gasLimit: gas, shielded: true, registration: registration, optimistic: optimistic)
            d.notes = notes
            return d
        }
    }

    public enum Outcome: Identifiable {
        case succeeded(action: String, hash: String)
        /// Accepted by the node but not seen in a block before the wait ran
        /// out. It may still land or be dropped, so it is reported as neither
        /// — calling it a success is how a dropped send read as sent.
        case unconfirmed(action: String, hash: String)
        case failed(action: String, reason: String)
        /// Refused as a duplicate of something that already happened: a
        /// registration whose identity the wallet now finds live.
        case alreadyDone(action: String, note: String)

        public var id: String {
            switch self {
            case let .succeeded(_, hash): hash
            case let .unconfirmed(_, hash): "unconfirmed" + hash
            case let .failed(action, reason): action + reason
            case let .alreadyDone(action, note): "done" + action + note
            }
        }
    }

    /// What is waiting on the confirmation sheet, if anything.
    public private(set) var pending: Details?
    /// What came back, if anything.
    public private(set) var outcome: Outcome?
    public private(set) var submitting = false

    /// Single atomic presentation phase so `TxOverlay` and `TxWindow` never
    /// observe a gap between `pending -> submitting -> outcome`.
    public enum PresentationPhase: Equatable {
        case idle
        case confirming(UUID)
        case submitting
        case outcome(String)
    }

    public var phase: PresentationPhase {
        if let pending { return .confirming(pending.id) }
        if submitting { return .submitting }
        if let outcome { return .outcome(outcome.id) }
        return .idle
    }

    /// Whether a sheet is up: confirm, in flight, or result.
    public var isPresenting: Bool { phase != .idle }

    /// True while the grant is being asked for and the backend has not
    /// answered. Keeps a second tap from spending a second grant.
    public private(set) var requestingGas = false

    /// True from the moment the backend accepts a grant until the gas lands,
    /// or the wait gives up. Drives the sheet's "Waiting for gas…" state.
    public private(set) var awaitingGas = false

    /// Why the last grant was refused, in the backend's words. Cleared on the
    /// next attempt.
    public private(set) var gasError: String?

    /// The gas request's proof of work, 0...1, while it is being made.
    public private(set) var gasWork: Double?

    /// The action of the transaction in flight — "Send", "Register".
    ///
    /// Kept because `pending` is cleared the instant it is confirmed, and the
    /// waiting sheet still has to name what is being waited for. Android keeps
    /// it for the same reason.
    public private(set) var lastAction: String?
    /// Optional live step label shown under "Sending" for bundled multi-tx runs (e.g. "Vote 2 of 3").
    public var progressText: String?

    /// Which request's sheet is up, which is being sent, and which were sent:
    /// a sheet for a request being sent or already sent never comes back.
    private var gate = TxGate()
    /// The request the running gas wait belongs to.
    private var gasWaitFor: UUID?

    private var build: ((EarthKey) async throws -> [ProtoAny])?
    private var runPrivate: ((PrivacyWallet) async throws -> TxResult)?
    private var onSuccess: (() async -> Void)?
    private var onCompletion: ((Result<String, Error>) -> Void)?

    public init() {}

    /// Ask for a transaction. Shows the confirmation sheet; nothing is signed
    /// until it is confirmed.
    ///
    /// `build` runs at confirm time and receives the key, so a sequence number
    /// cannot be baked in while the sheet sits open.
    public func request(
        _ details: Details,
        onSuccess: (() async -> Void)? = nil,
        build: @escaping (EarthKey) async throws -> [ProtoAny]
    ) {
        guard gate.present(details.id) else { return }
        endGasWait()
        let priorCompletion = onCompletion
        onCompletion = nil
        priorCompletion?(.failure(PrivacyError("Replaced by another transaction.")))
        outcome = nil
        self.build = build
        self.runPrivate = nil
        self.onSuccess = onSuccess
        pending = details
    }

    /// Ask for a private transaction: unsigned, proven on the phone, its fee
    /// paid from a shielded ERTH note. `run` proves and broadcasts (a
    /// PrivacyWallet action) once confirmed.
    public func requestPrivate(
        _ details: Details,
        onSuccess: (() async -> Void)? = nil,
        run: @escaping (PrivacyWallet) async throws -> TxResult
    ) {
        guard gate.present(details.id) else { return }
        endGasWait()
        let priorCompletion = onCompletion
        onCompletion = nil
        priorCompletion?(.failure(PrivacyError("Replaced by another transaction.")))
        outcome = nil
        var d = details
        d.shielded = true
        self.build = nil
        self.runPrivate = run
        self.onSuccess = onSuccess
        pending = d
    }

    /// Presents the native confirmation sheet for a private transaction and awaits
    /// the outcome (`txHash`), throwing on user cancel or chain/proving failure.
    public func requestPrivateAwait(
        _ details: Details,
        run: @escaping (PrivacyWallet) async throws -> TxResult
    ) async throws -> String {
        // M-1: reject concurrent prompts cleanly instead of overwriting prior continuation.
        guard pending == nil, !submitting, onCompletion == nil else {
            throw PrivacyError("Another transaction is already pending confirmation.")
        }
        guard gate.present(details.id) else {
            throw PrivacyError("Another transaction is already in progress.")
        }
        endGasWait()
        var d = details
        d.shielded = true
        return try await withCheckedThrowingContinuation { cont in
            self.build = nil
            self.runPrivate = run
            self.onSuccess = nil
            self.onCompletion = { result in
                cont.resume(with: result)
            }
            self.pending = d
        }
    }

    /// Executes a private transaction directly without showing the confirmation or
    /// success modal when the user has explicitly enabled a time-bounded auto-approve
    /// grant for `(wallet, origin, contract)`. Still serialized through `TxGate` and
    /// bounded by `details.feeUerth`.
    public func executePrivateAutoApproved(
        _ details: Details,
        in model: AppModel,
        run: @escaping (PrivacyWallet) async throws -> TxResult
    ) async throws -> String {
        guard pending == nil, !submitting, onCompletion == nil else {
            throw PrivacyError("Another transaction is already pending confirmation.")
        }
        guard let w = model.privacy else { throw WalletStore.Error.notFound }
        guard gate.present(details.id), gate.confirm(details.id) else {
            throw PrivacyError("Another transaction is already in progress.")
        }
        var sent = true
        var landed: (hash: String?, height: UInt64?) = (nil, nil)
        defer {
            gate.finish(details.id)
            if sent {
                let h = landed.hash
                let ht = landed.height
                Task { @MainActor in
                    await model.afterTx(hash: h, height: ht)
                }
            }
        }
        do {
            let r = try await PrivacyWallet.$shownFee.withValue(UInt64(details.feeUerth)) {
                try await run(w)
            }
            landed = (r.hash, r.height)
            model.publishPrivacy()
            return r.hash
        } catch let EarthClient.Error.notCommitted(hash) {
            landed = (hash, nil)
            model.publishPrivacy()
            return hash
        } catch {
            if case EarthClient.Error.executionFailed = error {} else { sent = false }
            model.publishPrivacy()
            throw error
        }
    }

    /// Reports a failure that happened before any sheet (a read the action needed, a quote): nothing was sent.
    public func showFailure(_ action: String, _ error: Swift.Error, model: AppModel) {
        outcome = .failed(action: action, reason: model.describe(error))
    }

    public func cancel() {
        // No sheet is up while a tx is sent; what it holds is the send's.
        guard !gate.sending else { return }
        gate.cancel()
        endGasWait()
        let completion = onCompletion
        pending = nil
        build = nil
        runPrivate = nil
        onSuccess = nil
        onCompletion = nil
        gasError = nil
        completion?(.failure(PrivacyError("Transaction declined.")))
        // M-5: notify & clear any external deep-link callback waiting on this confirmation.
        WalletLinkBridge.shared.cancelActiveTxIfPending()
    }

    /// Stops showing a gas wait; the wait itself stops at its next poll
    /// (`awaitGas` acts only while its sheet is up).
    private func endGasWait() {
        gasWaitFor = nil
        awaitingGas = false
    }

    /// Asks the backend for free gas, then waits for it to land.
    ///
    /// One grant exists: a registration's, a shielded note paid against the
    /// registration itself (the backend checks it as the chain will) to a pc
    /// of our own with its v2 ciphertext, so its spend is unlinkable. Only
    /// the registration's sheet offers it; every other sheet says where its
    /// fee comes from (GasWarning). A 202 is treated like a 200: the chain is
    /// the only authority on arrival.
    public func requestGas(in model: AppModel) async {
        guard !requestingGas, !awaitingGas, !model.address.isEmpty, let id = pending?.id, let reg = pending?.registration else { return }
        requestingGas = true
        gasError = nil
        do {
            defer { gasWork = nil }
            _ = try await GasGrant.request(.register(reg.msg, pcGas: reg.pcGas, ciphertextGas: reg.ciphertextGas)) { p in
                Task { @MainActor [weak self] in if self?.requestingGas == true { self?.gasWork = p } }
            }
        } catch {
            requestingGas = false
            gasError = Self.describeGasFailure(error)
            // Its identity used before (1130, the chain's own set): the next
            // registration proves with the next generation. Only the service's
            // structured kind moves the floor; the message alone only prompts
            // a sync for a record of it. As Android.
            let structured = (error as? GasGrant.Refused)?.kind == GasGrant.kindIdcUsed
            if structured || gasError == PrivacyWallet.identityUsedMessage, let w = model.privacy {
                let movedOn = structured ? await w.identityRefused(idc: reg.msg.idc) : await w.identityRefusedUnconfirmed(idc: reg.msg.idc)
                gasError = movedOn ? PrivacyWallet.identityUsedMessage
                    : structured ? PrivacyWallet.identitySkipsExhaustedMessage : PrivacyWallet.identityRefusalUnconfirmedMessage
            }
            return
        }
        requestingGas = false
        // Cancelled or replaced while the backend answered: nothing to wait for.
        guard gate.showing(id) else { return }
        await awaitGas(in: model)
    }

    private static func describeGasFailure(_ error: Error) -> String {
        if let refused = error as? GasGrant.Refused { return refused.message }
        if let url = error as? URLError {
            return url.code == .timedOut
                ? "The gas service took too long to answer. Try again."
                : "Couldn't reach the gas service. Check your connection and try again."
        }
        if let l = error as? LocalizedError, let d = l.errorDescription { return d }
        return "Couldn't get free gas right now. Try again shortly."
    }

    /// Waits for a gas grant to arrive, then lets the sheet notice: the
    /// backend answering is not the gas landing. A shielded grant is found by
    /// syncing the note streams; a transparent one by the account balance.
    ///
    /// Bound to the sheet it started from: once that request is confirmed,
    /// cancelled or replaced, the wait stops at its next step and touches
    /// nothing. Confirming as soon as the balance shows is the normal path
    /// (the sheet watches the balance, not this wait), and a wait left
    /// syncing every 3 s contends with the send for the wallet.
    public func awaitGas(in model: AppModel) async {
        guard let details = pending, let needed = UInt64(details.feeUerth), !model.address.isEmpty else { return }
        let id = details.id
        gasWaitFor = id
        awaitingGas = true
        defer { if gasWaitFor == id { endGasWait() } }

        for _ in 0 ..< Self.gasPollAttempts {
            try? await Task.sleep(nanoseconds: Self.gasPollIntervalNanos)
            guard gate.showing(id), gasWaitFor == id else { return }
            if details.shielded {
                await model.syncPrivacy()
                if model.shieldedErth >= needed { return }
            } else {
                let raw = await model.client.balance(model.address, denom: Constants.gasDenom)
                if let now = BigInt(raw), now >= BigInt(needed) {
                    await model.refresh()
                    return
                }
            }
        }
    }

    // The grant is a bank send, so it lands in a block. Roughly a minute of
    // patience against a ~6s block time, matching Android.
    private static let gasPollAttempts = 20
    private static let gasPollIntervalNanos: UInt64 = 3_000_000_000

    public func confirm(in model: AppModel) async {
        // Single flight: only the request on screen, once. A second tap, or a
        // sheet some stale path put back, cannot send it again.
        guard let details = pending, build != nil || runPrivate != nil, gate.confirm(details.id) else { return }
        let build = self.build
        let runPrivate = self.runPrivate
        // Taken now, so what `onSuccess` queues (a chained
        // request, like the caretaker move after a handle move) is not
        // cleared when this one finishes.
        let onSuccess = self.onSuccess
        self.build = nil; self.runPrivate = nil; self.onSuccess = nil
        lastAction = details.action
        progressText = nil
        // Flip `submitting = true` BEFORE clearing `pending` so `isPresenting`
        // never transiently drops to `false` between confirm and sending.
        submitting = true
        pending = nil
        endGasWait()
        defer { submitting = false; progressText = nil }

        // Whether the tx may have landed: then the form is cleared, after the
        // outcome is on screen.
        var settled = true
        // Whether it may have reached a block (landed, failed there and paid
        // its fee, or still unanswered): then the wallet waits for that block
        // and refreshes. Which block, when known, and the hash otherwise.
        var sent = true
        var landed: (hash: String?, height: UInt64?) = (nil, nil)
        let completion = onCompletion
        onCompletion = nil
        do {
            let hash: String
            if let runPrivate {
                guard let w = model.privacy else { throw WalletStore.Error.notFound }
                // The fee the sheet showed bounds what the private run may pay.
                let r = try await PrivacyWallet.$shownFee.withValue(UInt64(details.feeUerth)) { try await runPrivate(w) }
                hash = r.hash
                landed.height = r.height
                model.publishPrivacy()
            } else {
                hash = try await broadcast(details: details, build: build!, model: model)
            }
            landed.hash = hash
            if var opt = details.optimistic {
                opt.hash = hash
                if let h = landed.height, h > 0 { opt.height = h }
                model.applyOptimistic(opt)
            }
            outcome = .succeeded(action: details.action, hash: hash)
            completion?(.success(hash))
        } catch let e as PrivateTxEngine.FeeAboveQuote {
            // Nothing was proven or sent: show the sheet again at the chain's
            // fee, saying so. The same request, so the gate allows it.
            var again = details
            again.feeOverride = e.fee
            again.reask = TxGate.reaskNote(fee: e.fee, shown: e.shown)
            self.build = build; self.runPrivate = runPrivate; self.onSuccess = onSuccess; self.onCompletion = completion
            _ = gate.reask(details.id)
            pending = again
            return
        } catch let EarthClient.Error.notCommitted(hash) {
            // Still `onSuccess`, as on Android: it clears the form and
            // refreshes, and a filled-in send left on screen invites sending
            // it again while the first may yet land.
            if runPrivate != nil { model.publishPrivacy() }
            landed.hash = hash
            if var opt = details.optimistic {
                opt.hash = hash
                if let h = landed.height, h > 0 { opt.height = h }
                model.applyOptimistic(opt)
            }
            outcome = .unconfirmed(action: details.action, hash: hash)
            completion?(.success(hash))
        } catch let error where details.registration != nil && TxGate.duplicateRegistration(error) {
            // Refused at CheckTx as already registered. If this wallet's
            // registration is live, it is a duplicate of one that landed.
            await model.syncPrivacy()
            if model.identityStatus == .live {
                outcome = .alreadyDone(action: details.action, note: "This wallet is already registered. The chain refused a second copy of the registration, so nothing more was sent or paid.")
                completion?(.failure(PrivacyError("Already registered.")))
            } else {
                settled = false
                sent = false
                let reason = model.describe(error)
                outcome = .failed(action: details.action, reason: reason)
                completion?(.failure(PrivacyError(reason)))
            }
        } catch {
            settled = false
            // Failed in its block: its fee was paid all the same.
            if case EarthClient.Error.executionFailed = error {} else { sent = false }
            if runPrivate != nil { model.publishPrivacy() }
            let reason = model.describe(error)
            outcome = .failed(action: details.action, reason: reason)
            completion?(.failure(PrivacyError(reason)))
        }
        // The outcome shows now. The refresh after it waits for the tx's
        // block to reach the wallet, then does a full sync and the public
        // reads: long enough on a busy node to read as a send that never
        // finished if it ran under "Sending". Every tx refreshes here, so a
        // caller's `onSuccess` is for its own screen (clearing a form) only.
        gate.finish(details.id)
        submitting = false
        progressText = nil
        if settled { await onSuccess?() }
        if sent { await model.afterTx(hash: landed.hash, height: landed.height) }
    }

    private func broadcast(
        details: Details,
        build: @escaping (EarthKey) async throws -> [ProtoAny],
        model: AppModel
    ) async throws -> String {
        // Decrypted again at the moment of signing. (The unlocked session
        // does hold the phrases, in AppModel.wallets; this read keeps
        // signing on the sealed copy, not on that list.)
        guard let pin = model.pin else { throw WalletStore.Error.notFound }
        let store = model.store
        let wallets = try await Task.detached { try store.unlock(pin: pin) }.value
        // The wallet on screen or nothing: signing with another would send
        // from an account the sheet never named.
        guard let wallet = wallets.first(where: { $0.address == model.address }) else { throw WalletStore.Error.notFound }
        let key = try EarthKey(mnemonic: wallet.mnemonic)
        let messages = try await build(key)
        let signer = key.address
        return try await model.client.broadcast(
            messages,
            key: key,
            gasLimit: details.gasLimit,
            feeUerth: details.feeUerth,
            // The activity list is the txs this wallet sent (SentTxLog): the
            // public node lists none by address.
            accepted: { SentTxLog.standard.record($0, for: signer) }
        )
    }

    public func dismissOutcome() {
        outcome = nil
    }
}
