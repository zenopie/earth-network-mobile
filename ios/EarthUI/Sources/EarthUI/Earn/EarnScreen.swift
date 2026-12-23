import BigInt
import EarthCore
import SwiftUI

/// Earn — Private Yield Ledger (Option D).
///
/// Unified daily-yield header, side-by-side Staking (Obsidian) and Liquidity
/// (Soft Mist) summary tiles with one-tap entry, conditional check-in strip,
/// and Wallet-style inline Validators / Pools ledger rows underneath.
struct EarnScreen: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Environment(TxController.self) private var tx

    @State private var staking: StakeAction?
    @State private var selectedPool: Dex.Pool?
    /// What a validator's sheet asked for, run once that sheet is gone: one
    /// sheet cannot present over another closing, and a confirm drawn while
    /// it is up would sit behind it.
    @State private var afterDismiss: (() -> Void)?
    @State private var mode = EarnScreen.initialMode
    @State private var round = StakeRoundModel()

    enum Mode: String, Hashable { case stake, liquidity }

    static var initialMode: Mode {
        #if targetEnvironment(simulator)
        if let name = UserDefaults.standard.string(forKey: "demoEarnMode"),
           let m = Mode(rawValue: name) {
            return m
        }
        #endif
        return .stake
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = Int64(context.date.timeIntervalSince1970)
            let cards = StakeCard.all(model)
            let retired = model.stakeHoldings.flatMap(\.retired)
            let leaving = model.stakeHoldings.filter { $0.maxLeave > 0 }
            let checkInDue = model.checkInDueBy(now: now)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    yieldHeader(cards: cards)
                        .padding(.top, 6)

                    Spacer().frame(height: 18)

                    yieldTiles(cards: cards)

                    if checkInDue > 0 {
                        checkInStrip(dueBy: checkInDue)
                            .padding(.top, 12)
                    }

                    Spacer().frame(height: 22)

                    ledgerTabBar(leaving: leaving)

                    Spacer().frame(height: 6)

                    if mode == .stake {
                        validatorsLedger(cards: cards, retired: retired, now: now)
                    } else {
                        PoolLedgerList(selectedPool: $selectedPool)
                    }

                    Spacer().frame(height: theme.space.x32)
                }
                .padding(.horizontal, theme.space.gutter)
            }
            .refreshable {
                await model.refresh()
                await round.load(rest: model.client.rest)
            }
            .scrollContentBackground(.hidden)
        }
        .background(theme.colors.bgPrimary)
        .task { await round.load(rest: model.client.rest) }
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
        .sheet(item: $staking, onDismiss: {
            let next = afterDismiss
            afterDismiss = nil
            next?()
        }) { action in
            switch action {
            case .move(let from): MoveStakeSheet(source: from).earthThemed()
            case .stake(let v): StakeSheet(unstaking: false, validator: v).earthThemed()
            case .unstake(let v): StakeSheet(unstaking: true, validator: v).earthThemed()
            case .validator(let v):
                ValidatorStakeSheet(validator: v, round: round, open: { next in
                    afterDismiss = { staking = next }
                    staking = nil
                }, merge: { op in
                    afterDismiss = { merge(op) }
                    staking = nil
                }, withdraw: { denom in
                    afterDismiss = { withdraw(denom) }
                    staking = nil
                })
                .earthThemed()
            }
        }
    }

    // MARK: - Editorial Yield Header

    private func yieldHeader(cards: [StakeCard]) -> some View {
        let total = model.displayStakedErth
        let daily = perDay(cards)
        let stakeApr = effectiveStakeApr(cards: cards, total: total)
        let poolApr = model.bestPoolApr
        let maxApr = [stakeApr, poolApr].compactMap { $0 }.max()

        return VStack(alignment: .leading, spacing: 0) {
            Text(total > 0 && daily > 0 ? "ESTIMATED DAILY YIELD" : "EARN ON EARTH")
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.0)
                .foregroundStyle(theme.colors.textTertiary)

            Spacer().frame(height: 6)

            if total > 0 && daily > 0 {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    FigureText(model.balancesVisible ? "+\(dailyText(daily))" : "••••")
                        .font(.system(size: 40, weight: .bold).monospacedDigit())
                        .tracking(-1.2)
                        .foregroundStyle(theme.colors.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text("ERTH / day")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(theme.colors.textTertiary)
                }
            } else if let maxApr {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    FigureText("Up to \(Figures.rate(maxApr))")
                        .font(.system(size: 36, weight: .bold).monospacedDigit())
                        .tracking(-1.0)
                        .foregroundStyle(theme.colors.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text("APR")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(theme.colors.textTertiary)
                }
            } else {
                Text("Put capital to work")
                    .font(.system(size: 30, weight: .bold))
                    .tracking(-0.7)
                    .foregroundStyle(theme.colors.textPrimary)
            }

            Spacer().frame(height: 10)

            HStack(spacing: 8) {
                if let aprSummary = aprPillText(stakeApr: stakeApr, poolApr: poolApr) {
                    FigureText(aprSummary)
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(theme.colors.accentInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(theme.colors.accentTint, in: Capsule())
                }
                Text("Private")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.colors.textDisabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Side-by-Side Yield Tiles

    private func yieldTiles(cards: [StakeCard]) -> some View {
        let total = model.displayStakedErth
        let stakeApr = effectiveStakeApr(cards: cards, total: total)
        let poolApr = model.bestPoolApr
        let lpLoaded = model.has(.pools) && model.has(.balances) && model.has(.privacy)

        let stakedText: String = {
            if !model.balancesVisible { return "••••" }
            guard model.stakeValuesLoaded else { return Figures.loading }
            return compactWhole(BigInt(total))
        }()

        let lpText: String = {
            if !model.balancesVisible { return "••••" }
            guard lpLoaded else { return Figures.loading }
            return compactWhole(model.totalLPShares)
        }()

        return HStack(spacing: 11) {
            // Obsidian Staking Tile
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center) {
                    Text("STAKING")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.9)
                        .foregroundStyle(Color.white.opacity(0.54))
                    Spacer(minLength: 4)
                    if let stakeApr {
                        FigureText(Figures.rate(stakeApr))
                            .font(.system(size: 12, weight: .bold).monospacedDigit())
                            .foregroundStyle(Palette.Brand.b500)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                }

                Spacer().frame(height: 12)

                FigureText(stakedText)
                    .font(.system(size: 26, weight: .bold).monospacedDigit())
                    .tracking(-0.7)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(height: 31, alignment: .leading)

                Text("ERTH staked")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.56))
                    .padding(.top, 2)

                Spacer().frame(height: 14)

                Button {
                    staking = .stake(validator: nil)
                } label: {
                    Text("+ Stake")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(model.privacy == nil ? Color.white.opacity(0.4) : Color.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(
                            model.privacy == nil ? Color.white.opacity(0.12) : Palette.Brand.b500,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                }
                .buttonStyle(EarthPressStyle())
                .disabled(model.privacy == nil)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(red: 0.067, green: 0.075, blue: 0.082), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .onTapGesture { mode = .stake }

            // Soft Mist Liquidity Tile
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center) {
                    Text("LIQUIDITY")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.9)
                        .foregroundStyle(theme.colors.textTertiary)
                    Spacer(minLength: 4)
                    if let poolApr {
                        FigureText(Figures.rate(poolApr))
                            .font(.system(size: 12, weight: .bold).monospacedDigit())
                            .foregroundStyle(theme.colors.accentInk)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                }

                Spacer().frame(height: 12)

                FigureText(lpText)
                    .font(.system(size: 26, weight: .bold).monospacedDigit())
                    .tracking(-0.7)
                    .foregroundStyle(theme.colors.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(height: 31, alignment: .leading)

                Text("LP shares")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.colors.textTertiary)
                    .padding(.top, 2)

                Spacer().frame(height: 14)

                Button {
                    if let primary = model.pools.first {
                        selectedPool = primary
                    } else {
                        mode = .liquidity
                    }
                } label: {
                    Text("+ Add LP")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(model.pools.isEmpty ? theme.colors.textDisabled : theme.colors.textPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(theme.colors.bgPrimary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(EarthPressStyle())
                .disabled(model.pools.isEmpty)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.colors.bgSecondary, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .onTapGesture { mode = .liquidity }
        }
    }

    // MARK: - Inline Check-in Strip

    private func checkInStrip(dueBy: Int64) -> some View {
        Button { checkIn() } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(Palette.Warning.w700)
                    .frame(width: 7, height: 7)
                Text("Check-in due \(StakeOverview.date(dueBy))")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.colors.warnInk)
                Spacer(minLength: 8)
                Text("Check in →")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(theme.colors.warnInk)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(theme.colors.warnTint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(EarthPressStyle())
        .disabled(model.privacy == nil)
    }

    // MARK: - Inline Ledger Tabs

    private func ledgerTabBar(leaving: [PrivacyWallet.StakeHolding]) -> some View {
        HStack(spacing: 22) {
            modeTab("Validators", .stake)
            modeTab("Pools", .liquidity)
            Spacer()
            if mode == .stake, !leaving.isEmpty {
                Button {
                    staking = .unstake(validator: leaving.count == 1 ? leaving[0].validator : nil)
                } label: {
                    Text("Unstake")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.colors.textTertiary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(theme.colors.bgSecondary, in: Capsule())
                }
                .buttonStyle(EarthPressStyle())
            } else if mode == .liquidity, model.has(.dexParams) {
                FigureText("\(NSDecimalNumber(decimal: model.swapFeePercent).stringValue)% swap fee")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(theme.colors.textTertiary)
            }
        }
        .padding(.bottom, 4)
    }

    private func modeTab(_ title: String, _ target: Mode) -> some View {
        let active = mode == target
        return Button {
            mode = target
        } label: {
            VStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 15.5, weight: active ? .bold : .semibold))
                    .foregroundStyle(active ? theme.colors.textPrimary : theme.colors.textDisabled)
                Capsule()
                    .fill(active ? theme.colors.textPrimary : Color.clear)
                    .frame(width: 24, height: 2.5)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Validators Ledger

    @ViewBuilder
    private func validatorsLedger(cards: [StakeCard], retired: [PrivacyWallet.StakeVintage], now: Int64) -> some View {
        let empty = cards.isEmpty && retired.isEmpty && model.pendingUnbonds.isEmpty

        if !model.has(.privacy) {
            ActivityPlaceholder().padding(.horizontal, -theme.space.gutter)
        } else if empty {
            VStack(spacing: 14) {
                infoHighlight(
                    icon: "lock.shield.fill",
                    title: "Private staking",
                    detail: "Your stake and rewards stay shielded on-chain."
                )
                infoHighlight(
                    icon: "arrow.triangle.2.circlepath",
                    title: "Auto-compounding",
                    detail: "Rewards compound into your validator rate each epoch."
                )
            }
            .padding(.top, 10)
        } else {
            VStack(spacing: 0) {
                ForEach(Array(cards.enumerated()), id: \.element.validator) { idx, c in
                    if idx > 0 { EarthDivider() }
                    StakeRow(
                        validator: c.validator,
                        value: stakeRowAmount(c.value),
                        status: c.status,
                        detail: validatorRowDetail(c, now: now)
                    ) {
                        staking = .validator(c.validator)
                    }
                }
                ForEach(Array(retired.enumerated()), id: \.element.denom) { idx, r in
                    if !cards.isEmpty || idx > 0 { EarthDivider() }
                    retiredRow(r)
                }
                ForEach(Array(model.pendingUnbonds.enumerated()), id: \.element.txHash) { idx, u in
                    if !cards.isEmpty || !retired.isEmpty || idx > 0 { EarthDivider() }
                    unbondRow(u, now: now)
                }
            }
        }
    }

    private func infoHighlight(icon: String, title: String, detail: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(theme.colors.accentInk)
                .frame(width: 40, height: 40)
                .background(theme.colors.accentTint, in: .circle)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.colors.textPrimary)
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(theme.colors.textTertiary)
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }

    private func retiredRow(_ r: PrivacyWallet.StakeVintage) -> some View {
        let q = model.retiredStake.first { $0.denom == r.denom }
        let line = StakeOverview.retiredLine(r, q)
        let validator = (try? PrivacyWallet.parseDerth(r.denom)) ?? ""
        return Button { withdraw(r.denom) } label: {
            HStack(spacing: theme.space.x12) {
                ValidatorMark(validator: validator, size: 42, muted: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.moniker(of: validator))
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(theme.colors.textPrimary)
                        .lineLimit(1)
                    Text(line.text)
                        .font(.system(size: 13))
                        .foregroundStyle(line.withdrawable ? theme.colors.accentInk : theme.colors.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: theme.space.x8)
                VStack(alignment: .trailing, spacing: 1) {
                    FigureText(model.balancesVisible ? Figures.when(q) { Figures.display(BigInt($0.value)) } : "••••")
                        .font(.system(size: 16, weight: .semibold).monospacedDigit())
                        .foregroundStyle(theme.colors.textTertiary)
                        .lineLimit(1)
                    Text("ERTH")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.colors.textDisabled)
                }
            }
            .padding(.vertical, 12)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(model.privacy == nil || !line.withdrawable)
    }

    private func unbondRow(_ u: PendingUnbond, now: Int64) -> some View {
        let value = u.value ?? model.derthValue(u.derth, validator: u.validator)
        let when: String
        if let due = u.dueBy {
            when = due > now ? Date(timeIntervalSince1970: TimeInterval(due)).formatted(.dateTime.month(.abbreviated).day()) : "Soon"
        } else if let s = round.unbondingSeconds {
            when = "~\(max(1, s / 86_400)) days"
        } else {
            when = Figures.loading
        }
        return HStack(spacing: theme.space.x12) {
            Image(systemName: "clock")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(theme.colors.textTertiary)
                .frame(width: 42, height: 42)
                .background(theme.colors.bgSecondary, in: .circle)
            VStack(alignment: .leading, spacing: 2) {
                FigureText("Unstaking · \(when)")
                    .font(.system(size: 15.5, weight: .medium))
                    .foregroundStyle(theme.colors.textSecondary)
                    .lineLimit(1)
                Text("Arrives automatically")
                    .font(.system(size: 13))
                    .foregroundStyle(theme.colors.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: theme.space.x8)
            VStack(alignment: .trailing, spacing: 1) {
                FigureText(stakeRowAmount(value))
                    .font(.system(size: 16, weight: .semibold).monospacedDigit())
                    .foregroundStyle(theme.colors.textTertiary)
                    .lineLimit(1)
                Text("ERTH")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.colors.textDisabled)
            }
        }
        .padding(.vertical, 12)
    }

    // MARK: - Yield Math & Formatting

    private var bonded: Int64 { Int64(model.totalBonded.description) ?? 0 }

    private func perDay(_ cards: [StakeCard]) -> Double {
        cards.reduce(0) { acc, c in
            guard c.standing?.earns ?? true,
                  let r = StakingApr.forValidator(bondedUerth: bonded, commission: model.commission(of: c.validator) ?? 0)
            else { return acc }
            return acc + c.earning * r / 365
        }
    }

    private func effectiveStakeApr(cards: [StakeCard], total: UInt64) -> Double? {
        guard model.has(.bonded) else { return nil }
        if total > 0 {
            let daily = perDay(cards)
            if daily > 0 { return daily * 365 / Double(total) }
        }
        return StakingApr.base(bondedUerth: bonded)
    }

    private func aprPillText(stakeApr: Double?, poolApr: Double?) -> String? {
        var parts: [String] = []
        if let stakeApr { parts.append("\(Figures.rate(stakeApr)) stake") }
        if let poolApr { parts.append("\(Figures.rate(poolApr)) LP") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func dailyText(_ uerth: Double) -> String {
        let erth = uerth / 1_000_000
        if erth >= 100 { return Figures.grouped(Int64(erth.rounded())) }
        if erth >= 1 { return String(format: "%.2f", erth) }
        if erth >= 0.001 { return String(format: "%.3f", erth) }
        return "<0.001"
    }

    private func validatorRowDetail(_ card: StakeCard, now: Int64) -> StakeRow.Detail? {
        if let warning = card.holding.flatMap({ StakeOverview.checkInLine($0, now: now) }) {
            return warning
        }
        if card.status == .idle {
            return .init(text: card.standing?.label ?? "Not earning", warn: false)
        }
        if model.has(.bonded),
           let rate = StakingApr.forValidator(bondedUerth: bonded, commission: model.commission(of: card.validator) ?? 0) {
            return .init(text: "Earning · \(Figures.rate(rate)) APR", warn: false)
        }
        return .init(text: "Earning", warn: false)
    }

    private func stakeRowAmount(_ uerth: UInt64) -> String {
        model.balancesVisible ? Figures.when(model.stakeValuesLoaded, Figures.display(BigInt(uerth))) : "••••"
    }

    private func compactWhole(_ units: BigInt) -> String {
        let whole = Double(units) / 1_000_000.0
        if whole >= 1_000_000_000 { return String(format: "%.1fB", whole / 1_000_000_000) }
        if whole >= 10_000_000 { return String(format: "%.1fM", whole / 1_000_000) }
        if whole >= 1000 { return Figures.grouped(Int64(whole.rounded())) }
        if whole == 0 { return "0" }
        return Figures.display(units)
    }

    // MARK: - Private Staking Transactions

    private var feeRow: (String, String) {
        ("Fee (estimate)", "\(Token.erth.format(Fees.forGas(PrivacyWallet.privateGasEstimate))) ERTH each, shielded")
    }

    /// Every check-in due, on one confirmation: one tx per validator and
    /// month, sent in turn. The stake moves into this month's vintage and
    /// earns (and votes) for another year; nothing is unbonded.
    private func checkIn() {
        guard let w = model.privacy else { return }
        Task { @MainActor in
            do {
                let items = try await w.checkInItems()
                guard !items.isEmpty else { throw PrivacyError("Nothing can be checked in right now.") }
                let validators = Set(items.map(\.validator))
                let derth = items.reduce(UInt64(0)) { PrivateMsgs.saturatingAdd($0, $1.derth) }
                let until = model.vintages.map { Vintage.retiresAt($0.current) }
                var rows: [(String, String)] = [
                    ("Stake", "\(Figures.balance(BigInt(derth))) derth" + (validators.count == 1 ? " with \(moniker(items[0].validator))" : " with \(validators.count) validators")),
                ]
                if let until { rows.append(("Earns until", StakeOverview.date(until))) }
                rows.append(("Sends", items.count == 1 ? "1 transaction" : "\(items.count) transactions, one per validator and month"))
                rows.append(feeRow)
                tx.requestPrivate(.private(action: "Check in stake", rows: rows)) { w in
                    guard let last = try await w.checkInAll().last else { throw PrivacyError("Nothing can be checked in right now.") }
                    return last
                }
            } catch {
                tx.showFailure("Check in stake", error, model: model)
            }
        }
    }

    /// A retired vintage's withdrawal: what it pays (its share of the value
    /// held when it retired) and when (the held payout's maturity, or now).
    private func withdraw(_ denom: String) {
        guard let w = model.privacy else { return }
        Task { @MainActor in
            do {
                let q = try await w.quoteWithdraw(denom: denom)
                let paid: String
                switch q.paidAt {
                case 0: paid = "Now"
                case let t where t > 0: paid = StakeRoundModel.day(t)
                default: paid = "When the unbonding period ends"
                }
                var rows: [(String, String)] = [
                    ("Amount", "\(Figures.balance(BigInt(q.derth))) derth (\(Figures.balance(BigInt(q.value))) ERTH)"),
                    ("From validator", moniker(q.validator)),
                    ("Paid", paid),
                ]
                // A share past one note's value goes in parts, one transaction each.
                if q.parts > 1 { rows.append(("Sends", "\(q.parts) transactions")) }
                rows.append(("Fee (estimate)", "\(Token.erth.format(Fees.forGas(PrivacyWallet.privateGasEstimate))) ERTH\(q.parts > 1 ? " each" : ""), shielded"))
                let stopped = q.retiredAt > 0 ? q.retiredAt : Vintage.retiresAt(q.month)
                tx.requestPrivate(.private(
                    action: "Withdraw retired stake",
                    rows: rows,
                    notes: ["This stake stopped earning on \(StakeOverview.date(stopped)). Withdrawing pays out its share as private ERTH."]
                )) { w in
                    try await w.withdrawRetired(q)
                }
            } catch {
                tx.showFailure("Withdraw retired stake", error, model: model)
            }
        }
    }

    private func moniker(_ operatorAddress: String) -> String {
        model.moniker(of: operatorAddress)
    }

    /// Merge a validator's notes into one (MsgRestake), on the user's tap only.
    private func merge(_ validator: String) {
        tx.requestPrivate(.private(
            action: "Merge stake notes",
            rows: [
                ("Validator", moniker(validator)),
                ("Fee (estimate)", "\(Token.erth.format(Fees.forGas(PrivacyWallet.privateGasEstimate))) ERTH, shielded"),
            ]
        )) { w in
            try await w.restake(validator: validator)
        }
    }
}
