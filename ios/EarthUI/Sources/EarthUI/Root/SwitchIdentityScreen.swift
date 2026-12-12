import EarthCore
import SwiftUI

/// Move your person to another wallet: the same passport registered to
/// another of this phone's wallets (its next identity). The chain zeroes this
/// wallet's leaf and makes a new one there. Afterwards the new wallet's
/// Identity offers to bring the handle and caretaker vote over
/// (`MoveOfferCard`): a move proves knowledge of both identities' secrets, so
/// it comes after the switch and needs both on this phone.
///
/// Two steps: where to (a new wallet, or one already here), then the passport
/// scan. A new wallet's phrase is backed up as it is created; for an existing
/// one its owner says they have its phrase, since moving into a wallet that
/// cannot be recovered loses the person with it.
///
/// Not offered: a fresh identity in this same wallet. It derives from the same
/// phrase, so it helps only if an identity secret leaked by itself off the
/// phone, never for a lost phone or an exposed phrase, which is what anyone
/// reaching for this screen is afraid of. Renewal still registers the next
/// identity here; that path is Identity's, not this one.
struct SwitchIdentityScreen: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Environment(TxController.self) private var tx
    @Environment(\.dismiss) private var dismiss
    /// Step two's wallet, once chosen; nil on step one.
    @State private var target: Target?
    @State private var hasPhrase = false
    @State private var adding = false
    /// Wallet count before creating one: a larger count after means it was made.
    @State private var countBeforeAdding = 0
    @State private var registering = false
    @State private var targetWarning: String?
    /// What this identity's predecessor still holds that has not moved here.
    @State private var unmoved: String?
    @State private var strandAccepted = false
    @State private var handleOpen = false

    struct Target: Equatable {
        let index: Int
        let name: String
        /// Made just now, its phrase shown and confirmed on the way.
        let created: Bool
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    if let target { scan(target) } else { whereTo }
                }
                .padding(.horizontal, theme.space.gutter)
                .padding(.bottom, theme.space.x32)
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Move to another wallet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .background(theme.colors.bgPrimary)
            .task {
                model.loadWallets(); await model.refreshPersonal()
                await model.refreshClaimOutlook()
                if let o = await model.moveOffer(), o.anything {
                    let what = [o.handle.isEmpty ? nil : "@\(o.handle)", o.voteLive ? "your caretaker vote" : nil].compactMap { $0 }.joined(separator: " and ")
                    let held = what.isEmpty ? "a move in flight" : what
                    unmoved = o.withinWallet ? "Your previous identity still holds \(held)" : "\(o.fromName) still holds \(held)"
                }
            }
            .sheet(isPresented: $adding, onDismiss: {
                // Creating selects the new wallet: it is the target.
                guard model.wallets.count > countBeforeAdding, model.wallets.indices.contains(model.selected) else { return }
                choose(Target(index: model.selected, name: model.wallets[model.selected].name, created: true))
            }) { AddWalletSheet(mode: .create).earthThemed() }
            .sheet(isPresented: $registering) { RegistrationSheet().earthThemed() }
            .sheet(isPresented: $handleOpen) { HandleScreen().earthThemed() }
        }
    }

    // MARK: - step one

    @ViewBuilder
    private var whereTo: some View {
        Hero(title: "Where to?", line: ("This wallet stops counting as you", theme.colors.textTertiary))
        VStack(alignment: .leading, spacing: theme.space.x12) {
            // Owed ANML stays with this identity: the one a switch moves to
            // first claims the day after next, so these days are claimed first.
            if model.canClaimAnml, let days = model.claimOutlook?.days, days > 0 {
                Caption("\(days) ANML unclaimed · claim before moving", error: true)
                Button("Claim first") { requestAnmlClaim(model, tx) }
                    .font(EarthType.body).fontWeight(.semibold)
                    .foregroundStyle(theme.colors.accentInk)
            }
            if let renewFirst {
                Caption(renewFirst, error: true)
                Button("Renew first") {
                    let handleSoon = Self.renewSoonText(handle: model.handle, handleExpiresAt: model.handleEntry?.expiresAt ?? 0, voteExpiresAt: 0,
                                                        now: Int64(Date().timeIntervalSince1970)) != nil
                    if handleSoon { handleOpen = true } else { model.governLink = .caretaker; model.tab = .govern; dismiss() }
                }
                .font(EarthType.body).fontWeight(.semibold)
                .foregroundStyle(theme.colors.accentInk)
            }
            if let unmoved {
                // A move goes only from an identity to the one that replaced it,
                // so after another switch it can never move.
                Caption("\(unmoved). Moving strands it.", error: true)
                Toggle("Move anyway", isOn: $strandAccepted)
                    .tint(theme.colors.brandButtonBg)
            }

            Group {
                option("New wallet", "Recommended", symbol: "plus") {
                    countBeforeAdding = model.wallets.count
                    adding = true
                }
                ForEach(model.wallets.enumerated().filter { $0.offset != model.selected }, id: \.offset) { index, w in
                    option(w.name, w.address, symbol: nil) {
                        choose(Target(index: index, name: w.name, created: false))
                    }
                }
            }
            .disabled(unmoved != nil && !strandAccepted)
        }
        .padding(.top, theme.space.x32)
    }

    private func option(_ title: String, _ subtitle: String, symbol: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: theme.space.x12) {
                Group {
                    if let symbol {
                        Image(systemName: symbol).font(.system(size: 17, weight: .bold))
                    } else {
                        Text(String(title.prefix(1)).uppercased()).font(.system(size: 17, weight: .bold))
                    }
                }
                .foregroundStyle(theme.colors.accentInk)
                .frame(width: 44, height: 44)
                .background(theme.colors.accentTint, in: .circle)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(EarthType.body).fontWeight(.semibold).foregroundStyle(theme.colors.textPrimary).lineLimit(1)
                    Text(subtitle).font(EarthType.bodySmall).foregroundStyle(theme.colors.textTertiary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.colors.textTertiary)
            }
            .padding(theme.space.x12)
            .background(theme.colors.bgSecondary, in: .rect(cornerRadius: 20))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func choose(_ t: Target) {
        target = t
        hasPhrase = t.created
        guard let info = model.switchTargetInfo(ofWallet: t.index) else { targetWarning = nil; return }
        // What a move after the switch could not bring there, said up front.
        if info.handleRefusal != nil || info.voteRefusal != nil {
            targetWarning = [info.handleRefusal.map { "Handle can't move there: \($0)" },
                             info.voteRefusal.map { "Vote can't move there: \($0)" }]
                .compactMap { $0 }.joined(separator: "\n")
        } else if info.live {
            // Its current identity keeps what it holds unless moved.
            targetWarning = "Replaces that wallet's own registration"
        } else {
            // A registration from the last two days that lands first refuses this switch.
            targetWarning = info.registered ? "Its pending registration may block this" : nil
        }
    }

    // MARK: - step two

    @ViewBuilder
    private func scan(_ t: Target) -> some View {
        Hero(title: "Scan your passport", line: ("\(t.name) will count as you", theme.colors.textTertiary))
        VStack(spacing: theme.space.x16) {
            if let targetWarning { Caption(targetWarning) }
            if !t.created {
                Toggle("I have \(t.name)'s phrase", isOn: $hasPhrase)
                    .tint(theme.colors.brandButtonBg)
            }
            EarthPillButton(title: "Scan passport") {
                // The target registers the same passport to its next identity.
                Task {
                    if model.selected != t.index { await model.select(t.index) }
                    registering = true
                }
            }
            .disabled(!hasPhrase)
            if !t.created {
                Button("Back") { target = nil }
                    .font(EarthType.body).fontWeight(.semibold)
                    .foregroundStyle(theme.colors.textTertiary)
            }
        }
        .padding(.top, theme.space.x32)
    }

    // MARK: - renew first

    /// What this identity holds whose lease ends soon: renewed first (it still
    /// can), its move after the switch has a full lease to land in.
    private var renewFirst: String? {
        guard model.identityStatus == .live else { return nil }
        return Self.renewSoonText(handle: model.handle, handleExpiresAt: model.handleEntry?.expiresAt ?? 0,
                                  voteExpiresAt: model.caretakerExpiresAt, now: Int64(Date().timeIntervalSince1970))
    }

    /// Before a switch: what this identity holds whose lease ends within
    /// PrivacyWallet.renewFirstWindowSeconds (0 for none), as a prompt to renew
    /// it first, or nil. Android's renewSoonText's condition, in fewer words:
    /// after the switch a move can bring it over only until its lease ends,
    /// and this identity can no longer renew it.
    static func renewSoonText(handle: String, handleExpiresAt: Int64, voteExpiresAt: Int64, now: Int64) -> String? {
        let soon = Handles.satAdd(now, PrivacyWallet.renewFirstWindowSeconds)
        let what = [
            !handle.isEmpty && handleExpiresAt > now && handleExpiresAt < soon ? "@\(handle)" : nil,
            voteExpiresAt > now && voteExpiresAt < soon ? "your vote" : nil,
        ].compactMap { $0 }
        guard !what.isEmpty else { return nil }
        return "Renew \(what.joined(separator: " and ")) before moving"
    }
}

