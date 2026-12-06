import BigInt
import EarthCore
import SwiftUI

/// Home.
///
/// A close port of the Android screen, because the composition is the thing
/// worth having: the balance centred with nothing beside it, four equal
/// actions on a row of squarish cards, and the activity list rising to tuck
/// under those cards so the screen reads as one surface rather than three
/// stacked panels.
struct WalletScreen: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Environment(TxController.self) private var tx

    @State private var sending = WalletScreen.initialDemoSheet == "send"
    @State private var receiving = WalletScreen.initialDemoSheet == "receive"
    @State private var registering = false
    /// The coin whose sheet is open.
    @State private var coin: CoinPick?
    /// Which list is under the action pills. Switched directly in the list header.
    @State private var panel = WalletScreen.initialPanel
    @State private var handleOpen = false
    @State private var identityOpen = false
    @State private var networkOpen = false

    enum Panel: String { case activity, portfolio }

    static var initialPanel: Panel {
        #if targetEnvironment(simulator)
        if let name = UserDefaults.standard.string(forKey: "demoPanel"),
           let p = Panel(rawValue: name) {
            return p
        }
        #endif
        return .activity
    }

    static var initialDemoSheet: String? {
        #if targetEnvironment(simulator)
        return UserDefaults.standard.string(forKey: "demoWalletSheet")
        #else
        return nil
        #endif
    }

    struct CoinPick: Identifiable {
        let denom: String
        var id: String { denom }
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer().frame(height: 30)
            BalanceWidget()
            if let notice = model.nodeNotice {
                ReminderBanner(text: notice) { networkOpen = true }
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
            }
            ForEach(Array(model.reminders.filter { $0 != .anmlReady }.enumerated()), id: \.offset) { _, r in
                ReminderBanner(text: Reminders.text(r, now: Int64(Date().timeIntervalSince1970))) { open(r) }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
            }
            Spacer().frame(height: 28)
            HomeActions(
                onReceive: { receiving = true },
                onSend: { sending = true },
                onRegister: { registering = true }
            )
            .padding(.horizontal, 20)
            Spacer().frame(height: 24)
            HomePanel(panel: $panel) { coin = CoinPick(denom: $0) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(theme.colors.bgPrimary)
        #if targetEnvironment(simulator)
        // `-demoCoin uerth` opens a coin's sheet, as `-demoSheet` opens one from Settings.
        .task { if let d = UserDefaults.standard.string(forKey: "demoCoin") { coin = CoinPick(denom: d) } }
        #endif
        .sheet(isPresented: $sending) { SendSheet().earthThemed() }
        .sheet(isPresented: $receiving) { ReceiveSheet().earthThemed() }
        .sheet(isPresented: $registering) { RegistrationSheet().earthThemed() }
        .sheet(item: $coin) { CoinSheet(denom: $0.denom).earthThemed() }
        .sheet(isPresented: $handleOpen) { HandleScreen().earthThemed() }
        .sheet(isPresented: $identityOpen) { IdentityScreen().earthThemed() }
        .sheet(isPresented: $networkOpen) { NetworkScreen().earthThemed() }
    }

    private func open(_ r: Reminders.Reminder) {
        switch r {
        case .anmlReady: requestAnmlClaim(model, tx)
        case .caretakerExpiring: model.governLink = .caretaker; model.tab = .govern
        // Stake is checked in on Earn, with one button for all of it.
        case .checkIn: model.tab = .earn
        case .handleExpiring, .handlePaysElsewhere: handleOpen = true
        case .moveSuggested: identityOpen = true
        // The handle first when it is one of them; the caretaker vote is renewed where it is cast.
        case let .renewBeforeLapse(_, h, _, _):
            if h.isEmpty { model.governLink = .caretaker; model.tab = .govern } else { handleOpen = true }
        }
    }
}

