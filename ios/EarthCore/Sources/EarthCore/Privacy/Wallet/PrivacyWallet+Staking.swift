import BigInt
import Foundation

extension PrivacyWallet {
    // MARK: - private staking (owner-locked stake notes)

    public static func derthDenom(_ valoper: String) -> String { "\(derthPrefix)\(valoper)" }
    public static func lpDenom(_ poolID: UInt64) -> String { "\(lpPrefix)\(poolID)" }

    /// The validator a derth denom (either vintage form) is at.
    public static func parseDerth(_ denom: String) throws -> String {
        guard let p = Vintage.parse(denom) else { throw PrivacyError("not a derth note") }
        return p.valoper
    }


    /// The stake tree's latest root: every stake proof's anchor, the empty
    /// tree's root before the first note (the chain records it at its first
    /// block, and a first delegation pads its input against it).
    func stakeAnchor() -> Fr { store.stakeTree.root() }

    /// Stake notes of `denom` this wallet can spend now.
    func spendableStake(_ denom: String) -> [OwnedStakeNote] {
        store.state.stakeNotes.filter { $0.spendable && $0.denom == denom }
    }

    /// The chain's slash debt now (Query/DebtTree, ORCHARD_DESIGN 8.7): its
    /// root and size, the label window and the clear_before a proof may name,
    /// and the rows (`tree`) when a label is cleared or voted, read whole
    /// (the indexer's stream, else the chain's pages) and checked against
    /// `root`: nothing asked names a move of this wallet.
    public struct DebtView: Sendable {
        public let root: Fr
        public let size: UInt64
        public let windowSeconds: UInt64
        public let clearBefore: UInt64
        let tree: DebtTree?

        /// Whether `l`'s window has closed: a proof naming `clearBefore` clears it.
        public func clearable(_ l: StakeLabel) -> Bool { l.moveTime < clearBefore }

        /// What `l`'s exposure is worth now: its row's retained, or all of it when the move was never slashed.
        public func retained(_ l: StakeLabel) -> UInt64 { min(tree?.retainedOf(l.moveKey) ?? l.exposed, l.exposed) }
    }

    /// Reads the chain's debt view (one page of Query/DebtTree: its root,
    /// window and clear_before), with the rows when `rows` says a label of
    /// `notes` needs them (a closed window to clear, or `always`).
    func debtView(_ notes: [OwnedStakeNote] = [], always: Bool = false) async throws -> DebtView {
        let p = try await reads.debtTree(start: 0, limit: 1)
        try require(p.size < Merkle.capacity, "debt tree size \(p.size)")
        try require(p.windowSeconds <= UInt64(PrivacyQueries.maxDurationSeconds), "label window \(p.windowSeconds)")
        if p.windowSeconds > 0, store.state.labelWindowSeconds != p.windowSeconds {
            store.mutate { $0.labelWindowSeconds = p.windowSeconds }
            persistNoThrow()
        }
        let need = notes.contains { n in n.label.map { always || $0.moveTime < p.clearBefore } ?? false }
        let tree = need ? try await debtTreeAt(root: p.root, size: p.size) : nil
        return DebtView(root: p.root, size: p.size, windowSeconds: p.windowSeconds, clearBefore: p.clearBefore, tree: tree)
    }

    static let debtPage = 1000
    static let lcdDebtPage = 1000

    /// The debt tree whose root is `root` (`size` leaves, sentinel included):
    /// the indexer's whole stream first, the chain's own pages when it does
    /// not rebuild `root` (an indexer behind, or lying).
    func debtTreeAt(root: Fr, size: UInt64) async throws -> DebtTree {
        if let t = debtTrees.first(where: { $0.root == root }) { return t.tree }
        try require(size <= UInt64(Int.max), "debt tree size \(size)")
        let n = Int(size > 0 ? size - 1 : 0)
        for chainOnly in [false, true] {
            guard let rows = try? await (chainOnly ? lcdDebtRows(n) : indexerDebtRows(n)) else { continue }
            if let t = try? DebtTree(rows), t.root() == root {
                debtTrees.append((root, t))
                if debtTrees.count > 2 { debtTrees.removeFirst() }
                return t
            }
        }
        throw PrivacyError("the slash debt rows served do not rebuild the chain's debt root; sync and try again")
    }

    /// The first `n` debt rows from the indexer's stream (aligned pages from leaf 0; the sentinel is never a row).
    func indexerDebtRows(_ n: Int) async throws -> [(key: Fr, retained: UInt64)] {
        var out: [(key: Fr, retained: UInt64)] = []
        var from: UInt64 = 0
        while out.count < n {
            let page = try await indexer.debtRows(fromIndex: from, limit: Self.debtPage)
            guard page.rows.count <= Self.debtPage else {
                throw WalletSync.Inconsistent(message: "the indexer sent \(page.rows.count) debt rows in a page of \(Self.debtPage)")
            }
            for r in page.rows {
                guard r.index == UInt64(out.count) + 1 else { throw WalletSync.Inconsistent(message: "debt row \(r.index) out of order") }
                if out.count >= n { break }
                out.append((r.key, r.retained))
            }
            if page.rows.isEmpty { break }
            from += UInt64(Self.debtPage)
        }
        try require(out.count == n, "only \(out.count) of the chain's \(n) debt rows were served")
        return out
    }

    /// The first `n` debt rows from the chain's Query/DebtTree pages.
    func lcdDebtRows(_ n: Int) async throws -> [(key: Fr, retained: UInt64)] {
        var out: [(key: Fr, retained: UInt64)] = []
        while out.count < n {
            let page = try await reads.debtTree(start: UInt64(out.count), limit: min(n - out.count, Self.lcdDebtPage))
            if page.rows.isEmpty { break }
            out.append(contentsOf: page.rows.prefix(min(Self.lcdDebtPage, n - out.count)))
        }
        try require(out.count == n, "only \(out.count) of the chain's \(n) debt rows were served")
        return out
    }

