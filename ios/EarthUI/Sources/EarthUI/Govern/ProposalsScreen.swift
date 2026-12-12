import BigInt
import EarthCore
import SwiftUI

/// Chain proposals — the SDK's governance, not Earth's allocation streams.
struct ProposalsScreen: View {
    @Environment(\.earth) private var theme
    @Environment(\.dismiss) private var dismiss

    let proposals: [Gov.Proposal]
    /// Whether the list has been read: before, it is not "no proposals".
    let loaded: Bool

    @State private var path = NavigationPath()

    init(proposals: [Gov.Proposal], loaded: Bool) {
        self.proposals = proposals
        self.loaded = loaded
        #if targetEnvironment(simulator)
        // `-demoProposal 1` opens the newest proposal, as `-demoStream` opens this list.
        if UserDefaults.standard.bool(forKey: "demoProposal"), let p = proposals.first {
            _path = State(initialValue: NavigationPath([p]))
        }
        #endif
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: theme.space.x8) {
                    if !loaded {
                        ForEach(0 ..< 3, id: \.self) { _ in ActivityPlaceholder().padding(.horizontal, -24) }
                    } else if proposals.isEmpty {
                        Text("No proposals yet")
                            .font(EarthType.body)
                            .foregroundStyle(theme.colors.textTertiary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, theme.space.x32)
                    }
                    // Pushed, not presented: a sheet over this sheet would put
                    // the detail two presentations deep for no gain.
                    ForEach(proposals) { proposal in
                        NavigationLink(value: proposal) {
                            ProposalRow(proposal: proposal)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(theme.space.gutter)
            }
            .navigationTitle("Proposals")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .background(theme.colors.bgPrimary)
            .scrollContentBackground(.hidden)
            .navigationDestination(for: Gov.Proposal.self) { proposal in
                // `onVoted` closes this sheet rather than popping the push:
                // dismiss() inside a pushed view pops, which would leave the
                // list on screen behind the confirmation.
                ProposalDetailScreen(proposal: proposal, onVoted: { dismiss() })
            }
        }
    }
}

struct ProposalRow: View {
    @Environment(\.earth) private var theme
    let proposal: Gov.Proposal

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("#\(proposal.id)")
                    .font(EarthType.caption)
                    .foregroundStyle(theme.colors.textTertiary)
                Spacer()
                EarthStatusPill(status: status, text: shortStatus)
            }
            Spacer().frame(height: theme.space.x4)
            Text(proposal.title)
                .font(EarthType.body).fontWeight(.semibold)
                .foregroundStyle(theme.colors.textPrimary)
            if proposal.total > 0 {
                Spacer().frame(height: theme.space.x8)
                TallyBar(proposal: proposal)
            }
        }
        .padding(theme.space.x16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.colors.bgSecondary, in: .rect(cornerRadius: 20))
    }

    private var status: EarthStatus {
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
}
