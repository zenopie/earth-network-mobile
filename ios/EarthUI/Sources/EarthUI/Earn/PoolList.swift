import BigInt
import EarthCore
import SwiftUI

/// Borderless Pools ledger used under Earn's inline `Validators | Pools` tabs.
struct PoolLedgerList: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Binding var selectedPool: Dex.Pool?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !model.has(.pools) {
                ForEach(0 ..< 2, id: \.self) { _ in
                    ActivityPlaceholder().padding(.horizontal, -theme.space.gutter)
                }
            } else if model.pools.isEmpty {
                EarthEmpty(
                    systemName: "drop",
                    title: "No pools yet",
                    detail: "Nothing has been listed against ERTH on this chain."
                )
            } else {
                ForEach(Array(model.pools.enumerated()), id: \.element.id) { idx, pool in
                    if idx > 0 { EarthDivider() }
                    PoolRow(pool: pool) { selectedPool = pool }
                }
            }

            if !model.lpUnbondings.isEmpty {
                Spacer().frame(height: 20)
                Text("WITHDRAWING")
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(1.0)
                    .foregroundStyle(theme.colors.textTertiary)
                    .padding(.bottom, 6)
                ForEach(Array(model.lpUnbondings.enumerated()), id: \.offset) { idx, entry in
                    if idx > 0 { EarthDivider() }
                    unbondingRow(entry)
                }
            }
        }
    }

    private func unbondingRow(_ entry: Dex.Unbonding) -> some View {
        let sym = symbol(entry.poolID)
        return HStack(spacing: 12) {
            Image(systemName: "clock")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(theme.colors.textTertiary)
                .frame(width: 42, height: 42)
                .background(theme.colors.bgSecondary, in: .circle)
            VStack(alignment: .leading, spacing: 2) {
                Text("ERTH / \(sym)")
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(theme.colors.textPrimary)
                Text("Returns \(returnDate(entry.completionTime))")
                    .font(.system(size: 13))
                    .foregroundStyle(theme.colors.textTertiary)
            }
            Spacer(minLength: 8)
            FigureText("\(Figures.balance(entry.shares)) shares")
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .foregroundStyle(theme.colors.textSecondary)
        }
        .padding(.vertical, 12)
    }

    private func symbol(_ poolID: UInt64) -> String {
        guard let pool = model.pools.first(where: { $0.id == poolID }) else { return "#\(poolID)" }
        return (Token.named(pool.tokenDenom) ?? Token.unknown(denom: pool.tokenDenom)).symbol
    }

    private func returnDate(_ unixSeconds: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(unixSeconds))
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}

/// Cash App-style unified Liquidity screen: centered optimistic hero matching
/// Stake, full-width Add liquidity CTA, and clean borderless pool rows with
/// overlapped coin marks, compact reserves, and transparent APR breakdown.
struct PoolList: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model

    @State private var selectedPool: Dex.Pool?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            liquidityHero

            Spacer().frame(height: 28)

            if let primary = model.pools.first {
                EarthPillButton(title: "Add liquidity") { selectedPool = primary }
                Spacer().frame(height: 28)
            }

            HStack {
                Text("Pools")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.colors.textPrimary)
                Spacer()
                if model.has(.dexParams) {
                    FigureText("\(NSDecimalNumber(decimal: model.swapFeePercent).stringValue)% swap fee")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(theme.colors.textTertiary)
                }
            }
            .padding(.bottom, 6)

            if !model.has(.pools) {
                ForEach(0 ..< 2, id: \.self) { _ in
                    ActivityPlaceholder().padding(.horizontal, -24)
                }
            } else if model.pools.isEmpty {
                EarthEmpty(
                    systemName: "drop",
                    title: "No pools yet",
                    detail: "Nothing has been listed against ERTH on this chain."
                )
            } else {
                ForEach(model.pools) { pool in
                    PoolRow(pool: pool) { selectedPool = pool }
                }
            }

            if !model.lpUnbondings.isEmpty {
                Spacer().frame(height: 24)
                Text("Withdrawing")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.colors.textTertiary)
                    .padding(.bottom, 8)
                ForEach(Array(model.lpUnbondings.enumerated()), id: \.offset) { _, entry in
                    unbondingRow(entry)
                }
            }
        }
        #if targetEnvironment(simulator)
        .task(id: model.pools.count) {
            if selectedPool == nil,
               UserDefaults.standard.bool(forKey: "demoPoolSheet"),
               let first = model.pools.first {
                selectedPool = first
            }
        }
        #endif
        .sheet(item: $selectedPool) { pool in
            PoolActionSheet(pool: pool).earthThemed()
        }
    }

    private var liquidityHero: some View {
        let shares = model.totalLPShares
        let loaded = model.has(.pools) && model.has(.balances) && model.has(.privacy)
        return VStack(spacing: 0) {
            if model.balancesVisible {
                SplitAmount(amount: Figures.when(loaded, Figures.plain(shares)))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            } else {
                Text("-----")
                    .font(EarthType.header2).fontWeight(.semibold)
                    .foregroundStyle(theme.colors.textPrimary)
            }
            Text("LP shares")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(theme.colors.textTertiary)
                .padding(.top, 4)

            if let best = model.bestPoolApr {
                Text(shares > 0 ? "Earning up to \(Figures.rate(best)) APR" : "Earn up to \(Figures.rate(best)) APR")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.colors.accentInk)
                    .padding(.top, 10)
            }
            Text("Swap fees + daily ERTH emissions")
                .font(.system(size: 13))
                .foregroundStyle(theme.colors.textDisabled)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, theme.space.x24)
    }

    private func unbondingRow(_ entry: Dex.Unbonding) -> some View {
        let sym = symbol(entry.poolID)
        return HStack(spacing: 12) {
            Image(systemName: "clock")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(theme.colors.textTertiary)
                .frame(width: 44, height: 44)
                .background(theme.colors.bgSecondary, in: .circle)
            VStack(alignment: .leading, spacing: 2) {
                Text("ERTH / \(sym)")
                    .font(EarthType.body).fontWeight(.semibold)
                    .foregroundStyle(theme.colors.textPrimary)
                Text("Returns \(returnDate(entry.completionTime))")
                    .font(EarthType.bodySmall)
                    .foregroundStyle(theme.colors.textTertiary)
            }
            Spacer(minLength: 8)
            FigureText("\(Figures.balance(entry.shares)) shares")
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .foregroundStyle(theme.colors.textSecondary)
        }
        .padding(.vertical, 12)
    }

    private func symbol(_ poolID: UInt64) -> String {
        guard let pool = model.pools.first(where: { $0.id == poolID }) else { return "#\(poolID)" }
        return (Token.named(pool.tokenDenom) ?? Token.unknown(denom: pool.tokenDenom)).symbol
    }

    private func returnDate(_ unixSeconds: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(unixSeconds))
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}