    /// The label window as last read (0: never): for showing when moved stake may move again.
    public var labelWindowSeconds: UInt64 { store.state.labelWindowSeconds }

    /// When `l`'s exposure may leave its note (unix seconds): after move_time + the label window.
    public static func movableAfter(_ l: StakeLabel, windowSeconds: UInt64) -> UInt64 { PrivateMsgs.saturatingAdd(l.moveTime, windowSeconds) }

    /// What `n` may give up now (ORCHARD_DESIGN 8.7): its amount; for a
    /// labelled note with its window open, the amount less the exposure (the
    /// exposure stays in place); with the window closed, less the exposure
    /// plus what it retains (the proof clears it).
    static func freeOf(_ n: OwnedStakeNote, _ d: DebtView) -> UInt64 {
        guard let l = n.label else { return n.amount }
        return d.clearable(l) ? n.amount - l.exposed + d.retained(l) : n.amount - l.exposed
    }

    /// Why a move of exposed stake waits: the earliest date one of `notes`' open labels frees its exposure.
    static func lockedText(_ notes: [OwnedStakeNote], _ d: DebtView) -> String? {
        guard let until = notes.compactMap(\.label).filter({ !d.clearable($0) }).map({ movableAfter($0, windowSeconds: d.windowSeconds) }).min()
        else { return nil }
        return "moved stake can move again after \(dateText(until)): until then a slash of the validator it left can still reach it, so it stays where it is (the rest of this stake moves freely)"
    }

    /// One vintage of a validator's stake as this wallet holds it (one note
    /// per vintage as a rule; v1.3.0).
    public struct StakeVintage: Sendable, Equatable {
        public let denom: String
        /// YYYYMM (0: a chain before vintages).
        public let month: UInt32
        public let derth: UInt64
        /// derth that may leave now; moved-in derth whose window is open, and when the first of it may move again.
        public let free: UInt64
        public let locked: UInt64
        public let lockedUntil: UInt64?
        public let notes: Int
        /// Whether two of its notes can merge now (at most one labelled).
        public let mergeable: Bool
        /// When it retires (unix seconds; 0 unknown), and whether it has: then it earns nothing and can only be withdrawn.
        public let retiresAt: Int64
        public let retired: Bool

        public init(denom: String, month: UInt32, derth: UInt64, free: UInt64, locked: UInt64, lockedUntil: UInt64?, notes: Int,
                    mergeable: Bool, retiresAt: Int64, retired: Bool) {
            self.denom = denom; self.month = month; self.derth = derth; self.free = free; self.locked = locked
            self.lockedUntil = lockedUntil; self.notes = notes; self.mergeable = mergeable; self.retiresAt = retiresAt; self.retired = retired
        }

        /// Whether a check-in is due: it retires within `Vintage.checkInLeadSeconds` of `now` and has not yet passed retirement.
        public func dueSoon(_ now: Int64) -> Bool {
            !retired && retiresAt > 0 && now < retiresAt && now >= retiresAt - Vintage.checkInLeadSeconds
        }
    }

    /// One validator's stake as this wallet holds it. `derth`, `free`,
    /// `locked` and `notes` count its live vintages (one rate per validator);
    /// retired vintages are only `retired`.
    public struct StakeHolding: Sendable, Equatable {
        public let validator: String
        /// derth held (every spendable note of a live vintage).
        public let derth: UInt64
        /// derth that may leave now (what undelegating, locking or moving can take).
        public let free: UInt64
        /// Moved-in derth whose window is open, and when the first of it may move again (nil: none).
        public let locked: UInt64
        public let lockedUntil: UInt64?
        /// Notes held here: more than one can be merged (`restake`).
        public let notes: Int
        /// Whether two of them can merge now (one vintage, at most one labelled).
        public let mergeable: Bool
        /// Its live vintages, oldest first, and its retired ones (withdraw only).
        public var vintages: [StakeVintage] = []
        public var retired: [StakeVintage] = []

        public init(validator: String, derth: UInt64, free: UInt64, locked: UInt64, lockedUntil: UInt64?, notes: Int, mergeable: Bool,
                    vintages: [StakeVintage] = [], retired: [StakeVintage] = []) {
            self.validator = validator; self.derth = derth; self.free = free; self.locked = locked; self.lockedUntil = lockedUntil
            self.notes = notes; self.mergeable = mergeable; self.vintages = vintages; self.retired = retired
        }

        /// The most one undelegation or move takes: one vintage's free derth (a msg spends one vintage).
        public var maxLeave: UInt64 { vintages.isEmpty ? free : vintages.map(\.free).max() ?? 0 }
    }

