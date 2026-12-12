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
    /// A stake vote waiting on the user's choice for a validator with more
    /// notes than one vote holds (vote in parts, or merge first).
    @State private var partsChoice: StakeVoting?
    /// Why the stake votes could not be laid out, if they could not.
    @State private var voteError: String?
    /// The summary past its first three lines.
    @State private var expanded = false

    /// The stake votes still to confirm (one sheet each), and the validators
    /// the user chose to vote in parts.
    struct StakeVoting {
        let vote: Gov.Vote
        var items: [PrivacyWallet.StakeVoteItem]
        /// Items (`key`) the user chose to vote in parts.
        var inParts: Set<String> = []
        /// The item (`key`) whose choice is asked, if any.
        var asking: String?

        /// One validator's vintage: what one vote proof names.
        static func key(_ item: PrivacyWallet.StakeVoteItem) -> String { "\(item.validator)#\(item.vintage)" }

        func item(_ key: String) -> PrivacyWallet.StakeVoteItem? { items.first { Self.key($0) == key } }
    }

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
        .confirmationDialog(
            partsChoice?.asking.flatMap { k in partsChoice?.item(k) }.map { item in
                if case let .validator(v, n, _) = item { return "\(n) stake notes at \(name(v))" }
                return ""
            } ?? "",
            isPresented: Binding(get: { partsChoice != nil }, set: { if !$0 { partsChoice = nil } }),
            titleVisibility: .visible
        ) {
            Button("Vote in parts") { voteInParts() }
            Button("Merge notes") { mergeFirst() }
            Button("Cancel", role: .cancel) { partsChoice = nil }
        } message: {
            Text(partsChoiceText)
        }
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

    /// The validator's name, for the sheets.
    private func name(_ valoper: String) -> String {
        model.moniker(of: valoper)
    }

    /// Stake votes without spending: one vote per validator,
    /// up to two of its notes with one weight (their sum rounded down to
    /// three significant figures). Each is its own
    /// confirm sheet and tx, raised one after the other and sent only on its
    /// own tap; nothing is cast in the background. A validator with more than
    /// two notes is asked about first: vote in parts, or merge.
    private func cast(_ option: Gov.Vote) {
        voteError = nil
        Task { @MainActor in
            guard let w = model.privacy else { return }
            do {
                let items = try await w.stakeVoteItems(proposalID: proposal.id)
                guard !items.isEmpty else {
                    voteError = "No stake from before voting opened is left to vote on this proposal."
                    return
                }
                start(StakeVoting(vote: option, items: items))
            } catch {
                voteError = model.describe(error)
            }
        }
    }

    /// Asks about the first validator that needs a choice, else raises the first sheet.
    private func start(_ v: StakeVoting) {
        var v = v
        for item in v.items where item.parts > 1 && !v.inParts.contains(StakeVoting.key(item)) {
            v.asking = StakeVoting.key(item)
            partsChoice = v
            return
        }
        let tx = self.tx, model = self.model, id = proposal.id, title = proposal.title
        Self.next(v, proposalID: id, title: title, tx: tx, model: model, name: name)
        onVoted()
    }

    /// Raises the sheet for `v`'s first vote; its success raises the next.
    @MainActor
    private static func next(_ v: StakeVoting, proposalID: UInt64, title: String, tx: TxController, model: AppModel, name: @escaping (String) -> String) {
        guard let item = v.items.first, let w = model.privacy else { return }
        var rest = v
        rest.items = Array(v.items.dropFirst())
        let left = rest.items.count
        let opts = [WeightedVoteOption(option: v.vote.proto, weight: "1")]
        Task { @MainActor in
            let preview = try? await w.stakeVotePreview(proposalID: proposalID, item: item)
            let whereText: String
            switch item {
            case let .validator(valoper, _, _): whereText = "at \(name(valoper))"
            }
            var rows: [(String, String)] = [
                ("Proposal", "#\(proposalID) \(title)"),
                ("Vote", v.vote.label),
                ("Weight", preview.map { p in
                    "\(Figures.balance(BigInt(p.uerth))) ERTH" + (p.notes > 0 ? " (" + Figures.count(p.notes, "note") + ")" : "")
                } ?? "Private stake from before voting opened"),
            ]
            if left > 0 { rows.append(("Then", "\(Figures.count(left, "more vote")) after this one, each confirmed on its own")) }
            tx.requestPrivate(.private(action: "Vote \(v.vote.label) with stake \(whereText) (final)", rows: rows), onSuccess: {
                if !rest.items.isEmpty { next(rest, proposalID: proposalID, title: title, tx: tx, model: model, name: name) }
            }) { w in
                // The last vote's fee change lands as a note: sync before the next.
                try await w.sync()
                guard let r = try await w.castStakeVote(proposalID: proposalID, item: item, options: opts) else {
                    throw PrivacyError("Nothing of this stake is left to vote on this proposal.")
                }
                return r
            }
        }
    }

    /// The choice for a validator with more notes than one vote holds.
    private var partsChoiceText: String {
        guard let v = partsChoice, let key = v.asking, let item = v.item(key) else { return "" }
        // In parts: a fee each, and the parts can be linked to each other. A
        // merge helps later proposals only: this one counts the notes as they
        // were when voting opened.
        return "In parts: \(item.parts) votes, a fee each.\nMerge: helps later proposals, not this one."
    }

    private func voteInParts() {
        guard var v = partsChoice, let key = v.asking else { return }
        partsChoice = nil
        v.items = v.items.flatMap { item -> [PrivacyWallet.StakeVoteItem] in
            StakeVoting.key(item) == key ? Array(repeating: item, count: item.parts) : [item]
        }
        v.inParts.insert(key)
        v.asking = nil
        start(v)
    }

    private func mergeFirst() {
        guard let key = partsChoice?.asking, let item = partsChoice?.item(key) else { return }
        partsChoice = nil
        // The item's vintage's notes (0: a chain before vintages, the unsuffixed denom).
        let denom = item.denom(model.vintages)
        tx.requestPrivate(.private(action: "Merge two stake notes", rows: [("Validator", name(item.validator))])) { w in
            try await w.mergeStake(denom: denom)
        }
        onVoted()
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
