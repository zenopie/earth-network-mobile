import BigInt
import EarthCore
import SwiftUI

/// The confirmation, the wait, and the result — in that order, over everything.
///
/// Drawn in its own window (`TxWindow`), never inside a screen. An overlay
/// renders inside the view it decorates, so one on the root sat behind every
/// sheet, and copies hosted per sheet still lost to whatever was presented or
/// dismissing above them: Govern's slider editor closing over the pie charts
/// left the confirmation under the stream sheet. A window above the app's is
/// above every presentation it can make, so there is one place this draws and
/// it is always on top.
struct TxOverlay: View {
    @Environment(TxController.self) private var tx

    /// Whether anything is showing. The scrim keys off it rather than off each
    /// branch, so moving between confirm -> submitting -> result slides the
    /// card without flashing the dim behind it.
    private var presenting: Bool {
        tx.isPresenting
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if presenting {
                Color.black.opacity(0.35)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .zIndex(0)
            }

            if let details = tx.pending {
                TxConfirmSheet(details: details)
                    .transition(.move(edge: .bottom))
                    .zIndex(1)
            } else if tx.submitting {
                TxSubmittingOverlay()
                    .transition(.move(edge: .bottom))
                    .zIndex(2)
            } else if let outcome = tx.outcome {
                TxResultSheet(outcome: outcome)
                    .transition(.move(edge: .bottom))
                    .zIndex(3)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        // One unified animation keyed off `tx.phase` so transitions between
        // confirm -> submitting -> result never collide across multiple drivers.
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: tx.phase)
    }
}

/// What you are about to sign, before anything is signed.
///
/// The whole reason `TxController` exists: every transaction in the app comes
/// through this sheet, so there is one place that shows the amount, the
/// destination, and the fee — and no screen can broadcast around it.
struct TxConfirmSheet: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Environment(TxController.self) private var tx

    let details: TxController.Details
    @State private var enableAutoApprove = false

    var body: some View {
        TxOverlayCard {
            Text(details.action)
                .font(EarthType.headline)
                .foregroundStyle(theme.colors.textPrimary)

            EarthCard {
                ForEach(Array(details.rows.enumerated()), id: \.offset) { _, row in
                    EarthDetailRow(label: row.0, value: row.1)
                }
            }
            if let reask = details.reask {
                // Above everything else the sheet says: without it, a re-ask
                // reads as the request that was just confirmed coming back.
                Text(reask)
                    .font(EarthType.bodySmall)
                    .foregroundStyle(theme.colors.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(theme.space.x12)
                    .background(theme.colors.warnTint, in: .rect(cornerRadius: theme.space.radiusMd))
            }
            ForEach(Array(details.notes.enumerated()), id: \.offset) { _, note in
                Text(note)
                    .font(EarthType.bodySmall)
                    .foregroundStyle(theme.colors.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !funded {
                // The gas gate's place. A new human has no ERTH and no account
                // on chain, so the fee cannot be paid — and this is the moment
                // that becomes true rather than a surprise at broadcast.
                GasWarning(awaitingGas: tx.awaitingGas, error: tx.gasError, shielded: details.shielded,
                           canGrant: details.registration != nil)
            }

            if let opt = details.autoApproveOption, funded {
                Toggle(isOn: $enableAutoApprove) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(opt.title)
                            .font(EarthType.bodySmall)
                            .fontWeight(.semibold)
                            .foregroundStyle(theme.colors.textPrimary)
                        Text(opt.subtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.colors.textTertiary)
                    }
                }
                .tint(theme.colors.accentInk)
                .padding(theme.space.x12)
                .background(theme.colors.bgTertiary, in: .rect(cornerRadius: theme.space.radiusMd))
            }

            HStack(spacing: theme.space.x12) {
                EarthButton(title: "Cancel", role: .secondary) { tx.cancel() }
                if funded {
                    // `confirm` clears `pending` itself, which is what takes
                    // this card away — there is no dismissal to coordinate.
                    EarthButton(title: "Confirm") {
                        if enableAutoApprove {
                            details.autoApproveOption?.onEnable()
                        }
                        Task { await tx.confirm(in: model) }
                    }
                } else if details.registration != nil {
                    EarthButton(
                        title: tx.awaitingGas ? "Waiting for gas…"
                            : tx.gasWork.map { "Preparing request… \(Int($0 * 100))%" } ?? "Get free gas",
                        busy: tx.requestingGas || tx.awaitingGas
                    ) {
                        Task { await tx.requestGas(in: model) }
                    }
                }
            }
        }
        .onChange(of: details.id) {
            enableAutoApprove = false
        }
    }

    /// Whether the balance covers this transaction's fee.
    ///
    /// Against the fee, not against zero: holding some ERTH says nothing about
    /// holding enough, and a Confirm button that fails at broadcast is worse
    /// than none.
    private var funded: Bool {
        guard let needed = BigInt(details.feeUerth) else { return true }
        // A private action pays from shielded ERTH, not the account.
        if details.shielded { return BigInt(details.payerErth ?? model.shieldedErth) >= needed }
        return model.balance(.erth) >= needed
    }
}