    /// This wallet's stake per validator, each vintage apart. The chain's
    /// debt view is read only when a label is held; without it a closed
    /// window counts as still open (nothing is shown as movable that is
    /// not). The chain's vintages are read first (a failed read keeps the
    /// last ones).
    public func stakeHoldings() async -> [StakeHolding] {
        let fresh = try? await reads.vintageContext()
        return await locked {
            noteVintages(fresh ?? nil)
            let c = localVintages
            let notes = store.state.stakeNotes.filter { $0.spendable && Vintage.parse($0.denom) != nil }
            let view = notes.contains { $0.label != nil } ? try? await debtView(notes) : nil
            let window = view?.windowSeconds ?? store.state.labelWindowSeconds
            func vintage(_ denom: String, _ ns: [OwnedStakeNote]) -> StakeVintage {
                let open = ns.compactMap(\.label).filter { l in view.map { !$0.clearable(l) } ?? true }
                let month = Self.stakeKey(denom, c)?.month ?? 0
                return StakeVintage(
                    denom: denom, month: month,
                    derth: ns.reduce(UInt64(0)) { Snapshot.satAdd63($0, $1.amount) },
                    free: ns.reduce(UInt64(0)) { acc, n in Snapshot.satAdd63(acc, view.map { Self.freeOf(n, $0) } ?? (n.amount - (n.label?.exposed ?? 0))) },
                    locked: open.reduce(UInt64(0)) { Snapshot.satAdd63($0, $1.exposed) },
                    lockedUntil: open.map { Self.movableAfter($0, windowSeconds: window) }.min(),
                    notes: ns.count, mergeable: ns.count >= 2 && ns.contains { $0.label == nil },
                    retiresAt: c != nil && Vintage.valid(month) ? Vintage.retiresAt(month) : 0,
                    retired: Self.isRetired(denom, c))
            }
            let byValidator = Dictionary(grouping: notes) { Self.stakeKey($0.denom, c)!.validator }
            return byValidator.keys.sorted().map { v in
                let vs = Dictionary(grouping: byValidator[v]!, by: \.denom).map { vintage($0.key, $0.value) }
                    .sorted { ($0.month, $0.denom) < ($1.month, $1.denom) }
                let live = vs.filter { !$0.retired }
                return StakeHolding(
                    validator: v,
                    derth: live.reduce(UInt64(0)) { Snapshot.satAdd63($0, $1.derth) },
                    free: live.reduce(UInt64(0)) { Snapshot.satAdd63($0, $1.free) },
                    locked: live.reduce(UInt64(0)) { Snapshot.satAdd63($0, $1.locked) },
                    lockedUntil: live.compactMap(\.lockedUntil).min(),
                    notes: live.reduce(0) { $0 + $1.notes },
                    mergeable: live.contains(where: \.mergeable),
                    vintages: live, retired: vs.filter(\.retired))
            }
        }
    }

    /// When the oldest live vintage holding our stake retires (unix seconds;
    /// 0: none, or a chain before vintages): the check-in reminder's date.
    public static func checkInBy(_ holdings: [StakeHolding]) -> Int64 {
        holdings.flatMap(\.vintages).filter { $0.derth > 0 && $0.retiresAt > 0 }.map(\.retiresAt).min() ?? 0
    }

    /// The clear_before and debt root every stake proof names (also when it
    /// clears nothing, so a clearing proof looks like any other), and the
    /// clear of `l` when its window has closed.
    static func clearOf(_ l: StakeLabel?, _ d: DebtView) throws -> StakePlan.Clear {
        if d.clearBefore == 0 { return .none }
        guard let l, d.clearable(l) else { return StakePlan.Clear(clearBefore: d.clearBefore, debtRoot: d.root) }
        guard let w = d.tree?.witness(l.moveKey), let r = w.retained(key: l.moveKey, exposed: l.exposed, root: d.root) else {
            throw PrivacyError("the debt tree does not read this stake's move")
        }
        return StakePlan.Clear(clearBefore: d.clearBefore, debtRoot: d.root, witness: w, retained: r)
    }

    /// Lane A of `denom`: `spends` (at most one labelled) merged with `vIn`
    /// less `vOut` into one note back to us (the change, or a zero note), the
    /// label kept or cleared (`clearOf`).
    func laneA(_ denom: String, spends: [OwnedStakeNote], vIn: UInt64, vOut: UInt64, _ d: DebtView,
                       credit: StakePlan.Credit? = nil, gw: GroundworksContext = .none) throws -> StakePlan {
        let l = spends.compactMap(\.label).first
        let clear = try Self.clearOf(l, d)
        var amount = BigUInt(try Self.sum(spends))
        if clear.clears, let l { amount = amount - BigUInt(l.exposed) + BigUInt(clear.retained) }
        amount += BigUInt(vIn)
        try require(amount >= BigUInt(vOut), "insufficient stake")
        amount -= BigUInt(vOut)
        try require(amount <= BigUInt(Int64.max), "a stake note holds at most 2^63-1")
        let out = try StakePlan.out(keys, denom: denom, amount: UInt64(amount), label: clear.clears ? nil : l)
        // A split chosen: each output votes with it, when it weighs enough
        // (its exposure included: it votes pending and counts once its move's
        // window closes, the chain needing nothing more from us).
        let vote = Self.votes(gw, denom: denom, unexposed: out.amount)
        let creditVote = credit.map { Self.votes(gw, denom: $0.denom, unexposed: $0.out.amount) } ?? false
        return try StakePlan(keys: keys, denom: denom, spends: spends, paths: spends.map { store.stakeTree.path($0.position) }, out: out,
                             vIn: vIn, vOut: vOut, clear: clear, credit: credit, vote: vote, creditVote: creditVote, anchor: stakeAnchor())
    }

    /// What a lane A clear gives up: the slash's cut of the cleared exposure (0 when nothing is cleared, or nothing was cut).
    static func haircutOf(_ p: StakePlan) -> UInt64 {
        guard p.clear.clears, let l = p.spends.compactMap(\.label).first else { return 0 }
        return l.exposed - p.clear.retained
    }

    /// The chain refused nothing yet, but what the sheet showed no longer holds: show it again.
    public struct QuoteChanged: Swift.Error, LocalizedError, Equatable {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// The margin a credit is quoted with beyond the rewards `creditHorizonSeconds`
    /// adds (rounding, a reward the bound misses), in ppm of the derth the value buys.
    public static let creditMarginPPM: UInt64 = 10

