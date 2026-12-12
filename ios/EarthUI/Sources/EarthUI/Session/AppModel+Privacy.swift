import BigInt
import EarthCore
import Observation
import SwiftUI

extension AppModel {
    // MARK: - privacy

    /// Builds the selected wallet's private side from its mnemonic. Nothing
    /// here sends anything: every tx the app makes is one the user confirmed
    /// on a sheet. Undelegations pay out by themselves (the chain mints the
    /// payout); the ANML claim, the caretaker vote and the handle are
    /// reminders (`reminders`).

    func openPrivacy() {
        guard privacy == nil, wallets.indices.contains(selected) || !wallets.isEmpty else { return }
        let entry = wallets.indices.contains(selected) ? wallets[selected] : wallets[0]
        do {
            let w = try PrivacySession.open(mnemonic: entry.mnemonic, client: client)
            privacy = w
            shieldedAddress = w.address.encode()
            publishPrivacy()
        } catch {
            privacySyncError = describe(error)
        }
    }

    func closePrivacy() {
        privacy = nil
        loaded.subtract(Self.privacyParts)
        pendingUnbonds = []
        shielded = [:]
        shieldedAddress = ""
        identityStatus = .none
        claimOpensAt = nil
        claimOutlook = nil
        syncedHeight = 0
        mergeable = [:]
        unshieldableErth = 0
        groundworksVotes = []
        stakeHoldings = []
        retiredStake = []
        labelWindowSeconds = 0
        derthRates = [:]
        handle = ""; handleEntry = nil; handleMovedOut = false; handleDirectoryError = nil
        caretakerExpiresAt = 0; caretakerMovedOut = false; predecessorAt = 0; reminders = []
        addressedHandles = []; caretakerSplitUnknown = false; outgoingMoves = []; incomingMoves = []
        caretakerSplit = [:]; registeredBefore = false
        PrivacyProving.registrationMayFollow = true
    }

    /// What a claim now takes, asked of the wallet (and the chain's
    /// LeaseBounds, only while a claim is open). Unknown (nil) when the read
    /// fails: a stale count is never shown.
    @discardableResult
    func refreshClaimOutlook(bounds: PrivacyReads.LeaseBounds? = nil) async -> PrivacyWallet.ClaimOutlook? {
        guard let w = privacy else { return nil }
        let o = try? await w.claimOutlook(bounds: bounds)
        if w === privacy { claimOutlook = o ?? nil }
        return o ?? nil
    }

    /// Copies the wallet's snapshot into what the screens read.
    func publishPrivacy() {
        guard let w = privacy else { return }
        let snap = w.snapshot
        // A store that has synced before holds a real answer (it is saved);
        // a fresh one's empty balances are not one until its first sync.
        if snap.syncedHeight > 0 { loaded.insert(.privacy) }
        shielded = snap.balances
        pendingUnbonds = snap.pendingUnbonds
        identityStatus = snap.identityStatus
        claimOpensAt = w.claimOpensAt()
        // A store reset onto a new chain starts lower: drop the old chain's height with it.
        if snap.syncedHeight < syncedHeight { chainHeight = snap.syncedHeight }
        syncedHeight = snap.syncedHeight
        // A sync that lands after the tip was read has seen a later block.
        chainHeight = max(chainHeight, snap.syncedHeight)
        // Atomically drop optimistic shielded deltas once the synced store
        // includes their block height so balances hand off cleanly with zero
        // double-counting.
        reconcileOptimisticShielded(upTo: snap.syncedHeight)
        mergeable = snap.mergeable.merging(snap.stakeMergeable) { a, _ in a }
        unshieldableErth = snap.unshieldableErth
        handle = snap.handle; handleMovedOut = snap.handleMovedOut
        caretakerMovedOut = snap.caretakerMovedOut; caretakerSplitUnknown = snap.caretakerSplitUnknown
        caretakerSplit = snap.caretakerSplit; registeredBefore = snap.registeredBefore
        outgoingMoves = snap.pendingMoves.filter { !$0.incoming }; incomingMoves = snap.pendingMoves.filter(\.incoming)
        predecessorAt = snap.identity?.predecessorAt ?? 0
        // A registered wallet still may register in this launch if it can
        // switch to another wallet, which may not be.
        PrivacyProving.registrationMayFollow = snap.identityStatus != .live || wallets.count > 1
        applyDemoIdentity()
        mergeActivity()
    }