/// The balance: ERTH large, ANML beneath it.
///
/// The fractional part is set smaller than the whole. It keeps a six-decimal
/// micro-denomination from dominating a glance without truncating it away,
/// which matters when the fee is measured in the digits being shrunk.
///
/// ANML sits under ERTH rather than beside it because they are not peers: ERTH
/// is what the wallet spends and what the fee comes out of, ANML is what
/// personhood accrues. Two equal-sized numbers side by side would invite
/// adding them together.
struct BalanceWidget: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model

    @State private var now = Date()

    /// Both halves are summed, so both have to be in.
    private var balancesLoaded: Bool { model.has(.balances) && model.has(.privacy) }
    private var notRegistered: Bool { !model.isRegistered }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                EarthAsset.erthLogo?
                    .resizable().scaledToFit()
                    .frame(width: 30, height: 30)
                if model.balancesVisible {
                    SplitAmount(amount: Figures.when(balancesLoaded, Figures.plain(model.displayErth)))
                } else {
                    Text("-----")
                        .font(EarthType.header2)
                        .tracking(-1.2)
                        .foregroundStyle(theme.colors.textPrimary)
                }
            }

            Spacer().frame(height: 10)

            HStack(alignment: .center, spacing: 6) {
                EarthAsset.anml?
                    .resizable().scaledToFit()
                    .frame(width: 16, height: 16)
                FigureText(model.balancesVisible
                     ? "\(Figures.when(balancesLoaded, Figures.plain(model.displayAnml))) ANML"
                     : "---")
                    .font(.system(size: 15, weight: .medium).monospacedDigit())
                    .foregroundStyle(theme.colors.textTertiary)

                if model.has(.privacy), !notRegistered, !model.canClaimAnml {
                    let opens = model.claimOpensAt ?? Personhood.nextClaimOpensAt()
                    let seconds = max(0, opens - Int64(now.timeIntervalSince1970))
                    FigureText("· Next claim \(countdown(seconds))")
                        .font(.system(size: 14, weight: .medium).monospacedDigit())
                        .foregroundStyle(theme.colors.textDisabled)
                }
            }

            if let notice = model.privacySyncError {
                Spacer().frame(height: 8)
                Text("Private balances, stake and registration: \(notice)")
                    .font(EarthType.bodySmall)
                    .foregroundStyle(theme.colors.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
        }
        .task(id: model.claimOpensAt) {
            now = Date()
            var republished = false
            while !Task.isCancelled, !notRegistered, !model.canClaimAnml {
                try? await Task.sleep(for: .seconds(1))
                now = Date()
                if !republished, let opens = model.claimOpensAt, opens > 0, opens <= Int64(now.timeIntervalSince1970) {
                    republished = true
                    model.publishPrivacy()
                }
            }
            if !Task.isCancelled, model.canClaimAnml { await model.refreshClaimOutlook() }
        }
    }

    private func countdown(_ seconds: Int64) -> String {
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        if hours > 0 { return "\(hours)h \(minutes)m" }
        if minutes > 0 { return "\(minutes)m" }
        return "\(seconds)s"
    }
}

/// Unified live freshness indicator across the app: Updating (pending tx),
/// Syncing, Offline, or Synced. Tapping reveals block heights.
struct SyncStatus: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @State private var detailed = false

    var body: some View {
        let status = model.liveStatus
        Button { detailed.toggle() } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(dotColor(status))
                    .frame(width: 7, height: 7)
                FigureText(detailed ? numbers : label(status))
                    .font(EarthType.caption.monospacedDigit())
                    .foregroundStyle(status == .updating ? theme.colors.accentInk : theme.colors.textTertiary)
            }
            .padding(.vertical, 2)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func dotColor(_ status: LiveStatus) -> Color {
        switch status {
        case .live, .updating: return theme.colors.accentLive
        case .syncing, .offline: return theme.colors.warnInk
        }
    }

    private func label(_ status: LiveStatus) -> String {
        switch status {
        case .updating: return "Updating…"
        case .syncing: return "Syncing…"
        case .offline: return "Offline"
        case .live: return "Synced"
        }
    }

    private var numbers: String {
        if model.liveStatus == .offline { return "Showing last known state" }
        let synced = Figures.when(model.syncedHeight > 0, Figures.grouped(Int64(clamping: model.syncedHeight)))
        guard model.chainHeight > 0 else { return "Synced to block \(synced)" }
        return "Synced to \(synced) of \(Figures.grouped(Int64(clamping: model.chainHeight)))"
    }
}