    /// How long a credit's quote must hold: its confirm sheet, the proof and
    /// the tx's timeout (`PrivateTxEngine.timeoutBlocks`). Rewards raise the
    /// rate every block, and while little is bonded they raise it fast (3.6
    /// ppm a second on launch week), so the quote prices the backing the
    /// validator will have by then. A quote the rate outran anyway is refused
    /// in the ante at no cost, and retried.
    public static let creditHorizonSeconds: UInt64 = 600

    /// What of a redelegation's value beyond the source's queue may stay in its book (chain bondedDust, 0.001 ERTH).
    public static let bondedDust: UInt64 = 1_000

    /// What of a move's value `u` arrives at dst (ORCHARD_DESIGN 8.7, 12.2),
    /// from src's list entry `a`: all of u when the value leaves the queue
    /// first (`ValidatorQuote.queueFirst`) and the queue P + W covers it;
    /// otherwise u splits between the queue and the bonded stake pro rata, a
    /// bonded part of at most 0.001 ERTH stays in src's book and x/staking
    /// may truncate a uerth: u - 1001.
    public static func arrives(_ a: PrivacyReads.ValidatorQuote, _ u: BigUInt) -> BigUInt {
        if a.queueFirst && u <= a.queue { return u }
        let dust = BigUInt(bondedDust + 1)
        return u > dust ? u - dust : 0
    }

    /// x/shieldedstaking MaxEntryHeightsPerPair: at this many counted entries a move first merges two.
    public static let maxEntryHeightsPerPair: UInt64 = 1_024

    /// Gas a move declares beyond its simulation's headroom: the pair's
    /// record gains at most an entry a block until the tx lands (within
    /// PrivateTxEngine.timeoutBlocks of the tip), and the 10% headroom covers
    /// those entries' 2,500 each, but not the merge (2,500 an entry more and
    /// 128 x 20,000, the chain's redelegateGas) the move pays once the pair
    /// reaches `maxEntryHeightsPerPair` counted entries. So when it could
    /// reach the cap before the tx lands without being there when simulated,
    /// that much more; otherwise nothing (at the cap, the simulation priced it).
    public static func redelegateHeadroom(entries: UInt64, counted: UInt64) -> UInt64 {
        let ahead = PrivateTxEngine.timeoutBlocks + 1
        if counted >= maxEntryHeightsPerPair || counted + ahead < maxEntryHeightsPerPair { return 0 }
        return (Swift.min(entries, maxEntryHeightsPerPair) + ahead) * 2_500 + 128 * 20_000
    }

    /// derth bought for `value` uerth at the rate `book` will have after
    /// `creditHorizonSeconds` of rewards, less a margin (ORCHARD_DESIGN 12.2):
    /// the chain refuses a credit the value does not buy, in its ante, at no
    /// cost. The rewards are the module's part of the validator's pro-rata
    /// share of the emission over `bonded` (x/staking's bonded tokens), before
    /// commission: at most what accrues.
    static func creditFor(_ value: BigUInt, _ book: PrivacyReads.ValidatorQuote, bonded: BigUInt) throws -> UInt64 {
        if book.supply == 0 {
            try require(book.backing == 0, "this validator's book is settling (no derth, some backing); try again after the epoch ends")
            return UInt64(min(value, BigUInt(Int64.max)))
        }
        try require(book.backing > 0, "this validator's stake is backed by nothing (slashed to zero)")
        let accrues = bonded > 0 ? BigUInt(StakingApr.emissionUerthPerSecond) * BigUInt(creditHorizonSeconds) * book.delegation / bonded : 0
        let buys = value * book.supply / (book.backing + accrues)
        let margin = (buys * BigUInt(creditMarginPPM) + 999_999) / 1_000_000
        guard buys > margin else { return 0 }
        return UInt64(min(buys - margin, BigUInt(Int64.max)))
    }

    /// A delegation's quote (ORCHARD_DESIGN 12.2), shown on its confirm
    /// sheet: `derth` credited to our note at `validator` for `amount` uerth,
    /// and the `haircut` a merge clearing a moved-in label takes (0: none).
    public struct DelegateQuote: Sendable, Equatable {
        public let validator: String
        public let amount: UInt64
        public let derth: UInt64
        public let haircut: UInt64
        /// The vintage it credits: the current month (0 before vintages).
        public var vintage: UInt32 = 0
    }

    public func quoteDelegate(validator: String, amount: UInt64) async throws -> DelegateQuote {
        try require(amount > 0, "the amount must be positive")
        let min = try await reads.minDelegation()
        if min > 0 { try require(amount >= min, "a private delegation is at least \(min)uerth") }
        let list = try await reads.validators()
        let book = try Self.takesStake(try list.of(validator))
        let derth = try Self.creditFor(BigUInt(amount), book, bonded: list.bondedTokens)
        try require(derth > 0, "\(amount)uerth buys 0 derth at the live rate; stake more")
        let c = try await vintageCtx()
        return try await locked {
            noteVintages(c)
            // A delegation credits the current vintage, merging only with our note there.
            let denom = Self.stakeDenom(validator, c?.current ?? 0, c)
            let d = try await debtView(spendableStake(denom))
            let plan = try laneA(denom, spends: StakeSelection.merge(spendableStake(denom)) { Self.freeOf($0, d) }, vIn: derth, vOut: 0, d)
            return DelegateQuote(validator: validator, amount: amount, derth: derth, haircut: Self.haircutOf(plan), vintage: c?.current ?? 0)
        }
    }

