import Foundation

/// The wallet's privacy data on disk (or in memory, for tests): `state` and
/// the trees. One directory per wallet, named by a hash of its owner key so
/// wallets in the same app never share notes. Three trees: the pool's notes,
/// the identity leaves and the stake notes.
///
/// Not thread-safe on its own: `PrivacyWallet` holds it behind its lock.
public final class PrivacyStore {
    private static let stateFile = "state.json"
    private let dir: URL?
    /// The install's data key (StateSeal); nil only for a store with no file.
    private let key: Data?
    private let walletID: String
    public private(set) var state: PrivacyState
    public let noteTree: MerkleTree
    public let identityTree: MerkleTree
    public let stakeTree: MerkleTree

    /// state.json exists but does not parse: shown as an error, never silently replaced by an empty state.
    public struct CorruptState: Swift.Error, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// A save failed (the state file, or a tree's files): surfaced, never silent.
    public struct SaveFailed: Swift.Error, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    private let fileStores: [FileNodeStore]

    private init(dir: URL?, key: Data? = nil, walletID: String = "") throws {
        self.dir = dir
        self.key = key
        self.walletID = walletID
        let files = dir.map { d in ["notes", "identity", "stake"].map { FileNodeStore(directory: d.appendingPathComponent($0)) } }
        fileStores = files ?? []
        let noteNodes: NodeStore = files?[0] ?? MemNodeStore()
        let identityNodes: NodeStore = files?[1] ?? MemNodeStore()
        let stakeNodes: NodeStore = files?[2] ?? MemNodeStore()
        var loaded: PrivacyState?
        var contents: StateSeal.Contents?
        if let dir {
            let url = dir.appendingPathComponent(Self.stateFile)
            if FileManager.default.fileExists(atPath: url.path) {
                do {
                    let c = try StateSeal.open(Data(contentsOf: url), key: key, walletID: walletID)
                    contents = c
                    switch c {
                    case let .legacy(json), let .opened(json): loaded = try JSONDecoder().decode(PrivacyState.self, from: json)
                    case .otherKey: loaded = nil
                    }
                } catch {
                    throw CorruptState(message: "this wallet's private data (\(Self.stateFile)) is unreadable: \(error.localizedDescription)")
                }
            }
        }
        state = loaded ?? PrivacyState()
        noteTree = MerkleTree(store: noteNodes, size: state.notesNext)
        identityTree = MerkleTree(store: identityNodes, size: state.identityNext)
        stakeTree = MerkleTree(store: stakeNodes, size: state.stakeNext)
        switch contents {
        // Sealed under an earlier install's key (the vault, and with it the
        // key, was made anew): unreadable, and everything in it is found again
        // by a sync from the mnemonic. Its trees go too.
        case .otherKey:
            noteTree.clear(); identityTree.clear(); stakeTree.clear()
            try save()
        // Plaintext from before sealing: sealed now, not at some later save.
        case .legacy where key != nil:
            try save()
        default:
            break
        }
    }

    public static func memory() -> PrivacyStore { try! PrivacyStore(dir: nil) } // no file: nothing to fail

    private final class WeakStore { weak var store: PrivacyStore?; init(_ s: PrivacyStore) { store = s } }

    /// Open stores by directory. `sharedStores` holds them while a session
    /// is open; `lockAll` lets go of it, and only `liveStores` (weak) still
    /// finds one a task finishing after the lock holds, so the next unlock
    /// reopens that same instance and never a second one beside it. One
    /// nothing holds is gone, key copy and decrypted state with it.
    nonisolated(unsafe) private static var sharedStores: [String: PrivacyStore] = [:]
    nonisolated(unsafe) private static var liveStores: [String: WeakStore] = [:]
    private static let sharedLock = NSLock()

    /// The process's one store for a wallet's directory: two
    /// instances on one directory each save their whole state over the
    /// other's. Every app path opens stores through this.
    public static func shared(root: URL, walletID: String, key dataKey: Data) throws -> PrivacyStore {
        let key = root.appendingPathComponent("privacy").appendingPathComponent(walletID).standardizedFileURL.path
        sharedLock.lock(); defer { sharedLock.unlock() }
        if let s = sharedStores[key] { return s }
        let s = try liveStores[key]?.store ?? open(root: root, walletID: walletID, key: dataKey)
        sharedStores[key] = s
        liveStores[key] = WeakStore(s)
        return s
    }

    /// At lock: the process stops holding any store (see `sharedStores`).
    public static func lockAll() {
        sharedLock.lock(); defer { sharedLock.unlock() }
        sharedStores = [:]
        liveStores = liveStores.filter { $0.value.store != nil }
    }

