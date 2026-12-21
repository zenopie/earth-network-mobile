import BigInt
import Foundation

extension PrivacyWallet {
    // MARK: - assembly

    /// A human vote on an x/gov proposal. The scope is recomputed here rather than taken from the node.
    public func voteProposal(proposalID: UInt64, yes: Bool) async throws -> TxResult {
        let mx = await maxActions()
        return try await locked {
            let b = try await reads.ballotInputs(proposalID: proposalID, optionID: 0)
            guard b.scope == PrivacyHash.proposalScope(proposalID: proposalID, round: b.round) else {
                throw PrivacyError("the node's ballot scope is not this proposal's")
            }
            // The chain's statement: max_activation no bound, max_predecessor the ballot's (opened - 86400).
            let m = try membership(scope: b.scope, excludedDsc: b.excludedDsc, excludedCountry: b.excludedCountry,
                                   maxActivation: b.maxActivation, maxPredecessor: b.maxPredecessor)
            return try await run(Act(kind: .vote, counterparty: "proposal \(proposalID)")) { fee in
                Assembled(bundles: [try self.feeBundle(fee, maxActions: mx)], membership: m) { bs, _, mem in
                    MsgVoteProposalPrivate(fee: bs[0], membership: mem!, proposalID: proposalID, option: yes ? .yes : .no)
                }
            }
        }
    }

    public func proposeRemoval(optionID: UInt64) async throws -> TxResult {
        let mx = await maxActions()
        let t = await chainNow()
        return try await locked {
            // The chain's day: its scope is the including block's UTC day.
            let day = UInt64(max(0, t) / Self.secondsPerDay)
            // The predecessor bound: the start of today (UTC) less a day, whatever the root window; no activation bound.
            let maxPred = UInt64(max(0, Int64(day) * Self.secondsPerDay - Self.activationMargin))
            let m = try membership(scope: PrivacyHash.proposeRemovalScope(optionID: optionID, day: day), excludedDsc: .zero,
                                   excludedCountry: .zero, maxActivation: PrivacyHash.noBound, maxPredecessor: maxPred)
            return try await run(Act(kind: .vote, counterparty: "removal of option \(optionID)")) { fee in
                Assembled(bundles: [try self.feeBundle(fee, maxActions: mx)], membership: m) { bs, _, mem in
                    MsgProposeRemoval(fee: bs[0], membership: mem!, optionID: optionID)
                }
            }
        }
    }

    public func voteRemoval(optionID: UInt64, yes: Bool) async throws -> TxResult {
        let mx = await maxActions()
        return try await locked {
            let b = try await reads.ballotInputs(proposalID: 0, optionID: optionID)
            guard b.scope == PrivacyHash.removalScope(ballotID: b.ballotID) else {
                throw PrivacyError("the node's ballot scope is not this ballot's")
            }
            let m = try membership(scope: b.scope, excludedDsc: b.excludedDsc, excludedCountry: b.excludedCountry,
                                   maxActivation: b.maxActivation, maxPredecessor: b.maxPredecessor)
            return try await run(Act(kind: .vote, counterparty: "removal of option \(optionID)")) { fee in
                Assembled(bundles: [try self.feeBundle(fee, maxActions: mx)], membership: m) { bs, _, mem in
                    MsgVoteRemoval(fee: bs[0], membership: mem!, optionID: optionID, option: yes ? .yes : .no)
                }
            }
        }
    }


    /// Votes this wallet's stake at `validator` on `proposalID` (ORCHARD_DESIGN
    /// 18.2, 20.4): one msg, one vote proof for up to `MsgStakeVote.maxVoteNotes`
    /// of its derth notes (the largest eligible ones), one weight, their value
    /// rounded down to three significant digits (`voteWeight`). The proof
    /// shows every note under the proposal's snapshot root, its spend
    /// nullifier absent from the snapshot's stake nullifier tree (rebuilt here
    /// and checked against nf_root), a labelled note's value under the
    /// current debt root, and each note's vote nullifier; an unused slot
    /// carries a padding nullifier (fresh r, random slot), so every vote looks
    /// alike. Nothing is spent: a note spent since the snapshot (a top-up, a move)
    /// still votes the value it held then, its opening kept for that; the
    /// merged note it became cannot vote on this proposal. The fee bundle is
    /// against the pool's current roots. Each note's (proposal, vote
    /// nullifier) is remembered from the moment the node accepts the tx, so no
    /// note votes twice. A validator with more notes than one vote holds votes
    /// the rest in another msg (`stakeVoteItems` says how many).
    ///
    /// A note the wallet does not know already voted (a restored wallet) is
    /// refused by the chain before anything is sent (1119 at simulate, naming
    /// its vote nullifier): it is recorded and the vote laid out again without
    /// it, within this one confirmed action, until it carries only fresh notes.
    public func stakeVote(proposalID: UInt64, validator: String, options: [WeightedVoteOption], vintage: UInt32 = 0) async throws -> TxResult {
        let mx = await maxActions()
        let snap = try await snapshot(proposalID: proposalID)
        let c = try await vintageCtx()
        await lockedNoThrow { noteVintages(c) }
        // One vote proof names one asset: one vintage's notes (the base's, or the one asked).
        let denom = Self.stakeDenom(validator, vintage == 0 ? (c?.base ?? 0) : vintage, c)
        try require(!Self.isRetired(denom, c), "this stake has retired: a retired vintage does not vote")
        for _ in 0 ..< MsgStakeVote.maxVoteNotes {
            do {
                return try await locked { try await stakeVoteLocked(proposalID: proposalID, denom: denom, snap: snap, options: options, mx: mx, c) }
            } catch is NoteVoted {
                // Recorded; lay the vote out again with the notes left.
            }
        }
        return try await locked { try await stakeVoteLocked(proposalID: proposalID, denom: denom, snap: snap, options: options, mx: mx, c) }
    }

