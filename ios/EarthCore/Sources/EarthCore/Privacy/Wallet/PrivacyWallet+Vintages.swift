import BigInt
import Foundation

extension PrivacyWallet {
    // MARK: stake vintages (v1.3.0)

    /// The vintage context the wallet last read (its base), with the current
    /// month the later of the one read and the device clock's: what screens
    /// and the reminders go by between reads. Nil while no base is known (a
    /// chain before vintages, or never read): every note is then live.
    public var localVintages: VintageCtx? { Self.localCtx(base: store.state.vintageBase, current: store.state.vintageCurrent, now: now()) }

    static func localCtx(base: UInt32, current: UInt32, now: Int64) -> VintageCtx? {
        guard Vintage.valid(base) else { return nil }
        let device = Vintage.monthOf(now)
        let cur = Vintage.valid(device) && Vintage.index(device) > Vintage.index(current) ? device : current
        return Vintage.valid(cur) ? VintageCtx(base: base, current: cur) : nil
    }

    /// The chain's vintages now (Query/VintageInfo; nil before v1.3.0), read
    /// before the wallet's lock and remembered (`noteVintages`) under it.
    func vintageCtx() async throws -> VintageCtx? {
        do { return try await reads.vintageContext() } catch {
            throw PrivacyError("could not read the chain's stake vintages; try again")
        }
    }

    func noteVintages(_ c: VintageCtx?) {
        guard let c, store.state.vintageBase != c.base || store.state.vintageCurrent != c.current else { return }
        store.mutate { $0.vintageBase = c.base; $0.vintageCurrent = c.current }
        persistNoThrow()
    }

    /// `validator`'s denom for vintage `month` (before vintages: the unsuffixed one).
    public static func stakeDenom(_ validator: String, _ month: UInt32, _ c: VintageCtx?) -> String {
        c.map { $0.denom(validator, month) } ?? derthDenom(validator)
    }

    /// A held denom's validator and month (the base month for the unsuffixed form; 0 before vintages).
    public static func stakeKey(_ denom: String, _ c: VintageCtx?) -> (validator: String, month: UInt32)? {
        guard let p = Vintage.parse(denom) else { return nil }
        return (p.valoper, c?.resolve(p.month) ?? p.month)
    }

    /// The vintage a msg on `denom`'s notes names: its month, always explicit
    /// on a v1.3.0 chain (never 0, which the sighash tells apart); 0 before.
    static func msgVintage(_ denom: String, _ c: VintageCtx?) -> UInt32 { c == nil ? 0 : stakeKey(denom, c)?.month ?? 0 }

    /// Whether `denom` earns, merges, moves and votes (a live vintage; every one before vintages).
    public static func isLive(_ denom: String, _ c: VintageCtx?) -> Bool {
        guard let c, let k = stakeKey(denom, c) else { return true }
        return c.live(k.month)
    }

    public static func isRetired(_ denom: String, _ c: VintageCtx?) -> Bool {
        guard let c, let k = stakeKey(denom, c) else { return false }
        return c.retired(k.month)
    }

    /// Our derth denoms at `validator` that are live, oldest vintage first.
    func liveDenoms(_ validator: String, _ c: VintageCtx?) -> [String] {
        let ds = Set(store.state.stakeNotes.filter { $0.spendable && Self.stakeKey($0.denom, c)?.validator == validator && Self.isLive($0.denom, c) }.map(\.denom))
        return ds.sorted { (Self.stakeKey($0, c)?.month ?? 0, $0) < (Self.stakeKey($1, c)?.month ?? 0, $1) }
    }

    /// Spendable notes of every live vintage at `validator`.
    func liveStake(_ validator: String, _ c: VintageCtx?) -> [OwnedStakeNote] {
        store.state.stakeNotes.filter { $0.spendable && Self.stakeKey($0.denom, c)?.validator == validator && Self.isLive($0.denom, c) }
    }


    // MARK: check-ins and retired withdrawals (v1.3.0)

    /// The chain's vintages, refused before v1.3.0 (nothing there to check in or withdraw).
    func requireVintages() async throws -> VintageCtx {
        guard let c = try await vintageCtx() else { throw PrivacyError("this chain has no stake vintages yet") }
        return c
    }

    /// A vintage of ours a check-in moves into the current one: a live
    /// vintage before the current month holding derth that may move now.
    public struct CheckInItem: Sendable, Equatable {
        public let validator: String
        public let month: UInt32
        public let denom: String
        /// What one check-in moves now (up to two notes; moved-in derth whose window is open stays).
        public let derth: UInt64
        public let retiresAt: Int64
    }