    /// A full sync of the indexer's streams (nothing asked about this
    /// wallet), then the public reads the private screens show.
    func syncPrivacy() async {
        guard let w = privacy else { return }
        // A sync error, else roots the chain has not vouched for (no private
        // tx is built on them), else a registration whose leaf did not match:
        // each is shown, none is hidden.
        // Its own task, so a refresh overtaken mid-sync does not cancel the
        // sync under it: the store is the wallet's, whoever asked.
        let failure: Error?
        do { _ = try await Task { try await w.sync() }.value; failure = nil } catch { failure = error }
        // Switched or locked meanwhile: the wallet on screen is another.
        guard w === privacy else { return }
        if let failure {
            privacySyncError = describe(failure)
        } else {
            loaded.insert(.privacy)
            let snap = w.snapshot
            privacySyncError = (snap.rootsVerified ? nil : snap.rootsError) ?? snap.saveError ?? snap.pendingRegistration?.failure
        }
        publishPrivacy()
        EarthNotifications.scheduleAnml(claimOpensAt: claimOpensAt)
        let queries = PrivacyQueries(rest: client.rest)
        await refreshGroundworks()
        await refreshStakeHoldings()
        guard w === privacy else { return }
        // The list the sync just read.
        applyValidatorList(PrivacyQueries.cachedValidators)
        let params = try? await queries.personhoodParams()
        // The claim wait uses the lease the chain's bound uses (LeaseBounds: the longest ever in force), never Params.
        let bounds = try? await queries.leaseBounds()
        guard w === privacy else { return }
        if let p = params { leaseSeconds = p.caretakerVoteSeconds; registrationValiditySeconds = p.registrationValiditySeconds }
        if let b = bounds, (1 ... Handles.maxAheadSeconds).contains(b.handleLeaseSeconds) { handleLeaseSeconds = b.handleLeaseSeconds }
        // The wallet reads (and checks) LeaseBounds itself.
        await refreshClaimOutlook()
        await refreshPersonal()
        // Inside a full pass, that pass says when it is done.
        if w === privacy, refreshTask == nil { dataVersion &+= 1 }
    }

    /// This wallet's Groundworks votes (the chain's whole list, never a query
    /// about ours). Since v1.3.0 they have no lease: they end with their
    /// vintage, so the check-in reminder keeps them.
    func refreshGroundworks() async {
        guard let w = privacy else { return }
        let mine = try? await w.groundworksVotes()
        guard w === privacy else { return }
        if let mine { groundworksVotes = mine; loaded.insert(.groundworks) }
    }

    /// This wallet's stake per validator and vintage (the chain's debt view
    /// is read only when a label is held), and what its retired vintages
    /// withdraw for (every validator's, read only while one is held).
    func refreshStakeHoldings() async {
        guard let w = privacy else { return }
        let holdings = await w.stakeHoldings()
        guard w === privacy else { return }
        stakeHoldings = holdings
        labelWindowSeconds = w.labelWindowSeconds
        if holdings.allSatisfy({ $0.retired.isEmpty }) {
            retiredStake = []
            loaded.insert(.retired)
            return
        }
        let quotes = try? await w.retiredStake()
        guard w === privacy else { return }
        if let quotes { retiredStake = quotes ?? []; loaded.insert(.retired) }
    }

    /// Re-reads this identity's handle (from the whole directory, never a
    /// query for it alone) and caretaker standing, and the reminders due.
    func refreshPersonal() async {
        guard let w = privacy else { return }
        // Every wallet reads the chain's own directory, whole, holder or not,
        // and squares its handle with it (a handle a restore lost, one the chain swept).
        var addressed: [HandleEntry] = []
        var dir: [String: HandleEntry]?
        var dirError: String?
        do {
            let (d, at) = try await PrivacySession.handles.chainDirectoryRead()
            dir = d
            addressed = await w.reconcileHandle(d, readAt: at)
        } catch {
            dirError = describe(error)
        }
        guard w === privacy else { return }
        handleDirectoryError = dirError
        publishPrivacy()
        let snap = w.snapshot
        let entry = snap.handle.isEmpty ? nil : dir?[snap.handle]
        let caretakerExp = await w.caretakerExpiresAt()
        let live = snap.identityStatus == .live
        // The chain's registered_at is the registration's block time (activated_at).
        let registrationEndsAt = live ? snap.identity.map { Handles.satAdd(Int64(clamping: $0.activatedAt), registrationValiditySeconds) } ?? 0 : 0
        var handleExp = entry?.expiresAt ?? 0
        if entry == nil { handleExp = await w.handleExpiresAt() }
        // The move reminder's deadline, read here too, not only when Identity opens.
        await refreshMoveDeadline(w)
        guard w === privacy else { return }
        handle = snap.handle
        handleEntry = entry
        addressedHandles = addressed
        caretakerExpiresAt = caretakerExp
        reminders = Reminders.due(Reminders.Inputs(
            now: Int64(Date().timeIntervalSince1970), identityLive: live, claimOpensAt: w.claimOpensAt(),
            claimedToday: w.claimedToday(), caretakerExpiresAt: caretakerExpiresAt, handle: snap.handle, handleEntry: handleEntry,
            addressed: addressed, ownAddress: w.address.encode(),
            stakeRetiresAt: PrivacyWallet.checkInBy(stakeHoldings),
            moveSuggestedAt: w.moveSuggestionDue(), moveDeadline: w.moveDeadline(),
            registrationEndsAt: registrationEndsAt, handleExpiresAt: handleExp))
        // The handle and caretaker standing are the store's own, so they hold
        // once the store does; the directory's failure is shown on its own.
        if has(.privacy) { loaded.insert(.personal) }
        applyDemoIdentity()
    }