/// The whole in display size, the fraction one step down.
struct SplitAmount: View {
    @Environment(\.earth) private var theme
    let amount: String

    var body: some View {
        let parts = amount.split(separator: ".", maxSplits: 1)
        HStack(alignment: .top, spacing: 0) {
            FigureText(parts.first.map(String.init) ?? amount)
                .font(EarthType.header2)
                .tracking(-1.4)
                .foregroundStyle(theme.colors.textPrimary)
            if parts.count > 1 {
                Text(".\(parts[1])")
                    .font(.system(size: 17, weight: .semibold).monospacedDigit())
                    .foregroundStyle(theme.colors.textTertiary)
                    .padding(.top, 9)
            }
        }
    }
}

/// Hero Claim/Verify CTA (shown when free ANML is ready or verification is needed)
/// above two calm Cash App-style secondary pills (Receive & Send).
struct HomeActions: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Environment(TxController.self) private var tx

    let onReceive: () -> Void
    let onSend: () -> Void
    let onRegister: () -> Void

    private var notRegistered: Bool { !model.isRegistered }
    private var showHero: Bool { model.has(.privacy) && (notRegistered || model.canClaimAnml || model.isClaimingAnml) }

    private var heroLabel: String {
        if model.isClaimingAnml { return "Claiming ANML…" }
        if notRegistered { return "Verify to claim ANML" }
        if let days = model.claimOutlook?.days, days > 0 { return "Claim \(days) ANML" }
        return "Claim ANML"
    }

    var body: some View {
        VStack(spacing: 10) {
            if showHero {
                ActionPillButton(
                    label: heroLabel,
                    image: EarthAsset.anml,
                    style: .brandGreen,
                    height: 54,
                    enabled: !model.isClaimingAnml,
                    action: notRegistered ? onRegister : { requestAnmlClaim(model, tx) }
                )
            }
            HStack(spacing: 12) {
                ActionPillButton(
                    label: "Receive",
                    style: .neutral,
                    height: 50,
                    action: onReceive
                )
                ActionPillButton(
                    label: "Send",
                    style: .primaryDark,
                    height: 50,
                    action: onSend
                )
            }
        }
        .animation(.easeOut(duration: 0.2), value: showHero)
    }
}

@MainActor private var claimRequestPending = false

/// Private: one claim proof for every unclaimed day up to a week (a
/// membership proof for today alone on a chain before v1.4.0), its fee paid
/// from a shielded ERTH note, the ANML minted as one note. Nothing links it
/// to the registration. Nothing claims on its own: a reminder says when the
/// day's claim is open. The amount shown is what the claim takes as of the
/// tap (the chain's day and this wallet's claims), not a cached count.
@MainActor
func requestAnmlClaim(_ model: AppModel, _ tx: TxController) {
    // One tap, one sheet: a second tap while the outlook is read does nothing.
    guard !claimRequestPending else { return }
    claimRequestPending = true
    Task { @MainActor in
        defer { claimRequestPending = false }
        let outlook = await model.refreshClaimOutlook()
        if let outlook, outlook.days <= 0 { return }
        // Unknown (the read failed): the sheet says what the claim does, not a guess.
        let amount = outlook.map { "\($0.days) ANML" } ?? "every unclaimed day"
        let days = Int64(outlook?.days ?? 1)
        let optUnits = days * 1_000_000
        let opt = OptimisticEffect(
            shieldedDeltas: ["uanml": optUnits],
            claimingAnml: true,
            activityTitle: "Claimed ANML",
            activityGlyph: .receive,
            activityCoins: [ActivityCoin("uanml", optUnits)],
            isPrivate: true
        )
        tx.requestPrivate(.private(action: "Claim", rows: [("Token", "ANML"), ("Amount", amount), ("Paid as", "a private note")], optimistic: opt)) { w in
            try await w.claimAnml()
        }
    }
}

