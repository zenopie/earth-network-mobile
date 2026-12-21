import Foundation

/// Brings a wallet's `PrivacyStore` up to the indexer's tip. Ports
/// `privacy/sync/WalletSync.kt`:
///
///  1. `/privacy/status`: refuse a halted indexer or another chain; a new
///     (chain id, genesis) wipes the local data;
///  2. every note commitment, appended to the local note tree, every
///     ciphertext trial-decrypted with this wallet's ek (v1, or v2 against
///     the row's public amount: one note-discovery rule, no counters), and
///     every open note (no ciphertext: the referral note) whose owner_pk is
///     ours checked against its cm; a split payout's rows sharing one
///     ciphertext are each a note of their own;
///  3. every nullifier, up to the height the notes reached;
///  4. the stake tree the same way (the wallet's own stake ciphertexts);
///  5. every identity leaf and zeroing up to the same height; registration
///     record notes matched to their leaf (restore), a pending registration
///     resolved;
///  6. the local roots checked against the indexer's latest (repeating the
///     pass while the indexer moves) and then against the chain's own.
///
/// Nothing is ever requested about one note or one leaf: the trees, and with
/// them this wallet's Merkle paths, are built here from the full streams.
public final class WalletSync {
    public struct Inconsistent: Swift.Error, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// The chain disagrees with what the indexer served: nothing synced is trusted.
    public struct ChainMismatch: Swift.Error, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// The indexer names another genesis the LCD does not confirm: nothing is wiped, nothing synced.
    public struct GenesisUnverified: Swift.Error, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    public struct Result: Sendable {
        public let syncedHeight: UInt64
        public let newNotes: [OwnedNote]
        public let spent: [OwnedNote]
        public let noteRoot: Fr
        public let identityRoot: Fr
        public let newStake: [OwnedStakeNote]
        public let identityStatus: IdentityStatus
        /// Whether every root matched the chain's (false: the indexer moved too fast to pin; sync again).
        public let verified: Bool
    }

    public enum IdentityStatus: Sendable, Equatable { case none, live, zeroed }

    /// Pending marks made before txs carried a timeout_height are released after this long (wall clock).
    public static let pendingTimeout: Int64 = 15 * 60
    /// One sync's time limit, its retries included.
    public static let syncTimeoutSeconds: Double = 10 * 60
    /// What rootsError says while a sync has not finished.
    public static let syncUnfinished = "unverified: the last sync did not finish; sync again"
    /// Block heights asked of the LCD with a record's own when the indexer serves no block time.
    public static let coverSet = 16
    /// LCD cover-set fetches a record may make.
    public static let maxCoverTries = 3

