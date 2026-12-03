import EarthCore
import Foundation

/// Where a referrer handle arrives from and where it is kept until
/// registration (ports `referral/Referral.kt`). Only the
/// verified universal link `https://erth.network/ref/<handle>` names one
/// (`ReferralLink`); there is no custom scheme. Kept in plain defaults: it is
/// a public handle, needed before any wallet exists.
///
/// First write wins, so a later link does not overwrite it; the registrant
/// sees it and may remove or replace it, and one that does not resolve to a
/// live handle at registration is cleared.
public enum ReferralStore {
    private static let legacyKey = "referrer_handle"

    private static func fileURL() -> URL? {
        guard let base = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else {
            return nil
        }
        var dir = base.appendingPathComponent("Referral", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir.appendingPathComponent("referrer.txt")
    }

    private static func migrateIfNeeded() {
        guard let legacy = UserDefaults.standard.string(forKey: legacyKey) else { return }
        UserDefaults.standard.removeObject(forKey: legacyKey)
        if let h = Handles.parse(legacy), var url = fileURL(), !FileManager.default.fileExists(atPath: url.path) {
            try? Data(h.utf8).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        }
    }

    /// The captured referrer handle (without the @), or nil.
    public static func get() -> String? {
        migrateIfNeeded()
        guard let url = fileURL(), let data = try? Data(contentsOf: url) else { return nil }
        return Handles.parse(String(decoding: data, as: UTF8.self))
    }

    /// Records the handle of a universal link if it is one and none is stored. Returns whether it was taken.
    @discardableResult
    public static func capture(_ url: URL?) -> Bool {
        guard let h = ReferralLink.handle(fromLink: url?.absoluteString), get() == nil, var dst = fileURL() else { return false }
        try? Data(h.utf8).write(to: dst, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dst.setResourceValues(values)
        return true
    }

    /// Forgets the stored referrer: removed or replaced by the registrant, or not a live handle.
    public static func clear() {
        UserDefaults.standard.removeObject(forKey: legacyKey)
        if let url = fileURL() { try? FileManager.default.removeItem(at: url) }
    }
}
