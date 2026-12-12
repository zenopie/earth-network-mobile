import BigInt
import EarthCore
import Observation
import SwiftUI

extension AppModel {
    // MARK: - unified optimistic & cache layer

    public func applyOptimistic(_ effect: OptimisticEffect) {
        pruneExpiredOptimistic()
        var e = effect
        if let h = e.height, h <= syncedHeight {
            e.shieldedDeltas = [:]
            if e.publicDeltas.isEmpty && e.stakedErthDelta == 0 {
                return
            }
        }
        optimisticEffects.removeAll { !$0.hash.isEmpty && $0.hash == e.hash }
        optimisticEffects.insert(e, at: 0)
        dataVersion &+= 1
    }

    public func reconcileOptimistic(hash: String?) {
        pruneExpiredOptimistic()
        if let hash, !hash.isEmpty {
            optimisticEffects.removeAll { $0.hash.caseInsensitiveCompare(hash) == .orderedSame }
        }
        dataVersion &+= 1
    }

    func reconcileOptimisticShielded(upTo height: UInt64) {
        guard height > 0, !optimisticEffects.isEmpty else { return }
        optimisticEffects = optimisticEffects.compactMap { effect in
            guard let h = effect.height, h <= height else { return effect }
            var updated = effect
            updated.shieldedDeltas = [:]
            if updated.publicDeltas.isEmpty && updated.stakedErthDelta == 0 {
                return nil
            }
            return updated
        }
    }

    func reconcileOptimisticShielded(hash: String?) {
        pruneExpiredOptimistic()
        guard let hash, !hash.isEmpty else { return }
        var changed = false
        optimisticEffects = optimisticEffects.compactMap { effect in
            guard effect.hash.caseInsensitiveCompare(hash) == .orderedSame else { return effect }
            changed = true
            var updated = effect
            updated.shieldedDeltas = [:]
            if updated.publicDeltas.isEmpty && updated.stakedErthDelta == 0 {
                return nil
            }
            return updated
        }
        if changed { dataVersion &+= 1 }
    }

    func pruneExpiredOptimistic() {
        optimisticEffects.removeAll { $0.isExpired }
    }

    public var hasPendingTx: Bool {
        optimisticEffects.contains { !$0.isExpired }
    }

    public var liveStatus: LiveStatus {
        if hasPendingTx { return .updating }
        if lastError != nil { return .offline }
        let behind = !has(.privacy) || (chainHeight > 0 && chainHeight > syncedHeight + 3)
        return behind ? .syncing : .live
    }

    /// Public balance with active optimistic deltas applied (clamped ≥ 0).
    public func displayBalance(_ token: Token) -> BigInt {
        let base = balance(token)
        let delta = optimisticEffects
            .filter { !$0.isExpired }
            .reduce(BigInt(0)) { $0 + ($1.publicDeltas[token.denom] ?? 0) }
        return max(0, base + delta)
    }

    /// Shielded balance with active optimistic deltas applied (clamped ≥ 0).
    public func displayShielded(_ denom: String) -> UInt64 {
        let base = Int64(clamping: shielded[denom] ?? 0)
        let delta = optimisticEffects
            .filter { !$0.isExpired }
            .reduce(Int64(0)) { $0 + ($1.shieldedDeltas[denom] ?? 0) }
        return UInt64(max(0, base + delta))
    }

    /// Unified spendable ERTH (public + shielded + optimistic deltas).
    public var displayErth: BigInt {
        displayBalance(.erth) + BigInt(displayShielded("uerth"))
    }

    /// Unified ANML (public + shielded + optimistic deltas).
    public var displayAnml: BigInt {
        displayBalance(.anml) + BigInt(displayShielded("uanml"))
    }

    /// Unified private stake ERTH value with optimistic stake/unstake deltas.
    public var displayStakedErth: UInt64 {
        let base = Int64(clamping: privateStakeValue)
        let delta = optimisticEffects
            .filter { !$0.isExpired }
            .reduce(Int64(0)) { $0 + $1.stakedErthDelta }
        return UInt64(max(0, base + delta))
    }