    /// The sync ran past `syncTimeoutSeconds`: an indexer that never stops serving, or one far too slow.
    public struct SyncTimeout: Swift.Error, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }
    /// The page size every stream is asked with (the backend's paging rule,
    /// `limit` is 100 or 1000, a position or index cursor a multiple
    /// of it). Every wallet asks for the same URLs, so a CDN keeps one copy.
    public static let pageSize = 1000
    /// The page sizes the backend serves (PRIVACY_PAGE_SIZES).
    public static let pageSizes: Set<Int> = [100, 1000]
    /// A height page never splits a block, so one block may bring more than the limit; never more than this.
    public static let maxHeightPageRows = 5000
    /// The aligned page holding `cursor`: page k is positions [k*limit, (k+1)*limit).
    public static func aligned(_ cursor: UInt64, _ limit: Int) -> UInt64 { cursor - cursor % UInt64(limit) }
    /// Blocks an indexer height may run past the chain's tip as the LCD
    /// reports it. Anything further is Inconsistent: a height past
    /// the tip would poison the persisted cursors for good.
    public static let tipSlack: UInt64 = 10
    /// Seconds an indexer row's block time may run past the tip's time (or the wallet's clock).
    public static let timeSlack: UInt64 = 3_600
    /// No block time before this (2025-01-01 UTC) is the chain's.
    public static let minBlockTime: UInt64 = 1_735_689_600
    /// Identity row heights kept (a uniform sample) to draw a record's LCD cover set from.
    public static let identityHeightSample = 256
    /// Passes over the streams while the indexer keeps moving, before giving up on pinning a height.
    static let maxPasses = 4
    /// The largest tree position the circuits take (u32).
    static let maxPosition: UInt64 = 0xffff_ffff

    /// Nullifiers of this sync's streams (pool, stake) spot-checked against the chain.
    public static let nullifierSample = 4
    /// Blocks the indexer may trail the chain by before what it served is labelled stale.
    public static let staleBlocks: UInt64 = 30


    /// Identity leaves kept per record (registrations sharing its block).
    public static let maxRecordLeaves = 64
    /// Leaf hashes the fallback search may spend in one sync, across all
    /// records: bounds how long a sync holds the wallet lock.
    public static let syncSearchBudget: UInt64 = 50_000
    /// Leaf hashes the fallback search may spend on one record before it is given up.
    public static let recordSearchCap: UInt64 = 8_000_000

    /// predecessor_at candidates per (country, time): 0, or the time itself (a switch or re-entry).
    public static let predecessors: UInt64 = 2
    /// The fallback windows around built_at (seconds before, after): hinted countries, then every other.
    static let narrowBefore: UInt64 = 3_600, narrowAfter: UInt64 = 86_400
    static let wideBefore: UInt64 = 600, wideAfter: UInt64 = 3_600

    /// The `i`th offset of an outward walk over [-before, after]: 0, +1, -1,
    /// +2, -2, ..., then the longer side alone.
    static func offsetAt(_ i: UInt64, before: UInt64, after: UInt64) -> Int64 {
        let m = min(before, after)
        if i <= 2 * m {
            if i == 0 { return 0 }
            return i % 2 == 1 ? Int64((i + 1) / 2) : -Int64(i / 2)
        }
        let k = Int64(m + (i - 2 * m))
        return after >= before ? k : -k
    }

    /// A uniform sample of up to `n` of everything offered (reservoir): nothing about which are ours.
    final class Reservoir {
        private let n: Int
        private(set) var items: [Fr] = []
        private var seen: UInt64 = 0
        init(_ n: Int) { self.n = n }
        func offer(_ x: Fr) {
            seen += 1
            if items.count < n { items.append(x); return }
            let j = UInt64.random(in: 0 ..< seen)
            if j < UInt64(n) { items[Int(j)] = x }
        }
    }

    /// Every country the chain's leaf may commit to: unknown (0), then each A..Z pair.
    static let allCountries: [Fr] = {
        var out: [Fr] = [.zero]
        let az = UInt8(ascii: "A") ... UInt8(ascii: "Z")
        for a in az { for b in az { out.append(PrivacyHash.countryField(String(bytes: [a, b], encoding: .ascii)!)) } }
        return out
    }()

    static func countryOrZero(_ c: String) -> Fr { c.isEmpty ? .zero : PrivacyHash.countryField(c) }

    let indexer: PrivacyIndexer
    let store: PrivacyStore
    let keys: PrivacyKeys
    let chainID: String
    let chain: ChainRoots
    let now: () -> Int64
    let searchBudget: UInt64
    let syncTimeout: Double
    let monotonic: () -> Double
    var deadline = Double.infinity
    let poolSample = Reservoir(WalletSync.nullifierSample)
    let stakeSample = Reservoir(WalletSync.nullifierSample)
    /// The chain's tip (LCD) every indexer height and row time this sync is bounded by.
    var tip: ChainTip?
    /// Our own tx landed but the indexer never reported its spend: what it served is not the chain's.
    var ownSpendMissing = false
    /// The asset-id lookup, built once per sync from the
    /// persisted denoms and grown as notes of our own name new ones.
    var assetDenoms = AssetDenoms()
    /// Whether this sync has read the chain's asset list (at most once a sync, and only when a note of ours needs it).
    var chainAssetsRead = false
    /// Whether this sync has read the chain's validator list (at most once, and only when a stake note of ours needs it).
    var validatorsRead = false
    /// The validator list as read for naming stake notes.
    var stakeOperators: [String] = []

    @discardableResult
    func readTip() async throws -> ChainTip {
        guard let t = await chain.latestBlock() else { throw PrivacyError("the node did not say its latest height; nothing was synced") }
        tip = t
        return t
    }

    /// `h`, an indexer's height (a row's, a cursor, a synced_height), at most
    /// the chain's tip plus `tipSlack`: past it the tip is read
    /// again once (the chain moved), then the page is Inconsistent.
    @discardableResult
    func bounded(_ name: String, _ h: UInt64) async throws -> UInt64 {
        let t0: ChainTip
        if let t = tip { t0 = t } else { t0 = try await readTip() }
        if h <= t0.height &+ Self.tipSlack { return h }
        if h <= (try await readTip()).height &+ Self.tipSlack { return h }
        throw Inconsistent(message: "the indexer's \(name) height \(h) is past the chain's tip \(tip?.height ?? 0)")
    }

    /// A height page's heights and cursors, bounded by the tip.
    func bounded<T>(_ name: String, _ page: HeightPage<T>) async throws {
        try await bounded("\(name) synced", page.syncedHeight)
        try await bounded("\(name) next", page.nextHeight == 0 ? 0 : page.nextHeight - 1)
        for b in page.blocks { try await bounded(name, b.height) }
    }

    /// The latest block time an indexer row may carry: the tip's (or, unknown, the wallet's clock) plus `timeSlack`.
    func maxTime() -> UInt64 {
        let base = tip?.time ?? UInt64(max(now(), 0))
        let (v, o) = base.addingReportingOverflow(Self.timeSlack)
        return o ? .max : v
    }

    /// Whether `t` can be a block time of this chain: never 0, never before `minBlockTime`, never past the tip.
    func timeOK(_ t: UInt64) -> Bool { t >= Self.minBlockTime && t <= maxTime() }

    public init(indexer: PrivacyIndexer, store: PrivacyStore, keys: PrivacyKeys, chainID: String, chain: ChainRoots,
                now: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970) }, searchBudget: UInt64 = WalletSync.syncSearchBudget,
                syncTimeout: Double = WalletSync.syncTimeoutSeconds,
                monotonic: @escaping () -> Double = { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }) {
        self.indexer = indexer; self.store = store; self.keys = keys; self.chainID = chainID; self.chain = chain; self.now = now
        self.searchBudget = searchBudget; self.syncTimeout = syncTimeout; self.monotonic = monotonic
    }

    func tick() throws {
        if monotonic() > deadline { throw SyncTimeout(message: "the privacy sync did not finish in \(Int(syncTimeout))s") }
    }

    /// Syncs; on an inconsistency with the indexer, starts over once from an
    /// empty store. The whole of it, retries included, is bounded by
    /// `syncTimeout`.
    public func sync(pageLimit: Int = WalletSync.pageSize) async throws -> Result {
        deadline = monotonic() + syncTimeout
        do {
            return try await syncRetryingBase(pageLimit)
        } catch is Inconsistent {
            try store.reset(chainID: chainID)
            return try await syncRetryingBase(pageLimit)
        }
    }

    /// Before a sync's first request the roots are unverified, and
    /// persisted so: a sync that fails part way (an indexer that serves
    /// forged notes and then breaks a later stream) leaves nothing labelled
    /// verified. Only `verifyRoots` at the end of this same sync sets the new
    /// generation verified.
    func markSyncing() throws {
        store.mutate { s in
            s.syncGeneration &+= 1
            s.rootsVerified = false
            s.rootsError = Self.syncUnfinished
        }
        try store.save()
    }

    /// A 404 means the indexer's base moved (a relaunch): read the status again, once.
    func syncRetryingBase(_ limit: Int) async throws -> Result {
        do {
            return try await syncOnce(limit)
        } catch is IndexerBaseMoved {
            return try await syncOnce(limit)
        }
    }

    func syncOnce(_ limit: Int) async throws -> Result {
        try markSyncing()
        try tick()
        let status = try await indexer.status()
        if let h = status.halted { throw IndexerHalted(h) }
        guard let c = status.chainID else { throw PrivacyError("the privacy indexer names no chain yet") }
        if c != chainID { throw PrivacyError("the privacy indexer follows \(c), not \(chainID)") }
        if store.state.chainID != chainID || store.state.genesis != status.genesis {
            try await switchChain(status.genesis)
            try markSyncing()
        }
        try await readTip()
        ownSpendMissing = false
        beginDenoms()
        var newNotes: [OwnedNote] = []
        var spent: [OwnedNote] = []
        var newStake: [OwnedStakeNote] = []
        var roots: LatestRoots
        var pass = 0
        while true {
            newNotes += try await syncNotes(limit)
            spent += try await syncNullifiers(limit)
            newStake += try await syncStakeNotes(limit)
            try await syncStakeNullifiers(limit)
            try await syncIdentity(limit)
            try tick()
            roots = try await indexer.rootsLatest()
            try await boundRoots(roots)
            pass += 1
            if try atIndexerTip(roots) || pass >= Self.maxPasses { break }
        }
        try await rescanRecords(limit)
        await resolveUnresolved()
        await releaseStalePending()
        // The activity list's clock (the tip this sync read anyway) and its sent txs in a block.
        let clockTip = tip
        store.mutate { s in
            if let clockTip { s.activity.tick(height: clockTip.height, time: clockTip.time.flatMap { $0 <= UInt64(Int64.max) ? Int64($0) : nil }) }
            PrivateActivity.settle(&s)
        }
        let verified = try await verifyRoots(roots)
        // A registration is matched only against an identity
        // tree this same sync verified against the chain's; an unverified one
        // waits (its leaves are kept) for a sync that verifies. Once a sync,
        // after every pass: the record search is budgeted per sync.
        if verified {
            // The resync reached the verified tip: a carried mark whose note
            // it did not find again has nothing left to hold.
            store.mutate { $0.carriedMarks = [:] }
            await matchRecords()
            resolvePending()
            // An identity from before (or a reset) whose leaf this verified tree holds is verified now.
            if let id = store.state.identity, !id.verified, identityStatus() == .live { store.mutate { $0.identity?.verified = true } }
        }
        try store.save()
        return Result(syncedHeight: store.state.notesHeight, newNotes: newNotes, spent: spent, noteRoot: store.noteTree.root(),
                      identityRoot: store.identityTree.root(), newStake: newStake, identityStatus: identityStatus(), verified: verified)
    }

    /// The indexer names a (chain id, genesis) other than the store's.
    /// The LCD must confirm it (its chain id, its block 1 hash) before
    /// anything is wiped; an indexer's word alone never drops the identity.
    /// A first sync goes ahead when the LCD cannot say (the root checks still
    /// guard it) but not when it says otherwise. A confirmed relaunch keeps
    /// the identity record (its leaf is re-verified against the new tree by
    /// `identityStatus`), the pending registration and the passport
    /// nullifier; everything else is the old chain's and goes.
    func switchChain(_ genesis: String?) async throws {
        let old = store.state
        let switching = old.chainID == chainID && old.genesis != nil
        let id = await chain.chainIdentity()
        let confirmed = id != nil && id!.chainID == chainID && id!.genesis != nil && id!.genesis == genesis
        let contradicted = id != nil && (id!.chainID != chainID || (id!.genesis != nil && id!.genesis != genesis))
        if genesis == nil || contradicted || (switching && !confirmed) {
            let m = "unverified: the indexer names genesis \(genesis ?? "none"), which the chain does not confirm" +
                (id.map { " (the LCD serves \($0.chainID), genesis \($0.genesis ?? "unknown"))" } ?? " (the LCD could not say)")
            store.mutate { $0.rootsVerified = false; $0.rootsError = m }
            try store.save()
            throw GenesisUnverified(message: m)
        }
        // A store with no genesis recorded (same chain id, written before the
        // wallet kept one) is treated like a switch: the synced data goes,
        // the registration stays.
        let noGenesisRecorded = old.chainID == chainID && old.genesis == nil
        if switching || noGenesisRecorded { try store.switchGenesis(genesis!) } else { try store.reset(chainID: chainID, genesis: genesis) }
    }

    /// Every height /roots/latest names, bounded by the chain's tip.
    func boundRoots(_ roots: LatestRoots) async throws {
        try await bounded("roots synced", roots.syncedHeight)
        for r in [roots.note, roots.identity, roots.stake].compactMap({ $0 }) { try await bounded("root", r.height) }
    }

    /// Whether every local tree is the indexer's latest; a tree of the same
    /// size with another root, or a larger one, is inconsistent (the stream
    /// and the roots disagree), a smaller one just means the indexer moved on.
    func atIndexerTip(_ roots: LatestRoots) throws -> Bool {
        var tip = true
        func check(_ name: String, _ r: RootRecord?, _ tree: MerkleTree) throws {
            let size = r?.treeSize ?? 0
            // More than the indexer now says it has: what it served before is not its tree.
            if tree.size > size { throw Inconsistent(message: "\(name) tree holds \(tree.size) leaves, the indexer's latest \(size)") }
            if size != tree.size { tip = false; return }
            if let r, r.root != tree.root() { throw Inconsistent(message: "\(name) tree root differs from the indexer's at \(size)") }
        }
        try check("note", roots.note, store.noteTree)
        try check("identity", roots.identity, store.identityTree)
        try check("stake", roots.stake, store.stakeTree)
        return tip
    }

    /// Every local root against the chain's own (the LCD:
    /// PRIVACY_FORMATS 18 says what that trusts). Only a positive
    /// contradiction is a mismatch, which wipes the synced data and throws
    /// `ChainMismatch`: a note root the chain recorded at another tree size,
    /// or an identity or stake tree that differs from the chain's read at
    /// exactly the indexer's root height (the node echoed that height).
    /// Everything that cannot be established leaves the roots unverified,
    /// and the wallet builds nothing on them and labels what it shows until a
    /// later sync verifies them: a note root the chain no longer
    /// holds (pruned after its window: an indexer far behind, or a forged
    /// root; the two look the same), a tree read at another height, the
    /// indexer still moving, a sampled nullifier the chain does not hold
    /// spent, or the indexer trailing the chain's tip.
    func verifyRoots(_ roots: LatestRoots) async throws -> Bool {
        var problems: [String] = []
        var mismatch: String?
        if store.noteTree.size > 0 {
            let rec = try await chain.noteRoot(store.noteTree.root())
            if rec == nil {
                problems.append("unverified: the chain no longer holds the indexer's note root (the indexer is behind, or its notes are not the chain's)")
            } else if rec!.treeSize != store.noteTree.size {
                mismatch = "the chain recorded the indexer's note root at \(rec!.treeSize) notes, not \(store.noteTree.size)"
            } else if !rec!.valid {
                problems.append("unverified: the indexer is too far behind the chain (its note root is no longer an anchor)")
            }
            // The indexer dates its root as the chain does.
            if let h = rec?.height, let n = roots.note, h != n.height {
                problems.append("unverified: the indexer dates its note root at height \(n.height), the chain at \(h)")
            }
        }
        let tip = try atIndexerTip(roots)
        if !tip { problems.append("unverified: the indexer kept moving; sync again") }
        // The height the indexer claims to be synced to is
        // checked, not taken: the chain's note tree at exactly that height
        // (pinned) must be the one served. A stale indexer naming the
        // current height is caught here (every spend appends notes).
        if mismatch == nil, tip, roots.syncedHeight > 0, let t = await chain.noteTree(height: roots.syncedHeight), t.pinned, t.size != store.noteTree.size {
            problems.append("unverified: the chain's note tree at the indexer's height \(roots.syncedHeight) holds \(t.size) notes, the indexer served \(store.noteTree.size)")
        }
        func tree(_ name: String, _ local: MerkleTree, _ r: RootRecord?, _ read: (UInt64?) async throws -> TreeState) async throws {
            // Pinned to the indexer's root height, which is only the local
            // tree's when the local tree is the indexer's latest.
            if mismatch != nil || !tip { return }
            let height: UInt64? = (r?.height).flatMap { $0 > 0 ? $0 : nil } ?? (roots.syncedHeight > 0 ? roots.syncedHeight : nil)
            let t = try await read(height)
            let localRoot: Fr? = local.size == 0 ? nil : local.root()
            // Two empty trees agree whatever root the chain names for its
            // empty tree: an empty tree has exactly one root.
            if t.size == local.size && (t.root == localRoot || local.size == 0) {
                return
            } else if t.pinned {
                mismatch = "the chain's \(name) tree (\(t.size)) at height \(height.map(String.init) ?? "latest") differs from the indexer's (\(local.size))"
            } else {
                problems.append("unverified: the \(name) tree could not be read at the indexer's height \(height.map(String.init) ?? "latest")")
            }
        }
        try await tree("identity", store.identityTree, roots.identity) { try await self.chain.identityTree(height: $0) }
        try await tree("stake", store.stakeTree, roots.stake) { try await self.chain.stakeTree(height: $0) }
        if let m = mismatch {
            try store.reset(chainID: chainID)
            store.mutate { $0.rootsVerified = false; $0.rootsError = m }
            try store.save()
            throw ChainMismatch(message: m)
        }
        // A sample of the spends this sync read, asked of the chain: an
        // indexer inventing spends is caught without asking about ours.
        var invented = false
        for nf in poolSample.items where await chain.nullifierSpent(nf) == false { invented = true }
        for nf in stakeSample.items where await chain.stakeNullifierSpent(nf) == false { invented = true }
        if invented { problems.append("unverified: the indexer reported a spend the chain does not hold") }
        if ownSpendMissing { problems.append("unverified: a tx of this wallet is in a block but the indexer did not report its spend") }
        // Behind the chain's tip as the LCD says it, the indexer's
        // height having been checked against the chain's note tree above.
        if let tipHeight = try? await readTip().height {
            if tipHeight > roots.syncedHeight, tipHeight - roots.syncedHeight > Self.staleBlocks {
                problems.append("unverified: the indexer is \(tipHeight - roots.syncedHeight) blocks behind the chain")
            }
        } else {
            problems.append("unverified: the node did not say its latest height")
        }
        store.mutate { s in
            s.rootsVerified = problems.isEmpty
            s.rootsError = problems.first
            if problems.isEmpty {
                s.verifiedGeneration = s.syncGeneration
                s.verifiedHeight = max(s.verifiedHeight, roots.syncedHeight)
            }
        }
        return problems.isEmpty
    }

    func checkPage(_ n: Int, _ limit: Int) throws {
        if n > limit { throw Inconsistent(message: "the indexer sent \(n) rows in a page of \(limit)") }
    }

    /// The rows of an aligned position page past `held` (the backend's
    /// paging rule): the page starts at `from`, so the rows before `held` are
    /// ones the wallet holds already, and each must be the very leaf it holds.
    func fresh<R>(_ name: String, _ rows: [R], from: UInt64, held: UInt64, _ position: (R) -> UInt64, same: (R) -> Bool) throws -> [R] {
        try checkPositions(rows.map(position), from: from, name)
        let n = Int(held - from)
        if rows.count < n { throw Inconsistent(message: "a \(name) page from \(from) ends before the \(held) held") }
        for r in rows.prefix(n) where !same(r) { throw Inconsistent(message: "\(name) \(position(r)) differs from the one held") }
        return Array(rows.dropFirst(n))
    }

    /// Positions must follow the cursor one by one and stay within the tree.
    func checkPositions(_ positions: [UInt64], from next: UInt64, _ what: String) throws {
        for (i, p) in positions.enumerated() {
            let (want, o) = next.addingReportingOverflow(UInt64(i))
            if o || p != want { throw Inconsistent(message: "\(what) at position \(p), expected \(o ? "none" : String(want))") }
            if p > Self.maxPosition { throw Inconsistent(message: "\(what) position \(p) beyond the tree") }
        }
    }

    /// A position page must say where it ends (next = from + rows)
    /// and a page that says more follows must carry rows; otherwise the same
    /// page could be asked for forever while the wallet lock is held.
    func checkPositions(_ name: String, from: UInt64, rows: Int, next: UInt64, complete: Bool) throws {
        let (want, o) = from.addingReportingOverflow(UInt64(rows))
        if o || next != want { throw Inconsistent(message: "a \(name) page from \(from) with \(rows) rows names next \(next)") }
        if complete && rows == 0 { throw Inconsistent(message: "an empty \(name) page from \(from) says more follows") }
    }

    /// A height page never moves backwards, and one that says more follows moves forwards.
    func checkHeights<T>(_ name: String, from: UInt64, _ page: HeightPage<T>) async throws {
        try await bounded(name, page)
        if page.nextHeight < from || (page.complete && page.nextHeight <= from) {
            throw Inconsistent(message: "a \(name) page from height \(from) names next \(page.nextHeight)")
        }
        if page.blocks.contains(where: { $0.height < from }) { throw Inconsistent(message: "a \(name) page from height \(from) holds an earlier height") }
    }

    func syncNotes(_ limit: Int) async throws -> [OwnedNote] {
        var found: [OwnedNote] = []
        while true {
            try tick()
            let from = Self.aligned(store.state.notesNext, limit)
            let page = try await indexer.notes(fromPos: from, limit: limit)
            try checkPage(page.rows.count, limit)
            try await bounded("note synced", page.syncedHeight)
            for r in page.rows { try await bounded("note", r.height) }
            try checkPositions("note", from: from, rows: page.rows.count, next: page.nextPos, complete: page.complete)
            let tree = store.noteTree
            let rows = try fresh("note", page.rows, from: from, held: store.state.notesNext, { $0.position }) { tree.leaf($0.position) == $0.cm }
            if !rows.isEmpty {
                store.noteTree.appendAll(rows.map(\.cm))
                for r in rows {
                    if var n = open(r) {
                        if let c = store.mutate({ $0.carriedMarks.removeValue(forKey: n.nf.hex) }) {
                            n.pendingAt = c.at; n.pendingUntil = c.until; n.pendingTx = c.tx
                        }
                        found.append(n)
                        store.mutate { $0.notes.append(n) }
                    } else if let outNote = openOutgoing(r) {
                        store.mutate { s in
                            if !s.outgoingNotes.contains(where: { $0.position == outNote.position }) {
                                s.outgoingNotes.append(outNote)
                            }
                        }
                    }
                }
                store.mutate { $0.notesNext += UInt64(rows.count) }
            }
            store.mutate { $0.notesHeight = max($0.notesHeight, page.syncedHeight) }
            if !page.complete { break }
        }
        return found
    }

    /// A restore's record scan grew its window (it found a record near the
    /// top of it) after notes it had already passed carried a record's magic
    /// and no tag it tried: those notes are tried again, from the earliest,
    /// with the wider window, so a record past the old window is not missed
    /// for good. Only the record side of `open` runs (its state is keyed by
    /// note position, so a record seen again changes nothing); the notes are
    /// the ones held, each checked against the local tree. Repeats while the
    /// window keeps growing, up to `maxRecordRescans` a sync. As Android.
    func rescanRecords(_ limit: Int) async throws {
        var rounds = 0
        while let start = store.state.unmatchedRecordFrom, start < store.state.notesNext,
              Self.maxRecordGeneration(store.state) > store.state.unmatchedRecordWindow, rounds < Self.maxRecordRescans {
            rounds += 1
            let end = store.state.notesNext
            var pos = start
            // Found again by this pass, with the window it tries them with.
            store.mutate { $0.unmatchedRecordFrom = nil; $0.unmatchedRecordWindow = 0 }
            while pos < end {
                try tick()
                let from = Self.aligned(pos, limit)
                let page = try await indexer.notes(fromPos: from, limit: limit)
                try checkPage(page.rows.count, limit)
                try checkPositions("note", from: from, rows: page.rows.count, next: page.nextPos, complete: page.complete)
                if page.rows.isEmpty { throw Inconsistent(message: "a note page from \(from) ends before the \(end) held") }
                try checkPositions(page.rows.map(\.position), from: from, "note")
                for r in page.rows where r.position >= pos && r.position < end {
                    if store.noteTree.leaf(r.position) != r.cm { throw Inconsistent(message: "note \(r.position) differs from the one held") }
                    // Value-0 rows are all `open` keeps; a note with value is held already.
                    _ = open(r)
                }
                pos = from + UInt64(page.rows.count)
            }
        }
    }

    /// A note row is ours if its ciphertext opens with our ek and the opening
    /// reproduces the cm under our owner key: a v1 ciphertext (217 bytes,
    /// value inside), or a value-blind v2 one (177 bytes) against the asset
    /// and value the chain published on the row. Every note the chain mints
    /// carries v2, so the mnemonic alone finds everything. A value-0 v1 note
    /// is kept only as a registration record (its memo).
    func open(_ r: NoteRow) -> OwnedNote? {
        // The row's amount is only checked here, never
        // learned from: a denom is learned once a note of ours reproduces
        // its cm with it.
        let amount = Self.publicAmount(r.amount)
        let note: NotePlaintext
        let origin: NoteOrigin = r.ciphertext.isEmpty ? .open : (r.ciphertext.count == NoteCipher.blindCiphertextBytes ? .blind : .output)
        switch r.ciphertext.count {
        // An open mint (the referral note to a handle we hold):
        // no ciphertext, the opening on the row. Ours if its owner_pk is ours
        // and the opening with the public amount recomputes the row's cm
        // (which the tree check pins to the chain's root). Matched here, over
        // the whole stream: no query ever names our owner_pk.
        case 0:
            guard let a = amount, let owner = r.ownerPK, let rho = r.rho, let rcm = r.rcm, owner == keys.ownerPK else { return nil }
            let n = NotePlaintext(denom: a.denom, value: a.value, rho: rho, rcm: rcm)
            guard n.cm(ownerPK: keys.ownerPK) == r.cm else { return nil }
            note = n
        case NoteCipher.blindCiphertextBytes:
            guard let a = amount, let n = NoteCipher.tryDecryptBlind(r.ciphertext, cm: r.cm, denom: a.denom, value: a.value, keys: keys) else { return nil }
            note = n
        case NoteCipher.ciphertextBytes:
            guard let n = NoteCipher.tryDecrypt(r.ciphertext, cm: r.cm, keys: keys, denoms: assetDenoms) else { return nil }
            note = n
        default:
            return nil
        }
        // A value past 2^63-1 is not one the wallet holds (PRIVACY_FORMATS 4; as Android).
        if note.value > UInt64(Int64.max) { return nil }
        if note.value == 0 {
            let gens = Self.maxRecordGeneration(store.state)
            let reg = Self.parseRegMemo(nk: keys.nk, note.memo, maxGeneration: gens)
            let state = Self.parseStateRecord(nk: keys.nk, note.memo, maxGeneration: gens)
            // A record's magic and none of the tags tried: perhaps a generation past
            // the window, tried again if the window grows (`rescanRecords`).
            if reg == nil, state == nil, Self.recordCandidate(note.memo) {
                store.mutate { s in
                    if s.unmatchedRecordFrom.map({ r.position < $0 }) ?? true { s.unmatchedRecordFrom = r.position }
                    s.unmatchedRecordWindow = s.unmatchedRecordWindow <= 0 ? gens : min(s.unmatchedRecordWindow, gens)
                }
            }
            if let m = reg, !store.state.regRecords.contains(where: { $0.position == r.position }) {
                store.mutate { s in
                    s.regRecords.append(RegRecord(height: r.height, position: r.position, dscKey: m.dscKey, country: m.country, builtAt: m.builtAt,
                                                  generation: m.generation))
                    if s.regRecords.count > Self.maxRecords, let i = s.regRecords.indices.min(by: { s.regRecords[$0].height < s.regRecords[$1].height }) {
                        s.regRecords.remove(at: i)
                    }
                }
            }
            if let rec = state {
                let t = now()
                store.mutate { Self.applyStateRecord(&$0, position: r.position, height: r.height, rec.record, now: t, generation: rec.generation) }
            }
            return nil
        }
        learnOwn(note.denom)
        return OwnedNote(position: r.position, height: r.height, note: note, cm: r.cm,
                         nf: PrivacyHash.nf(nk: keys.nk, rho: note.rho, position: r.position), origin: origin)
    }

    /// Outgoing note recovery via our OutgoingViewingKey (`ovk`): opens the
    /// action's 80-byte `out_ciphertext` to recover `(recipientEKPub, esk)`,
    /// then opens the note's 217-byte v1 ciphertext to recover amount/denom/memo.
    func openOutgoing(_ r: NoteRow) -> OutgoingNote? {
        guard r.ciphertext.count == NoteCipher.ciphertextBytes,
              let cv = r.cv, cv.count == 64,
              let cvPoint = try? Grumpkin.Point(bytes: cv), !cvPoint.isInfinity,
              let outCt = r.outCiphertext, outCt.count == NoteCipher.outCiphertextBytes
        else { return nil }
        let epk = Data(r.ciphertext.prefix(32))
        guard let (recEK, esk) = NoteCipher.tryDecryptOutCiphertext(ovk: keys.ovk, outCiphertext: outCt, cm: r.cm, cv: cv, epk: epk),
              let note = NoteCipher.tryDecryptWithEsk(r.ciphertext, cm: r.cm, recipientEKPub: recEK, esk: esk, denoms: assetDenoms),
              note.value > 0, note.value <= UInt64(Int64.max)
        else { return nil }
        return OutgoingNote(
            position: r.position,
            height: r.height,
            denom: note.denom,
            value: note.value,
            recipientEKPubHex: recEK.map { String(format: "%02x", $0) }.joined(),
            eskHex: esk.map { String(format: "%02x", $0) }.joined(),
            memo: note.memo
        )
    }

    static func publicAmount(_ amount: String?) -> (value: UInt64, denom: String)? {
        guard let amount else { return nil }
        let digits = amount.prefix { $0.isASCII && $0.isNumber }
        let denom = String(amount.dropFirst(digits.count))
        // An SDK denom only; never the wallet's own "asset/" name.
        guard !digits.isEmpty, Denoms.valid(denom), let v = UInt64(digits), v <= UInt64(Int64.max) else { return nil }
        return (v, denom)
    }

    /// A denom a note of ours carries (its cm binds it): learned and kept.
    func learnOwn(_ denom: String) {
        if assetDenoms.learn(denom), store.state.denoms.count < Denoms.max { store.mutate { _ = $0.denoms.insert(denom) } }
    }

    /// The persisted denoms are the ones of notes this wallet
    /// holds (anything else a store learned before is dropped), at most
    /// `Denoms.max`, and the lookup is built from them once for the sync. A
    /// held note named "asset/<hex>" whose id is now known is renamed (same
    /// asset, same cm), which also undoes a relabel an indexer slipped into
    /// a store before rows' denoms were checked.
    func beginDenoms() {
        chainAssetsRead = false
        validatorsRead = false
        stakeOperators = []
        let own = Set((store.state.notes.map(\.note.denom) + store.state.stakeNotes.map(\.denom)).filter(Denoms.valid))
        let kept = Set(own.sorted().prefix(Denoms.max))
        store.mutate { $0.denoms = kept }
        assetDenoms = AssetDenoms(kept)
        renameResolved()
    }

    /// Renames every held "asset/<hex>" note whose id the lookup now knows.
    func renameResolved() {
        let p = NotePlaintext.unresolvedPrefix
        guard store.state.notes.contains(where: { $0.note.denom.hasPrefix(p) }) else { return }
        let d = assetDenoms
        var added: [String] = []
        store.mutate { s in
            for i in s.notes.indices where s.notes[i].note.denom.hasPrefix(p) {
                let name = d.resolve(s.notes[i].note.asset)
                if !name.hasPrefix(p) { s.notes[i] = s.notes[i].withDenom(name); added.append(name) }
            }
            for a in added where s.denoms.count < Denoms.max { s.denoms.insert(a) }
        }
    }

    /// A held note whose asset id the wallet cannot name: the chain's asset
    /// list, read at most once a sync, each entry learned only if its id is
    /// the denom's own.
    func resolveUnresolved() async {
        guard !chainAssetsRead, store.state.notes.contains(where: { $0.note.denom.hasPrefix(NotePlaintext.unresolvedPrefix) }) else { return }
        chainAssetsRead = true
        guard let list = await chain.assets() else { return }
        for a in list.prefix(Denoms.max) { assetDenoms.learn(a.denom, id: a.id) }
        renameResolved()
    }

    func syncNullifiers(_ limit: Int) async throws -> [OwnedNote] {
        var mine: [Fr: Int] = [:]
        for (i, n) in store.state.notes.enumerated() where n.unspent { mine[n.nf] = i }
        // The spot-check sample never holds one of ours (spent or not): asking
        // the chain about it would name our note (PRIVACY_FORMATS 18).
        let own = Set(store.state.notes.map(\.nf))
        var spent: [OwnedNote] = []
        // Only up to the height the note stream reached: a note found next
        // time could otherwise have been spent in a block this pass skipped.
        let ceiling = store.state.notesHeight
        while store.state.nullifiersNext <= ceiling {
            try tick()
            let page = try await indexer.nullifiers(fromHeight: store.state.nullifiersNext, limit: limit)
            try checkPage(page.blocks.reduce(0) { $0 + $1.items.count }, max(limit, Self.maxHeightPageRows))
            try await checkHeights("nullifier", from: store.state.nullifiersNext, page)
            for (h, nfs) in page.blocks {
                if h > ceiling { break }
                for nf in nfs where !own.contains(nf) { poolSample.offer(nf) }
                for nf in nfs {
                    if let i = mine[nf] {
                        store.mutate { $0.notes[i].spentHeight = h }
                        spent.append(store.state.notes[i])
                    }
                }
            }
            store.mutate { $0.nullifiersNext = min(page.nextHeight, ceiling &+ 1) }
            if !page.complete { break }
        }
        return spent
    }

    /// A note marked pending by a broadcast is released (spendable again)
    /// only once its tx can no longer land: the chain's tip (LCD)
    /// is past the tx's timeout_height and this wallet has read the nullifier
    /// stream through that height without seeing its nullifier. Never by the
    /// wall clock. Marks made before txs carried a timeout keep the old
    /// 15-minute rule.
    func releaseStalePending() async {
        let t = now()
        let needsTip = store.state.notes.contains { $0.unspent && $0.pendingUntil != nil } ||
            store.state.stakeNotes.contains { $0.unspent && $0.pendingUntil != nil }
        let tipHeight = needsTip ? (try? await readTip())?.height : nil
        let st = store.state
        let poolRead = st.nullifiersNext == 0 ? 0 : st.nullifiersNext - 1
        let stakeRead = st.stakeNullifiersNext == 0 ? 0 : st.stakeNullifiersNext - 1
        // Past its timeout and read through: the chain's word on its tx.
        func due(_ at: Int64?, _ until: UInt64?, _ readThrough: UInt64) -> Bool {
            guard at != nil, let until, let tipHeight else { return false }
            return readThrough >= until && tipHeight > until
        }
        var status: [String: TxStatus?] = [:]
        // Marks whose timeout no sane tip gives are asked about too.
        func outsized(_ at: Int64?, _ until: UInt64?) -> Bool {
            guard let at, let until else { return false }
            return !PrivateTxEngine.timeoutSane(until, verifiedNow: st.verifiedHeight) && t - at > Self.pendingTimeout
        }
        for h in Set(st.notes.filter { $0.unspent && (due($0.pendingAt, $0.pendingUntil, poolRead) || outsized($0.pendingAt, $0.pendingUntil)) }.compactMap(\.pendingTx) +
                     st.stakeNotes.filter { $0.unspent && (due($0.pendingAt, $0.pendingUntil, stakeRead) || outsized($0.pendingAt, $0.pendingUntil)) }.compactMap(\.pendingTx)) {
            status[h] = await chain.txStatus(h)
        }
        var missing = false
        func release(_ at: Int64?, _ until: UInt64?, _ hash: String?, _ readThrough: UInt64) -> Bool {
            guard let at else { return false }
            guard let until else { return t - at > Self.pendingTimeout }
            // A timeout no sane tip gives (a node inflated the
            // tip at send) is never reached: the tx's status alone settles
            // it, after the mempool's grace.
            if !PrivateTxEngine.timeoutSane(until, verifiedNow: st.verifiedHeight) {
                guard let hash, t - at > Self.pendingTimeout else { return false }
                switch status[hash] ?? nil {
                case .missing?, .failed?: return true
                default: return false
                }
            }
            guard due(at, until, readThrough) else { return false }
            // A mark made before marks carried the hash: the timeout alone.
            guard let hash else { return true }
            switch status[hash] ?? nil {
            case .missing?, .failed?: return true
            case .committed?: missing = true; return false
            case nil: return false
            }
        }
        // A tx whose marks go is one the chain says did not land, or failed: its activity row says so.
        func failed(_ s: inout PrivacyState, _ hash: String?) {
            guard let hash else { return }
            let failedInBlock: Bool = { if case .some(.some(.failed)) = status[hash] { return true }; return false }()
            s.activity.fail(hash, reason: failedInBlock ? PrivateActivity.failedInBlock : PrivateActivity.neverLanded)
        }
        store.mutate { s in
            for i in s.notes.indices where s.notes[i].unspent && release(s.notes[i].pendingAt, s.notes[i].pendingUntil, s.notes[i].pendingTx, poolRead) {
                failed(&s, s.notes[i].pendingTx)
                s.notes[i].pendingAt = nil; s.notes[i].pendingUntil = nil; s.notes[i].pendingTx = nil
            }
            for i in s.stakeNotes.indices where s.stakeNotes[i].unspent &&
                release(s.stakeNotes[i].pendingAt, s.stakeNotes[i].pendingUntil, s.stakeNotes[i].pendingTx, stakeRead) {
                failed(&s, s.stakeNotes[i].pendingTx)
                s.stakeNotes[i].pendingAt = nil; s.stakeNotes[i].pendingUntil = nil; s.stakeNotes[i].pendingTx = nil
            }
        }
        if missing { ownSpendMissing = true }
    }

    func syncStakeNotes(_ limit: Int) async throws -> [OwnedStakeNote] {
        var found: [OwnedStakeNote] = []
        while true {
            try tick()
            let from = Self.aligned(store.state.stakeNext, limit)
            let page = try await indexer.stakeNotes(fromPos: from, limit: limit)
            try checkPage(page.rows.count, limit)
            try await bounded("stake note synced", page.syncedHeight)
            for r in page.rows { try await bounded("stake note", r.height) }
            try checkPositions("stake note", from: from, rows: page.rows.count, next: page.nextPos, complete: page.complete)
            let tree = store.stakeTree
            let rows = try fresh("stake note", page.rows, from: from, held: store.state.stakeNext, { $0.position }) { tree.leaf($0.position) == $0.cm }
            if !rows.isEmpty {
                let opened = rows.compactMap { r in Self.openStake(r, keys: keys).map { (r, $0) } }
                // derth/<valoper> by the chain's validator list, read once, only when a note of ours needs it.
                // Before anything is appended: a list that cannot be read fails the sync
                // here, so the cursor never passes a note of ours it could not name.
                if !validatorsRead, opened.contains(where: { assetDenoms.resolve($0.1.asset).hasPrefix(NotePlaintext.unresolvedPrefix) }) {
                    guard let ops = await chain.validatorOperators() else {
                        throw PrivacyError("the validator list could not be read, so a stake note of this wallet cannot be named yet")
                    }
                    validatorsRead = true
                    stakeOperators = Array(ops.prefix(Denoms.max))
                    for op in stakeOperators { assetDenoms.learn("derth/\(op)") }
                }
                // A vintage's suffixed denom (v1.3.0): every month from the
                // floor to next month, for every validator, matched by id and
                // only the matches learned. The range is the wallet's own (the
                // device clock and the tip's time), never the node's vintage
                // context: a base or month a node misreports would leave a
                // note of ours unnamed, and the cursor would pass it. As Android.
                let unnamed = Set(opened.map(\.1.asset).filter { assetDenoms.resolve($0).hasPrefix(NotePlaintext.unresolvedPrefix) })
                if !unnamed.isEmpty, !stakeOperators.isEmpty {
                    // The tip's time only ahead of a slow clock, and by a month at most: a far-future time is a long loop.
                    let t = max(now(), min(tip?.time.map { Int64(clamping: $0) } ?? 0, now() + 31 * 86_400))
                    let base = store.state.vintageBase
                    let first = Vintage.valid(base) ? min(base, Self.vintageFloor) : Self.vintageFloor
                    for d in Self.vintageDenoms(operators: stakeOperators, from: first, through: Vintage.addMonths(Vintage.monthOf(t), 1),
                                                matching: unnamed) { learnOwn(d) }
                }
                store.stakeTree.appendAll(rows.map(\.cm))
                for (r, o) in opened {
                    if var n = ownedStake(r, o) {
                        if let c = store.mutate({ $0.carriedMarks.removeValue(forKey: n.nf.hex) }) {
                            n.pendingAt = c.at; n.pendingUntil = c.until; n.pendingTx = c.tx
                        }
                        found.append(n)
                        store.mutate { $0.stakeNotes.append(n) }
                    }
                }
                store.mutate { $0.stakeNext += UInt64(rows.count) }
            }
            store.mutate { $0.stakeHeight = max($0.stakeHeight, page.syncedHeight) }
            if !page.complete { break }
        }
        return found
    }

    /// The earliest suffixed vintage a stake note is looked for in before the
    /// base vintage is known: earth-3's genesis window. As Android's VINTAGE_FLOOR.
    static let vintageFloor: UInt32 = 202611

    /// The suffixed stake denoms whose asset ids are among `ids`: every
    /// validator's, each month from `from` through `through` (the base
    /// month's unsuffixed denom is learned with the validators).
    static func vintageDenoms(operators: [String], from: UInt32, through: UInt32, matching ids: Set<Fr>) -> [String] {
        guard Vintage.valid(from), Vintage.valid(through) else { return [] }
        var out: [String] = []
        var left = ids
        var m = through
        // Newest first: a note is most likely of a recent month.
        while Vintage.index(m) >= Vintage.index(from), !left.isEmpty {
            for op in operators {
                let d = Vintage.denom(op, m, base: 0)
                if left.remove(PrivacyHash.assetID(d)) != nil { out.append(d) }
            }
            m = Vintage.addMonths(m, -1)
        }
        return out
    }

    /// A stake row is ours if its ciphertext opens (the wallet stake note,
    /// 201 bytes, label inside): every stake note is a stake proof's output.
    /// A zero note (a full exit's padding output) is dropped.
    static func openStake(_ r: StakeNoteRow, keys: PrivacyKeys) -> NoteCipher.StakeOpening? {
        guard let o = NoteCipher.tryDecryptStake(r.ciphertext, cm: r.cm, keys: keys) else { return nil }
        // Zero, or past 2^63-1: nothing the wallet holds (as Android).
        guard o.amount > 0, o.amount <= UInt64(Int64.max) else { return nil }
        return o
    }

    /// The note `o` opened at `r`, named derth/<valoper> (nil: an asset the wallet cannot name is not one it can use).
    func ownedStake(_ r: StakeNoteRow, _ o: NoteCipher.StakeOpening) -> OwnedStakeNote? {
        let denom = assetDenoms.resolve(o.asset)
        guard !denom.hasPrefix(NotePlaintext.unresolvedPrefix) else { return nil }
        learnOwn(denom)
        return OwnedStakeNote(position: r.position, height: r.height, denom: denom, amount: o.amount, rho: o.rho, rcm: o.rcm, cm: r.cm,
                              nf: PrivacyHash.stakeNF(nk: keys.nk, rho: o.rho, position: r.position), label: o.label)
    }

    func syncStakeNullifiers(_ limit: Int) async throws {
        var mine: [Fr: Int] = [:]
        for (i, n) in store.state.stakeNotes.enumerated() where n.unspent { mine[n.nf] = i }
        let own = Set(store.state.stakeNotes.map(\.nf))
        let ceiling = store.state.stakeHeight
        while store.state.stakeNullifiersNext <= ceiling {
            try tick()
            let page = try await indexer.stakeNullifiers(fromHeight: store.state.stakeNullifiersNext, limit: limit)
            try checkPage(page.blocks.reduce(0) { $0 + $1.items.count }, max(limit, Self.maxHeightPageRows))
            try await checkHeights("stake nullifier", from: store.state.stakeNullifiersNext, page)
            for (h, nfs) in page.blocks {
                if h > ceiling { break }
                for nf in nfs where !own.contains(nf) { stakeSample.offer(nf) }
                for nf in nfs { if let i = mine[nf] { store.mutate { $0.stakeNotes[i].spentHeight = h } } }
            }
            store.mutate { $0.stakeNullifiersNext = min(page.nextHeight, ceiling &+ 1) }
            if !page.complete { break }
        }
    }

}