    /// This stake already voted on this proposal (the chain's code 1119): votes are final.
    public struct AlreadyVoted: Swift.Error, LocalizedError {
        public var errorDescription: String? { "This stake already voted on this proposal; vote again to cast any of it that has not." }
    }

    /// The note's nullifier is in the proposal's snapshot nullifier tree: it was spent before voting opened.
    public struct SpentBeforeSnapshot: Swift.Error, LocalizedError {
        public var errorDescription: String? { "This stake was spent before the proposal's snapshot and cannot vote on it." }
    }

    /// A 1119 naming one of the vote's notes, refused before it reached a block: that note is recorded, the rest may vote.
    struct NoteVoted: Swift.Error {}

    /// Whether the vote's tx reached a mempool (and so may have landed, fee paid).
    private final class Sent: @unchecked Sendable { var value = false }

    func stakeVoteLocked(proposalID: UInt64, denom: String, snap: PrivacyReads.Snapshot, options: [WeightedVoteOption],
                                 mx: Int, _ c: VintageCtx?) async throws -> TxResult {
        guard let validator = Self.stakeKey(denom, c)?.validator else { throw PrivacyError("not a derth note") }
        let tree = store.stakeTree
        // A snapshot past the local tree (stake landed since the last
        // sync) cannot be checked here: "sync first", never a trap.
        guard snap.treeSize <= tree.size else { throw SyncFirst() }
        guard tree.rootAt(snap.treeSize) == snap.root else {
            throw PrivacyError("the local stake tree disagrees with the proposal's snapshot root")
        }
        guard let nfRoot = snap.nfRoot else { throw PrivacyError("this proposal's snapshot has no stake nullifier root; it takes no stake vote") }
        await resolveVotesLocked()
        let candidates = eligibleLocked(proposalID, snap).filter { $0.denom == denom }.sorted(by: Self.voteOrder)
        guard !candidates.isEmpty else { throw AlreadyVoted() }
        // Every vote names the current debt root (the chain checks it is current), labelled notes or not.
        let d = try await debtView(Array(candidates.prefix(MsgStakeVote.maxVoteNotes + 1)), always: true)
        let nfs = try await snapshotNullifiers(snap)
        var chosen: [OwnedStakeNote] = []
        var slots: [VoteSlot] = []
        for note in candidates {
            if chosen.count == MsgStakeVote.maxVoteNotes { break }
            guard let low = nfs.nonMembership(PrivacyHash.stakeNF(nk: keys.nk, rho: note.rho, position: note.position)) else {
                // Skipped only when sync, too, saw the spend at
                // or before the snapshot's block. Otherwise the two disagree (a
                // stream or a snapshot that is not the chain's): an error, never
                // a vote silently skipped.
                if let h = note.spentHeight, snap.height > 0, h <= UInt64(snap.height) { continue }
                throw PrivacyError("the proposal's snapshot nullifier tree holds a note's nullifier, but sync saw no spend before the snapshot; sync again")
            }
            // A labelled note's value is read from the debt tree under the current root.
            var debt = DebtTree.Witness.none
            if let l = note.label {
                var t = d.tree
                if t == nil { t = try await debtTreeAt(root: d.root, size: d.size) }
                guard let w = t?.witness(l.moveKey) else { throw PrivacyError("no debt witness for a move key") }
                debt = w
            }
            let slot = try VoteSlot(amount: note.amount, rho: note.rho, rcm: note.rcm, pos: note.position,
                                    path: tree.pathAt(note.position, size: snap.treeSize), low: low, label: note.label, debt: debt)
            // A note slashed to nothing votes nothing.
            guard (slot.value(debtRoot: d.root) ?? 0) > 0 else { continue }
            chosen.append(note)
            slots.append(slot)
        }
        guard !chosen.isEmpty else { throw SpentBeforeSnapshot() }
        let weight = try Self.voteWeight(slots.reduce(UInt64(0)) { Snapshot.satAdd63($0, $1.value(debtRoot: d.root) ?? 0) })
        let nk = keys.nk
        let ak = keys.ak
        let ask = keys.ask
        let alpha = BundlePlan.randomAlpha(ask: ask)
        let rk = Grumpkin.randomizeAK(ak, alpha: alpha)
        let rsk = Grumpkin.randomizeASK(ask, alpha: alpha)
        let used = chosen.map { PrivacyHash.voteNF(nk: nk, rho: $0.rho, position: $0.position, proposalID: proposalID) }
        let layout = try VoteLayout.random(used: slots.count)
        let vnfs = layout.vnfs(nk: nk, slots: slots, proposalID: proposalID)
        let asset = PrivacyHash.assetID(denom)
        let voteSlots = slots
        let debtRoot = d.root
        let vote = try VoteWitnessSpec(vnfs: vnfs, rk: rk, sign: { sighash in
            Grumpkin.signSpendAuth(rsk: rsk, sighash: sighash, rnd: NotePlaintext.randomBytes(32))
        }) { sighash in
            try VoteWitness(ak: ak, alpha: alpha, nk: nk, slots: voteSlots, layout: layout, noteRoot: snap.root, nfRoot: nfRoot, debtRoot: debtRoot, asset: asset, weight: weight,
                            proposalID: proposalID, sighash: sighash, rk: rk)
        }
        let sent = Sent()
        do {
            let r = try await run(Act(kind: .vote, counterparty: "proposal \(proposalID)"), accepted: { [self] hash, timeout in
                sent.value = true
                for v in used { recordVote(StakeVoteRecord(proposalID: proposalID, vnf: v, txHash: hash, until: timeout, confirmed: false)) }
            }, rejected: { [self] hash in
                sent.value = false
                for v in used { forgetVote(proposalID, v, hash: hash) }
            }) { fee in
                Assembled(bundles: [try self.feeBundle(fee, maxActions: mx)], vote: vote) { bs, _, _ in
                    MsgStakeVote(bundle: bs[0], proposalID: proposalID, validator: validator, options: try PrivateMsgs.canonicalOptions(options),
                                 weight: weight, debtRoot: debtRoot.bytes, vintage: Self.msgVintage(denom, c))
                }
            }
            for v in used { recordVote(StakeVoteRecord(proposalID: proposalID, vnf: v, txHash: r.hash, until: nil, confirmed: true)) }
            return r
        } catch {
            // One note already voted (a restored wallet, a vote whose block
            // the wallet missed): the chain names it. It is recorded, so the
            // next vote leaves it out; the others never voted.
            if Self.alreadyVotedError(error) {
                guard let named = Self.usedVoteNullifier(error, used) else { throw AlreadyVoted() }
                recordVote(StakeVoteRecord(proposalID: proposalID, vnf: named, txHash: nil, until: nil, confirmed: true))
                // Refused before any mempool (simulate, CheckTx): nothing was
                // paid and the other notes never voted, so lay it out again.
                // A refusal in a block is settled by resolveVotes.
                if !sent.value { throw NoteVoted() }
                throw AlreadyVoted()
            }
            throw error
        }
    }