    /// Seals every wallet's plaintext state.json from before sealing under
    /// `key`, not just the stores the user opens again: a wallet never
    /// selected after the upgrade would otherwise keep its notes,
    /// registration and handle in plaintext. The store id (the directory
    /// name) is all the seal's AAD needs. A store open in this process is
    /// skipped (opening one seals it); the lock is held per directory, so
    /// none opens mid-seal. The plaintext is replaced atomically: its file
    /// is unlinked under its per-file Data Protection key, which is what
    /// erases it. Returns how many were sealed; one that fails is left for
    /// the next unlock.
    @discardableResult
    public static func sealLegacy(root: URL, key: Data) -> Int {
        let top = root.appendingPathComponent("privacy")
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: top, includingPropertiesForKeys: [.isDirectoryKey]) else { return 0 }
        var sealed = 0
        for d in dirs where (try? d.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            let url = d.appendingPathComponent(stateFile)
            guard fm.fileExists(atPath: url.path) else { continue }
            sharedLock.lock()
            defer { sharedLock.unlock() }
            let path = d.standardizedFileURL.path
            if sharedStores[path] != nil || liveStores[path]?.store != nil { continue }
            let id = d.lastPathComponent
            guard let plain = try? Data(contentsOf: url), case .legacy(_)? = (try? StateSeal.open(plain, key: key, walletID: id)),
                  let data = try? StateSeal.seal(plain, key: key, walletID: id),
                  (try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil
            else { continue }
            sealed += 1
        }
        return sealed
    }

    /// `key`: the install's data key (WalletStore.Opened.dataKey), which seals state.json.
    public static func open(root: URL, walletID: String, key: Data) throws -> PrivacyStore {
        let top = root.appendingPathComponent("privacy")
        let d = top.appendingPathComponent(walletID)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        // The notes, trees and registration are derivable from the
        // mnemonic and the chain; a device backup (iCloud, iTunes/Finder)
        // would only carry this wallet's private history off the device.
        excludeFromBackup(top)
        excludeFromBackup(d)
        return try PrivacyStore(dir: d, key: key, walletID: walletID)
    }