    /// Every check-in this wallet can make now, oldest vintage first.
    public func checkInItems() async throws -> [CheckInItem] {
        let c = try await vintageCtx()
        return try await locked {
            noteVintages(c)
            guard let c else { return [] }
            let ds = Set(store.state.stakeNotes.filter { n in
                n.spendable && Self.stakeKey(n.denom, c).map { c.live($0.month) && Vintage.index($0.month) < Vintage.index(c.current) } ?? false
            }.map(\.denom))
            var out: [CheckInItem] = []
            for denom in ds {
                let k = Self.stakeKey(denom, c)!
                let notes = spendableStake(denom)
                let d = try await debtView(notes)
                let moves = StakeSelection.merge(notes) { Self.freeOf($0, d) }.reduce(UInt64(0)) { Snapshot.satAdd63($0, Self.freeOf($1, d)) }
                if moves > 0 { out.append(CheckInItem(validator: k.validator, month: k.month, denom: denom, derth: moves, retiresAt: Vintage.retiresAt(k.month))) }
            }
            return out.sorted { ($0.month, $0.denom) < ($1.month, $1.denom) }
        }
    }

    /// Checks `denom`'s stake in (MsgCheckIn): what up to two of its notes
    /// may move now leaves the old vintage (lane A; a note whose moved-in
    /// exposure is still in its window keeps the exposure there, labelled,
    /// and moves the rest) and is credited, unlabelled, to the validator's
    /// current vintage, merged into our unlabelled note there or a new one.
    /// The Groundworks split carries to both outputs. Nothing moves in
    /// x/staking; the stake earns and votes for another year. A fee.
    public func checkIn(denom: String) async throws -> TxResult {
        let mx = await maxActions()
        let gw = try await groundworksContext()
        let c = try await requireVintages()
        return try await locked {
            noteVintages(c)
            guard let k = Self.stakeKey(denom, c) else { throw PrivacyError("not a derth note") }
            try require(!c.retired(k.month), "this stake has retired: it earns nothing and can only be withdrawn")
            try require(Vintage.index(k.month) < Vintage.index(c.current), "this stake is in the current month's vintage already")
            let notes = spendableStake(denom)
            let d = try await debtView(notes)
            let ins = StakeSelection.merge(notes) { Self.freeOf($0, d) }
            let amount = ins.reduce(UInt64(0)) { Snapshot.satAdd63($0, Self.freeOf($1, d)) }
            guard amount > 0 else {
                throw PrivacyError(Self.lockedText(notes, d) ?? (notes.isEmpty ? "nothing to check in" : "nothing here can move now"))
            }
            let current = Self.stakeDenom(k.validator, c.current, c)
            let vBooks = try? await reads.vintageBooks()
            let bookScale = (try? await reads.validators().of(k.validator))?.scale ?? 1
            let fromScale = vBooks?[denom]?.scale ?? 1
            let toScale = vBooks?[current]?.scale ?? bookScale
            let ratio = toScale >= fromScale && toScale % fromScale == 0 ? toScale / fromScale : 1
            let (creditAmt, overflow) = amount.multipliedReportingOverflow(by: ratio)
            try require(!overflow && creditAmt <= UInt64(Int64.max), "check-in scaled derth exceeds one note")
            let target = creditTarget(current)
            let credit = try StakePlan.checkInCredit(keys, denom: current, spend: target, path: target.map { store.stakeTree.path($0.position) }, vIn: creditAmt)
            let stake = try laneA(denom, spends: ins, vIn: 0, vOut: amount, d, credit: credit, gw: gw)
            return try await run(Act(kind: .checkIn, counterparty: k.validator)) { fee in
                Assembled(bundles: [try self.feeBundle(fee, maxActions: mx)], stake: stake) { bs, sp, _ in
                    MsgCheckIn(bundle: bs[0], validator: k.validator, fromVintage: k.month, amount: amount, stake: sp!,
                               groundworksSplit: gw.split(for: stake), creditVintage: c.current)
                }
            }
        }
    }

    /// Checks in everything that can be now, one tx each (each its own fee),
    /// sent in turn on the one confirmation: the wallet syncs between them,
    /// so each pays from what the last one left. Again while a vintage still
    /// has notes (more than two), at most eight rounds.
    public func checkInAll() async throws -> [TxResult] {
        var out: [TxResult] = []
        var stalled = Set<String>()
        for _ in 0 ..< 8 {
            guard let item = try await checkInItems().first(where: { !stalled.contains($0.denom) }) else { break }
            let before = spendableCount(item.denom)
            out.append(try await checkIn(denom: item.denom))
            try await syncThrough(out.last!)
            let after = spendableCount(item.denom)
            if after >= before { stalled.insert(item.denom) }
        }
        return out
    }

    /// How many spendable stake notes of `denom` remain.
    func spendableCount(_ denom: String) -> Int { snapshot.stakeNotes.filter { $0.spendable && $0.denom == denom }.count }