    /// Stakes `q.amount` uerth with its validator (ORCHARD_DESIGN 8.1): the
    /// bundle releases it (and the fee) into the module; the stake proof
    /// merges the quoted derth into our note there (up to two of them, a
    /// labelled one cleared once its window closed), or pads its input when
    /// we hold none, so a first delegation looks like a top-up. A rate that
    /// outran the quote is refused in the ante: nothing spent, nothing paid.
    public func delegate(_ q: DelegateQuote) async throws -> TxResult {
        let mx = await maxActions()
        let gw = try await groundworksContext()
        let c = try await vintageCtx()
        // The delegation names the quote's month explicitly. A month that began
        // since the quote: during its first hour (the chain's grace, by the
        // latest block's time) the quote is sent as it stands, into last
        // month's vintage; after it, the quote is shown again.
        let vintage = q.vintage
        if let c, vintage != c.current {
            let t = await roots.latestBlock()?.time.map { Int64(clamping: $0) } ?? now()
            guard Vintage.index(c.current) == Vintage.index(vintage) + 1, Vintage.creditAccepted(vintage, at: t) else {
                throw QuoteChanged(message: "a new month began since the quote: stake now joins this month's vintage; review it again")
            }
        }
        return try await locked {
            noteVintages(c)
            let denom = Self.stakeDenom(q.validator, vintage, c)
            let d = try await debtView(spendableStake(denom))
            let stake = try laneA(denom, spends: StakeSelection.merge(spendableStake(denom)) { Self.freeOf($0, d) }, vIn: q.derth, vOut: 0, d, gw: gw)
            if Self.haircutOf(stake) > q.haircut {
                throw QuoteChanged(message: "a slash reached stake you moved to this validator since the quote; review it again")
            }
            return try await run(Act(kind: .stake, counterparty: q.validator)) { fee in
                // The fee is the bundle's uerth balance less amount.
                let b = try self.bundle(release: try Self.plus([Self.fee: q.amount], Self.fee, fee), maxActions: mx)
                return Assembled(bundles: [b], stake: stake) { bs, sp, _ in
                    MsgShieldedDelegate(bundle: bs[0], validator: q.validator, amount: q.amount, derth: q.derth, stake: sp!,
                                        groundworksSplit: gw.split(for: stake), vintage: vintage)
                }
            }
        }
    }

    /// Stakes `amount` uerth with `validator` at a quote taken now.
    public func delegate(validator: String, amount: UInt64) async throws -> TxResult {
        try await delegate(try await quoteDelegate(validator: validator, amount: amount))
    }

    /// Merges two of our notes at `validator` (MsgRestake, ORCHARD_DESIGN
    /// 20.3): needed only for a note made beside a labelled one (a move into a
    /// validator where ours was labelled) or by another device. At most one
    /// labelled; a closed window clears. Notes merge within one vintage
    /// only: the newest live vintage with notes to merge. One user tap;
    /// nothing merges by itself.
    public func restake(validator: String) async throws -> TxResult {
        let c = try await vintageCtx()
        let denom = await locked { () -> String in
            noteVintages(c)
            let ds = liveDenoms(validator, c)
            return ds.reversed().first { spendableStake($0).count >= 2 } ?? ds.last ?? Self.stakeDenom(validator, c?.current ?? 0, c)
        }
        return try await restake(denom: denom, c)
    }

    func restake(denom: String, _ c: VintageCtx?) async throws -> TxResult {
        let mx = await maxActions()
        let gw = try await groundworksContext()
        guard let validator = Self.stakeKey(denom, c)?.validator else { throw PrivacyError("not a derth note") }
        try require(!Self.isRetired(denom, c), "this stake has retired: it earns nothing and can only be withdrawn")
        return try await locked {
            let d = try await debtView(spendableStake(denom))
            let two = StakeSelection.merge(spendableStake(denom)) { Self.freeOf($0, d) }
            guard two.count == 2 else {
                throw PrivacyError(spendableStake(denom).count >= 2 ? "these notes each hold stake moved here recently; they merge once one of their windows closes"
                    : "nothing to merge")
            }
            let stake = try laneA(denom, spends: two, vIn: 0, vOut: 0, d, gw: gw)
            return try await run(Act(kind: .restake, counterparty: validator)) { fee in
                Assembled(bundles: [try self.feeBundle(fee, maxActions: mx)], stake: stake) { bs, sp, _ in
                    MsgRestake(bundle: bs[0], validator: validator, stake: sp!, groundworksSplit: gw.split(for: stake),
                               vintage: Self.msgVintage(denom, c))
                }
            }
        }
    }

    /// derth denoms held in more than one stake note that can merge now.
    public func stakeMergeable() -> [String: Int] { snapshot.stakeMergeable }

    /// Merges two stake notes of `denom` (one validator's vintage) into one.
    public func mergeStake(denom: String) async throws -> TxResult {
        let c = try await vintageCtx()
        await lockedNoThrow { noteVintages(c) }
        return try await restake(denom: denom, c)
    }

    /// What leaving `amount` derth/`validator` (an undelegation or a lock)
    /// spends: the notes whose free value covers it, refused up front when
    /// the exposure a window keeps in place is what it would take.
    func leave(_ denom: String, amount: UInt64, _ d: DebtView,
                       credit: StakePlan.Credit? = nil, gw: GroundworksContext = .none) throws -> StakePlan {
        let notes = spendableStake(denom)
        let ins = try StakeSelection.cover(notes, amount: amount, free: { Self.freeOf($0, d) }) { Self.lockedText(notes, d) }
        return try laneA(denom, spends: ins, vIn: 0, vOut: amount, d, credit: credit, gw: gw)
    }