    /// `-demoIdentity <handle>` shows a verified identity holding that handle,
    /// for screenshots: a simulator cannot read a passport, so the verified
    /// screens are otherwise out of reach. Simulator-only, compiled out of
    /// every device build; it changes only what is shown, never the store.
    func applyDemoIdentity() {
        #if targetEnvironment(simulator)
        guard let h = UserDefaults.standard.string(forKey: "demoIdentity"), !h.isEmpty else { return }
        let now = Int64(Date().timeIntervalSince1970)
        identityStatus = .live
        handle = h
        handleEntry = HandleEntry(handle: h, address: shieldedAddress, status: HandleEntry.live,
                                  expiresAt: now + 300 * 86_400, renewalUntil: now + 330 * 86_400)
        loaded.formUnion([.privacy, .personal])
        #endif
    }

    /// What the identity this wallet's registration succeeded (another wallet
    /// on this phone, same passport) holds that a move can bring here: shown
    /// after a switch lands. As PrivacySession.MoveOffer on Android.
    public struct MoveOffer: Sendable {
        /// The predecessor's wallet index and name (`AppModel.selfIndex` and "" for an earlier identity of this wallet).
        public let fromIndex: Int
        public let fromName: String
        /// Its handle ("" none) and whether it is live (only a live one moves).
        public let handle: String
        public let handleLive: Bool
        /// Whether it holds a live caretaker vote, and until when.
        public let voteLive: Bool
        public let voteExpiresAt: Int64
        /// Its moves already sent and not yet confirmed (or not recorded here).
        public let inFlight: [PendingMove]
        /// Its shielded ERTH: the moves' fees come out of it.
        public let feeErth: UInt64
        /// When the wallet suggests moving (PrivacyWallet.suggestedMoveAt; 0 when there is nothing to move).
        public var suggestedAt: Int64 = 0
        /// The predecessor is this wallet's own identity generation `fromGeneration` (re-entry or a fresh identity): one phrase, one fee payer.
        public var fromGeneration: Int = -1
        /// Its handle's lease end (0: unknown or none).
        public var handleExpiresAt: Int64 = 0
        public var anything: Bool { !handle.isEmpty || voteLive || !inFlight.isEmpty }
        /// Something the old identity can still move now: a live handle or
        /// vote not already being moved. What has lapsed or is on its way
        /// needs no reminder. As Android.
        public var movable: Bool { handleToMove || voteToMove }
        public var withinWallet: Bool { fromIndex == AppModel.selfIndex }

        private var handleToMove: Bool { handleLive && !inFlight.contains { $0.kind == PendingMove.handleKind && !$0.confirmed } }
        private var voteToMove: Bool { voteLive && !inFlight.contains { $0.kind == PendingMove.caretakerKind && !$0.confirmed } }

        /// The move's deadline: the earliest lease end of what is still to
        /// move (0: none known). Past it the old identity can neither move nor
        /// renew it. As Android.
        public var deadline: Int64 {
            [handleToMove && handleExpiresAt > 0 ? handleExpiresAt : nil, voteToMove && voteExpiresAt > 0 ? voteExpiresAt : nil]
                .compactMap { $0 }.min() ?? 0
        }

        /// What runs out at `deadline`, for the sentence that names it.
        public var deadlineWhat: String {
            let h = handleToMove && handleExpiresAt > 0 && handleExpiresAt == deadline
            let v = voteToMove && voteExpiresAt > 0 && voteExpiresAt == deadline
            if h && v { return "@\(handle)'s lease and your caretaker vote end" }
            return h ? "@\(handle)'s lease ends" : "your caretaker vote's lease ends"
        }
    }

