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

    @State private var sending = false
    @State private var receiving = false
    @State private var registering = false
    /// The coin whose sheet is open.
    @State private var coin: CoinPick?
    /// Which list is under the cards. The third action toggles it.
    @State private var panel = Panel.activity
    @State private var handleOpen = false
    @State private var identityOpen = false
    @State private var networkOpen = false

    enum Panel { case activity, portfolio }

    struct CoinPick: Identifiable {
        let denom: String
        var id: String { denom }
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer().frame(height: 10)
            BalanceWidget()
            if let notice = model.nodeNotice {
                ReminderBanner(text: notice) { networkOpen = true }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
            }
            ForEach(Array(model.reminders.filter { $0 != .anmlReady }.enumerated()), id: \.offset) { _, r in
                ReminderBanner(text: Reminders.text(r, now: Int64(Date().timeIntervalSince1970))) { open(r) }
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
            }
            Spacer().frame(height: 14)
            HomeActions(
                panel: $panel,
                onReceive: { receiving = true },
                onSend: { sending = true },
                onRegister: { registering = true }
            )
            .padding(.horizontal, 20)
            Spacer().frame(height: 16)
            HomePanel(panel: panel) { coin = CoinPick(denom: $0) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(theme.colors.bgSecondary)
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

    /// Both halves are summed, so both have to be in.
    private var balancesLoaded: Bool { model.has(.balances) && model.has(.privacy) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                EarthLabel("Total balance")
                Spacer()
                if model.isRegistered {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(theme.colors.accentInk)
                            .frame(width: 6, height: 6)
                        Text("Verified Human")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(theme.colors.accentInk)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(theme.colors.accentTint, in: .capsule)
                    .overlay {
                        Capsule().strokeBorder(theme.colors.accentBorder, lineWidth: 1)
                    }
                }
            }

            Spacer().frame(height: 12)

            HStack(alignment: .center, spacing: 8) {
                EarthAsset.erthLogo?
                    .resizable().scaledToFit()
                    .frame(width: 30, height: 30)
                if model.balancesVisible {
                    SplitAmount(amount: Figures.when(balancesLoaded, Figures.plain(model.balance(.erth) + BigInt(model.shieldedErth))))
                } else {
                    Text("-----")
                        .font(EarthType.header2).fontWeight(.semibold)
                        .foregroundStyle(theme.colors.textPrimary)
                }
            }

            Spacer().frame(height: 12)

            HStack(alignment: .center, spacing: 6) {
                EarthAsset.anml?
                    .resizable().scaledToFit()
                    .frame(width: 16, height: 16)
                FigureText(model.balancesVisible
                     ? "\(Figures.when(balancesLoaded, Figures.plain(model.balance(.anml) + BigInt(model.shielded["uanml"] ?? 0)))) ANML shielded"
                     : "---")
                    .font(EarthType.bodySmall).fontWeight(.medium)
                    .foregroundStyle(theme.colors.textSecondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(theme.colors.bgSecondary, in: .capsule)
            .overlay {
                Capsule().strokeBorder(theme.colors.strokePrimary, lineWidth: 1)
            }

            if let notice = model.privacySyncError {
                Spacer().frame(height: 8)
                Text("Private balances, stake and registration: \(notice)")
                    .font(EarthType.bodySmall)
                    .foregroundStyle(theme.colors.textSecondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(
                colors: [theme.colors.bgPrimary, theme.colors.bgPrimary.opacity(0.96)],
                startPoint: .top,
                endPoint: .bottom
            ),
            in: .rect(cornerRadius: 24)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 24)
                .strokeBorder(theme.colors.strokePrimary, lineWidth: 1)
        }
        .padding(.horizontal, 20)
    }
}

/// Whether the private side is caught up, as a dot and a word; a tap shows
/// the block numbers behind it.
struct SyncStatus: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @State private var detailed = false

    /// A few blocks behind is a sync in flight, not a wallet out of date.
    private static let slackBlocks: UInt64 = 3

    var body: some View {
        // Never synced is behind, whether or not the tip has been read.
        let behind = !model.has(.privacy) || model.chainHeight > model.syncedHeight + Self.slackBlocks
        Button { detailed.toggle() } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(behind ? theme.colors.warnInk : theme.colors.accentLive)
                    .frame(width: 7, height: 7)
                FigureText(detailed ? numbers : (behind ? "Syncing…" : "Synced · Shielded"))
                    .font(EarthType.caption.monospacedDigit())
                    .foregroundStyle(theme.colors.textTertiary)
            }
            .padding(.vertical, 2)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private var numbers: String {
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
                .font(EarthType.header2).fontWeight(.semibold)
                .foregroundStyle(theme.colors.textPrimary)
            if parts.count > 1 {
                Text(".\(parts[1])")
                    .font(EarthType.bodySmall).fontWeight(.semibold)
                    .foregroundStyle(theme.colors.textTertiary)
                    .padding(.top, 8)
            }
        }
    }
}

