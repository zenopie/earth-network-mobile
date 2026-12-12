import BigInt
import EarthCore
import SwiftUI

/// One proposal in full, and the four ways to vote on it.
///
/// A pushed screen, not a sheet. `ProposalsScreen` is itself presented, so a
/// sheet here would be the second presentation — and `TxController`'s
/// confirmation is hosted on the root view, which cannot draw over anything
/// presented above it. Pushing keeps the whole flow inside one presentation,
/// which is what lets `onVoted` close it and reveal the confirmation.
///
/// Four options, not two. Abstain counts toward quorum without taking a side,
/// and no-with-veto is a distinct outcome on this chain — collapsing them into
/// a yes/no pair would hide the two votes that behave differently.
struct ProposalDetailScreen: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Environment(TxController.self) private var tx

    let proposal: Gov.Proposal
    /// Closes the presentation this was pushed inside.
    let onVoted: () -> Void

    /// The human house's tally, loaded when this screen opens.
    ///
    /// Fetched here rather than with the proposal list: it is one request per
    /// proposal and only the open ones have an answer, so loading twenty of
    /// them to show one would be nineteen wasted round trips on a screen that
    /// may never be opened.
    ///
    /// `nil` when the tally could not be read; the second house is then
    /// hidden rather than shown empty.
    @State private var assembly: Assembly.Tally?
    /// Whether the tally has been asked for yet: until then the second
    /// house holds its place with "…" rather than not being there.
    @State private var tallyAsked = false
    /// This wallet's stake-vote weight on the proposal, at the snapshot's
    /// rates. Nil until read (or when the proposal is not open).
    @State private var weight: PrivacyWallet.StakeWeight?
    /// Why the stake votes could not be laid out, if they could not.
    @State private var voteError: String?
    /// The summary past its first three lines.
    @State private var expanded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: theme.space.x16) {
                HStack {
                    Text("#\(proposal.id)")
                        .font(EarthType.caption)
                        .foregroundStyle(theme.colors.textTertiary)
                    Spacer()
                    EarthStatusPill(status: pillStatus, text: shortStatus)
                }

                Text(proposal.title)
                    .font(EarthType.headline)
                    .foregroundStyle(theme.colors.textPrimary)

                if !proposal.summary.isEmpty {
                    VStack(alignment: .leading, spacing: theme.space.x4) {
                        Text(proposal.summary)
                            .font(EarthType.body)
                            .foregroundStyle(theme.colors.textSecondary)
                            .lineLimit(expanded ? nil : 3)
                            .textSelection(.enabled)
                        Button(expanded ? "Less" : "More") { expanded.toggle() }
                            .font(EarthType.bodySmall).fontWeight(.semibold)
                            .foregroundStyle(theme.colors.accentInk)
                    }
                }

                if !closesAt.isEmpty {
                    EarthDetailRow(label: proposal.isLive ? "Voting ends" : "Voting ended", value: closesAt)
                }

                if proposal.total > 0 {
                    // Labelled by house once there are two. Stake and people
                    // are different quantities — one is ERTH, the other a
                    // headcount — so they are never combined into one score;
                    // there is no exchange rate between them and the chain does
                    // not have one either. Both must clear their own bar.
                    EarthLabel(assembly == nil ? "Tally" : "Stake")
                    TallyBar(proposal: proposal)
                    Text("Yes \(Figures.display(BigInt(proposal.yes))) · No \(Figures.display(BigInt(proposal.no))) · Abstain \(Figures.display(BigInt(proposal.abstain))) · Veto \(Figures.display(BigInt(proposal.veto)))")
                        .font(EarthType.caption.monospacedDigit())
                        .foregroundStyle(theme.colors.textTertiary)
                } else if proposal.isLive {
                    Text("No votes yet")
                        .font(EarthType.bodySmall)
                        .foregroundStyle(theme.colors.textTertiary)
                }

                if let assembly {
                    people(assembly)
                } else if proposal.isLive, !tallyAsked {
                    EarthLabel("People")
                    FigureText(Figures.loading)
                        .font(EarthType.bodySmall)
                        .foregroundStyle(theme.colors.textTertiary)
                }

                if proposal.isLive { voting }
            }
            .padding(theme.space.gutter)
        }
        .navigationTitle("Proposal")
        .navigationBarTitleDisplayMode(.inline)
        .background(theme.colors.bgPrimary)
        .scrollContentBackground(.hidden)
        .task(id: model.dataVersion) {
            async let tally = model.client.assemblyTally(proposalID: proposal.id)
            await loadWeight()
            // A failed read keeps the last tally on screen.
            if let t = await tally { assembly = t }
            tallyAsked = true
        }
    }

    private func loadWeight() async {
        guard proposal.isLive, let w = model.privacy else { return }
        weight = try? await w.stakeVoteWeight(proposalID: proposal.id)
    }

    /// The stake weight as the confirmation shows it: ERTH at the snapshot's
    /// rates, and what it is made of.
    private var weightText: String {
        guard let weight else { return "Private stake from before voting opened" }
        var parts: [String] = []
        if weight.notes > 0 { parts.append(Figures.count(weight.notes, "note")) }
        let made = parts.isEmpty ? "" : " (" + parts.joined(separator: ", ") + ")"
        return "\(Figures.balance(BigInt(weight.uerth))) ERTH" + made
    }

    /// The human house.
    private func people(_ tally: Assembly.Tally) -> some View {
        VStack(alignment: .leading, spacing: theme.space.x8) {
            EarthLabel("People")
            if tally.isSilent {
                // Not "no votes yet". Silence is a refusal here, and a voter
                // who reads it as "nothing has happened" is looking at the one
                // state that decides the proposal if it holds.
                Text(proposal.isLive ? "No human votes · fails without them" : "No human votes")
                    .font(EarthType.bodySmall)
                    .foregroundStyle(theme.colors.textTertiary)
            } else {
                PeopleTallyBar(tally: tally)
                // Plain counts, not run through the ERTH formatter: these are
                // headcounts, and formatting two voters as a token amount
                // renders them "0.000002".
                Text("Yes \(tally.yes) · No \(tally.no) · \(tally.approved ? "clears two thirds" : "below two thirds")")
                    .font(EarthType.caption)
                    .foregroundStyle(theme.colors.textTertiary)
            }
        }
    }

    private var voting: some View {
        VStack(alignment: .leading, spacing: theme.space.x12) {
            EarthDivider()
            // Named only when there are two houses. With one, a heading over
            // the buttons is noise; with two, unlabelled buttons leave it
            // ambiguous which tally they move.
            if assembly != nil { EarthLabel("Vote with stake") }

            // Stake decides this half, not personhood. An address with nothing
            // delegated can broadcast a vote that succeeds and moves the tally
            // by nothing, which would otherwise look like a vote that failed.
            if model.privateStakeTotal == 0 {
                Text("No private stake")
                    .font(EarthType.body)
                    .foregroundStyle(theme.colors.textTertiary)
            } else if let weight, weight.uerth == 0 {
                // Only stake from before voting opened counts, and a voted note cannot vote again.
                Text("No stake left to vote")
                    .font(EarthType.body)
                    .foregroundStyle(theme.colors.textTertiary)
            } else if weight != nil {
                // Final: each validator's stake votes once.
                EarthDetailRow(label: "Your weight · final", value: weightText)
            }

            if let voteError {
                Text(voteError)
                    .font(EarthType.bodySmall)
                    .foregroundStyle(theme.colors.textSecondary)
            }

            ForEach(Gov.Vote.allCases, id: \.rawValue) { option in
                EarthPillButton(
                    title: option.label,
                    role: option == .yes ? .primary : .secondary
                ) { cast(option) }
                .disabled(model.privateStakeTotal == 0 || weight?.uerth == 0)
            }

            // The human house. A separate vote on the same proposal, not a
            // confirmation of the one above: a wallet with stake and a
            // registration has two to cast, and casting one does nothing to the
            // other.
            if assembly != nil {
                EarthDivider()
                EarthLabel("Vote as a person")
                if !model.isRegistered {
                    Text("Not registered")
                        .font(EarthType.body)
                        .foregroundStyle(theme.colors.textTertiary)
                }

                ForEach(Assembly.Vote.allCases, id: \.rawValue) { option in
                    EarthPillButton(
                        title: option.label,
                        role: option == .yes ? .primary : .secondary
                    ) { castAsPerson(option) }
                    .disabled(!model.isRegistered)
                }
            }
        }
    }

    private var pillStatus: EarthStatus {
        switch proposal.status {
        case "PROPOSAL_STATUS_PASSED": .success
        case "PROPOSAL_STATUS_VOTING_PERIOD", "PROPOSAL_STATUS_DEPOSIT_PERIOD": .pending
        case "PROPOSAL_STATUS_REJECTED", "PROPOSAL_STATUS_FAILED": .failed
        default: .neutral
        }
    }

    private var shortStatus: String {
        proposal.status
            .replacingOccurrences(of: "PROPOSAL_STATUS_", with: "")
            .replacingOccurrences(of: "_", with: " ")
            .lowercased()
    }

    /// The chain sends RFC 3339; the date alone is what anyone plans around.
    private var closesAt: String {
        String(proposal.votingEndTime.prefix(10))
    }

    /// Bundles every eligible stake vote (across all validators, vintages, and
    /// multi-note parts) under a single confirmation sheet and sequential run.
    private func cast(_ option: Gov.Vote) {
        voteError = nil
        let id = proposal.id, title = proposal.title, tx = self.tx
        Task { @MainActor in
            guard let w = model.privacy else { return }
            do {
                let items = try await w.stakeVoteItems(proposalID: id)
                guard !items.isEmpty else {
                    voteError = "No stake from before voting opened is left to vote on this proposal."
                    return
                }
                let totalParts = items.reduce(0) { $0 + max(1, $1.parts) }
                let totalWeight = (try? await w.stakeVoteWeight(proposalID: id)) ?? weight
                let weightRow = totalWeight.map {
                    "\(Figures.balance(BigInt($0.uerth))) ERTH" + ($0.notes > 0 ? " (" + Figures.count($0.notes, "note") + ")" : "")
                } ?? "Private stake from before voting opened"
                var rows: [(String, String)] = [
                    ("Proposal", "#\(id) \(title)"),
                    ("Vote", option.label),
                    ("Weight", weightRow),
                ]
                if totalParts > 1 {
                    rows.append(("Transactions", "\(totalParts) private votes (sent automatically)"))
                }
                let opts = [WeightedVoteOption(option: option.proto, weight: "1")]
                tx.requestPrivate(.private(
                    action: "Vote \(option.label) with stake (final)",
                    rows: rows,
                    gas: PrivacyWallet.privateGasEstimate * UInt64(totalParts)
                )) { w in
                    let results = try await w.castAllStakeVotes(proposalID: id, options: opts) { step, total in
                        guard total > 1 else { return }
                        Task { @MainActor in tx.progressText = "Vote \(step) of \(total)" }
                    }
                    return results.last!
                }
                onVoted()
            } catch {
                voteError = model.describe(error)
            }
        }
    }

    /// Private: a membership proof in this ballot's scope; who voted is never
    /// known, and a second vote replaces the first.
    private func castAsPerson(_ option: Assembly.Vote) {
        let id = proposal.id
        let title = proposal.title
        tx.requestPrivate(.private(
            // Says which house: the stake vote on the same proposal produces an
            // otherwise identical confirmation, and the two are different acts.
            action: "Vote as a person",
            rows: [
                ("Proposal", "#\(id) \(title)"),
                ("Vote", option.label),
                ("Weight", "1 person"),
            ]
        )) { w in
            try await w.voteProposal(proposalID: id, yes: option == .yes)
        }
        onVoted()
    }
}