    /// `MoveOffer.fromIndex` of an earlier identity of the selected wallet.
    public static let selfIndex = -1
    /// How many of a wallet's own earlier generations Identity looks back over for its predecessor.
    static let ownLookback = 8

    /// Finds the predecessor among this phone's wallets by the succession
    /// leaf the chain appended for this identity's registration (searched in
    /// this wallet's own tree: nothing asked names it), syncs that wallet, and
    /// says what it holds. Nil when this identity is not live or no wallet on
    /// the phone is its predecessor (a switch from a lost phrase: nothing can
    /// move, as the move proof needs both identity secrets).
    func moveOffer(clearIfNone: Bool = true) async -> MoveOffer? {
        guard let w = privacy, let id = w.snapshot.identity, id.verified, w.snapshot.identityStatus == .live else { return nil }
        let now = Int64(Date().timeIntervalSince1970)
        // This wallet's own earlier identity first (a re-entry after a lapse, or
        // a fresh identity): the chain appends the succession right after the
        // new leaf, so only that leaf is looked at for each.
        let g = w.generation
        for k in stride(from: g - 1, through: max(0, g - Self.ownLookback), by: -1) {
            guard await w.successionIndex(idcOld: w.keys.idc(k), idcNew: w.idc, near: id.leafIndex &+ 1, nearOnly: true) != nil else { continue }
            let t = w.snapshot.identities[k] ?? IdentitySlot()
            let handleExp = await w.handleExpiresAt(generation: k)
            var offer = MoveOffer(fromIndex: Self.selfIndex, fromName: "", handle: t.handle,
                                  handleLive: !t.handle.isEmpty && (handleExp == 0 || handleExp > now),
                                  voteLive: await w.caretakerLive(generation: k), voteExpiresAt: await w.caretakerExpiresAt(generation: k),
                                  inFlight: w.outgoingMoves(generation: k).filter { !$0.confirmed }, feeErth: w.poolBalances()[PrivacyWallet.fee] ?? 0)
            offer.fromGeneration = k
            offer.handleExpiresAt = handleExp
            // Capped before what it holds stops being movable.
            return await suggest(w, offer)
        }
        for index in wallets.indices where index != selected {
            // The identity that wallet acts as: the one the passport registered before this.
            guard let p = try? predecessorWallet(index), p.idc != w.idc else { continue }
            guard await w.successionIndex(idcOld: p.idc, idcNew: w.idc, near: id.leafIndex &+ 1) != nil else { continue }
            try? await p.sync()
            await p.resolvePendingMoves()
            let snap = p.snapshot
            let handleExp = await p.handleExpiresAt()
            var offer = MoveOffer(fromIndex: index, fromName: wallets[index].name, handle: snap.handle,
                                  handleLive: !snap.handle.isEmpty && (handleExp == 0 || handleExp > now),
                                  voteLive: await p.caretakerLive(), voteExpiresAt: await p.caretakerExpiresAt(),
                                  inFlight: p.outgoingMoves(), feeErth: p.poolBalances()[PrivacyWallet.fee] ?? 0)
            offer.handleExpiresAt = handleExp
            // Something to bring: the suggested time (drawn once, capped before
            // what it holds stops being movable). Nothing: its reminder ends.
            return await suggest(w, offer)
        }
        // No predecessor on this phone (a switch from a lost phrase): nothing
        // can move here. Only Identity decides that: the reminder's refresh
        // may have failed to open another wallet for a passing reason.
        if clearIfNone { await w.clearMoveSuggestion() }
        return nil
    }

    /// `offer` with the suggested move time, which also keeps its deadline
    /// for the reminder. Nothing left to move (all of it moved, on its way,
    /// or lapsed): the suggestion and its reminder end. As Android.
    func suggest(_ w: PrivacyWallet, _ offer: MoveOffer) async -> MoveOffer {
        var offer = offer
        if offer.movable { offer.suggestedAt = await w.suggestedMoveAt(deadline: offer.deadline) } else { await w.clearMoveSuggestion() }
        return offer
    }

    /// How often the reminder pipeline re-reads the move offer while a suggestion stands.
    static let deadlineRefreshSeconds: Int64 = 10 * 60