/// Four equal actions.
///
/// Filled as a primary, not outlined: these are the app's headline actions,
/// the first thing on the first screen, and there is nothing above them to
/// rank against. Making them the quieter of the two ranks would say the main
/// thing is somewhere else.
struct HomeActions: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Environment(TxController.self) private var tx

    @Binding var panel: WalletScreen.Panel

    let onReceive: () -> Void
    let onSend: () -> Void
    let onRegister: () -> Void

    /// Recomputed once a second only while a claim is actually pending, so the
    /// label counts down without the row ticking the rest of the time.
    @State private var now = Date()

    var body: some View {
        HStack(spacing: 9) {
            BigIconButton(label: "Receive", symbol: "arrow.down", action: onReceive)
            BigIconButton(label: "Send", symbol: "arrow.up", action: onSend)
            // Not a second way to the Earn tab — that is one tap away in the
            // bar already. This swaps the list below, and names what it will
            // switch to rather than what is showing, so the card is always an
            // action.
            BigIconButton(
                label: panel == .activity ? "Portfolio" : "Activity",
                symbol: panel == .activity ? "chart.pie" : "list.bullet"
            ) {
                panel = panel == .activity ? .portfolio : .activity
            }
            // The ANML coin in its own colour: this is the one action here
            // about a specific token rather than about the balance, and the
            // mark says which token faster than the word does.
            BigIconButton(
                label: claimLabel,
                image: EarthAsset.anml,
                enabled: model.has(.privacy) && (notRegistered || model.canClaimAnml),
                accent: model.has(.privacy) && (notRegistered || model.canClaimAnml),
                action: notRegistered ? onRegister : claim
            )
        }
        .task(id: model.claimOpensAt) {
            // Ticks only while something is counting down.
            now = Date()
            var republished = false
            while !Task.isCancelled, !notRegistered, !model.canClaimAnml {
                try? await Task.sleep(for: .seconds(1))
                now = Date()
                // The claim opens at a time, not on a read: recomputed when
                // that time comes, so Claim enables without a pull.
                if !republished, let opens = model.claimOpensAt, opens > 0, opens <= Int64(now.timeIntervalSince1970) {
                    republished = true
                    model.publishPrivacy()
                }
            }
            // Open: the label's day count is the one a claim now takes.
            if !Task.isCancelled, model.canClaimAnml { await model.refreshClaimOutlook() }
        }
    }

    private var notRegistered: Bool { !model.isRegistered }

    /// Three states, and the button is a different action in the first.
    ///
    /// An unregistered wallet has nothing to claim, so the slot offers the
    /// thing that would give it something instead of a disabled button
    /// explaining why it cannot be pressed.
    private var claimLabel: String {
        if !model.has(.privacy) { return Figures.loading }
        if notRegistered { return "Verify" }
        // Days saved up: the button says how many ANML it collects.
        if model.canClaimAnml, let d = model.claimOutlook?.days, d > 1 { return "Claim \(d)" }
        if model.canClaimAnml { return "Claim" }
        let opens = model.claimOpensAt ?? Personhood.nextClaimOpensAt()
        let seconds = opens - Int64(now.timeIntervalSince1970)
        return countdown(max(0, seconds))
    }

    /// "5h 12m", or "48s" in the last minute. Minutes are dropped past an hour
    /// and seconds past a minute: at that distance the extra unit is noise.
    private func countdown(_ seconds: Int64) -> String {
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        if hours > 0 { return "\(hours)h \(minutes)m" }
        if minutes > 0 { return "\(minutes)m" }
        return "\(seconds)s"
    }

    private func claim() { requestAnmlClaim(model, tx) }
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
        tx.requestPrivate(.private(action: "Claim", rows: [("Token", "ANML"), ("Amount", amount), ("Paid as", "a private note")])) { w in
            try await w.claimAnml()
        }
    }
}