struct GasWarning: View {
    @Environment(\.earth) private var theme

    /// True once the backend has accepted a grant and it is still in flight.
    var awaitingGas: Bool = false

    /// Why the last grant was refused, shown in place of the prompt so the
    /// button stays a retry rather than a mystery.
    var error: String? = nil

    /// The fee comes from shielded ERTH (a private action).
    var shielded = false

    /// Whether a grant can be asked for here at all.
    var canGrant = true

    private var prompt: String {
        if shielded && !canGrant {
            return "Not enough shielded ERTH for the fee. Private actions pay from your shielded balance: shield some from Portfolio, or have ERTH sent to your shielded address."
        }
        if !canGrant { return "Not enough ERTH in your public account for the fee. Unshield some from Portfolio, or send ERTH here." }
        return "Not enough ERTH for the fee. Tap to get free gas for this transaction."
    }

    var body: some View {
        HStack(alignment: .top, spacing: theme.space.x8) {
            Image(systemName: "fuelpump.fill").foregroundStyle(theme.colors.warnInk)
            Text(awaitingGas
                ? "The gas hasn't arrived yet. Give it a moment."
                : error ?? prompt)
                .font(EarthType.bodySmall)
                .foregroundStyle(theme.colors.textSecondary)
        }
        .padding(theme.space.x12)
        .background(theme.colors.warnTint, in: .rect(cornerRadius: theme.space.radiusMd))
    }
}

/// What came back.
///
/// The failure case prints the chain's own words in full and selectable, never
/// truncated: in "out of gas in location: ReadFlat; gasWanted: 400000,
/// gasUsed: 400324" the tail is the part that explains everything.
struct TxResultSheet: View {
    @Environment(\.earth) private var theme
    @Environment(TxController.self) private var tx

    let outcome: TxController.Outcome

    var body: some View {
        TxOverlayCard {
            switch outcome {
            case let .succeeded(action, hash):
                header(status: .success, title: "\(action) confirmed", glyph: "checkmark.circle.fill")
                EarthLabel("Transaction")
                EarthCodeBlock(text: hash)
            case let .unconfirmed(action, hash):
                header(status: .pending, title: "\(action) not confirmed yet", glyph: "clock.fill")
                Text("The network accepted it, but it hasn't appeared in a block yet. It may still go through, or be dropped. Check your activity before trying again.")
                    .font(EarthType.bodySmall)
                    .foregroundStyle(theme.colors.textSecondary)
                if !hash.isEmpty {
                    EarthLabel("Transaction")
                    EarthCodeBlock(text: hash)
                }
            case let .alreadyDone(action, note):
                header(status: .success, title: "Already \(action == "Register" ? "registered" : "done")", glyph: "checkmark.circle.fill")
                Text(note)
                    .font(EarthType.bodySmall)
                    .foregroundStyle(theme.colors.textSecondary)
            case let .failed(action, reason):
                header(status: .failed, title: "\(action) failed", glyph: "xmark.circle.fill")
                EarthLabel("The chain said")
                EarthCodeBlock(text: reason)
            }
            EarthButton(title: "Done", role: .secondary) { tx.dismissOutcome() }
        }
    }