    /// The vintage `amount` derth leaves `validator` from: the oldest live
    /// one whose notes cover it (one msg spends one vintage), else the
    /// largest (its refusal says why).
    func leaveDenom(_ validator: String, amount: UInt64, _ d: DebtView, _ c: VintageCtx?) -> String {
        let ds = liveDenoms(validator, c)
        if let one = ds.first(where: { (try? StakeSelection.cover(spendableStake($0), amount: amount, free: { Self.freeOf($0, d) })) != nil }) {
            return one
        }
        let free = { (x: String) in self.spendableStake(x).reduce(UInt64(0)) { Snapshot.satAdd63($0, Self.freeOf($1, d)) } }
        return ds.max { free($0) < free($1) } ?? Self.stakeDenom(validator, c?.current ?? 0, c)
    }

    /// What leaving `amount` derth/`validator` costs beyond its fee: a cleared label's slash cut (0: none). Refuses as the tx would.
    public func leaveHaircut(validator: String, amount: UInt64) async throws -> UInt64 {
        let c = try await vintageCtx()
        return try await locked {
            noteVintages(c)
            let d = try await debtView(liveStake(validator, c))
            return Self.haircutOf(try leave(leaveDenom(validator, amount: amount, d, c), amount: amount, d))
        }
    }

    /// An undelegation's quote, for its confirm sheet: `amount` derth worth
    /// `value` uerth at the validator's live rate now (what the chain books it
    /// at, floor(amount x B / S); a slash before the payout lowers what
    /// arrives), and the `haircut` a cleared label takes (0: none).
    public struct UndelegateQuote: Sendable, Equatable {
        public let validator: String
        public let amount: UInt64
        public let value: UInt64
        public let haircut: UInt64
        /// The vintage's denom it leaves from ("": chosen when sent).
        public var denom: String = ""
    }

    public func quoteUndelegate(validator: String, amount: UInt64) async throws -> UndelegateQuote {
        try require(amount > 0, "the amount must be positive")
        let c = try await vintageCtx()
        let (haircut, denom) = try await locked { () -> (UInt64, String) in
            noteVintages(c)
            let d = try await debtView(liveStake(validator, c))
            let denom = leaveDenom(validator, amount: amount, d, c)
            return (Self.haircutOf(try leave(denom, amount: amount, d)), denom)
        }
        let book = try await reads.validators().of(validator)
        let vScale = (try? await reads.vintageBooks())?[denom]?.scale ?? 1
        let factor = book.scale >= vScale && book.scale % vScale == 0 ? book.scale / vScale : 1
        let canon = BigUInt(amount) * BigUInt(factor)
        try require(book.supply > 0 && canon <= book.supply, "more derth than this validator has")
        let value = canon * book.backing / book.supply
        return UndelegateQuote(validator: validator, amount: amount, value: UInt64(Swift.min(value, BigUInt(Int64.max))), haircut: haircut,
                               denom: denom)
    }

    /// `book`, refused with the chain's own reason when it takes no delegation or redelegation now (1102).
    static func takesStake(_ book: PrivacyReads.ValidatorQuote) throws -> PrivacyReads.ValidatorQuote {
        guard book.delegatable else {
            throw PrivacyError("this validator is not taking stake now" + (book.refusal.isEmpty ? "" : ": \(book.refusal)"))
        }
        return book
    }

    /// Undelegates `amount` derth/`validator` (ORCHARD_DESIGN 8.4): the
    /// stake proof spends it (the change, or a zero note when nothing is left,
    /// back to us) and the msg names where the chain pays it out, a fresh pool
    /// note opening of our own (pc and its v2 amount-blind ciphertext). At
    /// maturity the chain mints the ERTH there by itself, as one note or,
    /// past 2^63-1, several sharing that ciphertext; sync finds them by trial
    /// decryption like any minted note. Nothing to claim, nothing sent later.
    /// Moved-in derth whose window is open cannot leave: refused up front.
    ///
    /// The undelegation is remembered locally (`PendingUnbond`) from the
    /// moment the node takes the tx, with its epoch, value and payout id from
    /// the committed event, until a note to its pc arrives: what the wallet
    /// shows while it waits. The chain's per-id payout query is never asked
    /// (it would tie this wallet's IP to the undelegation).
    public func undelegate(validator: String, amount: UInt64, maxHaircut: UInt64 = .max, denom: String = "") async throws -> TxResult {
        let mx = await maxActions()
        let gw = try await groundworksContext()
        let c = try await vintageCtx()
        let r = try await locked { () -> TxResult in
            noteVintages(c)
            let d = try await debtView(liveStake(validator, c))
            let from = denom.isEmpty ? leaveDenom(validator, amount: amount, d, c) : denom
            try require(Self.stakeKey(from, c)?.validator == validator && Self.isLive(from, c),
                        "this stake's vintage has retired since the sheet was shown; withdraw it instead")
            let stake = try leave(from, amount: amount, d, gw: gw)
            if Self.haircutOf(stake) > maxHaircut {
                throw QuoteChanged(message: "a slash reached stake you moved to this validator since the sheet was shown; review it again")
            }
            let payout = try mint(Self.fee)
            let pc = payout.pc
            let started = now()
            store.mutate { s in if let rho = payout.note?.rho { s.activity.expect(rho, .unbondingPayout) } }
            return try await run(Act(kind: .unstake, counterparty: validator), accepted: { [self] hash, timeout in
                recordUnbond(PendingUnbond(txHash: hash, validator: validator, derth: amount, pc: pc, startedAt: started, until: timeout))
            }, rejected: { [self] hash in
                dropUnbond(hash)
            }) { fee in
                Assembled(bundles: [try self.feeBundle(fee, maxActions: mx)], stake: stake) { bs, sp, _ in
                    MsgShieldedUndelegate(bundle: bs[0], validator: validator, amount: amount, stake: sp!, pc: pc.bytes,
                                          ciphertext: payout.ciphertext, groundworksSplit: gw.split(for: stake), vintage: Self.msgVintage(from, c))
                }
            }
        }
        await confirmUnbond(r)
        return r
    }