/// One action card: icon over label, on brand.
///
/// The proportion is fixed rather than left to the content. With four labels
/// of different lengths, letting height follow content makes one card a few
/// points taller than its neighbours, which reads as a mistake.
struct BigIconButton: View {
    @Environment(\.earth) private var theme
    let label: String
    var symbol: String?
    var image: Image?
    var enabled = true
    var accent = false
    let action: () -> Void

    private static let ratio: CGFloat = 104.0 / 100.0

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Spacer(minLength: 0)
                ZStack {
                    Circle()
                        .fill(wellFill)
                        .frame(width: 36, height: 36)
                    if let image {
                        image.resizable().scaledToFit()
                            .frame(width: 23, height: 23)
                    } else if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(glyphInk)
                    }
                }
                FigureText(label)
                    .font(EarthType.caption)
                    .fontWeight(accent && enabled ? .semibold : .medium)
                    .foregroundStyle(labelInk)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .aspectRatio(Self.ratio, contentMode: .fit)
            .background(cardFill, in: .rect(cornerRadius: 20))
            .overlay {
                RoundedRectangle(cornerRadius: 20)
                    .strokeBorder(borderStroke, lineWidth: 1)
            }
        }
        .buttonStyle(EarthPressStyle())
        .disabled(!enabled)
    }

    private var cardFill: Color {
        if !enabled { return theme.colors.buttonDisabledBg }
        return accent ? theme.colors.brandButtonBg : theme.colors.bgPrimary
    }

    private var borderStroke: Color {
        if !enabled { return theme.colors.strokeSecondary }
        return accent ? Color.white.opacity(0.18) : theme.colors.strokePrimary
    }

    private var wellFill: Color {
        if !enabled { return theme.colors.textDisabled.opacity(0.14) }
        return accent ? Color.white.opacity(0.18) : theme.colors.accentTint
    }

    private var glyphInk: Color {
        if !enabled { return theme.colors.buttonDisabledFg }
        return accent ? theme.colors.brandButtonFg : theme.colors.accentInk
    }

    private var labelInk: Color {
        if !enabled { return theme.colors.buttonDisabledFg }
        return accent ? theme.colors.brandButtonFg : theme.colors.textPrimary
    }
}

/// The list under the action cards: what has happened, or what is held.
struct HomePanel: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model

    let panel: WalletScreen.Panel
    /// A coin row was tapped: its denom.
    let onCoin: (String) -> Void
    /// The activity row whose detail sheet is open.
    @State private var opened: ActivityEntry?

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                HStack {
                    Text(panel == .activity ? "Activity" : "Portfolio")
                        .font(EarthType.body).fontWeight(.semibold)
                        .foregroundStyle(theme.colors.textPrimary)
                    Spacer()
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 8)

                if panel == .portfolio {
                    portfolio
                } else if let activity = model.activity {
                    ActivityList(entries: activity) { opened = $0 }
                } else {
                    // Placeholder rows rather than a spinner: the list keeps
                    // its shape, so nothing jumps when the real rows land.
                    ForEach(0 ..< 3, id: \.self) { _ in ActivityPlaceholder() }
                }
            }
            .padding(.top, 14)
            .padding(.bottom, 24)
        }
        .refreshable { await model.refresh() }
        .scrollContentBackground(.hidden)
        .background(
            theme.colors.bgPrimary,
            in: UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28)
        )
        .overlay {
            UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28)
                .strokeBorder(theme.colors.strokePrimary, lineWidth: 1)
        }
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28))
        .sheet(item: $opened) { ActivityDetailSheet(entry: $0).earthThemed() }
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