    /// A retired vintage's withdrawal, for its confirm sheet: `derth` (up to
    /// two notes, a cleared label's retained part included) of `denom` paid
    /// as `value` uerth, its pro-rata share of what the vintage held when it
    /// retired (less any slash since), at `paidAt` (the chain's
    /// expected_completion; 0: the next block, the held payout having
    /// matured). A share past one note's value (2^63-1) is withdrawn in
    /// `parts` txs, each its own fee (the chain refuses a larger one, 1103).
    ///
    /// A retiring vintage (past its retirement, its value not booked until
    /// the next epoch end) is quoted too, at the validator's live rate (it
    /// still earns), with `withdrawFrom` that epoch end: nothing can be sent
    /// on it until then.
    public struct WithdrawQuote: Sendable, Equatable {
        public let validator: String
        public let month: UInt32
        public let denom: String
        public let derth: UInt64
        public let value: UInt64
        public let paidAt: Int64
        public let retiredAt: Int64
        /// Retiring: about when it can be withdrawn (unix seconds); 0: it can be now.
        public var withdrawFrom: Int64 = 0
        /// How many txs the withdrawal takes (1 unless its share is past one note's value).
        public var parts: Int = 1

        public var retiring: Bool { withdrawFrom > 0 }
    }

    public func quoteWithdraw(denom: String) async throws -> WithdrawQuote {
        let c = try await requireVintages()
        guard let k = Self.stakeKey(denom, c), c.retired(k.month) else { throw PrivacyError("this stake has not retired: it can be unstaked") }
        guard let books = try await reads.vintageBooks() else { throw PrivacyError("this chain has no stake vintages yet") }
        guard let q = try await withdrawQuote(denom, c, books) else {
            throw PrivacyError("the chain has not booked this vintage's retirement yet; try again in a few minutes")
        }
        if q.retiring {
            throw PrivacyError("this stake is retiring: it can be withdrawn from \(Self.dateText(UInt64(q.withdrawFrom)))")
        }
        try require(q.derth > 0, "nothing here can be withdrawn now")
        return q
    }

    /// A withdrawal's quote for every retired or retiring vintage this
    /// wallet holds, from one whole read of Query/VintageBooks (nil: a chain
    /// before vintages; a vintage the chain does not list is left out).
    public func retiredStake() async throws -> [WithdrawQuote]? {
        guard let c = try await vintageCtx() else { return nil }
        let held = await locked { () -> [String] in
            noteVintages(c)
            return Set(store.state.stakeNotes.filter { $0.spendable && Self.isRetired($0.denom, c) }.map(\.denom)).sorted()
        }
        guard !held.isEmpty else { return [] }
        guard let books = try await reads.vintageBooks() else { return nil }
        var out: [WithdrawQuote] = []
        for d in held { if let q = try await withdrawQuote(d, c, books), q.derth > 0 { out.append(q) } }
        return out
    }

    func withdrawQuote(_ denom: String, _ c: VintageCtx, _ books: [String: PrivacyReads.VintageBook]) async throws -> WithdrawQuote? {
        guard let k = Self.stakeKey(denom, c), let b = books[Vintage.denom(k.validator, k.month, base: c.base)] else { return nil }
        let derth = try await locked { () -> UInt64 in
            let notes = spendableStake(denom)
            let d = try await debtView(notes)
            return StakeSelection.merge(notes) { Self.freeOf($0, d) }.reduce(UInt64(0)) { Snapshot.satAdd63($0, Self.freeOf($1, d)) }
        }
        switch b.state {
        case .live:
            return nil
        case .retiring:
            // Still in the validator's book, earning at its live rate until the epoch end books it.
            let book = try? await reads.validators().of(k.validator)
            let factor = book.map { $0.scale >= b.scale && $0.scale % b.scale == 0 ? $0.scale / b.scale : 1 } ?? 1
            let value = book.map { $0.supply > 0 ? BigUInt(derth) * BigUInt(factor) * $0.backing / $0.supply : 0 } ?? 0
            return WithdrawQuote(validator: k.validator, month: k.month, denom: denom, derth: derth,
                                 value: UInt64(Swift.min(value, BigUInt(Int64.max))), paidAt: b.expectedCompletion, retiredAt: 0,
                                 withdrawFrom: max(1, b.withdrawFrom))
        case .retired:
            guard b.remainingSupply > 0 else { return nil }
            let parts = Self.withdrawalParts(derth, b)
            let value = parts.reduce(UInt64(0)) { Snapshot.satAdd63($0, b.value($1) ?? 0) }
            return WithdrawQuote(validator: k.validator, month: k.month, denom: denom, derth: derth, value: value,
                                 paidAt: b.expectedCompletion, retiredAt: b.retiredAt, parts: max(1, parts.count))
        }
    }