    /// Whether a 1119 refusal's `log` names `vnf` (the chain: "vote nullifier <HEX>").
    public static func namesVoteNullifier(_ log: String, _ vnf: Fr) -> Bool { log.lowercased().contains(vnf.hex.lowercased()) }

    /// Which of `vnfs` a 1119 refusal names, if any.
    public static func usedVoteNullifier(_ e: Swift.Error, _ vnfs: [Fr]) -> Fr? {
        var text = "\(e) \(e.localizedDescription)"
        if let r = e as? UnsignedTx.TxRejected { text += " " + r.log }
        return vnfs.first { namesVoteNullifier(text, $0) }
    }

    /// The notes one stake vote takes first: the largest (the most weight in one msg), then by position.
    static func voteOrder(_ a: OwnedStakeNote, _ b: OwnedStakeNote) -> Bool {
        a.amount != b.amount ? a.amount > b.amount : a.position < b.position
    }

    /// The event an undelegation emits: its epoch, value and payout_id.
    public static let undelegateEvent = "shieldedstaking_undelegate"
    /// What a retired vintage's withdrawal emits instead (the same attributes).
    public static let retiredWithdrawalEvent = "shieldedstaking_retired_withdrawal"

    /// Slack past the computed payout time for the epoch transition and the block that pays it.
    public static let payoutMarginSeconds: Int64 = 15 * 60

    /// The latest moment an undelegation booked in epoch `e` is paid, given
    /// the current epoch `current` (started `currentStart`, due to end
    /// `currentEnd`). Epoch e ends in the block that starts e+1 and every
    /// epoch lasts at least `epochSeconds`: an epoch not ended yet ends
    /// (e - current) epochs after the current one does; an ended one by
    /// start(current) - (current - 1 - e) x epochSeconds. The SDK entry then
    /// matures `unbondingSeconds` later and the chain pays it in a following
    /// block. Nil on nonsense or overflow (chain-supplied numbers: never a
    /// wrapped answer).
    public static func unbondDueBy(epoch e: UInt64, current: UInt64, currentStart: Int64, currentEnd: Int64, epochSeconds: Int64,
                                   unbondingSeconds: Int64) -> Int64? {
        guard e <= UInt64(Int64.max), current <= UInt64(Int64.max), epochSeconds > 0, unbondingSeconds >= 0 else { return nil }
        let ei = Int64(e), ci = Int64(current)
        func add(_ a: Int64, _ b: Int64) -> Int64? { let (r, o) = a.addingReportingOverflow(b); return o ? nil : r }
        func mul(_ a: Int64, _ b: Int64) -> Int64? { let (r, o) = a.multipliedReportingOverflow(by: b); return o ? nil : r }
        let end: Int64?
        if ei >= ci {
            guard let s = add(currentStart, epochSeconds), let k = mul(ei - ci, epochSeconds) else { return nil }
            end = add(max(currentEnd, s), k)
        } else {
            guard let k = mul(ci - 1 - ei, epochSeconds) else { return nil }
            let (r, o) = currentStart.subtractingReportingOverflow(k)
            end = o ? nil : r
        }
        guard let end, let u = add(end, unbondingSeconds) else { return nil }
        return add(u, payoutMarginSeconds)
    }

    /// x/shieldedstaking ErrVoteNullifierUsed.
    public static let voteNullifierUsed = 1119

    /// The codespace `voteNullifierUsed` is registered in: the code alone could be any module's.
    public static let voteCodespace = "shieldedstaking"

    /// Whether `e` is the chain refusing a vote nullifier already used on the proposal.
    public static func alreadyVotedError(_ e: Swift.Error) -> Bool {
        if let r = e as? UnsignedTx.TxRejected { return r.code == voteNullifierUsed && r.codespace == voteCodespace }
        // Simulate answers with the error's registered text, not its code.
        return "\(e) \(e.localizedDescription)".contains("this stake note already voted on this proposal")
    }

    /// A stake vote's public weight for a note of `amount` uderth
    /// (PRIVACY_FORMATS 15): the amount rounded down to three significant
    /// decimal digits (whole below 1000), so the published weight names a
    /// bucket rather than the note's exact amount (a delegation's minted
    /// amount is public). Gives up less than 1% of the note's voice.
    public static func voteWeight(_ amount: UInt64) throws -> UInt64 {
        try require(amount > 0, "an empty note has no vote")
        var unit: UInt64 = 1
        while amount / unit >= 1000 { unit *= 10 }
        return amount / unit * unit
    }

    /// A vote the node refused outright (in no mempool): the note may vote again.
    func forgetVote(_ proposalID: UInt64, _ vnf: Fr, hash: String) {
        store.mutate { s in s.stakeVotes.removeAll { $0.proposalID == proposalID && $0.vnf == vnf && !$0.confirmed && $0.txHash == hash } }
        persistNoThrow()
    }

