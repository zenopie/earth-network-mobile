import BigInt
import Foundation

/// One wallet's private side: its notes, stake notes and registration, kept
/// in sync with the chain through the indexer, and every private action the
/// chain offers, laid out as Orchard-style bundles (any number of notes, any
/// asset, padded to at least two actions), proven, signed and broadcast as an
/// unsigned tx whose fee comes out of the bundle's ERTH balance. Ports
/// `privacy/PrivacyWallet.kt` method for method.
///
/// Every public operation holds one lock for its whole run (the Kotlin side's
/// `@Synchronized`), so a sync never interleaves with a spend. Screens read
/// `snapshot`, which is replaced after each operation and never torn.
public final class PrivacyWallet: @unchecked Sendable {
    public static let secondsPerDay: Int64 = 86_400
    /// The chain's current_date_max_skew_seconds (48 h): a registration lands
    /// only while its proof's current_date is within it of the block time. A
    /// switch must also be proven on a later date than the live registration
    /// (error 1128), so the wallet always proves on today's UTC date.
    public static let registrationSkewSeconds: Int64 = 172_800
    /// The largest skew governance may set (x/personhood: a year) plus a
    /// day: past it the chain refuses any current_date anyway.
    public static let maxRegistrationSkewSeconds: Int64 = 366 * secondsPerDay

    /// How long after its current_date a sent registration is kept as
    /// possibly landing: the chain's current_date_max_skew_seconds as the
    /// node reports it, never below the default 48 h (a shorter window only
    /// means keeping longer than needed; a node that says nothing, or 0, gets
    /// the default) and never above `maxRegistrationSkewSeconds`. As Android.
    public static func keepSkew(_ param: Int64?) -> Int64 {
        min(max(param ?? 0, registrationSkewSeconds), maxRegistrationSkewSeconds)
    }
    /// MsgRegister's gas for the confirm sheet, and so the most it may pay
    /// without asking again: the passport proof (3M), the DSC chain (300k)
    /// and six note writes (`PrivateTxEngine.registerGas`, 4.2M), the fee
    /// bundle (100k) and its two actions (4.6M), the base (100k), ~50 KB of
    /// tx bytes (500k), and the 10% headroom the quote adds: ~10.5M. It was
    /// 7M, under the proofs alone, so every registration's quote came in
    /// above the sheet and the sheet came back over "Sending" (build 21).
    /// At 0.005 uerth/gas the fee (65,000) stays inside the 100,000 gas
    /// grant. As Android.
    public static let registerGasEstimate: UInt64 = 13_000_000
    /// A private tx's gas for the confirm sheet: what the sheet shows is the
    /// most the tx may then pay without asking again (a higher
    /// simulated fee shows the sheet again at it). Two actions, a stake or
    /// membership proof, the tx's bytes and the 10% headroom fit under it.
    public static let privateGasEstimate: UInt64 = 10_000_000
    /// A handle bind's: the chain prices it as nine note writes, 1.2M more
    /// than `privateGasEstimate`'s
    /// membership, with a three-action fee bundle (the state record). As Android.
    public static let bindHandleGasEstimate: UInt64 = 12_500_000
    /// Slack against the chain's clock for bounds the wallet must stay under.
    public static let clockMargin: Int64 = 600
    /// x/shielded's default max_actions_per_bundle, until the chain is read.
    public static let defaultMaxActions = 16

    public static let fee = "uerth"
    public static let derthPrefix = "derth/"
    public static let lpPrefix = "dexlp/"
    /// A pending registration whose tx failed in its block.
    public static let txFailed = "the registration tx failed"
    /// A register proof's public signals: [current_date, address, nullifier, dsc_key, idc].
    public static let registerSignals = 5
    /// The idc's index among them (the chain's params.idc_index).
    public static let idcSignal = 4
    /// What a wallet says when its identity was registered before (personhood 1130). As Android's IDENTITY_USED.
    public static let identityUsedMessage = "This identity has been registered before, and the chain accepts each identity once. "
        + "The wallet has moved on to your next identity, from the same recovery phrase: start the registration again."
    /// What a wallet says when a refusal named its identity used but nothing confirms it. As Android's IDENTITY_REFUSAL_UNCONFIRMED.
    public static let identityRefusalUnconfirmedMessage = "This identity was refused as already registered, but the refusal "
        + "did not carry the chain's code and this wallet has no record of registering it, so the wallet keeps it. "
        + "If you use your own node over plain http, check it or switch to Earth's node, then try again."
    /// The chain refused another identity, and the wallet has skipped as many unrecorded ones as a restore can find. As Android's IDENTITY_SKIPS_EXHAUSTED.
    public static let identitySkipsExhaustedMessage = "The chain refused this identity as already registered, and this wallet has "
        + "already skipped as many identities with no record as it can. Create a new wallet and register there."
    /// The chain's text for personhood 1130 (ErrIdcUsed).
    public static let identityUsedText = "identity commitment has been registered before"
    /// ErrIdcUsed's code and codespace: a code means nothing without its codespace.
    public static let identityUsedCode = 1130
    public static let identityUsedCodespace = "personhood"
    /// A move within the wallet names its target as this, followed by the generation moved to.
    public static let withinTarget = "generation:"