    /// A move's quote (MsgRedelegate, ORCHARD_DESIGN 8.7), shown on its
    /// confirm sheet: `amount` derth/`src` worth `value` uerth at src's live
    /// rate arrives as `dstDerth` derth/`dst` (dst's live rate, less the
    /// margin and what may stay behind in src's book), merged into our
    /// unlabelled note there (`merges`) or a new note; `haircut` is a cleared
    /// label's slash cut on the src side (0: none). The credited derth is
    /// labelled: it cannot move again until the label window
    /// (`windowSeconds`) has passed. `pairEntries` and `pairCounted` are the
    /// (src, dst) x/staking record's entries when quoted: what the move's gas
    /// headroom is sized by (`redelegateHeadroom`).
    public struct MoveQuote: Sendable, Equatable {
        public let src: String
        public let dst: String
        public let amount: UInt64
        public let value: UInt64
        public let dstDerth: UInt64
        public let haircut: UInt64
        public let merges: Bool
        public let windowSeconds: UInt64
        public var pairEntries: UInt64 = 0
        public var pairCounted: UInt64 = 0
        /// The source vintage's denom ("": chosen when sent).
        public var srcDenom: String = ""
    }

    /// The note at `denom` (a credit's: dst's current vintage) a credit merges into: our largest unlabelled one there (none: the lane pads, making a second note beside a labelled one).
    func creditTarget(_ denom: String) -> OwnedStakeNote? {
        spendableStake(denom).filter { $0.label == nil }
            .max { $0.amount != $1.amount ? $0.amount < $1.amount : $0.position > $1.position }
    }

    public func quoteMove(src: String, dst: String, amount: UInt64) async throws -> MoveQuote {
        try require(amount > 0, "the amount must be positive")
        try require(src != dst, "move stake to another validator")
        let c = try await vintageCtx()
        let (haircut, window, srcDenom) = try await locked { () -> (UInt64, UInt64, String) in
            noteVintages(c)
            let d = try await debtView(liveStake(src, c))
            let denom = leaveDenom(src, amount: amount, d, c)
            return (Self.haircutOf(try leave(denom, amount: amount, d)), d.windowSeconds, denom)
        }
        let min = try await reads.minDelegation()
        let list = try await reads.validators()
        let a = try list.of(src)
        let b = try Self.takesStake(try list.of(dst))
        let srcVScale = (try? await reads.vintageBooks())?[srcDenom]?.scale ?? 1
        let srcFactor = a.scale >= srcVScale && a.scale % srcVScale == 0 ? a.scale / srcVScale : 1
        let canonSrc = BigUInt(amount) * BigUInt(srcFactor)
        try require(a.supply > 0 && canonSrc <= a.supply, "more derth than this validator has")
        let u = canonSrc * a.backing / a.supply
        try require(u > 0, "this stake is worth 0 uerth")
        if min > 0 { try require(u >= BigUInt(min), "this stake is worth \(u)uerth, less than the \(min)uerth a move must carry") }
        let credit = try Self.creditFor(Self.arrives(a, u), b, bonded: list.bondedTokens)
        try require(credit > 0, "this move would credit 0 derth; move more")
        let merges = await locked { creditTarget(Self.stakeDenom(dst, c?.current ?? 0, c)) != nil }
        let load = a.redelegations[dst]
        return MoveQuote(src: src, dst: dst, amount: amount, value: UInt64(Swift.min(u, BigUInt(Int64.max))), dstDerth: credit,
                         haircut: haircut, merges: merges, windowSeconds: window,
                         pairEntries: load?.entries ?? 0, pairCounted: load?.countedEntries ?? 0, srcDenom: srcDenom)
    }

    /// Moves `q.amount` derth from `q.src` to `q.dst` with no unbonding gap
    /// (MsgRedelegate; the user's one approved addition to the freeze). Lane
    /// A spends our src notes (free value only: moved-in stake whose window
    /// is open stays put, refused up front) with the change back; the credit
    /// lane merges the quoted derth/dst into our unlabelled note there (or
    /// pads), labelled with this move: move key = the lane's nullifier,
    /// move_time = the chain's latest block time (the chain takes it within
    /// 600 s before its block), exposed = the credit. A refusal (the rates
    /// outran the quote, move_time too old) costs nothing: the ante runs
    /// before any spend.
    public func redelegate(_ q: MoveQuote) async throws -> TxResult {
        let mx = await maxActions()
        let gw = try await groundworksContext()
        let c = try await vintageCtx()
        return try await locked {
            noteVintages(c)
            let d = try await debtView(liveStake(q.src, c))
            guard let moveTime = await roots.latestBlock()?.time, moveTime > 0 else {
                throw PrivacyError("the node did not say its latest block time; try again")
            }
            let from = q.srcDenom.isEmpty ? leaveDenom(q.src, amount: q.amount, d, c) : q.srcDenom
            try require(Self.stakeKey(from, c)?.validator == q.src && Self.isLive(from, c),
                        "this stake's vintage has retired since the quote; withdraw it instead")
            // The credit lands in dst's current vintage, named explicitly (credit_vintage): a
            // proof built before a month's boundary still lands in its first hour.
            let dstDenom = Self.stakeDenom(q.dst, c?.current ?? 0, c)
            let target = creditTarget(dstDenom)
            let credit = try StakePlan.credit(keys, denom: dstDenom, spend: target,
                                              path: target.map { store.stakeTree.path($0.position) }, vIn: q.dstDerth, moveTime: moveTime)
            let stake = try leave(from, amount: q.amount, d, credit: credit, gw: gw)
            if Self.haircutOf(stake) > q.haircut {
                throw QuoteChanged(message: "a slash reached stake you moved to this validator since the quote; review it again")
            }
            return try await run(Act(kind: .redelegate, counterparty: "\(q.src) → \(q.dst)")) { fee in
                Assembled(bundles: [try self.feeBundle(fee, maxActions: mx)], stake: stake,
                          extraGas: Self.redelegateHeadroom(entries: q.pairEntries, counted: q.pairCounted)) { bs, sp, _ in
                    MsgRedelegate(bundle: bs[0], srcValidator: q.src, dstValidator: q.dst, amount: q.amount, stake: sp!,
                                  dstDerth: q.dstDerth, moveTime: moveTime, groundworksSplit: gw.split(for: stake), vintage: Self.msgVintage(from, c),
                                  creditVintage: c?.current ?? 0)
                }
            }
        }
    }