    func voted(_ proposalID: UInt64, _ vnf: Fr) -> Bool {
        store.state.stakeVotes.contains { $0.proposalID == proposalID && $0.vnf == vnf }
    }

    func recordVote(_ v: StakeVoteRecord) {
        store.mutate { s in
            s.stakeVotes.removeAll { $0.proposalID == v.proposalID && $0.vnf == v.vnf }
            s.stakeVotes.append(v)
        }
        persistNoThrow()
    }

    /// Settles the votes still pending: committed (or refused as already
    /// voted) they are final; failed in their block, or unknown once the
    /// chain is past their timeout_height, they are forgotten and the note
    /// may vote again.
    func resolveVotesLocked() async {
        let pending = store.state.stakeVotes.filter { !$0.confirmed }
        guard !pending.isEmpty else { return }
        var tip: UInt64??
        for v in pending {
            var r: TxResult?
            if let h = v.txHash { r = (try? await chain.tx(h)) ?? nil }
            if let r { outcome(r) }
            var next: StakeVoteRecord? = v
            if let r {
                // A 1119 refuses the whole msg for the one note the chain names: only that one is final.
                let final = r.code == 0 || (r.code == Self.voteNullifierUsed && r.codespace == Self.voteCodespace && Self.namesVoteNullifier(r.log, v.vnf))
                next = final ? StakeVoteRecord(proposalID: v.proposalID, vnf: v.vnf, txHash: v.txHash, until: v.until, confirmed: true) : nil
            } else if v.txHash == nil {
                next = nil
            } else {
                if tip == nil { tip = .some(try? await chain.tipHeight()) }
                if let until = v.until, let t = tip ?? nil, t > until { next = nil }
                // A timeout no sane tip gives is settled by the tx's status alone.
                else if let until = v.until, let h = v.txHash, !PrivateTxEngine.timeoutSane(until, verifiedNow: store.state.verifiedHeight),
                        await roots.txStatus(h) == .missing { next = nil }
                else { continue }
            }
            store.mutate { s in
                s.stakeVotes.removeAll { $0.proposalID == v.proposalID && $0.vnf == v.vnf }
                if let next { s.stakeVotes.append(next) }
            }
            persistNoThrow()
        }
    }

    static let nfPage = WalletSync.pageSize
    static let lcdNfPage = 1000

    /// The stake nullifier tree at `snap` (ORCHARD_DESIGN 3.4):
    /// its first nf_size - 1 values in insertion order, from the indexer's
    /// stream by leaf index (full ranges only: nothing names a note of ours),
    /// the chain's Query/StakeNullifierTree for whatever the indexer lacks,
    /// inserted in order; its root must be the snapshot's nf_root. A mismatch
    /// drops what was fetched and rebuilds from the chain alone once.
    func snapshotNullifiers(_ snap: PrivacyReads.Snapshot) async throws -> IndexedTree {
        guard let nfRoot = snap.nfRoot else { throw PrivacyError("this proposal's snapshot has no stake nullifier root; it takes no stake vote") }
        snapshotLock.lock(); let stale = nfCacheStale; nfCacheStale = false; snapshotLock.unlock()
        if stale { nfValues = []; nfTrees = [] }
        if let t = nfTrees.first(where: { $0.root == nfRoot }) { return t.tree }
        try require(snap.nfSize <= Merkle.capacity && snap.nfSize <= UInt64(Int.max), "nf_size \(snap.nfSize)")
        // nf_size is the LCD's (snapshot()), so the fetch below
        // is bounded by the chain's own count, never an indexer's.
        let n = Int(snap.nfSize > 0 ? snap.nfSize - 1 : 0)
        for chainOnly in [false, true] {
            let values: [Fr]
            do {
                values = try await fetchNullifiers(n, chainOnly: chainOnly)
            } catch {
                if chainOnly { throw error }
                nfValues = []
                continue
            }
            if let t = try? IndexedTree(values), t.root() == nfRoot {
                nfTrees.append((nfRoot, t))
                if nfTrees.count > 2 { nfTrees.removeFirst() }
                return t
            }
            nfValues = []
        }
        throw PrivacyError("the stake nullifiers served do not rebuild the proposal's snapshot nullifier root")
    }

    /// The first `n` stake nullifiers in insertion order.
    func fetchNullifiers(_ n: Int, chainOnly: Bool) async throws -> [Fr] {
        if !chainOnly {
            do {
                while nfValues.count < n {
                    // The backend's paging rule: aligned pages of nfPage leaf
                    // indexes from 0 (leaf 0, the sentinel, is never a row); the
                    // leaves already held are dropped, each checked against ours.
                    let next = UInt64(nfValues.count) + 1
                    let page = try await indexer.stakeNullifierLeaves(fromIndex: WalletSync.aligned(next, Self.nfPage), limit: Self.nfPage)
                    guard page.leaves.count <= Self.nfPage else {
                        throw WalletSync.Inconsistent(message: "the indexer sent \(page.leaves.count) stake nullifiers in a page of \(Self.nfPage)")
                    }
                    var added = 0
                    for (index, v) in page.leaves {
                        if index >= 1 && index < next {
                            guard nfValues[Int(index - 1)] == v else { throw WalletSync.Inconsistent(message: "stake nullifier leaf \(index) differs from the one held") }
                            continue
                        }
                        // Contiguous from where we are, or the page is not the tree's order.
                        guard index == UInt64(nfValues.count) + 1 else { throw WalletSync.Inconsistent(message: "stake nullifier leaf \(index) out of order") }
                        if nfValues.count >= n { break }
                        nfValues.append(v); added += 1
                    }
                    if added == 0 { break }
                }
            } catch is WalletSync.Inconsistent {
                throw PrivacyError("the indexer's stake nullifiers are out of order")
            } catch {
                // An indexer without the stream, or down: the chain serves the rest.
            }
        }
        while nfValues.count < n {
            let page = try await reads.stakeNullifierTree(start: UInt64(nfValues.count), limit: min(n - nfValues.count, Self.lcdNfPage))
            if page.values.isEmpty { break }
            nfValues.append(contentsOf: page.values.prefix(Self.lcdNfPage))
        }
        try require(nfValues.count >= n, "only \(nfValues.count) of the snapshot's \(n) stake nullifiers were served")
        return Array(nfValues.prefix(n))
    }