    /// Deletes a wallet's private data (notes, identity, records, trees) when
    /// the wallet is forgotten: every file is overwritten with
    /// zeros and synced before it is unlinked (best effort on flash; the
    /// app's sandbox and Data Protection are the real boundary). `walletID`
    /// nil: every wallet's.
    public static func delete(root: URL, walletID: String? = nil) throws {
        let top = root.appendingPathComponent("privacy")
        let target = walletID.map { top.appendingPathComponent($0) } ?? top
        sharedLock.lock()
        let prefix = target.standardizedFileURL.path
        sharedStores = sharedStores.filter { $0.key != prefix && !$0.key.hasPrefix(prefix + "/") }
        liveStores = liveStores.filter { $0.key != prefix && !$0.key.hasPrefix(prefix + "/") }
        sharedLock.unlock()
        let fm = FileManager.default
        guard fm.fileExists(atPath: target.path) else { return }
        if let e = fm.enumerator(at: target, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let url as URL in e where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                if let h = try? FileHandle(forUpdating: url) {
                    let n = (try? h.seekToEnd()) ?? 0
                    try? h.seek(toOffset: 0)
                    var left = n
                    let zeros = Data(count: 64 * 1024)
                    while left > 0 { let k = Int(min(left, UInt64(zeros.count))); try? h.write(contentsOf: zeros.prefix(k)); left -= UInt64(k) }
                    try? h.synchronize()
                    try? h.close()
                }
            }
        }
        try fm.removeItem(at: target)
    }

    /// Marks `url` (and so everything under it) as excluded from device backups.
    static func excludeFromBackup(_ url: URL) {
        var u = url
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? u.setResourceValues(v)
    }

    public func mutate<T>(_ body: (inout PrivacyState) throws -> T) rethrows -> T { try body(&state) }

    /// Persists state after the trees, so a crash between the two leaves
    /// state behind (and resyncs) rather than ahead. The state is written
    /// atomically (a temp file renamed over it); any failure, the trees'
    /// included, throws (never silent).
    public func save() throws {
        noteTree.flush(); identityTree.flush(); stakeTree.flush()
        for f in fileStores { if let e = f.takeError() { throw SaveFailed(message: "could not save this wallet's private data: \(e)") } }
        guard let dir else { return }
        guard let key else { throw SaveFailed(message: "a stored wallet's private data needs the data key to be saved") }
        do {
            let data = try StateSeal.seal(try JSONEncoder().encode(state), key: key, walletID: walletID)
            try data.write(to: dir.appendingPathComponent(Self.stateFile), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            throw SaveFailed(message: "could not save this wallet's private data: \(error.localizedDescription)")
        }
    }

    /// Forgets the synced data. On the same chain (an inconsistent sync, a
    /// root mismatch) it keeps the Groundworks split, the registration (its
    /// leaf only when it was matched against a verified tree; or
    /// the one pending) and what the wallet itself cast (claims, caretaker
    /// split, handle, the moves, its stake votes); a different chain or genesis (a relaunch under the same chain
    /// id) keeps only the Groundworks split.
    public func reset(chainID: String?) throws { try reset(chainID: chainID, genesis: state.genesis) }

    public func reset(chainID: String?, genesis: String?) throws {
        noteTree.clear()
        identityTree.clear()
        stakeTree.clear()
        let old = state
        var s = PrivacyState()
        s.chainID = chainID
        s.genesis = genesis
        s.groundworksSplit = old.groundworksSplit
        s.groundworksChosen = old.groundworksChosen
        if old.chainID == chainID && old.genesis == genesis {
            s.pendingUnbonds = old.pendingUnbonds
            // Every generation's slot: registrations (verified ones), handles, splits, moves.
            Self.keepSlots(old, &s) { $0.verified }
            s.pendingRegistration = old.pendingRegistration
            s.registrationKeepUntil = old.registrationKeepUntil
            s.stakeVotes = old.stakeVotes
            s.groundworksExpiresAt = old.groundworksExpiresAt
            s.labelWindowSeconds = old.labelWindowSeconds
            s.vintageBase = old.vintageBase; s.vintageCurrent = old.vintageCurrent
            s.claimedDays = old.claimedDays
            // What it sent and expects: the resync finds the notes again and folds them in.
            s.activity = old.activity
            Self.keepHandleState(old, &s)
            // Notes a tx in flight spends stay unspendable through the resync.
            s.carriedMarks = old.carriedMarks
            for n in old.notes where n.unspent { if let at = n.pendingAt { s.carriedMarks[n.nf.hex] = CarriedMark(at: at, until: n.pendingUntil, tx: n.pendingTx) } }
            for n in old.stakeNotes where n.unspent { if let at = n.pendingAt { s.carriedMarks[n.nf.hex] = CarriedMark(at: at, until: n.pendingUntil, tx: n.pendingTx) } }
        } else if old.chainID == nil {
            // Never synced: what a switch moved to this identity was
            // recorded for the chain the app follows (PrivacyWallet.recordIncoming).
            Self.keepSlots(old, &s) { _ in false }
            Self.keepHandleState(old, &s)
            // A gas grant asked for before the first sync is still expected.
            s.activity = old.activity
        }
        state = s
        try save()
    }

    /// What a reset keeps of the moves and state records: the records already
    /// applied are not applied again over what the wallet did since (a resync
    /// reads them from the start), and moves in flight stay in flight.
    private static func keepHandleState(_ old: PrivacyState, _ s: inout PrivacyState) {
        s.voidRecordHeights = old.voidRecordHeights
        s.verifiedHeight = old.verifiedHeight
    }

    /// Every generation's slot (what each identity holds and its moves, the
    /// records applied), the generation the wallet acts as and its floor; a
    /// registration only where `keepIdentity`.
    private static func keepSlots(_ old: PrivacyState, _ s: inout PrivacyState, _ keepIdentity: (IdentityRecord) -> Bool) {
        s.generation = old.generation
        s.generationFloor = old.generationFloor
        for (g, t0) in old.identities {
            var t = t0
            if let id = t.identity, !keepIdentity(id) { t.identity = nil }
            s.identities[g] = t
        }
    }

    /// A relaunch of the same chain id under a new genesis, confirmed by the
    /// LCD: the synced data goes, but the registration stays (the
    /// identity record, its passport nullifier, a pending registration) and
    /// so does the Groundworks split; the old chain's bookkeeping does not.
    public func switchGenesis(_ genesis: String) throws {
        noteTree.clear()
        identityTree.clear()
        stakeTree.clear()
        let old = state
        var s = PrivacyState()
        s.chainID = old.chainID
        s.genesis = genesis
        s.groundworksSplit = old.groundworksSplit
        s.groundworksChosen = old.groundworksChosen
        // The registration stays: every generation's, and which the wallet acts as.
        s.generation = old.generation
        s.generationFloor = old.generationFloor
        for (g, t) in old.identities { if let id = t.identity { s.withSlot(g) { $0.identity = id } } }
        s.pendingRegistration = old.pendingRegistration
        s.pendingRegistration?.failure = nil
        s.registrationKeepUntil = old.registrationKeepUntil
        state = s
        try save()
    }
}

