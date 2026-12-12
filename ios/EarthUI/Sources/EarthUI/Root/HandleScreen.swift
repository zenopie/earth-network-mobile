import EarthCore
import SwiftUI

/// A reminder, as a tappable banner: what is due and where to do it. Nothing
/// happens until the owner acts.
struct ReminderBanner: View {
    @Environment(\.earth) private var theme
    let text: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(EarthType.bodySmall)
                .foregroundStyle(theme.colors.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(theme.space.x16)
                .background(theme.colors.bgSecondary, in: .rect(cornerRadius: theme.space.radiusMd))
        }
        .buttonStyle(.plain)
    }
}

private func day(_ t: Int64) -> String {
    Date(timeIntervalSince1970: TimeInterval(t)).formatted(date: .abbreviated, time: .omitted)
}

/// A screen's one big line and the short line under it, as the Stake screen's
/// hero: the thing itself, then its state in a few words.
struct Hero: View {
    @Environment(\.earth) private var theme
    let title: String
    var muted = false
    var line: (text: String, color: Color)?

    var body: some View {
        VStack(spacing: 0) {
            FigureText(title)
                .font(.system(size: 40, weight: .bold))
                .foregroundStyle(muted ? theme.colors.textTertiary : theme.colors.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            if let line {
                Text(line.text)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(line.color)
                    .multilineTextAlignment(.center)
                    .padding(.top, theme.space.x12)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, theme.space.x24)
    }
}

/// A short caption: a warning at the point of action, or a state in a few words.
struct Caption: View {
    @Environment(\.earth) private var theme
    let text: String
    var error = false

    init(_ text: String, error: Bool = false) { self.text = text; self.error = error }

    var body: some View {
        Text(text)
            .font(EarthType.bodySmall)
            .foregroundStyle(error ? theme.colors.textError : theme.colors.textTertiary)
    }
}

/// The handle: a name in the chain's public directory for this wallet's
/// shielded address, so others can pay "@name" privately. Claimed, renewed,
/// changed or released with a membership proof (one per person; who holds it
/// is not public). A lease lasts a year; nothing renews it on its own, so the
/// app reminds the owner from 30 days before it ends and through the 30-day
/// renewal period after. Ports HandleScreen (Android).
struct HandleScreen: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Environment(TxController.self) private var tx
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var copied = false

    private var now: Int64 { Int64(Date().timeIntervalSince1970) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    Hero(title: !model.has(.personal) ? Figures.loading : shown ? "@\(model.handle)" : "No handle",
                         muted: !shown, line: model.has(.personal) ? heroLine : nil)
                    VStack(alignment: .leading, spacing: theme.space.x12) { content }
                        .padding(.top, theme.space.x32)
                }
                .padding(.horizontal, theme.space.gutter)
                .padding(.bottom, theme.space.x32)
            }
            .navigationTitle("Handle")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .background(theme.colors.bgPrimary)
            .scrollContentBackground(.hidden)
            .task { await model.refreshPersonal() }
        }
    }

    private var shown: Bool { model.isRegistered && !model.handle.isEmpty }

    /// The hero's one line: where the handle stands. A move in flight wins,
    /// since nothing else here can be done until it lands.
    private var heroLine: (text: String, color: Color)? {
        let quiet = theme.colors.textTertiary
        guard model.isRegistered else { return ("Register to claim one", quiet) }
        if movingOut { return ("Moving to your new identity", quiet) }
        if model.incomingMoves.contains(where: { $0.kind == PendingMove.handleKind }) { return ("Move waiting for the chain", quiet) }
        if model.handle.isEmpty {
            if model.handleMovedOut { return ("Moved to another identity", quiet) }
            if waitUntil > now { return ("New claims from \(day(waitUntil))", quiet) }
            return ("Get paid by name", quiet)
        }
        // An unread directory says nothing about the entry (its error is shown below).
        guard let e = model.handleEntry else {
            return model.handleDirectoryError == nil ? ("Not in the directory", theme.colors.textError) : nil
        }
        let st = e.status(at: now)
        if st == HandleEntry.live { return ("Live · until \(day(e.expiresAt))", theme.colors.accentInk) }
        if st == HandleEntry.renewal { return ("Expired · only you can renew", theme.colors.textError) }
        return ("Released", quiet)
    }

    /// When an identity that replaced another may claim: the old one's lease
    /// and a day's margin past its last possible bind. Clamped: a hostile lease
    /// param cannot trap here.
    private var waitUntil: Int64 {
        model.predecessorAt > 0
            ? Handles.satAdd(Handles.satAdd(Int64(clamping: model.predecessorAt), model.handleLeaseSeconds), 86_400 + 3_600) : 0
    }

    @ViewBuilder
    private var content: some View {
        if model.has(.personal), model.isRegistered {
            ForEach(Array(model.reminders.enumerated()), id: \.offset) { _, r in
                switch r {
                case let .handleExpiring(h, _, _, _) where h == model.handle: ReminderBanner(text: Reminders.text(r, now: now)) { renew() }
                case .handlePaysElsewhere: ReminderBanner(text: Reminders.text(r, now: now)) { renew() }
                default: EmptyView()
                }
            }
            if let err = model.handleDirectoryError {
                Caption("Couldn't read the directory: \(err)", error: true)
            }
            // Entries naming this wallet's address that the store does not hold (a restore
            // loses track of a handle): renewing one is checked by the chain, at no cost if it is not ours.
            // Only while no handle is held (a bind of another would free it), and renew-only.
            ForEach(model.handle.isEmpty ? model.addressedHandles : [], id: \.handle) { a in
                EarthDetailRow(label: "Names this wallet", value: "@\(a.handle)")
                EarthDetailRow(label: "Expires", value: day(a.expiresAt))
                EarthPillButton(title: "Renew @\(a.handle)") { bind(a.handle) }
                Caption("Free if it isn't yours")
            }
            if !model.handle.isEmpty && !movingOut { held }
            if !movingOut { claim }
        }
    }

    private var movingOut: Bool { model.outgoingMoves.contains { $0.kind == PendingMove.handleKind && !$0.confirmed } }

    @ViewBuilder
    private var held: some View {
        HStack(spacing: theme.space.x8) {
            EarthPillButton(title: model.handleEntry.map { $0.address != model.shieldedAddress } == true ? "Renew here" : "Renew 1 year") { renew() }
            EarthPillButton(title: copied ? "Copied" : "Copy link", role: .secondary) {
                Clipboard.copy("Pay me privately on Earth: @\(model.handle) · join with https://erth.network/ref/\(model.handle)")
                copied = true
            }
        }
        if let e = model.handleEntry {
            if e.status(at: now) == HandleEntry.renewal {
                // Past expiry, a renewal is bounded like a claim, and the handle cannot be moved.
                Caption(waitUntil > now
                        ? "Renew \(day(waitUntil))–\(day(e.renewalUntil)) · can't move"
                        : "Renew by \(day(e.renewalUntil)) · can't move", error: true)
            }
            EarthDetailRow(label: "Expires", value: day(e.expiresAt))
            EarthDetailRow(label: "Renewable until", value: day(e.renewalUntil))
            EarthDetailRow(label: "Pays", value: e.address == model.shieldedAddress
                ? "This wallet · \(Handles.truncate(e.address))" : "Another address · \(Handles.truncate(e.address))")
        }
        VStack(spacing: theme.space.x4) {
            Button {
                let h = model.handle
                tx.requestPrivate(.private(action: "Release @\(h)", rows: [], gas: PrivacyWallet.bindHandleGasEstimate)) { w in
                    try await w.releaseHandle()
                }
            } label: {
                Text("Release @\(model.handle)")
                    .font(EarthType.body).fontWeight(.semibold)
                    .foregroundStyle(theme.colors.textError)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.plain)
            Caption("Anyone can claim it after")
        }
        .frame(maxWidth: .infinity)
        .padding(.top, theme.space.x8)
    }

    @ViewBuilder
    private var claim: some View {
        // Moved out: the hero says so, and there is nothing to claim.
        if !(model.handleMovedOut && model.handle.isEmpty) {
            let parsed = Handles.parse(input)
            EarthLabel(model.handle.isEmpty ? (waitUntil > now ? "Renew a handle this identity holds" : "Claim a handle") : "Change to another handle")
                .padding(.top, theme.space.x12)
            TextField("@name", text: $input)
                .font(EarthType.mono)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(theme.space.x12)
                .background(theme.colors.bgPrimary, in: .rect(cornerRadius: theme.space.radiusMd))
                .overlay { RoundedRectangle(cornerRadius: theme.space.radiusMd).strokeBorder(theme.colors.strokePrimary, lineWidth: theme.space.stroke) }
            if !input.isEmpty, parsed == nil {
                Caption("3-32 of a-z, 0-9, -; no end dash", error: true)
            }
            EarthPillButton(title: model.handle.isEmpty ? "Claim \(parsed.map { "@\($0)" } ?? "handle")" : (parsed.map { "Change to @\($0)" } ?? "Change handle")) {
                guard let h = parsed else { return }
                let pays = "@\(h) · \(Handles.truncate(model.shieldedAddress))"
                tx.requestPrivate(.private(action: model.handle.isEmpty ? "Claim @\(h)" : "Change handle to @\(h)", rows: [("Pays", pays)],
                                           gas: PrivacyWallet.bindHandleGasEstimate), onSuccess: { input = "" }) { w in
                    try await w.bindHandle(h)
                }
            }
            .disabled(parsed == nil || parsed == model.handle)
            Caption(model.handle.isEmpty ? "One per person · fee spent if taken" : "Frees @\(model.handle) for anyone")
                .frame(maxWidth: .infinity)
        }
    }

    /// Renew-only: the wallet refuses a bind that would change
    /// the handle held; the sheet names a change as one all the same.
    private func bind(_ h: String) {
        let changing = !model.handle.isEmpty && model.handle != h
        tx.requestPrivate(.private(action: changing ? "Change handle to @\(h)" : "Renew @\(h) for a year",
                                   rows: [("Pays", "@\(h) · \(Handles.truncate(model.shieldedAddress))")],
                                   gas: PrivacyWallet.bindHandleGasEstimate)) { w in
            try await w.bindHandle(h, renewOnly: true)
        }
    }

    private func renew() {
        let h = model.handle
        guard !h.isEmpty else { return }
        tx.requestPrivate(.private(action: "Renew @\(h) for a year", rows: [("Pays", "@\(h) · \(Handles.truncate(model.shieldedAddress))")],
                                   gas: PrivacyWallet.bindHandleGasEstimate)) { w in
            try await w.bindHandle(h, renewOnly: true)
        }
    }
}