    func cachedSnapshot(_ id: UInt64) -> PrivacyReads.Snapshot? {
        let g = snapshot.genesis
        snapshotLock.lock(); defer { snapshotLock.unlock() }
        if g != cacheGenesis { snapshots = [:]; cacheGenesis = g; nfCacheStale = true }
        return snapshots[id]
    }

    func cacheSnapshot(_ id: UInt64, _ s: PrivacyReads.Snapshot) {
        snapshotLock.lock(); snapshots[id] = s; snapshotLock.unlock()
    }

    /// `proposalID`'s snapshot, from the chain's own Query/Snapshot: its
    /// stake root and size, nullifier root and size, block and validator
    /// rates are taken from the LCD, never from the indexer (a
    /// forged nf_root would make a note look spent before the snapshot). The
    /// proposal id is public, so asking names nothing of this wallet. The
    /// note root is then checked against the wallet's verified stake tree and
    /// the nullifier root against the tree the nullifiers rebuild.
    public func snapshot(proposalID: UInt64) async throws -> PrivacyReads.Snapshot {
        if let s = cachedSnapshot(proposalID) { return s }
        let s = try await reads.snapshot(proposalID: proposalID)
        cacheSnapshot(proposalID, s)
        return s
    }

    /// Derth notes that may vote on `proposalID`: in the stake tree at the
    /// snapshot, not spent before it as far as sync knows (the cast checks
    /// the snapshot's nullifier tree itself), and not already voted on it. A
    /// note spent after the snapshot still votes; its outputs cannot.
    func eligible(_ proposalID: UInt64, _ snap: PrivacyReads.Snapshot) async -> [OwnedStakeNote] {
        guard snap.nfRoot != nil else { return [] }
        return await locked {
            await resolveVotesLocked()
            return eligibleLocked(proposalID, snap)
        }
    }

    func eligibleLocked(_ proposalID: UInt64, _ snap: PrivacyReads.Snapshot) -> [OwnedStakeNote] {
        guard snap.nfRoot != nil else { return [] }
        let nk = keys.nk
        let c = localVintages
        return store.state.stakeNotes.filter {
            Self.votesOn(snap, $0.denom, c) && $0.amount > 0 && $0.position < snap.treeSize &&
                // Spent in the snapshot's own block is spent before it (the
                // snapshot is the trees at that block's end).
                ($0.spentHeight == nil || snap.height <= 0 || $0.spentHeight! > UInt64(snap.height)) &&
                !voted(proposalID, PrivacyHash.voteNF(nk: nk, rho: $0.rho, position: $0.position, proposalID: proposalID))
        }
    }

    /// Whether notes of `denom` vote on `snap`'s proposal: a live vintage, no
    /// later than the snapshot's (a snapshot from before v1.3.0 skips that).
    static func votesOn(_ snap: PrivacyReads.Snapshot, _ denom: String, _ c: VintageCtx?) -> Bool {
        guard Vintage.parse(denom) != nil else { return false }
        guard let c, let k = stakeKey(denom, c) else { return true }
        return c.live(k.month) && (snap.vintage == 0 || Vintage.index(k.month) <= Vintage.index(snap.vintage))
    }

    /// What a stake vote on a proposal weighs, in uerth.
    public struct StakeWeight: Sendable, Equatable {
        public let notes: Int
        public let uerth: UInt64
    }

    /// floor(derth x rate), the chain's conversion.
    public static func derthValue(_ derth: UInt64, rate: Decimal) -> UInt64 {
        var product = Decimal(derth) * rate
        var floored = Decimal()
        NSDecimalRound(&floored, &product, 0, .down)
        // Saturating at 2^63-1, as Android (a negative rate is 0).
        if floored <= 0 { return 0 }
        if floored >= Decimal(Int64.max) { return UInt64(Int64.max) }
        return UInt64(truncating: floored as NSNumber)
    }

    /// This wallet's weight on `proposalID`: per validator, its eligible derth
    /// notes in votes of up to `MsgStakeVote.maxVoteNotes` (each the rounded
    /// `voteWeight` of its notes' sum), each at its validator's rate
    /// (`rateFor`: the snapshot's, else the live book's; a validator with
    /// neither adds nothing).
    public func stakeVoteWeight(proposalID: UInt64) async throws -> StakeWeight {
        let snap = try await snapshot(proposalID: proposalID)
        let books = snap.rates.isEmpty ? try? await reads.validators() : nil
        let notes = await eligible(proposalID, snap)
        let d = notes.contains(where: { $0.label != nil }) ? try? await locked { try await debtView(notes, always: true) } : nil
        var total: UInt64 = 0
        for (denom, ns) in Dictionary(grouping: notes, by: \.denom) {
            guard let rate = Self.rateFor(snap, (try? Self.parseDerth(denom)) ?? "", books) else { continue }
            for part in Self.parts(ns.sorted(by: Self.voteOrder)) {
                let v = part.reduce(UInt64(0)) { Snapshot.satAdd63($0, Self.voteValue($1, d)) }
                guard v > 0, let w = try? Self.voteWeight(v) else { continue }
                total = PrivateMsgs.saturatingAdd(total, Self.derthValue(w, rate: rate))
            }
        }
        return StakeWeight(notes: notes.count, uerth: total)
    }

