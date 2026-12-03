import Foundation

/// The transactions this wallet sent, kept on the device: what the activity
/// list is built from.
///
/// Earth's public node lists no transactions by address (a search by address
/// is a scan of that address's whole history on the only validator, round-5
/// R5-E-1), so the wallet remembers the hash of every transaction it
/// broadcast and looks each up by hash. Nothing about which address this is
/// leaves the phone beyond the lookups themselves, which name only the
/// transactions. Per address, newest first, at most ``limit``; hashes only,
/// which are public on the chain anyway. Ports `chain/SentTxLog.kt`.
public final class SentTxLog: @unchecked Sendable {
    /// The app's log, in a backup-excluded file under Application Support
    /// (migrating and purging any legacy UserDefaults entries once).
    public static let standard = SentTxLog(fileURL: SentTxLog.defaultFileURL(), migrateFrom: .standard)
    public static let limit = 50

    private let defaults: UserDefaults?
    private let fileURL: URL?
    private let lock = NSLock()

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        self.fileURL = nil
    }

    public init(fileURL: URL?, migrateFrom legacy: UserDefaults? = nil) {
        self.defaults = nil
        self.fileURL = fileURL
        if let legacy { migrate(from: legacy) }
    }

    private static func defaultFileURL() -> URL? {
        guard let base = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else {
            return nil
        }
        var dir = base.appendingPathComponent("SentTxLog", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir.appendingPathComponent("sent_txs.json")
    }

    private func migrate(from legacy: UserDefaults) {
        lock.lock(); defer { lock.unlock() }
        var map = loadFileLocked()
        var moved = false
        for (k, v) in legacy.dictionaryRepresentation() where k.hasPrefix("sentTxs.") {
            let addr = String(k.dropFirst("sentTxs.".count))
            if let arr = v as? [String], !addr.isEmpty, map[addr] == nil {
                let valid = arr.filter(Self.isHash).map { $0.uppercased() }
                if !valid.isEmpty { map[addr] = Array(valid.prefix(Self.limit)); moved = true }
            }
            legacy.removeObject(forKey: k)
        }
        if moved { saveFileLocked(map) }
    }

    private func loadFileLocked() -> [String: [String]] {
        guard let url = fileURL, let data = try? Data(contentsOf: url),
              let map = try? JSONDecoder().decode([String: [String]].self, from: data)
        else { return [:] }
        return map
    }

    private func saveFileLocked(_ map: [String: [String]]) {
        guard var url = fileURL, let data = try? JSONEncoder().encode(map) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// A tx hash as the LCD names one: 64 hex digits.
    public static func isHash(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }
    }

    private static func key(_ address: String) -> String { "sentTxs." + address }

    /// Records a broadcast the node accepted (CheckTx passed): it may still
    /// land, fail in its block, or be dropped; the lookup says which.
    public func record(_ hash: String, for address: String) {
        guard Self.isHash(hash), !address.isEmpty else { return }
        let h = hash.uppercased()
        lock.lock(); defer { lock.unlock() }
        if let defaults {
            var list = defaults.stringArray(forKey: Self.key(address)) ?? []
            list.removeAll { $0 == h }
            list.insert(h, at: 0)
            defaults.set(Array(list.prefix(Self.limit)), forKey: Self.key(address))
            return
        }
        var map = loadFileLocked()
        var list = map[address] ?? []
        list.removeAll { $0 == h }
        list.insert(h, at: 0)
        map[address] = Array(list.prefix(Self.limit))
        saveFileLocked(map)
    }

    /// This address's sent hashes, newest first.
    public func hashes(for address: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        if let defaults {
            return (defaults.stringArray(forKey: Self.key(address)) ?? []).filter(Self.isHash)
        }
        return (loadFileLocked()[address] ?? []).filter(Self.isHash)
    }

    /// Forgets an address's log (the wallet was removed).
    public func clear(_ address: String) {
        lock.lock(); defer { lock.unlock() }
        if let defaults {
            defaults.removeObject(forKey: Self.key(address))
            return
        }
        var map = loadFileLocked()
        if map.removeValue(forKey: address) != nil { saveFileLocked(map) }
    }

    /// Forgets every address's log (install erased or reinstalled).
    public func clearAll() {
        lock.lock(); defer { lock.unlock() }
        if let defaults {
            for k in defaults.dictionaryRepresentation().keys where k.hasPrefix("sentTxs.") {
                defaults.removeObject(forKey: k)
            }
            return
        }
        if let url = fileURL { try? FileManager.default.removeItem(at: url) }
    }
}
