import BigInt
import EarthCore
import Observation
import SwiftUI

extension AppModel {
    // MARK: - derived

    public func balance(_ token: Token) -> BigInt { balances[token.denom] ?? 0 }

    /// LP shares held in one pool, public and private.
    ///
    /// Public shares are an ordinary bank denom — `dexlp/<id>` — so they
    /// arrive with every other balance; private ones (a shielded deposit's)
    /// are share notes of the same denom in the pool. Both are this wallet's.
    public func lpShares(poolID: UInt64) -> BigInt {
        publicLPShares(poolID: poolID) + privateLPShares(poolID: poolID)
    }

    public func publicLPShares(poolID: UInt64) -> BigInt { balances[Dex.shareDenom(poolID: poolID)] ?? 0 }

    /// Share notes (dexlp/<id>) in the pool: withdrawn privately.
    public func privateLPShares(poolID: UInt64) -> BigInt { BigInt(shielded[Dex.shareDenom(poolID: poolID)] ?? 0) }

    /// Tokens worth listing: the registry, plus anything held that it does not
    /// know about, minus registry entries with no balance beyond the two this
    /// chain is about.
    public var holdings: [(token: Token, amount: BigInt)] {
        var rows: [(Token, BigInt)] = []
        for token in Token.all {
            let amount = balance(token)
            // ERTH and ANML always show: one is gas, the other is the point of
            // registering, and a zero of either is information.
            if amount > 0 || token == .erth || token == .anml {
                rows.append((token, amount))
            }
        }
        for (denom, amount) in balances where Token.named(denom) == nil && amount > 0 {
            rows.append((Token.unknown(denom: denom), amount))
        }
        return rows.sorted { lhs, rhs in
            if (lhs.1 > 0) != (rhs.1 > 0) { return lhs.1 > 0 }
            return lhs.0.symbol < rhs.0.symbol
        }
    }

    /// A live registration in the identity tree (private: nothing on chain
    /// names this wallet's registration).
    public var isRegistered: Bool { identityStatus == .live }

    public var canClaimAnml: Bool { claimOpensAt == 0 }

    /// Shielded ERTH: what every private action's fee is paid from.
    public var shieldedErth: UInt64 { shielded["uerth"] ?? 0 }

    /// Private stake (derth notes) per denom, a validator's live vintage
    /// each: retired stake earns nothing and votes nothing (`retiredStake`).
    public var privateStake: [String: UInt64] {
        let c = vintages
        return shielded.filter { $0.key.hasPrefix("derth/") && !PrivacyWallet.isRetired($0.key, c) }
    }

    /// The stake vintages as the wallet last read them (nil: none known, or a chain before them).
    public var vintages: VintageCtx? { privacy?.snapshot.vintages }

    /// When a check-in is due: the oldest live vintage holding stake retires within 30 days (0: none due).
    public func checkInDueBy(now: Int64 = Int64(Date().timeIntervalSince1970)) -> Int64 {
        let by = PrivacyWallet.checkInBy(stakeHoldings)
        return by > 0 && now >= by - Vintage.checkInLeadSeconds && now < by ? by : 0
    }

    /// Private stake in derth. A count of notes' units, not ERTH: what
    /// decides whether the wallet can stake-vote at all.
    public var privateStakeTotal: UInt64 {
        // Saturating: amounts a node publishes never trap a sum.
        privateStake.values.reduce(0, PrivateMsgs.saturatingAdd)
    }

    /// What `derth` derth/`validator` is worth in uerth at the live rate:
    /// floor(derth x rate_v), as the chain converts it. At face value until
    /// the rate has been read (it starts at 1 and only rewards move it).
    public func derthValue(_ derth: UInt64, validator: String) -> UInt64 {
        PrivacyWallet.derthValue(derth, rate: derthRates[validator] ?? 1)
    }

    /// Private stake per validator at the live rates. What the Stake tab
    /// shows; the Portfolio's rows add up to it.
    public func stakeLines() -> [StakeRound.Line] {
        StakeRound.lines(notes: privacy?.stakeNotes ?? [], rate: { [derthRates] in derthRates[$0] ?? 1 }, vintages: vintages,
                         leaving: Set(pendingUnbonds.map { $0.txHash.lowercased() }))
    }

    /// The Groundworks split this wallet votes with (empty: none).
    public var groundworksSplit: [UInt64: UInt64] {
        _ = groundworksVotes
        return privacy?.groundworksSplit ?? [:]
    }

    /// Whether stake can be valued: its notes, and the rates that turn derth
    /// into ERTH (at face value until read, which under-reports it).
    public var stakeValuesLoaded: Bool { has(.privacy) && has(.validators) }

    /// Private stake in ERTH (uerth): every derth note at its validator's live rate.
    public var privateStakeValue: UInt64 {
        stakeLines().reduce(UInt64(0)) { PrivateMsgs.saturatingAdd($0, $1.value) }
    }


    /// `valoper`'s moniker, or its address when it has none.
    public func moniker(of valoper: String) -> String {
        let m = validatorNames[valoper]?.moniker ?? ""
        return m.isEmpty ? valoper : m
    }

    /// `valoper`'s commission (nil: not in the list).
    public func commission(of valoper: String) -> Double? { validatorNames[valoper]?.commission }

    public var totalStaked: BigInt {
        delegations.reduce(BigInt(0)) { $0 + (BigInt($1.amount) ?? 0) }
    }

    /// Stake on its way back out. Not spendable and not earning.
    public var unbondingTotal: BigInt {
        unbondings.reduce(BigInt(0)) { $0 + (BigInt($1.balance) ?? 0) }
    }

    public func pool(for token: Token) -> Dex.Pool? {
        pools.first { $0.tokenDenom == token.denom }
    }

}