    /// `ns` in votes of up to `MsgStakeVote.maxVoteNotes`, in order.
    static func parts(_ ns: [OwnedStakeNote]) -> [[OwnedStakeNote]] {
        stride(from: 0, to: ns.count, by: MsgStakeVote.maxVoteNotes).map { Array(ns[$0 ..< min($0 + MsgStakeVote.maxVoteNotes, ns.count)]) }
    }

    /// One stake vote msg: a validator's eligible notes (one msg votes up to
    /// `MsgStakeVote.maxVoteNotes`; more take `parts` msgs, each its own
    /// weight and fee).
    public enum StakeVoteItem: Sendable, Equatable {
        /// A validator's eligible notes of one vintage (0: a chain before vintages).
        case validator(String, notes: Int, vintage: UInt32)

        /// How many msgs the item takes.
        public var parts: Int {
            if case let .validator(_, n, _) = self { return (n + MsgStakeVote.maxVoteNotes - 1) / MsgStakeVote.maxVoteNotes }
            return 1
        }

        public var validator: String { if case let .validator(v, _, _) = self { return v }; return "" }
        public var vintage: UInt32 { if case let .validator(_, _, m) = self { return m }; return 0 }

        /// Its notes' denom under `c` (the wallet's vintages; nil: unknown, the month as it was read).
        public func denom(_ c: VintageCtx?) -> String {
            if let c { return c.denom(validator, vintage) }
            return vintage == 0 ? PrivacyWallet.derthDenom(validator) : Vintage.denom(validator, vintage, base: 0)
        }
    }

    /// Every stake vote `proposalID` takes from this wallet: one per
    /// validator with eligible derth notes. Each is its own tx,
    /// confirmed and sent by the user one at a time (`castStakeVote`);
    /// nothing is cast for them in the background.
    public func stakeVoteItems(proposalID: UInt64) async throws -> [StakeVoteItem] {
        let snap = try await snapshot(proposalID: proposalID)
        let c = localVintages
        let byDenom = Dictionary(grouping: await eligible(proposalID, snap), by: \.denom)
        return byDenom.keys.compactMap { d in Self.stakeKey(d, c).map { ($0.validator, $0.month, byDenom[d]!.count) } }
            .sorted { ($0.0, $0.1) < ($1.0, $1.1) }
            .map { .validator($0.0, notes: $0.2, vintage: $0.1) }
    }

    /// What one stake vote weighs: the notes it carries and the ERTH its weight is worth at the snapshot.
    public struct VotePreview: Sendable, Equatable {
        public let notes: Int
        public let uerth: UInt64
        public init(notes: Int, uerth: UInt64) { self.notes = notes; self.uerth = uerth }
    }

    /// What `item`'s next vote on `proposalID` carries, for its confirm sheet (nil: nothing left).
    public func stakeVotePreview(proposalID: UInt64, item: StakeVoteItem) async throws -> VotePreview? {
        let snap = try await snapshot(proposalID: proposalID)
        switch item {
        case .validator:
            let v = item.validator
            let denom = item.denom(localVintages)
            let part = Array(await eligible(proposalID, snap).filter { $0.denom == denom }.sorted(by: Self.voteOrder)
                .prefix(MsgStakeVote.maxVoteNotes))
            guard !part.isEmpty else { return nil }
            let d = part.contains(where: { $0.label != nil }) ? try? await locked { try await debtView(part, always: true) } : nil
            let value = part.reduce(UInt64(0)) { Snapshot.satAdd63($0, Self.voteValue($1, d)) }
            guard value > 0 else { return nil }
            let w = try Self.voteWeight(value)
            let books = snap.rates[v] == nil ? try? await reads.validators() : nil
            guard let rate = Self.rateFor(snap, v, books) else { return nil }
            return VotePreview(notes: part.count, uerth: Self.derthValue(w, rate: rate))
        }
    }

    /// ERTH per derth of `validator` for a vote's ERTH figure: the
    /// snapshot's, which a snapshot with a seq does not carry, else the live
    /// book's (backing / supply, Query/Validators read whole). Nil when
    /// neither is known: no ERTH figure rather than the derth count as one.
    static func rateFor(_ snap: PrivacyReads.Snapshot, _ validator: String, _ books: PrivacyReads.ValidatorList?) -> Decimal? {
        if let r = snap.rates[validator] { return r }
        guard let book = books?[validator], book.supply > 0,
              let backing = Decimal(string: book.backing.description), let supply = Decimal(string: book.supply.description)
        else { return nil }
        return backing / supply
    }

    /// Casts `item` as the last sync left things: a validator's next vote (up
    /// to two notes). Nil when there is nothing left of it to cast (its notes
    /// already voted on this proposal, or were spent before its snapshot).
    public func castStakeVote(proposalID: UInt64, item: StakeVoteItem, options: [WeightedVoteOption]) async throws -> TxResult? {
        switch item {
        case let .validator(v, _, m):
            do {
                return try await stakeVote(proposalID: proposalID, validator: v, options: options, vintage: m)
            } catch is AlreadyVoted {
                let snap = try await snapshot(proposalID: proposalID)
                let denom = item.denom(localVintages)
                if await eligible(proposalID, snap).contains(where: { $0.denom == denom }) { throw AlreadyVoted() }
                return nil
            } catch is SpentBeforeSnapshot {
                return nil
            }
        }
    }