struct PoolRow: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    let pool: Dex.Pool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 14) {
                PairMark(token: token)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("ERTH / \(token.symbol)")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(theme.colors.textPrimary)
                            .lineLimit(1)
                        if shares > 0 {
                            FigureText("\(Figures.whole(shares)) LP")
                                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                .foregroundStyle(theme.colors.accentInk)
                                .padding(.horizontal, 8)
                                .frame(height: 22)
                                .background(theme.colors.accentTint, in: .capsule)
                        }
                    }

                    FigureText("\(compactReserve(pool.erthReserve, .erth)) · \(compactReserve(pool.tokenReserve, token))")
                        .font(.system(size: 13))
                        .foregroundStyle(theme.colors.textTertiary)
                        .lineLimit(1)

                    if aprLoaded, let apr {
                        FigureText("\(Figures.rate(apr.fee)) fees · \(Figures.rate(apr.emission)) emissions")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(theme.colors.textDisabled)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 10)

                VStack(alignment: .trailing, spacing: 2) {
                    FigureText(aprLoaded ? (apr.map { Figures.rate($0.total) } ?? "—") : Figures.loading)
                        .font(.system(size: 17, weight: .bold).monospacedDigit())
                        .foregroundStyle(theme.colors.accentInk)
                        .lineLimit(1)
                    Text("APR")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(theme.colors.textTertiary)
                        .lineLimit(1)
                }
                .fixedSize(horizontal: true, vertical: false)

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.colors.textDisabled)
            }
            .padding(.vertical, 14)
            .contentShape(.rect)
        }
        .buttonStyle(EarthPressStyle())
    }

    private var shares: BigInt { model.lpShares(poolID: pool.id) }
    private var aprLoaded: Bool { model.has(.dexParams) && model.lpOptionShare != nil }

    private var token: Token {
        Token.named(pool.tokenDenom) ?? Token.unknown(denom: pool.tokenDenom)
    }

    private var apr: PoolApr? {
        AprMath.apr(
            for: pool,
            allPools: model.pools,
            lpOptionShare: model.lpOptionShare ?? 0,
            swapFeePercent: model.swapFeePercent
        )
    }

    private func compactReserve(_ raw: String, _ token: Token) -> String {
        guard let units = BigInt(raw) else { return "— \(token.symbol)" }
        let whole = Double(units) / pow(10.0, Double(token.decimals))
        let formatted: String
        if whole >= 1_000_000_000 {
            formatted = String(format: "%.1fB", whole / 1_000_000_000)
        } else if whole >= 1_000_000 {
            formatted = String(format: "%.1fM", whole / 1_000_000)
        } else if whole >= 10_000 {
            formatted = String(format: "%.1fK", whole / 1_000)
        } else {
            formatted = Figures.grouped(Int64(whole.rounded()))
        }
        return "\(formatted) \(token.symbol)"
    }
}

/// Overlapped ERTH + pair token logos with a crisp cutout ring.
struct PairMark: View {
    @Environment(\.earth) private var theme
    let token: Token

    var body: some View {
        ZStack(alignment: .leading) {
            CoinMark(token: .erth, size: 34)
            CoinMark(token: token, size: 34)
                .padding(2)
                .background(theme.colors.bgPrimary, in: .circle)
                .offset(x: 20)
        }
        .frame(width: 58, height: 38, alignment: .leading)
    }
}