/// After a switch has landed: what the identity this one replaced (another
/// wallet on this phone, same passport) still holds, and a move for each.
/// Each move is proven with both identities' secrets and paid from the
/// previous wallet's private ERTH; it shows as done only once confirmed.
struct MoveOfferCard: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Environment(TxController.self) private var tx
    let offer: AppModel.MoveOffer
    /// Asked to read the offer again (after a move, or a check).
    let refresh: () async -> Void
    /// A move asked for before the suggested time, waiting for the user's answer.
    @State private var early: Bool?

    private var handleInFlight: Bool { offer.inFlight.contains { $0.kind == PendingMove.handleKind && !$0.confirmed } }
    private var voteInFlight: Bool { offer.inFlight.contains { $0.kind == PendingMove.caretakerKind && !$0.confirmed } }

    var body: some View {
        let canHandle = !offer.handle.isEmpty && !handleInFlight && offer.handleLive
        let canVote = offer.voteLive && !voteInFlight
        VStack(alignment: .leading, spacing: theme.space.x12) {
            EarthLabel("From your previous identity")
            if offer.suggestedAt > 0 {
                Text(Self.timingText(offer, now: now))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(urgent ? theme.colors.textError : theme.colors.textPrimary)
            }
            if !offer.handle.isEmpty && !handleInFlight && !offer.handleLive {
                // Only a live handle can move, and the old identity can no longer renew it.
                Caption("@\(offer.handle) expired; it can't move")
            }
            if canHandle || canVote {
                HStack(spacing: theme.space.x8) {
                    if canHandle { EarthPillButton(title: "Bring @\(offer.handle)") { move(handle: true) } }
                    if canVote { EarthPillButton(title: "Bring vote", role: canHandle ? .secondary : .primary) { move(handle: false) } }
                }
                Caption("Fee from \(offer.withinWallet ? "this wallet" : offer.fromName) · old identity can't hold them again")
            }
            if !offer.inFlight.isEmpty {
                // In flight: this identity already counts it as pending. Confirmed
                // but unrecorded: a sync finds it on its own; the check records it now.
                Caption(handleInFlight || voteInFlight ? "Move sent · waiting for the chain" : "Move confirmed · not recorded yet")
                EarthPillButton(title: "Check again", role: .secondary) {
                    Task { await model.checkMoves(from: offer.fromIndex); await refresh() }
                }
            }
        }
        // Before the suggested time a move asks first; it is never sent on its own.
        .alert("Move before the suggested time?", isPresented: Binding(get: { early != nil }, set: { if !$0 { early = nil } })) {
            Button("Move now") { if let h = early { early = nil; bring(handle: h) } }
            Button("Wait", role: .cancel) { early = nil }
        } message: {
            Text("Moving soon after a switch can link the two. Suggested: after \(Self.moveTime(offer.suggestedAt)).")
        }
    }

    private var now: Int64 { Int64(Date().timeIntervalSince1970) }

    private var urgent: Bool { offer.deadline > 0 && offer.deadline - now <= PrivacyWallet.moveDeadlineMarginSeconds }

    private func move(handle: Bool) {
        if offer.suggestedAt > now { early = handle } else { bring(handle: handle) }
    }

    /// When to move, and the deadline: the earliest lease end of what is
    /// still to move, past which the old identity can neither move nor renew
    /// it, and this one cannot claim a handle or vote for up to a year. The
    /// suggested time is random, since a move right after a switch can be
    /// linked to it by its timing. Android's moveTimingText's cases, in fewer words.
    static func timingText(_ offer: AppModel.MoveOffer, now: Int64) -> String {
        let d = offer.deadline
        if d > 0 && d - now <= PrivacyWallet.moveDeadlineMarginSeconds {
            return "Move now · lapses \(moveTime(d))"
        }
        if offer.suggestedAt > now && d > 0 {
            return "Move after \(moveTime(offer.suggestedAt)) · by \(moveTime(d))"
        }
        if offer.suggestedAt > now {
            return "Move after \(moveTime(offer.suggestedAt))"
        }
        if d > 0 {
            return "Ready to move · by \(moveTime(d))"
        }
        return "Ready to move"
    }

    /// A suggested move time, in the phone's time zone.
    static func moveTime(_ at: Int64) -> String {
        Date(timeIntervalSince1970: TimeInterval(at)).formatted(date: .abbreviated, time: .shortened)
    }

    /// Proven with both identities' secrets: this wallet's (the successor) and
    /// the previous one's, which builds and pays for the tx; recorded in this
    /// wallet's store before the broadcast.
    private func bring(handle: Bool) {
        let from = offer.fromIndex
        let expected = offer.handle
        let within = offer.withinWallet
        let generation = offer.fromGeneration
        // The identity this one replaced pays: another wallet's, or this one's.
        var d = TxController.Details.private(action: handle ? "Bring @\(offer.handle) to this identity" : "Bring your Caretaker split to this identity",
                                             rows: [("Fee paid by", within ? "This wallet (its private ERTH)" : "\(offer.fromName) (its private ERTH)")])
        d.payerErth = offer.feeErth
        tx.requestPrivate(d, onSuccess: { await refresh() }) { w in
            if within {
                // This wallet's earlier identity: one phrase holds both secrets.
                try await w.sync()
                return handle ? try await w.moveHandleWithin(from: generation, expected: expected) : try await w.moveCaretakerWithin(from: generation)
            }
            let to = try model.selfAsSuccessor()
            let p = try model.predecessorWallet(from)
            try await p.sync()
            let rec = model.moveRecorder(for: to.keys)
            return handle ? try await p.moveHandle(to: to, recorder: rec, expected: expected) : try await p.moveCaretaker(to: to, recorder: rec)
        }
    }
}