    /// Whether `error` is CheckTx refusing an identity as used: the chain's code and codespace (1130, personhood).
    public static func identityRefusal(_ error: Swift.Error) -> Bool {
        guard let r = error as? UnsignedTx.TxRejected else { return false }
        return r.code == identityUsedCode && r.codespace == identityUsedCodespace
    }

    /// Whether `error` says in its text alone that an identity is used: a hint for a sync, never a floor.
    public static func identityRefusalText(_ error: Swift.Error) -> Bool {
        "\(error) \(error.localizedDescription)".contains(identityUsedText)
    }

    /// The suggested move comes at least this long before the earliest lease
    /// end of what is to move: room for the reminder to be seen and for a
    /// move that needs a retry. As Android.
    public static let moveDeadlineMarginSeconds: Int64 = 3 * 86_400
    /// Before a switch, and before the registration's year ends: a handle or
    /// caretaker split whose lease ends within this long is worth renewing
    /// first (the live identity can), so a move after the switch or renewal
    /// has a full lease to land in rather than days. As Android.
    public static let renewFirstWindowSeconds: Int64 = 30 * 86_400

    /// `drawn`, no later than `moveDeadlineMarginSeconds` before `deadline` (0: none).
    public static func cappedMoveAt(_ drawn: Int64, deadline: Int64) -> Int64 {
        deadline <= 0 ? drawn : min(drawn, Handles.satSub(deadline, moveDeadlineMarginSeconds))
    }
    /// The suggested wait before a move after a switch: drawn uniformly between these (hours to days).
    public static let moveDelayMinSeconds: Int64 = 6 * 3600
    public static let moveDelayMaxSeconds: Int64 = 3 * 86_400

    public let keys: PrivacyKeys
    let store: PrivacyStore
    let indexer: PrivacyIndexer
    let chain: PrivateChain
    let reads: PrivacyChainReads
    public let chainID: String
    /// The chain's own trees, every synced root is checked against.
    let roots: ChainRoots
    let now: @Sendable () -> Int64
    /// Whether a tx result's code and codespace can be taken as the chain's,
    /// given the LCD that answered it: the node is reached over https. An own
    /// node over plain http answers for anyone on its network, so its codes
    /// move nothing persistent.
    let chainCodesTrusted: @Sendable (_ lcd: String) -> Bool
    let engine: PrivateTxEngine
    let mutex = AsyncMutex()