/// Cash App-style full-capsule action pill: zero borders, clean typography, crisp fill.
struct ActionPillButton: View {
    @Environment(\.earth) private var theme
    let label: String
    var image: Image? = nil
    var style: Style = .neutral
    var height: CGFloat = 50
    var enabled = true
    let action: () -> Void

    enum Style { case neutral, primaryDark, brandGreen }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let image {
                    image.resizable().scaledToFit()
                        .frame(width: 22, height: 22)
                }
                FigureText(label)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(ink)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(fill, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(EarthPressStyle())
        .disabled(!enabled)
    }

    private var fill: Color {
        guard enabled else { return theme.colors.buttonDisabledBg }
        switch style {
        case .neutral: return theme.colors.secondaryButtonBg
        case .primaryDark: return theme.colors.textPrimary
        case .brandGreen: return theme.colors.brandButtonBg
        }
    }

    private var ink: Color {
        guard enabled else { return theme.colors.buttonDisabledFg }
        switch style {
        case .neutral: return theme.colors.secondaryButtonFg
        case .primaryDark: return theme.colors.bgPrimary
        case .brandGreen: return theme.colors.brandButtonFg
        }
    }
}

/// The list under the action pills: Activity or Portfolio, switched inline.
struct HomePanel: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model

    @Binding var panel: WalletScreen.Panel
    /// A coin row was tapped: its denom.
    let onCoin: (String) -> Void
    /// The activity row whose detail sheet is open.
    @State private var opened: ActivityEntry?

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                HStack(spacing: 22) {
                    panelTab("Activity", .activity)
                    panelTab("Portfolio", .portfolio)
                    Spacer()
                }
                .padding(.horizontal, 24)
                .padding(.top, 4)
                .padding(.bottom, 10)

                if panel == .portfolio {
                    portfolio
                } else if let activity = model.displayActivity {
                    ActivityList(entries: activity) { opened = $0 }
                } else {
                    // Placeholder rows rather than a spinner: the list keeps
                    // its shape, so nothing jumps when the real rows land.
                    ForEach(0 ..< 3, id: \.self) { _ in ActivityPlaceholder() }
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .refreshable { await model.refresh() }
        .scrollContentBackground(.hidden)
        .sheet(item: $opened) { ActivityDetailSheet(entry: $0).earthThemed() }
    }

    private func panelTab(_ title: String, _ target: WalletScreen.Panel) -> some View {
        let active = panel == target
        return Button {
            panel = target
        } label: {
            VStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 16, weight: active ? .bold : .semibold))
                    .foregroundStyle(active ? theme.colors.textPrimary : theme.colors.textDisabled)
                Capsule()
                    .fill(active ? theme.colors.textPrimary : Color.clear)
                    .frame(width: 24, height: 2.5)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    /// Every coin, each with its private and public amount (a tap opens its
    /// Shield / Unshield), then what is held but not spendable: stake,
    /// positions, rewards, unbonding. Those are named apart because a wallet
    /// that shows only the spendable figure looks to its owner like it lost
    /// the rest.
    @ViewBuilder
    private var portfolio: some View {
        if model.has(.balances) && model.has(.privacy) {
            ForEach(ShieldMove.coins(public: model.balances, shielded: model.shielded), id: \.denom) { coin in
                CoinRow(coin: coin) { onCoin(coin.denom) }
            }
        } else {
            ForEach(0 ..< 2, id: \.self) { _ in ActivityPlaceholder() }
        }
        // Positions not yet read: a row held for them, rather than a list
        // that looks complete without them.
        let positionsLoading = !(model.has(.delegations) && model.has(.rewards) && model.has(.unbondings) && model.has(.privacy))
        let hasPosition = positionsLoading || model.totalStaked > 0 || model.rewards > 0 || model.unbondingTotal > 0 ||
            model.privateStakeTotal > 0 || !model.pendingUnbonds.isEmpty

        if hasPosition {
            HStack {
                Text("Positions")
                    .font(EarthType.bodySmall).fontWeight(.semibold)
                    .foregroundStyle(theme.colors.textSecondary)
                Spacer()
            }
            .padding(.horizontal, 24)
            .padding(.top, 16)
            .padding(.bottom, 4)
            if model.totalStaked > 0 {
                positionRow("Staked", "Delegated · earning", "shield.fill",
                            Figures.whole(model.totalStaked) + " ERTH")
            }
            // Private stake: derth notes, worth more ERTH each epoch as rewards
            // compound into the validator's rate. One row per validator (every
            // live vintage at its one rate); a retired vintage earns nothing
            // and waits to be withdrawn.
            ForEach(model.stakeLines(), id: \.validator) { line in
                positionRow("Staked (private)", Figures.balance(BigInt(line.derth)) + " derth · " + model.moniker(of: line.validator),
                            "shield.lefthalf.filled", Figures.balance(BigInt(line.value)) + " ERTH")
            }
            ForEach(model.stakeHoldings.flatMap(\.retired), id: \.denom) { r in
                let q = model.retiredStake.first { $0.denom == r.denom }
                let retiring = q?.retiring == true
                positionRow(retiring ? "Retiring stake" : "Retired stake",
                            retiring ? "Withdraw from \(StakeOverview.date(q?.withdrawFrom ?? 0))" : "Not earning · withdraw on Earn",
                            "pause.circle", Figures.when(q) { Figures.balance(BigInt($0.value)) + " ERTH" })
            }
            // An undelegation waiting for its payout, from this wallet's own
            // record until the chain mints the payout to it.
            ForEach(model.pendingUnbonds, id: \.txHash) { u in
                positionRow("Unstaking (private)",
                            u.dueBy.map { "Arrives by about " + Date(timeIntervalSince1970: TimeInterval($0)).formatted(date: .abbreviated, time: .shortened) }
                                ?? "Arrives once the unbonding period ends",
                            "clock.arrow.circlepath",
                            Figures.balance(BigInt(u.value ?? model.derthValue(u.derth, validator: u.validator))) + " ERTH")
            }
            if model.rewards > 0 {
                positionRow("Rewards", "Pending", "sparkles",
                            Figures.precise(model.rewards) + " ERTH")
            }
            if model.unbondingTotal > 0 {
                // Neither spendable nor earning, and it returns on its own —
                // so it is named apart rather than folded into staked, where
                // it would look like it was still working.
                positionRow("Unbonding", "Returns when the period ends", "clock.arrow.circlepath",
                            Figures.balance(model.unbondingTotal) + " ERTH")
            }
            if positionsLoading { ActivityPlaceholder() }
        }
    }

    private func positionRow(_ title: String, _ subtitle: String, _ symbol: String, _ value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(theme.colors.accentInk)
                .frame(width: 32, height: 32)
                .background(theme.colors.accentTint, in: .rect(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(EarthType.body)
                    .foregroundStyle(theme.colors.textPrimary)
                FigureText(subtitle)
                    .font(EarthType.bodySmall)
                    .foregroundStyle(theme.colors.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(model.balancesVisible ? value : "••••")
                .font(EarthType.amount)
                .foregroundStyle(theme.colors.textPrimary)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }
}

struct ActivityPlaceholder: View {
    @Environment(\.earth) private var theme

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(theme.colors.bgTertiary).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 4).fill(theme.colors.bgTertiary)
                    .frame(width: 96, height: 14)
                RoundedRectangle(cornerRadius: 4).fill(theme.colors.bgTertiary)
                    .frame(width: 140, height: 12)
            }
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }
}
