import BigInt
import EarthCore
import Foundation

/// Unified calm status across the whole app.
public enum LiveStatus: Equatable, Sendable {
    /// A transaction was just broadcast and balances are updating optimistically.
    case updating
    /// Background sync is catching up to the latest chain height.
    case syncing
    /// Node temporarily unreachable — showing last cached state.
    case offline
    /// Authoritative and caught up.
    case live
}

/// An optimistic UI delta applied immediately when a transaction is accepted by
/// the node and automatically reconciled when `afterTx()` confirms the block
/// (or expired after `ttlSeconds`).
public struct OptimisticEffect: Sendable {
    public let id: UUID
    public var hash: String
    /// Block height the tx landed in, when known. Any `publishPrivacy()` at or
    /// past this height clears `shieldedDeltas` atomically so balances never
    /// double-count.
    public var height: UInt64?
    public let createdAt: Date
    /// Signed deltas to public balances (denom → base-unit delta, e.g. -10_000_000).
    public var publicDeltas: [String: BigInt]
    /// Signed deltas to shielded balances (denom → base-unit delta).
    public var shieldedDeltas: [String: Int64]
    /// Signed delta to staked ERTH display value (uerth).
    public var stakedErthDelta: Int64
    /// Optional optimistic Activity row displayed immediately at the top of the feed.
    public var activityTitle: String?
    public var activityGlyph: ActivityEntry.Glyph
    public var activityCoins: [ActivityCoin]
    public var activityCounterparty: String
    public var isPrivate: Bool

    public static let ttlSeconds: TimeInterval = 90

    public init(
        id: UUID = UUID(),
        hash: String = "",
        height: UInt64? = nil,
        createdAt: Date = Date(),
        publicDeltas: [String: BigInt] = [:],
        shieldedDeltas: [String: Int64] = [:],
        stakedErthDelta: Int64 = 0,
        activityTitle: String? = nil,
        activityGlyph: ActivityEntry.Glyph = .other,
        activityCoins: [ActivityCoin] = [],
        activityCounterparty: String = "",
        isPrivate: Bool = false
    ) {
        self.id = id
        self.hash = hash
        self.height = height
        self.createdAt = createdAt
        self.publicDeltas = publicDeltas
        self.shieldedDeltas = shieldedDeltas
        self.stakedErthDelta = stakedErthDelta
        self.activityTitle = activityTitle
        self.activityGlyph = activityGlyph
        self.activityCoins = activityCoins
        self.activityCounterparty = activityCounterparty
        self.isPrivate = isPrivate
    }

    public var isExpired: Bool { Date().timeIntervalSince(createdAt) > Self.ttlSeconds }

    public var activityEntry: ActivityEntry? {
        guard let title = activityTitle else { return nil }
        return ActivityEntry.optimistic(
            hash: hash,
            title: title,
            glyph: activityGlyph,
            coins: activityCoins,
            counterparty: activityCounterparty,
            isPrivate: isPrivate,
            now: Int64(createdAt.timeIntervalSince1970)
        )
    }
}

/// Lightweight local cache for strictly non-private chain state (public balances,
/// pools, DEX params, total bonded, chain height, staking timing).
///
/// Private notes, keys, and shielded balances are NEVER stored here — they stay
/// exclusively inside the encrypted `PrivacyStore`.
enum ChainCache {
    struct CachedPool: Codable, Sendable {
        let id: UInt64
        let erthReserve: String
        let tokenDenom: String
        let tokenReserve: String
        let volumeErth: String
        let lastTradedDay: Int64

        init(_ p: Dex.Pool) {
            self.id = p.id
            self.erthReserve = p.erthReserve
            self.tokenDenom = p.tokenDenom
            self.tokenReserve = p.tokenReserve
            self.volumeErth = p.volumeErth
            self.lastTradedDay = p.lastTradedDay
        }

        var asPool: Dex.Pool {
            Dex.Pool(
                id: id,
                erthReserve: erthReserve,
                tokenDenom: tokenDenom,
                tokenReserve: tokenReserve,
                volumeErth: volumeErth,
                lastTradedDay: lastTradedDay
            )
        }
    }

    struct Snapshot: Codable, Sendable {
        var savedAt: Int64
        var chainHeight: UInt64
        var totalBonded: String?
        var swapFeePercent: String?
        var lpUnbondingSeconds: Int64?
        var lpOptionShare: Double?
        var stakingUnbondingSeconds: Int64?
        var pools: [CachedPool]
        var publicBalancesByAddress: [String: [String: String]]
    }

    private static var fileURL: URL? {
        guard let dir = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else { return nil }
        return dir.appendingPathComponent("chain_snapshot_v1.json")
    }

    static func load() -> Snapshot? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Snapshot.self, from: data)
    }

    static func save(_ snapshot: Snapshot) {
        guard let url = fileURL, let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func clear() {
        guard let url = fileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