    /// Unified activity feed: instant optimistic pending rows merged cleanly
    /// above confirmed rows, automatically deduplicated by tx hash.
    var displayActivity: [ActivityEntry]? {
        let pendingRows = optimisticEffects
            .filter { !$0.isExpired }
            .compactMap(\.activityEntry)
        guard let confirmed = activity else {
            return pendingRows.isEmpty ? nil : pendingRows
        }
        if pendingRows.isEmpty { return confirmed }
        let confirmedHashes = Set(confirmed.compactMap { $0.hash?.lowercased() })
        let fresh = pendingRows.filter { row in
            guard let h = row.hash?.lowercased() else { return true }
            return !confirmedHashes.contains(h)
        }
        return fresh + confirmed
    }

    /// Total LP shares held across all pools (public + private).
    public var totalLPShares: BigInt {
        pools.reduce(BigInt(0)) { $0 + lpShares(poolID: $1.id) }
    }

    /// Best APR across all active pools (nil until pools, dex params, and LP share load).
    public var bestPoolApr: Double? {
        guard has(.pools), has(.dexParams), let share = lpOptionShare, !pools.isEmpty else { return nil }
        return pools.compactMap {
            AprMath.apr(for: $0, allPools: pools, lpOptionShare: share, swapFeePercent: swapFeePercent)?.total
        }.max()
    }

    func hydrateFromCache() {
        guard let snap = ChainCache.load() else { return }
        if !snap.pools.isEmpty, !has(.pools) {
            self.pools = snap.pools.map(\.asPool)
            loaded.insert(.pools)
        }
        if let feeStr = snap.swapFeePercent, let d = Decimal(string: feeStr), !has(.dexParams) {
            self.swapFeePercent = d
            self.lpUnbondingSeconds = snap.lpUnbondingSeconds ?? self.lpUnbondingSeconds
            loaded.insert(.dexParams)
        }
        if let share = snap.lpOptionShare, self.lpOptionShare == nil {
            self.lpOptionShare = share
        }
        if let bondedStr = snap.totalBonded, let b = BigInt(bondedStr), !has(.bonded) {
            self.totalBonded = b
            loaded.insert(.bonded)
        }
        if let unb = snap.stakingUnbondingSeconds, self.stakingUnbondingSeconds == nil {
            self.stakingUnbondingSeconds = unb
        }
        if snap.chainHeight > self.chainHeight {
            self.chainHeight = snap.chainHeight
        }
        if !address.isEmpty, let cachedBal = snap.publicBalancesByAddress[address], !has(.balances) {
            self.balances = cachedBal.compactMapValues { BigInt($0) }
            loaded.insert(.balances)
        }
    }

    func persistCache() {
        var existing = ChainCache.load() ?? ChainCache.Snapshot(
            savedAt: 0,
            chainHeight: 0,
            totalBonded: nil,
            swapFeePercent: nil,
            lpUnbondingSeconds: nil,
            lpOptionShare: nil,
            stakingUnbondingSeconds: nil,
            pools: [],
            publicBalancesByAddress: [:]
        )
        existing.savedAt = Int64(Date().timeIntervalSince1970)
        if chainHeight > 0 { existing.chainHeight = chainHeight }
        if has(.bonded) { existing.totalBonded = totalBonded.description }
        if has(.dexParams) {
            existing.swapFeePercent = NSDecimalNumber(decimal: swapFeePercent).stringValue
            existing.lpUnbondingSeconds = lpUnbondingSeconds
        }
        if let lpOptionShare { existing.lpOptionShare = lpOptionShare }
        if let stakingUnbondingSeconds { existing.stakingUnbondingSeconds = stakingUnbondingSeconds }
        if has(.pools) { existing.pools = pools.map(ChainCache.CachedPool.init) }
        if has(.balances), !address.isEmpty {
            existing.publicBalancesByAddress[address] = balances.mapValues(\.description)
        }
        ChainCache.save(existing)
    }

}