/// The human tally, drawn like ``TallyBar`` but over two options and counts.
struct PeopleTallyBar: View {
    @Environment(\.earth) private var theme
    let tally: Assembly.Tally

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space.x4) {
            GeometryReader { geometry in
                HStack(spacing: 1) {
                    segment(tally.yes, theme.colors.accentInk, geometry.size.width)
                    segment(tally.no, theme.colors.errorInk, geometry.size.width)
                }
            }
            .frame(height: 6)
            .clipShape(.capsule)

            Text("\(fraction(tally.yes)) yes · \(fraction(tally.no)) no · two thirds needed")
                .font(EarthType.caption)
                .foregroundStyle(theme.colors.textTertiary)
        }
    }

    private func segment(_ votes: Int64, _ color: Color, _ width: CGFloat) -> some View {
        Rectangle()
            .fill(color)
            .frame(width: width * (tally.total > 0 ? Double(votes) / Double(tally.total) : 0))
    }

    private func fraction(_ votes: Int64) -> String {
        guard tally.total > 0 else { return "0%" }
        return String(format: "%.0f%%", Double(votes) / Double(tally.total) * 100)
    }
}

struct TallyBar: View {
    @Environment(\.earth) private var theme
    let proposal: Gov.Proposal

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space.x4) {
            GeometryReader { geometry in
                HStack(spacing: 1) {
                    segment(proposal.yes, theme.colors.accentInk, geometry.size.width)
                    segment(proposal.no, theme.colors.errorInk, geometry.size.width)
                    segment(proposal.veto, theme.colors.warnInk, geometry.size.width)
                    segment(proposal.abstain, theme.colors.textDisabled, geometry.size.width)
                }
            }
            .frame(height: 6)
            .clipShape(.capsule)

            Text("\(fraction(proposal.yes)) yes · \(fraction(proposal.no)) no")
                .font(EarthType.caption)
                .foregroundStyle(theme.colors.textTertiary)
        }
    }

    private func segment(_ votes: Int64, _ color: Color, _ width: CGFloat) -> some View {
        Rectangle()
            .fill(color)
            .frame(width: width * (proposal.total > 0 ? Double(votes) / Double(proposal.total) : 0))
    }

    private func fraction(_ votes: Int64) -> String {
        guard proposal.total > 0 else { return "0%" }
        return String(format: "%.0f%%", Double(votes) / Double(proposal.total) * 100)
    }
}