    /// Casts every eligible stake vote on `proposalID` (across all validators,
    /// vintages, and multi-note parts) in one sequential run, syncing through
    /// each landed tx before proving the next so fee-change notes are ready.
    public func castAllStakeVotes(
        proposalID: UInt64,
        options: [WeightedVoteOption],
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> [TxResult] {
        let items = try await stakeVoteItems(proposalID: proposalID)
        let expanded = items.flatMap { Array(repeating: $0, count: max(1, $0.parts)) }
        guard !expanded.isEmpty else {
            throw PrivacyError("Nothing of this stake is left to vote on this proposal.")
        }
        var out: [TxResult] = []
        for (i, item) in expanded.enumerated() {
            onProgress?(i + 1, expanded.count)
            if let last = out.last { try await syncThrough(last) }
            if let r = try await castStakeVote(proposalID: proposalID, item: item, options: options) {
                out.append(r)
            }
        }
        guard !out.isEmpty else {
            throw PrivacyError("Nothing of this stake is left to vote on this proposal.")
        }
        return out
    }

    // MARK: - Groundworks votes

    /// What a stake tx votes in Groundworks with: the split the user chose
    /// (empty: none), the chain's least vote weight (min_position) and the
    /// validator list (each validator's epoch rate, what the chain weighs a
    /// vote at). Read before the wallet lock: chain reads only.
    struct GroundworksContext: Sendable {
        let split: [UInt64: UInt64]
        let min: UInt64
        let list: PrivacyReads.ValidatorList?
        let books: [String: PrivacyReads.VintageBook]?

        static let none = GroundworksContext(split: [:], min: 0, list: nil, books: nil)

        /// The msg's split: the chosen one when an output of `plan` votes.
        func split(for plan: StakePlan) -> [Msg.AllocationWeight] {
            plan.vote || plan.creditVote ? PrivacyWallet.weights(split) : []
        }
    }

    /// A read that fails refuses the tx rather than send it without the
    /// vote (its inputs' tags would cancel the vote held now). A split naming
    /// an option the fund has since removed is refused by the chain: stake
    /// moves go on without it (the Govern tab asks for a new split).
    func groundworksContext() async throws -> GroundworksContext {
        let (local, chosen) = await locked { (store.state.groundworksSplit, store.state.groundworksChosen) }
        var split = local
        if split.isEmpty, !chosen {
            guard let all = try? await reads.groundworksVotes() else {
                throw PrivacyError("could not read the Groundworks votes (to keep any of yours); try again")
            }
            split = await adopt(all)
        }
        guard !split.isEmpty else { return .none }
        if let live = try? await reads.groundworksOptions(), !Set(split.keys).isSubset(of: live) { return .none }
        guard let min = try? await reads.minGroundworksVote(), let list = try? await reads.validators() else {
            throw PrivacyError("could not read what a Groundworks vote needs (to keep yours); try again")
        }
        let books = try? await reads.vintageBooks()
        return GroundworksContext(split: split, min: min, list: list, books: books)
    }

    /// Whether `split` names only options the Groundworks fund still has (nil: unknown).
    public func groundworksSplitLive(_ split: [UInt64: UInt64]) async -> Bool? {
        guard let live = try? await reads.groundworksOptions() else { return nil }
        return Set(split.keys).isSubset(of: live)
    }

    /// Whether an output of `unexposed` derth of `denom` votes: a split is
    /// chosen and the output weighs at least the minimum at its validator's
    /// epoch rate (the chain refuses less).
    static func votes(_ c: GroundworksContext, denom: String, unexposed: UInt64) -> Bool {
        guard !c.split.isEmpty, unexposed > 0, let v = try? parseDerth(denom), let book = c.list?[v] else { return false }
        let vScale = c.books?[denom]?.scale ?? book.scale
        let factor = book.scale >= vScale && book.scale % vScale == 0 ? book.scale / vScale : 1
        return derthValue(unexposed, rate: book.epochRate * Decimal(factor)) >= c.min
    }

    /// The Groundworks split this wallet votes with (empty: none). Every stake
    /// tx carries it to the note it makes.
    public var groundworksSplit: [UInt64: UInt64] { snapshot.groundworksSplit }

    /// One of this wallet's Groundworks votes, as the chain stores it.
    public struct GroundworksVoteView: Sendable, Equatable {
        public let validator: String
        public let derth: UInt64
        /// derth x the validator's epoch rate (0 when a reset made it stale).
        public let weight: UInt64
        public let split: [UInt64: UInt64]
        /// 0 since v1.3.0: a stake vote has no lease, it ends with its vintage.
        public let expiresAt: Int64
        /// Moved-in derth voting pending, counted from `maturesAt` by the chain itself.
        public var pending: UInt64 = 0
        public var maturesAt: Int64 = 0
        /// The voting note's vintage (0 before v1.3.0).
        public var vintage: UInt32 = 0
    }

    /// This wallet's live Groundworks votes: the chain's whole list (never a
    /// query about one tag), matched against our notes' tags.
    public func groundworksVotes() async throws -> [GroundworksVoteView] {
        let all = try await reads.groundworksVotes()
        _ = await adopt(all)
        let mine = await myTags()
        return all.filter { mine.contains($0.tag) }.map {
            GroundworksVoteView(validator: $0.validator, derth: $0.derth, weight: $0.weight, split: $0.splits, expiresAt: $0.splitExpiresAt,
                                pending: $0.pending, maturesAt: $0.maturesAt, vintage: $0.vintage)
        }
    }

    func myTags() async -> Set<Fr> {
        await locked { Set(store.state.stakeNotes.filter(\.spendable).map { PrivacyHash.stakeGW(nk: keys.nk, rho: $0.rho) }) }
    }

    /// The split to vote with: ours, or, when none is chosen here and the
    /// chain holds a vote of ours (cast before a restore or on another
    /// device), that vote's (the latest cast), remembered so the next stake
    /// tx keeps voting rather than cancelling it.
    func adopt(_ all: [PrivacyReads.GroundworksVote]) async -> [UInt64: UInt64] {
        let mine = await myTags()
        return await locked {
            guard !store.state.groundworksChosen, store.state.groundworksSplit.isEmpty else { return store.state.groundworksSplit }
            guard let v = all.filter({ mine.contains($0.tag) && !$0.splits.isEmpty }).max(by: { $0.id < $1.id }) else { return [:] }
            store.mutate { $0.groundworksSplit = v.splits }
            persistNoThrow()
            return v.splits
        }
    }

    /// Votes every validator's stake of ours with `split` (or, empty, stops
    /// voting): a restake per validator, its notes merged into one that
    /// votes (or does not; more restakes while more notes can merge), and
    /// from then on every stake tx carries the split.
    /// Each restake is its own tx, sent in turn: the wallet syncs between
    /// them, so each pays its fee from what the last one left.
    public func castGroundworks(split: [UInt64: UInt64]) async throws -> [TxResult] {
        let c = try await vintageCtx()
        // Refused up front rather than sent without the vote (which would
        // cancel the one held): every option must still be live.
        if !split.isEmpty {
            let live: Set<UInt64>?
            do { live = try await reads.groundworksOptions() } catch {
                throw PrivacyError("could not read the Groundworks options; try again")
            }
            if let live, !Set(split.keys).isSubset(of: live) {
                throw PrivacyError("an option in this split has been removed from the fund; choose another split")
            }
        }
        // Per live vintage (one asset a proof): a retired vintage neither votes nor restakes.
        var validators = await locked { () -> [String] in
            noteVintages(c)
            return Set(store.state.stakeNotes.filter { $0.spendable && Vintage.parse($0.denom) != nil && Self.isLive($0.denom, c) }.map(\.denom)).sorted()
        }
        // A validator whose stake is too small to vote is skipped (a restake
        // there would only cost a fee), unless a note there holds a vote to cancel.
        if !split.isEmpty {
            guard let min = try? await reads.minGroundworksVote(), let list = try? await reads.validators() else {
                throw PrivacyError("could not read what a Groundworks vote needs; try again")
            }
            let books = try? await reads.vintageBooks()
            let gw = GroundworksContext(split: split, min: min, list: list, books: books)
            let all = try await reads.groundworksVotes()
            let mine = await myTags()
            // The vintages whose notes hold a vote (a vote names its validator, not its vintage's denom).
            let voted = Set(all.map(\.tag)).intersection(mine)
            let held: Set<String> = await locked {
                Set(store.state.stakeNotes.filter { $0.spendable && voted.contains(PrivacyHash.stakeGW(nk: keys.nk, rho: $0.rho)) }.map(\.denom))
            }
            let can: [String] = await locked {
                validators.filter { d in
                    Self.votes(gw, denom: d, unexposed: spendableStake(d).reduce(UInt64(0)) { PrivateMsgs.saturatingAdd($0, $1.amount) })
                }
            }
            guard !can.isEmpty || validators.isEmpty else {
                throw PrivacyError("the stake at each validator is below the least a Groundworks vote may weigh")
            }
            validators = validators.filter { can.contains($0) || held.contains($0) }
        }
        // Saved only once nothing refuses: a refused cast leaves the split as it was.
        try await locked {
            store.mutate { $0.groundworksSplit = split; $0.groundworksChosen = true }
            try store.save()
        }
        var out: [TxResult] = []
        for denom in validators {
            // A restake merges two notes: again while more can merge, so all of it votes.
            for _ in 0 ..< 8 {
                out.append(try await revote(denom: denom, c))
                try await syncThrough(out.last!)
                if await mergeableStake(denom) < 2 { break }
            }
            // Notes no merge reaches (two labelled notes never pair) still
            // holding another split: each respent alone, so none keeps it.
            let all = try await reads.groundworksVotes()
            let stale: [OwnedStakeNote] = await locked {
                spendableStake(denom).filter { n in
                    let tag = PrivacyHash.stakeGW(nk: keys.nk, rho: n.rho)
                    return all.contains { $0.tag == tag && $0.splits != split }
                }
            }
            for n in stale {
                out.append(try await revote(denom: denom, c, only: n))
                try await syncThrough(out.last!)
            }
        }
        return out
    }

    /// How many of our notes of `denom` the next restake would spend.
    func mergeableStake(_ denom: String) async -> Int {
        (try? await locked {
            let d = try await debtView(spendableStake(denom))
            return StakeSelection.merge(spendableStake(denom)) { Self.freeOf($0, d) }.count
        }) ?? 0
    }

    /// Respends our notes at `validator` onto one (merging up to two), voting
    /// with the chosen split when it weighs enough: a vote cast, changed,
    /// renewed or (no split) cancelled.
    public func revote(validator: String, only: OwnedStakeNote? = nil) async throws -> TxResult {
        let c = try await vintageCtx()
        var denom = only?.denom ?? ""
        if denom.isEmpty { denom = await locked { liveDenoms(validator, c).last } ?? Self.stakeDenom(validator, c?.current ?? 0, c) }
        return try await revote(denom: denom, c, only: only)
    }

    /// `revote` of one vintage's notes.
    func revote(denom: String, _ c: VintageCtx?, only: OwnedStakeNote? = nil) async throws -> TxResult {
        let mx = await maxActions()
        let gw = try await groundworksContext()
        guard let validator = Self.stakeKey(denom, c)?.validator else { throw PrivacyError("not a derth note") }
        try require(!Self.isRetired(denom, c), "this stake has retired: a retired vintage does not vote")
        return try await locked {
            let d = try await debtView(spendableStake(denom))
            let ins = only.map { n in spendableStake(denom).filter { $0.position == n.position } }
                ?? StakeSelection.merge(spendableStake(denom)) { Self.freeOf($0, d) }
            try require(!ins.isEmpty, "no stake at this validator")
            let stake = try laneA(denom, spends: ins, vIn: 0, vOut: 0, d, gw: gw)
            return try await run(Act(kind: .restake, counterparty: validator)) { fee in
                Assembled(bundles: [try self.feeBundle(fee, maxActions: mx)], stake: stake) { bs, sp, _ in
                    MsgRestake(bundle: bs[0], validator: validator, stake: sp!, groundworksSplit: gw.split(for: stake),
                               vintage: Self.msgVintage(denom, c))
                }
            }
        }
    }

}