    /// Keeps the move deadline current for the Home reminder, which reads it
    /// from the store: without this it is learned only when Identity or the
    /// switch screen opens, so the reminder could come at the uncapped time,
    /// without naming the deadline, and after the lease ended. Runs
    /// `moveOffer` while a drawn suggestion stands, at most every
    /// `deadlineRefreshSeconds` (it may sync the predecessor's wallet). As Android.
    func refreshMoveDeadline(_ w: PrivacyWallet) async {
        let drawn = w.snapshot.moveSuggestedAt
        guard drawn > 0 else { return }
        let key = w.address.encode() + "/" + String(drawn)
        let now = Int64(Date().timeIntervalSince1970)
        if let last = deadlineReadAt[key], (0 ..< Self.deadlineRefreshSeconds).contains(now - last) { return }
        deadlineReadAt[key] = now
        _ = await moveOffer(clearIfNone: false)
    }

    /// The private side of the wallet at `index` (the identity this one replaced): it builds and pays for the moves.
    func predecessorWallet(_ index: Int) throws -> PrivacyWallet {
        guard wallets.indices.contains(index) else { throw WalletStore.Error.notFound }
        return try PrivacySession.open(mnemonic: wallets[index].mnemonic, client: client)
    }

    /// This (selected) wallet's identity as the successor a move from another wallet names.
    func selfAsSuccessor() throws -> PrivacyWallet.Successor {
        guard let w = privacy, let id = w.snapshot.identity, id.verified else {
            throw PrivacyError("this wallet's registration has not been verified yet; sync, then try again")
        }
        return PrivacyWallet.Successor(keys: w.keys, identity: id, generation: w.generation)
    }

    /// Settles the predecessor's moves in flight by their tx, retries recording confirmed ones here, then this wallet's own.
    func checkMoves(from index: Int) async {
        if index != Self.selfIndex, let p = try? predecessorWallet(index) {
            await p.resolvePendingMoves()
            for m in p.outgoingMoves() where !m.recorded && !m.target.isEmpty {
                var inc = m
                inc.incoming = true; inc.target = ""; inc.recorded = true
                if (try? PrivacySession.Recorder(targetID: m.target).record(inc)) != nil { await p.markRecorded(m.txHash) }
            }
        }
        await privacy?.resolvePendingMoves()
        publishPrivacy()
        await refreshPersonal()
    }

    /// The store id of the wallet at `index` and what it already holds.
    func switchTargetInfo(ofWallet index: Int) -> PrivacySession.TargetInfo? {
        guard let keys = try? privacyKeys(ofWallet: index) else { return nil }
        return PrivacySession.targetInfo(keys)
    }

    /// The recorder that writes moves into the wallet whose keys are `keys`.
    func moveRecorder(for keys: PrivacyKeys) -> PrivacyWallet.MoveRecorder { PrivacySession.Recorder(targetID: PrivacySession.storeID(keys)) }

    /// The handle directory's verdict on paying `input` ("@alice", "alice"):
    /// the whole directory, fresh, and the entry checked against the chain's own.
    func resolveHandle(_ input: String) async -> HandleDirectory.Resolution {
        do { return try await PrivacySession.handles.resolveForPayment(input) } catch {
            return .notPayable("Couldn't load the handle directory: \(describe(error))")
        }
    }

    func invalidateHandles() async { await PrivacySession.handles.invalidate() }

    /// The privacy keys of the wallet at `index` (another of this phone's
    /// wallets): what an identity switch names its moves to.
    func privacyKeys(ofWallet index: Int) throws -> PrivacyKeys {
        guard wallets.indices.contains(index) else { throw WalletStore.Error.notFound }
        return try PrivacyKeys.fromMnemonic(wallets[index].mnemonic)
    }


    /// The validator list (Query/Validators, read whole: every sync, every
    /// quote and every refresh): names, rates and who takes stake, for every
    /// validator alike. Never a query about one validator: it would tell the
    /// node which ones this wallet holds or is about to act on.
    func applyValidatorList(_ list: PrivacyReads.ValidatorList?) {
        guard let list else { return }
        loaded.insert(.validators)
        let bonded = list.validators.filter(\.bonded)
        validators = bonded.map {
            Staking.Validator(operatorAddress: $0.validator, moniker: $0.moniker, tokens: String($0.tokens), commission: $0.commission)
        }
        stakeTargets = bonded.filter(\.delegatable).map(\.validator)
        validatorNames = Dictionary(list.validators.map { ($0.validator, (moniker: $0.moniker, commission: $0.commission)) }) { a, _ in a }
        derthRates = Dictionary(list.validators.map { ($0.validator, $0.rate) }) { a, _ in a }
    }

}