    public init(keys: PrivacyKeys, store: PrivacyStore, indexer: PrivacyIndexer, chain: PrivateChain, reads: PrivacyChainReads,
                prover: PrivacyProver, chainID: String, roots: ChainRoots,
                now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970) },
                chainCodesTrusted: @escaping @Sendable (_ lcd: String) -> Bool = { _ in true }) {
        self.keys = keys; self.store = store; self.indexer = indexer; self.chain = chain; self.reads = reads
        self.chainID = chainID; self.roots = roots; self.now = now; self.chainCodesTrusted = chainCodesTrusted
        engine = PrivateTxEngine(chainID: chainID, chain: chain, prover: prover)
        snapshotValue = Snapshot(store: store, keys: keys, maxActions: Self.defaultMaxActions)
    }

    public var address: ShieldedAddress { keys.address }
    public var fullViewingKey: FullViewingKey { keys.fullViewingKey }
    public var incomingViewingKey: IncomingViewingKey { keys.incomingViewingKey }
    public var outgoingViewingKey: OutgoingViewingKey { keys.outgoingViewingKey }

    /// Per-transaction `erthpay1...` payment disclosures recorded for a sent tx hash.
    public func paymentDisclosures(for txHash: String) -> [(record: PaymentProofRecord, disclosure: PaymentDisclosure)] {
        guard let sent = store.state.activity.sent.first(where: { $0.hash.caseInsensitiveCompare(txHash) == .orderedSame }) else {
            return []
        }
        return sent.paymentProofs.compactMap { rec in
            guard let d = try? rec.disclosure(txHash: sent.hash) else { return nil }
            return (rec, d)
        }
    }

    /// The identity generation this wallet acts as (PrivacyKeys): its
    /// registration, handle, split and votes are that identity's. A
    /// registration of a later one moves it up once it lands.
    public var generation: Int { snapshot.generation }

    /// The idc of the identity this wallet acts as.
    public var idc: Fr { keys.idc(generation) }

    // MARK: - snapshot

    /// What the screens show, as of the last operation.
    public struct Snapshot: Sendable {
        public let notes: [OwnedNote]
        public let stakeNotes: [OwnedStakeNote]
        public let identity: IdentityRecord?
        public let identityStatus: WalletSync.IdentityStatus
        public let claimedDays: Set<UInt64>
        public let caretakerSplit: [UInt64: UInt64]
        public let caretakerCastAt: Int64
        /// The split's expiry as the chain reported it (0: unknown or none).
        public let caretakerExpiresAt: Int64
        public let caretakerMovedOut: Bool
        /// This identity's handle ("" for none), and whether it moved one away.
        public let handle: String
        public let handleMovedOut: Bool
        /// The split is held but was restored without its options.
        public let caretakerSplitUnknown: Bool
        /// Moves in flight, either way, and the wallet a switch's moves went to.
        public let pendingMoves: [PendingMove]
        public let switchTarget: String
        /// Undelegations waiting for their payout (local only).
        public let pendingUnbonds: [PendingUnbond]
        public let syncedHeight: UInt64
        /// The stake tree's synced height.
        public let stakeSyncedHeight: UInt64
        /// The Groundworks split this wallet votes with (empty: none).
        public let groundworksSplit: [UInt64: UInt64]
        /// A committed registration whose leaf is not matched yet (nil: none), and why, if it failed.
        public let pendingRegistration: PendingRegistration?
        /// Until when a registration this wallet broadcast can still land (0: none ever).
        public let registrationKeepUntil: Int64
        /// Whether the last sync's roots matched the chain's; no private tx is built on unverified ones.
        public let rootsVerified: Bool
        public let rootsError: String?
        /// x/shielded max_actions_per_bundle: the most notes (and outputs) one bundle carries.
        public let maxActions: Int
        /// Why the last save that could not throw failed (nil: saved).
        public let saveError: String?
        /// The genesis the synced data is from.
        public let genesis: String?
        /// The identity generation the wallet acts as, and the one its next registration uses.
        public let generation: Int
        public let nextGeneration: Int
        /// A registration of one of this wallet's identities landed (`PrivacyWallet.registeredBefore`).
        public let registeredBefore: Bool
        /// Every generation's slot (what each identity holds), for the moves within the wallet.
        public let identities: [Int: IdentitySlot]
        /// The suggested move time after a switch (`moveSuggestedAt` in the state: 0 none, -1 nothing left).
        public let moveSuggestedAt: Int64
        /// The move's deadline (`moveDeadline` in the state; 0 none known).
        public let moveDeadline: Int64
        /// The private activity list, built from the store alone (`PrivateActivity.rows`).
        public let activity: [PrivateActivityRow]
        /// The stake vintages as last read (`PrivacyWallet.localVintages`; nil: none known).
        public let vintages: VintageCtx?

        init(store: PrivacyStore, keys: PrivacyKeys, maxActions: Int, saveError: String? = nil, now: Int64 = Int64(Date().timeIntervalSince1970)) {
            let s = store.state
            notes = s.notes; stakeNotes = s.stakeNotes; identity = s.identity; claimedDays = s.claimedDays
            caretakerSplit = s.caretakerSplit; caretakerCastAt = s.caretakerCastAt
            caretakerExpiresAt = s.caretakerExpiresAt; caretakerMovedOut = s.caretakerMovedOut
            handle = s.handle; handleMovedOut = s.handleMovedOut
            caretakerSplitUnknown = s.caretakerSplitUnknown; pendingMoves = s.pendingMoves; switchTarget = s.switchTarget
            pendingUnbonds = s.pendingUnbonds; syncedHeight = s.notesHeight
            stakeSyncedHeight = s.stakeHeight; groundworksSplit = s.groundworksSplit
            pendingRegistration = s.pendingRegistration; registrationKeepUntil = s.registrationKeepUntil; rootsVerified = s.rootsVerified; rootsError = s.rootsError
            identityStatus = WalletSync.identityStatus(store: store, keys: keys)
            self.maxActions = maxActions
            self.saveError = saveError
            genesis = s.genesis
            generation = s.generation
            nextGeneration = s.nextGeneration()
            registeredBefore = s.usedThrough() >= 0
            identities = s.identities
            moveSuggestedAt = s.moveSuggestedAt
            moveDeadline = s.moveDeadline
            activity = PrivateActivity.rows(s)
            vintages = PrivacyWallet.localCtx(base: s.vintageBase, current: s.vintageCurrent, now: now)
        }

        /// Spendable pool balance per denom (pending spends excluded),
        /// saturating at 2^63-1, as Android.
        public var poolBalances: [String: UInt64] {
            var out: [String: UInt64] = [:]
            for n in notes where n.unspent && n.pendingAt == nil {
                out[n.note.denom] = Self.satAdd63(out[n.note.denom] ?? 0, n.note.value)
            }
            return out
        }

        static func satAdd63(_ a: UInt64, _ b: UInt64) -> UInt64 { min(PrivateMsgs.saturatingAdd(a, b), UInt64(Int64.max)) }

        /// Stake (derth/<valoper>) per denom: owner-locked, never sendable.
        public var stakeBalances: [String: UInt64] {
            var out: [String: UInt64] = [:]
            for n in stakeNotes where n.spendable { out[n.denom] = Self.satAdd63(out[n.denom] ?? 0, n.amount) }
            return out
        }

        /// Everything held privately: the pool's denoms and the stake denoms.
        public var balances: [String: UInt64] { poolBalances.merging(stakeBalances, uniquingKeysWith: Self.satAdd63) }

        /// Spendable note counts per denom with more than one note.
        public var mergeable: [String: Int] {
            var counts: [String: Int] = [:]
            for n in notes where n.unspent && n.pendingAt == nil && n.note.value > 0 { counts[n.note.denom, default: 0] += 1 }
            return counts.filter { $0.value >= 2 }
        }

        /// derth denoms (one vintage each) held in more than one stake note that can merge now (at most one labelled; a live vintage), with their note counts.
        public var stakeMergeable: [String: Int] {
            var counts: [String: Int] = [:]
            var unlabelled: Set<String> = []
            for n in stakeNotes where n.spendable && Vintage.parse(n.denom) != nil && PrivacyWallet.isLive(n.denom, vintages) {
                counts[n.denom, default: 0] += 1
                if n.label == nil { unlabelled.insert(n.denom) }
            }
            return counts.filter { $0.value >= 2 && unlabelled.contains($0.key) }
        }

        /// Private LP shares per pool id (dexlp/<id> notes).
        public var lpShares: [UInt64: UInt64] {
            var out: [UInt64: UInt64] = [:]
            for (d, v) in poolBalances where d.hasPrefix(PrivacyWallet.lpPrefix) {
                if let id = UInt64(d.dropFirst(PrivacyWallet.lpPrefix.count)) { out[id] = v }
            }
            return out
        }

        /// The most of ERTH one unshield can release (every note one bundle carries).
        public var unshieldableErth: UInt64 { ShieldMove.maxUnshield(notes, maxNotes: maxActions) }
    }

    let snapLock = NSLock()
    var snapshotValue: Snapshot
    var maxActionsValue = PrivacyWallet.defaultMaxActions
    var saveErrorValue: String?

    public var snapshot: Snapshot {
        snapLock.lock(); defer { snapLock.unlock() }
        return snapshotValue
    }

    func publish() {
        snapLock.lock()
        let m = maxActionsValue
        let e = saveErrorValue
        snapLock.unlock()
        let s = Snapshot(store: store, keys: keys, maxActions: m, saveError: e, now: now())
        snapLock.lock(); snapshotValue = s; snapLock.unlock()
    }

    /// Runs `body` under the wallet's lock, then republishes the snapshot.
    func locked<T>(_ body: () async throws -> T) async rethrows -> T {
        try await mutex.withLock {
            defer { publish() }
            drainExpected()
            return try await body()
        }
    }

    /// Notes the chain will mint to this wallet later, by what they are,
    /// queued by callers outside the lock (a shield's note is made by a
    /// confirm sheet's builder) and written to the store under it.
    var expectQueue: [(Fr, PrivateActivityKind)] = []

    /// Queues `notes` as expected (`ActivityLog.expect`): written at the
    /// wallet's next locked operation, before any sync can find them.
    public func expect(_ kind: PrivateActivityKind, _ notes: NoteOut...) {
        let rhos = notes.compactMap { $0.note?.rho }
        guard !rhos.isEmpty else { return }
        snapLock.lock(); expectQueue += rhos.map { ($0, kind) }; snapLock.unlock()
    }

    func drainExpected() {
        snapLock.lock(); let q = expectQueue; expectQueue = []; snapLock.unlock()
        guard !q.isEmpty else { return }
        store.mutate { s in for (rho, k) in q { s.activity.expect(rho, k) } }
        persistNoThrow()
    }

    /// Private activity rows, newest first (local: `PrivateActivity.rows`).
    public func activity() -> [PrivateActivityRow] { snapshot.activity }

    /// `locked` for a body that cannot fail.
    func lockedNoThrow(_ body: () -> Void) async { await locked { body() } }

    public var notes: [OwnedNote] { snapshot.notes }
    public var stakeNotes: [OwnedStakeNote] { snapshot.stakeNotes }
    public func balances() -> [String: UInt64] { snapshot.balances }
    public func poolBalances() -> [String: UInt64] { snapshot.poolBalances }
    public func stakeBalances() -> [String: UInt64] { snapshot.stakeBalances }
    public func mergeable() -> [String: Int] { snapshot.mergeable }
    public func identityStatus() -> WalletSync.IdentityStatus { snapshot.identityStatus }
    /// A committed registration whose leaf is not matched yet (nil: none), and why, if it failed.
    public var pendingRegistration: PendingRegistration? { snapshot.pendingRegistration }

    /// x/shielded max_actions_per_bundle, read from the chain (the last value on a read failure).
    public func maxActions() async -> Int {
        if let m = try? await chain.maxActionsPerBundle() {
            setMaxActions(m)
            return m
        }
        return cachedMaxActions()
    }

    func setMaxActions(_ m: Int) { snapLock.lock(); maxActionsValue = m; snapLock.unlock() }

    func cachedMaxActions() -> Int { snapLock.lock(); defer { snapLock.unlock() }; return maxActionsValue }

    // MARK: - sync

    @discardableResult
    public func sync() async throws -> WalletSync.Result {
        _ = await maxActions()
        // The validator list (Query/Validators, whole) is read again with
        // every sync, as with every quote: what pickers and stake values
        // show, and the derth denoms sync names stake notes by. A failed read
        // keeps the last one.
        _ = try? await reads.validators()
        return try await locked {
            await fillPendingRegistration()
            _ = await resolvePendingMovesLocked()
            let r = try await syncLocked()
            await resolveUnbondsLocked()
            return r
        }
    }

    func syncLocked() async throws -> WalletSync.Result {
        try await WalletSync(indexer: indexer, store: store, keys: keys, chainID: chainID, chain: roots, now: now).sync()
    }

    /// A registration recorded at acceptance whose block the wallet has
    /// not seen (the wait timed out, the app was killed) is looked up by its
    /// hash: committed, it gets its leaf index and activated_at; failed in
    /// its block, the failure is kept for the UI (a new registration
    /// replaces it).
    func fillPendingRegistration() async {
        guard var p = store.state.pendingRegistration, p.leafIndex == nil, p.failure?.hasPrefix(Self.txFailed) != true,
              let r = try? await chain.tx(p.txHash) else { return }
        if r.code != 0 {
            store.mutate { $0.activity.fail(r.hash, reason: "\(PrivateActivity.failedInBlock) (code \(r.code))", height: r.height > 0 ? r.height : nil) }
            p.failure = "\(Self.txFailed) (code \(r.code)): \(r.log.prefix(200))"
        } else {
            guard let index = r.attr("register", "leaf_index").flatMap(UInt64.init) else { return }
            p.leafIndex = index; p.activatedAt = UInt64(max(0, r.time)); p.failure = nil
        }
        let updated = p
        store.mutate { $0.pendingRegistration = updated }
        persistNoThrow()
    }

    /// A note the chain will mint to us: fresh secrets, their v2 ciphertext to our own address.
    func mint(_ denom: String) throws -> NoteOut { try NoteOut.mintToSelf(keys, denom: denom) }

    func today() -> UInt64 { UInt64(max(0, now()) / Self.secondsPerDay) }

    /// The chain's time, the LCD tip's block time, for what the
    /// chain checks against its own clock (predecessor bounds, the removal
    /// day); the device clock only when the node cannot say.
    func chainNow() async -> Int64 {
        if let t = await roots.latestBlock()?.time, t > 0, t <= UInt64(Int64.max) { return Int64(t) }
        return now()
    }

    // MARK: - running

    /// Proves and broadcasts. Only on trees the chain itself vouched for at
    /// the last sync: a proof over an indexer's forged tree is refused by
    /// the chain anyway, and its notes may not exist.
    func run(_ act: Act, memo: String = "", accepted: (String, UInt64) -> Void = { _, _ in }, rejected: (String) -> Void = { _ in },
                     _ assemble: (UInt64) throws -> Assembled) async throws -> TxResult {
        try requireVerified()
        try await requireFreshAnchor()
        // The spent notes are marked before the tx is sent,
        // under its hash: a wait that times out (the tx may still land), a
        // lost answer or a killed app never leaves them spendable. They stay
        // pending until the chain is past the tx's timeout_height and says the
        // tx is not in a block (WalletSync.releaseStalePending).
        var sent: String?
        let result: TxResult
        do {
            (result, _) = try await tipChecked { [self] in
                try await engine.run(assemble, memo: memo, shownFee: Self.shownFee, verifiedHeight: store.state.verifiedHeight, accepted: { [self] hash, a, timeout in
                    markPending(a.spends, a.stakeSpends, timeoutHeight: timeout, hash: hash)
                    recordSent(act, hash: hash, a)
                    sent = hash
                    accepted(hash, timeout)
                }, rejected: { [self] hash, a in
                    unmarkPending(a.spends, a.stakeSpends, hash: hash)
                    store.mutate { $0.activity.drop(hash) }
                    persistNoThrow()
                    sent = nil
                    rejected(hash)
                })
            }
        } catch {
            // The broadcast's own wait saw it fail in its block: the activity row says why.
            if let h = sent, let why = Self.failedInBlock(error) {
                store.mutate { $0.activity.fail(h, reason: why) }
                persistNoThrow()
            }
            throw error
        }
        store.mutate { $0.activity.confirm(result.hash, height: result.height, time: result.time > 0 ? result.time : nil) }
        persistNoThrow()
        return result
    }

    /// What a private tx is, for the activity list (`PrivateActivity`): its
    /// kind, who it is with where the wallet knows (a handle, its own new
    /// identity), and the notes the chain mints to this wallet in the same tx
    /// (shown as what came in). Its coins and fee are read from the tx
    /// itself. As Android's Act.
    struct Act {
        let kind: PrivateActivityKind
        var counterparty = ""
        var receives: [NoteOut] = []
    }

    /// The broadcast's wait saw the tx fail in its block (the node's
    /// executionFailed; FakeChain's "tx failed"): the reason, else nil.
    static func failedInBlock(_ e: Swift.Error) -> String? {
        if case let EarthClient.Error.executionFailed(code, log) = e { return "tx failed (code \(code)): \(log.prefix(160))" }
        let text = String(describing: e)
        return text.hasPrefix("tx failed") ? String(text.prefix(200)) : nil
    }

    /// Records a tx the node took in the sealed store's activity: never looked up by hash for it.
    func recordSent(_ act: Act, hash: String, _ a: Assembled) {
        let own = keys.ownerPK
        let outs = a.bundles.flatMap { $0.actions.map(\.out) }
        let back = outs.filter { o in o.note.map { $0.pc(ownerPK: own) == o.pc } ?? false }
        var stakeBack: [ActivityCoin] = []
        if let p = a.stake { stakeBack.append(PrivateActivity.coin(p.denom, p.out.amount)) }
        if let c = a.stake?.credit { stakeBack.append(PrivateActivity.coin(c.denom, c.out.amount)) }
        let (o, i) = PrivateActivity.coins(poolSpent: PrivateActivity.ofNotes(a.spends), poolBack: back.map { PrivateActivity.coin($0.denom, $0.value) },
                                           stakeSpent: PrivateActivity.ofStake(a.stakeSpends), stakeBack: stakeBack, fee: a.fee)
        let change = back.compactMap { $0.note?.rho.hex } + [a.stake?.out.rho.hex, a.stake?.credit?.out.rho.hex].compactMap { $0 }
        var proofs: [PaymentProofRecord] = []
        if let firstBundle = a.bundles.first {
            for (idx, actAction) in firstBundle.actions.enumerated() where idx <= Int(UInt16.max) {
                let o = actAction.out
                guard let recipient = o.recipient, let esk = o.esk, o.value > 0, recipient.ownerPK != own else { continue }
                let memoStr = o.note.flatMap { String(data: $0.memo, encoding: .utf8) } ?? ""
                proofs.append(PaymentProofRecord(
                    actionIndex: UInt16(idx),
                    recipient: recipient.encode(),
                    eskHex: esk.map { String(format: "%02x", $0) }.joined(),
                    denom: o.denom,
                    value: o.value,
                    memo: memoStr
                ))
            }
        }
        let tx = SentPrivateTx(hash: hash, kind: act.kind, generation: store.state.generation, counterparty: act.counterparty, fee: a.fee,
                               submittedAt: now(), outs: o, ins: i, change: change, receives: act.receives.compactMap { $0.note?.rho.hex },
                               spent: (a.spends.map(\.nf) + a.stakeSpends.map(\.nf)).map(\.hex), paymentProofs: proofs)
        store.mutate { $0.activity.record(tx) }
        persistNoThrow()
    }

    /// A tx an existing check already looked up (a move, an undelegation, a vote): its activity row takes the outcome.
    func outcome(_ r: TxResult) {
        store.mutate { s in
            if r.code == 0 { s.activity.confirm(r.hash, height: r.height, time: r.time > 0 ? r.time : nil) }
            else { s.activity.fail(r.hash, reason: "\(PrivateActivity.failedInBlock) (code \(r.code))", height: r.height > 0 ? r.height : nil) }
        }
    }

    /// A tip far past the last verified sync height is either a
    /// stale sync (sync, and try once more) or a node lying about the tip
    /// (refused again: nothing was laid out, proven or sent). Under the lock.
    func tipChecked<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch is PrivateTxEngine.TipOutOfRange {
            _ = try await syncLocked()
            try requireVerified()
            do {
                return try await body()
            } catch let e as PrivateTxEngine.TipOutOfRange {
                throw PrivacyError("the node says the chain is at height \(e.tip), far past the \(e.verified) this wallet verified; try another node or sync again")
            }
        }
    }

    /// The fee the confirm sheet showed, for the private run in this task
    /// (TxController binds it around the run): a fee above it throws
    /// `PrivateTxEngine.FeeAboveQuote` and the sheet asks again.
    /// Every tx the app sends comes from a confirm sheet, so it is always
    /// bound there; unbound (tests) only the cap applies.
    @TaskLocal public static var shownFee: UInt64?

    /// Whether the local note tree's root, every bundle's anchor, stays an
    /// anchor long enough: CheckTx refuses one lapsing within
    /// 120 s of the last block, and a proposer leaves out a tx whose anchor
    /// lapsed by its block. `anchorMargin` covers proving and the tx's
    /// timeout_height on top. Nil: the node could not say (the chain's own
    /// check stands).
    func anchorFresh() async -> Bool? {
        if store.noteTree.size == 0 { return true }
        guard let rec = try? await roots.noteRoot(store.noteTree.root()) else { return nil }
        if !rec.valid { return false }
        guard let exp = rec.expiresAt else { return nil }
        if exp == 0 { return true }
        let t = await chainNow()
        return exp >= Handles.satAdd(t, Self.anchorMargin)
    }

    /// A root lapsing soon is replaced by a newer one before anything is laid
    /// out: sync (newer notes, a newer root), and refuse if it is still too
    /// old (an indexer behind the chain). Runs under the wallet's lock.
    func requireFreshAnchor() async throws {
        if await anchorFresh() != false { return }
        _ = try await syncLocked()
        try requireVerified()
        if await anchorFresh() == false { throw AnchorTooOld() }
    }

    /// How long an anchor must stay valid past the chain's last block for a
    /// tx built on it: the chain's CheckTx margin (120 s), the tx's
    /// timeout_height (50 blocks) and proving on a phone, with room.
    public static let anchorMargin: Int64 = 1_800

    /// The local note tree's root lapses too soon to anchor a tx, and a sync found none newer. Nothing was sent.
    public struct AnchorTooOld: Swift.Error, LocalizedError {
        public var errorDescription: String? {
            "This wallet's notes are anchored to a note tree the chain stops accepting within \(PrivacyWallet.anchorMargin / 60) minutes; sync again and retry."
        }
    }

    /// Only on roots verified by the last sync, in that sync's own
    /// generation (a sync that failed part way leaves them unverified).
    func requireVerified() throws {
        let s = store.state
        guard s.rootsVerified, s.verifiedGeneration == s.syncGeneration else {
            throw PrivacyError(s.rootsError ?? "the wallet has not checked its notes against the chain yet; sync again")
        }
    }


    func markPending(_ spent: [OwnedNote], _ stake: [OwnedStakeNote], timeoutHeight: UInt64, hash: String) {
        let positions = Set(spent.map(\.position))
        let stakePositions = Set(stake.map(\.position))
        let t = now()
        store.mutate { s in
            for i in s.notes.indices where positions.contains(s.notes[i].position) {
                s.notes[i].pendingAt = t; s.notes[i].pendingUntil = timeoutHeight; s.notes[i].pendingTx = hash
            }
            for i in s.stakeNotes.indices where stakePositions.contains(s.stakeNotes[i].position) {
                s.stakeNotes[i].pendingAt = t; s.stakeNotes[i].pendingUntil = timeoutHeight; s.stakeNotes[i].pendingTx = hash
            }
        }
        persistNoThrow()
    }

    /// A broadcast refused outright (in no mempool): the notes it marked are spendable again.
    func unmarkPending(_ spent: [OwnedNote], _ stake: [OwnedStakeNote], hash: String) {
        let positions = Set(spent.map(\.position))
        let stakePositions = Set(stake.map(\.position))
        store.mutate { s in
            for i in s.notes.indices where positions.contains(s.notes[i].position) && s.notes[i].pendingTx == hash {
                s.notes[i].pendingAt = nil; s.notes[i].pendingUntil = nil; s.notes[i].pendingTx = nil
            }
            for i in s.stakeNotes.indices where stakePositions.contains(s.stakeNotes[i].position) && s.stakeNotes[i].pendingTx == hash {
                s.stakeNotes[i].pendingAt = nil; s.stakeNotes[i].pendingUntil = nil; s.stakeNotes[i].pendingTx = nil
            }
        }
        persistNoThrow()
    }

    /// A bundle releasing `release` (per denom, the fee included in uerth)
    /// and paying `outputs`, from whichever notes cover it; `forced` are
    /// spent whatever (a merge), their surplus coming back as change.
    func bundle(_ outputs: [NoteOut] = [], release: [String: UInt64], forced: [OwnedNote] = [], maxActions: Int) throws -> BundlePlan {
        try BundleBuilder.plan(keys: keys, tree: store.noteTree, notes: store.state.notes, outputs: outputs, release: release,
                               maxActions: maxActions, forced: forced)
    }

    /// A bundle whose only balance is `fee` uerth: a private action's fee.
    func feeBundle(_ fee: UInt64, maxActions: Int) throws -> BundlePlan {
        try bundle(release: [Self.fee: fee], maxActions: maxActions)
    }

    static func plus(_ a: [String: UInt64], _ d: String, _ v: UInt64) throws -> [String: UInt64] {
        var out = a
        let (s, o) = (a[d] ?? 0).addingReportingOverflow(v)
        try require(!o, "amount overflows")
        out[d] = s
        return out
    }

    // MARK: - membership

    /// The chain is ahead of the local trees for what is asked: sync, then try again.
    public struct SyncFirst: Swift.Error, LocalizedError {
        public var errorDescription: String? { "The proposal's stake snapshot is ahead of this wallet; sync first." }
    }

    /// The identity is too recent for this action (or replaced another too recently); it opens `waitSeconds` from now.
    /// `notHeld`: a renewal or refresh sent with no bound, by an identity whose own bound has not
    /// passed, which the chain refused (in its ante, before any fee): this identity holds nothing there.
    /// `lapsed`: held but not live, so bounded like a claim, which this identity cannot make yet;
    /// refused before anything was sent (a handle in its renewal period, a caretaker split past its expiry).
    public struct NotYet: Swift.Error, LocalizedError {
        public enum Lapsed: Sendable, Equatable { case handle(String), caretaker }
        public let waitSeconds: Int64
        public var notHeld: Bool = false
        public var lapsed: Lapsed?
        public init(waitSeconds: Int64, notHeld: Bool = false, lapsed: Lapsed? = nil) {
            self.waitSeconds = waitSeconds; self.notHeld = notHeld; self.lapsed = lapsed
        }
        public var errorDescription: String? {
            let days = waitSeconds / PrivacyWallet.secondsPerDay + 1
            switch lapsed {
            case let .handle(h)?:
                return "@\(h) is past its expiry (in its renewal period): renewing or changing it now counts as a new claim, and this identity "
                    + "replaced another too recently to make one; that opens in \(days) days. Until its renewal period ends nobody else can take it."
            case .caretaker?:
                return "Your caretaker vote has lapsed: casting again counts as a new vote, and this identity replaced another too recently to make one; "
                    + "that opens in \(days) days."
            case nil: break
            }
            if notHeld {
                return "The chain says this identity holds nothing live here (nothing was charged): a lapsed one renews only as a new claim, "
                    + "and this identity replaced another too recently to make one; that opens in \(days) days."
            }
            return waitSeconds > 2 * PrivacyWallet.secondsPerDay
                ? "This identity replaced another too recently for this action; it opens in \(waitSeconds / PrivacyWallet.secondsPerDay + 1) days."
                : "This registration is too recent for this action; try again in \(waitSeconds / 3600 + 1)h."
        }
    }

    func identity() throws -> IdentityRecord {
        guard let id = store.state.identity else { throw PrivacyError("This wallet has no registration.") }
        guard WalletSync.identityStatus(store: store, keys: keys) == .live else {
            throw PrivacyError("This wallet's registration is no longer live; register again.")
        }
        return id
    }

    /// A membership proof's witness for `scope` under the chain's statement:
    /// activated_at <= `maxActivation`, predecessor_at <= `maxPredecessor`
    /// (PrivacyHash.noBound: none).
    func membership(scope: Fr, excludedDsc: Fr, excludedCountry: Fr, maxActivation: UInt64, maxPredecessor: UInt64) throws -> MembershipWitnessSpec {
        let id = try identity()
        if id.activatedAt > maxActivation { throw NotYet(waitSeconds: Int64(clamping: id.activatedAt - maxActivation)) }
        if id.predecessorAt > maxPredecessor { throw NotYet(waitSeconds: Int64(clamping: id.predecessorAt - maxPredecessor)) }
        let tree = store.identityTree
        let path = tree.path(id.leafIndex)
        let root = tree.root()
        let idSecret = keys.idSecret(store.state.generation)
        return MembershipWitnessSpec { signal in
            try MembershipWitness(idSecret: idSecret, dscKey: id.dscKey, country: id.country, activatedAt: id.activatedAt,
                                  predecessorAt: id.predecessorAt,
                                  leafIndex: id.leafIndex, siblings: path, root: root, scope: scope, signal: signal,
                                  excludedDsc: excludedDsc, excludedCountry: excludedCountry, maxActivation: maxActivation,
                                  maxPredecessor: maxPredecessor)
        }
    }


    /// A day the chain named as claimed when this wallet's run reached it
    /// (ErrDayClaimed at simulate), kept in memory only: the button and
    /// reminder stop offering a claim the chain refuses, and a node's word is
    /// never written to the store.
    let chainClaimedDay = ChainClaimedDay()
    final class ChainClaimedDay: @unchecked Sendable {
        private let l = NSLock()
        private var d: UInt64?
        var value: UInt64? {
            get { l.lock(); defer { l.unlock() }; return d }
            set { l.lock(); d = newValue; l.unlock() }
        }
    }

    /// Debt trees by root, the last two (used under the wallet's lock only).
    var debtTrees: [(root: Fr, tree: DebtTree)] = []
    /// Debt rows asked of the indexer a page (a size it serves), and of the LCD (its maximum).

    // The stake nullifier tree's values in insertion order (leaf 1 on), as far
    // as fetched (a prefix of the chain's), and the last two trees by nf_root.
    // Used under the wallet's lock only.
    var nfValues: [Fr] = []
    var nfTrees: [(root: Fr, tree: IndexedTree)] = []
    /// Stake nullifier leaves asked of the indexer a page (the backend's paging rule), and of the LCD (its maximum).

    let snapshotLock = NSLock()
    var snapshots: [UInt64: PrivacyReads.Snapshot] = [:]
    /// The genesis the per-wallet caches (snapshots, the stake nullifier
    /// tree) were built under: dropped when the store's changes.
    var cacheGenesis: String?


    /// Set when the genesis changed: the nullifier values and trees (held under the wallet's lock) are dropped at their next use.
    var nfCacheStale = false



    /// Syncs until the wallet has seen `r`'s block (its notes in the trees), at most a minute.
    func syncThrough(_ r: TxResult) async throws {
        for _ in 0 ..< 30 {
            try await sync()
            if snapshot.syncedHeight >= r.height && snapshot.stakeSyncedHeight >= r.height { return }
            try await Task.sleep(nanoseconds: 2_000_000_000)
        }
        throw PrivacyError("the wallet has not caught up with block \(r.height) yet; try again")
    }

    /// Syncs until both streams have seen block `height`: true once they
    /// have, false when `timeout` runs out first (or the task is cancelled).
    /// A tx's block is committed before the indexer serves it, so a sync
    /// straight after one shows its spends without its outputs. Unlike
    /// `syncThrough` it never throws: a failed sync is tried again.
    @discardableResult
    public func catchUp(height: UInt64, timeout: Duration = .seconds(60)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !Task.isCancelled {
            _ = try? await sync()
            if snapshot.syncedHeight >= height && snapshot.stakeSyncedHeight >= height { return true }
            guard ContinuousClock.now + .seconds(2) < deadline else { break }
            try? await Task.sleep(for: .seconds(2))
        }
        return false
    }


    // MARK: - saving

    /// Saves where nothing can be thrown (a broadcast's acceptance callback):
    /// a failure is kept and shown (`Snapshot.saveError`), never dropped
    /// The next save that succeeds clears it.
    func persistNoThrow() {
        do {
            try store.save()
            setSaveError(nil)
        } catch {
            setSaveError(error.localizedDescription)
        }
    }

    func setSaveError(_ e: String?) { snapLock.lock(); saveErrorValue = e; snapLock.unlock() }
}

public extension PrivacyWallet.MoveRecorder {
    /// No refusal by default: the chain still refuses an owner that cannot take the move (at no fee).
    func refusal(_ move: PendingMove) -> String? { nil }
}