    /// Undelegations of this wallet whose payout has not arrived yet, oldest first.
    public var pendingUnbonds: [PendingUnbond] { snapshot.pendingUnbonds }

    func recordUnbond(_ u: PendingUnbond) {
        store.mutate { s in
            s.pendingUnbonds.removeAll { $0.txHash == u.txHash }
            s.pendingUnbonds.append(u)
        }
        persistNoThrow()
    }

    func dropUnbond(_ hash: String) {
        store.mutate { s in s.pendingUnbonds.removeAll { $0.txHash == hash } }
        persistNoThrow()
    }

    /// The committed undelegation's epoch, value and payout id, from its event.
    func confirmUnbond(_ r: TxResult) async {
        let epoch = Self.unbondAttr(r, "epoch").flatMap(UInt64.init)
        var due: Int64?
        // A withdrawal's payout time is its vintage's held payout's (kept from the quote).
        if r.code == 0, let e = epoch, r.attr(Self.retiredWithdrawalEvent, "epoch") == nil { due = await reads.unbondDueBy(epoch: e) }
        await locked { confirmUnbondLocked(r, epoch: epoch, due: due) }
    }

    /// An undelegation's event attribute: the undelegation's, or a retired withdrawal's.
    static func unbondAttr(_ r: TxResult, _ k: String) -> String? { r.attr(undelegateEvent, k) ?? r.attr(retiredWithdrawalEvent, k) }

    func confirmUnbondLocked(_ r: TxResult, epoch: UInt64?, due: Int64?) {
        guard let i = store.state.pendingUnbonds.firstIndex(where: { $0.txHash.caseInsensitiveCompare(r.hash) == .orderedSame }) else { return }
        if r.code != 0 {
            store.mutate { $0.pendingUnbonds.remove(at: i) }
            persistNoThrow()
            return
        }
        func attr(_ k: String) -> UInt64? { Self.unbondAttr(r, k).flatMap(UInt64.init) }
        store.mutate { s in
            s.pendingUnbonds[i].confirmed = true
            s.pendingUnbonds[i].epoch = epoch
            s.pendingUnbonds[i].value = attr("value")
            s.pendingUnbonds[i].payoutID = attr("payout_id")
            if let due { s.pendingUnbonds[i].dueBy = due }
        }
        persistNoThrow()
    }

    /// Settles the undelegations remembered locally (after a sync): one whose
    /// pc a note of ours now carries has been paid; one still unconfirmed is
    /// looked up by its own hash, dropped when it failed in its block or is
    /// missing past its timeout_height, confirmed when committed.
    func resolveUnbondsLocked() async {
        let list = store.state.pendingUnbonds
        guard !list.isEmpty else { return }
        let opk = keys.ownerPK
        let paid = Set(store.state.notes.map { $0.note.pc(ownerPK: opk) })
        var tip: UInt64??
        for u in list {
            if paid.contains(u.pc) { dropUnbond(u.txHash); continue }
            if u.confirmed { continue }
            if let r = (try? await chain.tx(u.txHash)) ?? nil {
                outcome(r)
                let epoch = Self.unbondAttr(r, "epoch").flatMap(UInt64.init)
                var due: Int64?
                if r.code == 0, let e = epoch, r.attr(Self.retiredWithdrawalEvent, "epoch") == nil { due = await reads.unbondDueBy(epoch: e) }
                confirmUnbondLocked(r, epoch: epoch, due: due)
            } else {
                if tip == nil { tip = .some(try? await chain.tipHeight()) }
                if let until = u.until, let t = tip ?? nil, t > until { dropUnbond(u.txHash) }
            }
        }
    }

    /// Stake notes' summed amount; an overflowing sum (a forged index) is an error, never a trap.
    static func sum(_ ns: [OwnedStakeNote]) throws -> UInt64 {
        var t: UInt64 = 0
        for n in ns {
            let (s, o) = t.addingReportingOverflow(n.amount)
            try require(!o, "stake amounts overflow")
            t = s
        }
        return t
    }


    /// What a note votes (ORCHARD_DESIGN 8.5): its amount, or for a labelled
    /// note its amount less the slash cut of its exposure under the CURRENT
    /// debt tree (a slash after the snapshot counts).
    static func voteValue(_ n: OwnedStakeNote, _ d: DebtView?) -> UInt64 {
        guard let l = n.label else { return n.amount }
        guard let d else { return n.amount - l.exposed }
        return n.amount - l.exposed + d.retained(l)
    }

}