    private func glyphColor(_ status: EarthStatus) -> Color {
        switch status {
        case .success: theme.colors.accentInk
        case .pending: theme.colors.warnInk
        default: theme.colors.errorInk
        }
    }

    private func header(status: EarthStatus, title: String, glyph: String) -> some View {
        HStack(spacing: theme.space.x12) {
            Image(systemName: glyph)
                .font(.system(size: 28))
                .foregroundStyle(glyphColor(status))
            Text(title)
                .font(EarthType.headline)
                .foregroundStyle(theme.colors.textPrimary)
        }
    }
}

/// A card floating over the app, with the scrim that makes it modal.
/// The container every transaction step draws into: a bottom sheet.
///
/// Ports `EarthSheet` from `ui/components/EarthUi.kt`, which wraps Material's
/// `ModalBottomSheet` — full width against the bottom edge, only the top
/// corners rounded, `bgPrimary` behind it.
///
/// Not a SwiftUI `.sheet`: a `.sheet` presented from the root would land
/// *behind* whatever was already presented. It draws in `TxWindow`, above
/// everything. The scrim is not here either: it belongs to `TxOverlay`, so it
/// can stay put while the card slides.
struct TxOverlayCard<Content: View>: View {
    @Environment(\.earth) private var theme
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: theme.space.x16) {
            // Material's sheet draws a drag handle, and without one this reads
            // as a card that happens to be at the bottom rather than as
            // something that came up from it.
            Capsule()
                .fill(theme.colors.strokePrimary)
                .frame(width: 36, height: 4)
                .padding(.top, theme.space.x8)

            VStack(alignment: .leading, spacing: theme.space.x16) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, theme.space.gutter)
        .padding(.bottom, theme.space.x32)
        .frame(maxWidth: .infinity)
        .background(
            // Top corners only. `.rect(cornerRadius:)` would round the bottom
            // two as well, which then float above the home indicator instead of
            // sitting on the edge.
            UnevenRoundedRectangle(
                topLeadingRadius: theme.space.radiusSheet,
                topTrailingRadius: theme.space.radiusSheet
            )
            .fill(theme.colors.bgPrimary)
            .ignoresSafeArea(edges: .bottom)
        )
    }
}

/// Shown while a transaction is in flight.
///
/// The broadcast waits for the block rather than returning at accept time, so
/// this is up for a couple of seconds and a caller that re-queries straight
/// after sees its own effect.
/// The wait between confirming and the chain answering.
///
/// Ports `TxPendingSheet` from `ui/tx/TxResultSheet.kt`, including where it
/// sits: the same bottom sheet as the confirmation and the result, so the three
/// are one position and three states. The result's badge then grows in over the
/// spinner instead of appearing from nowhere, which is the whole reason Android
/// put it there.
///
/// No scrim of its own and no centred pill: a second scrim would dim twice over
/// `TxOverlay`'s, and a pill in the middle would jump from the bottom of the
/// screen and back for every transaction.
struct TxSubmittingOverlay: View {
    @Environment(\.earth) private var theme
    @Environment(TxController.self) private var tx

    var body: some View {
        TxOverlayCard {
            VStack(spacing: theme.space.x8) {
                // The web app's orbit loader, so the three clients wait the
                // same way. Smaller than the web's 160 — that is drawn across a
                // page, and this is most of the width of a sheet.
                OrbitLoader(diameter: 120)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, theme.space.x8)

                Text("Sending")
                    .font(EarthType.headline)
                    .foregroundStyle(theme.colors.textPrimary)

                if let progress = tx.progressText {
                    Text(progress)
                        .font(EarthType.bodySmall).fontWeight(.semibold)
                        .foregroundStyle(theme.colors.accentInk)
                }

                Text("\(tx.lastAction ?? "It") is on its way to the chain. This takes a few seconds.")
                    .font(EarthType.bodySmall)
                    .foregroundStyle(theme.colors.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, theme.space.x8)
        }
    }
}