    /// `derth` of `b` as withdrawals each paying at most one note's value
    /// (the chain's 1103 otherwise), largest first. Pro rata, so a part's
    /// value does not depend on the order.
    static func withdrawalParts(_ derth: UInt64, _ b: PrivacyReads.VintageBook) -> [UInt64] {
        guard derth > 0 else { return [] }
        let most = b.maxWithdrawal
        guard most > 0, most < derth else { return [derth] }
        var out: [UInt64] = []
        var left = derth
        while left > 0, out.count < 64 {
            let p = min(left, most)
            out.append(p)
            left -= p
        }
        return out
    }

    /// Withdraws a retired vintage's stake (MsgUndelegate naming the
    /// retired month): the proof spends the notes into a zero note (or, for
    /// a withdrawal in parts, the change back; no split, no vote: the chain
    /// refuses either), and the chain splits their share off the vintage's
    /// held payout to a fresh pool note of ours, minted at the payout's
    /// maturity, or in the next block once matured. Remembered like an
    /// undelegation until the note arrives. A share past one note's value
    /// goes in parts, one tx each, syncing between them; the last tx is
    /// returned (or the first that failed).
    public func withdrawRetired(_ q: WithdrawQuote) async throws -> TxResult {
        try require(!q.retiring, "this stake is retiring: it can be withdrawn from \(Self.dateText(UInt64(q.withdrawFrom)))")
        var left = q.derth
        var r: TxResult?
        for i in 0 ..< max(1, q.parts) + 1 {
            guard left > 0 else { break }
            if i > 0, let last = r { try await syncThrough(last) }
            var part = left
            if q.parts > 1 {
                // Each part sized from the vintage as it is now.
                let c = try await requireVintages()
                if let b = try await reads.vintageBooks()?[Vintage.denom(q.validator, q.month, base: c.base)], b.state == .retired {
                    part = Self.withdrawalParts(left, b).first ?? left
                }
            }
            let res = try await withdrawPart(q, amount: part, expectFree: i == 0 ? left : nil)
            r = res
            guard res.code == 0 else { break }
            left -= part
        }
        guard let r else { throw PrivacyError("nothing here can be withdrawn now") }
        return r
    }

    /// One withdrawal tx of `amount` derth of `q.denom`, its notes' free
    /// derth having to be `expectFree` still (the first part: else the sheet is stale).
    func withdrawPart(_ q: WithdrawQuote, amount: UInt64, expectFree: UInt64?) async throws -> TxResult {
        let mx = await maxActions()
        let c = try await requireVintages()
        let r = try await locked { () -> TxResult in
            noteVintages(c)
            guard let k = Self.stakeKey(q.denom, c), c.retired(k.month) else { throw PrivacyError("this stake has not retired") }
            let notes = spendableStake(q.denom)
            let d = try await debtView(notes)
            let ins = StakeSelection.merge(notes) { Self.freeOf($0, d) }
            let free = ins.reduce(UInt64(0)) { Snapshot.satAdd63($0, Self.freeOf($1, d)) }
            if expectFree.map({ free != $0 }) ?? false || amount > free { throw QuoteChanged(message: "this stake changed since the sheet was shown; review it again") }
            let stake = try laneA(q.denom, spends: ins, vIn: 0, vOut: amount, d)
            let payout = try mint(Self.fee)
            let pc = payout.pc
            let started = now()
            let due: Int64 = q.paidAt > 0
                ? Handles.satAdd(q.paidAt, Self.payoutMarginSeconds)
                : Handles.satAdd(started, Self.payoutMarginSeconds)
            store.mutate { s in if let rho = payout.note?.rho { s.activity.expect(rho, .unbondingPayout) } }
            return try await run(Act(kind: .withdrawStake, counterparty: k.validator), accepted: { [self] hash, timeout in
                recordUnbond(PendingUnbond(txHash: hash, validator: k.validator, derth: amount, pc: pc, startedAt: started, until: timeout,
                                           dueBy: due))
            }, rejected: { [self] hash in
                dropUnbond(hash)
            }) { fee in
                Assembled(bundles: [try self.feeBundle(fee, maxActions: mx)], stake: stake) { bs, sp, _ in
                    MsgShieldedUndelegate(bundle: bs[0], validator: k.validator, amount: amount, stake: sp!, pc: pc.bytes,
                                          ciphertext: payout.ciphertext, vintage: k.month)
                }
            }
        }
        await confirmUnbond(r)
        return r
    }

    /// A unix time as the wallet shows it in a sentence: "2026-10-25 14:03 UTC".
    public static func dateText(_ unix: UInt64) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm 'UTC'"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(min(unix, 253_402_300_799))))
    }

}
