import BigInt
import EarthCore
import SwiftUI

/// One allocation stream, as the chain has it and as you asked for it.
///
/// Two views of the same options, which is the comparison worth making: Actual
/// is where the stream's emission is going once every voter is counted;
/// Preferred is where you asked it to go. Your vote is one of many, so the two
/// differ, and the gap between them is the only measure of whether a vote
/// changed anything.
struct StreamDetailScreen: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let title: String
    let detail: String
    let stream: Msg.StreamID
    let state: StreamsModel.State
    /// Non-nil when this wallet cannot vote here, and why.
    let eligibility: String?
    let onChanged: () -> Void

    /// Which split the chart is showing.
    enum Lens: String, CaseIterable { case actual = "Actual", preferred = "Preferred" }

    @State private var lens = Lens.actual
    @State private var editing = false
    @State private var addingOption = false
    @State private var opened: Allocation.OptionInfo?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Spacer().frame(height: theme.space.x16)
                    lensPicker

                    Spacer().frame(height: theme.space.x24)
                    PieChart(
                        slices: slices,
                        // Only when there is nothing to draw. A stream nobody
                        // has voted in is an empty circle, indistinguishable
                        // from one that failed to load; a total in the middle
                        // of a populated ring is just "100%" restated.
                        centreLabel: !slicesLoaded ? Figures.loading : slices.isEmpty ? "none" : nil
                    )
                    .frame(maxWidth: .infinity)

                    Spacer().frame(height: theme.space.x16)
                    PieLegend(slices: slices, unallocated: unallocated) { slice in
                        opened = state.stream.options.first { $0.id == slice.optionID }
                    }

                    if let caption {
                        Spacer().frame(height: theme.space.x16)
                        FigureText(caption)
                            .font(EarthType.body)
                            .foregroundStyle(theme.colors.textTertiary)
                            .frame(maxWidth: .infinity)
                    }

                    // Only under Preferred. Actual is the whole stream's
                    // tally — a vote button there would sit under a chart it
                    // cannot change, and read as editing everyone's split
                    // rather than your own.
                    if stream == .groundworks, lens == .preferred, eligibility == nil {
                        // Your stake votes: every stake tx carries the split
                        // onto the note it makes, and it counts while the stake
                        // is checked in: all of it is your vote, so it lives with your split.
                        Spacer().frame(height: theme.space.x24)
                        GroundworksVoteControls(state: state, onChanged: onChanged) { editing = true }
                    } else if lens == .preferred, eligibility == nil {
                        Spacer().frame(height: theme.space.x24)
                        EarthPillButton(title: state.slices.isEmpty ? "Allocate" : "Change allocation") {
                            editing = true
                        }
                    }
                    // Open to anyone on the caretaker stream (a fee is burned);
                    // groundworks options come only through governance.
                    if stream == .caretaker {
                        Button("Add an option") { addingOption = true }
                            .font(EarthType.body).fontWeight(.semibold)
                            .foregroundStyle(theme.colors.accentInk)
                            .frame(maxWidth: .infinity)
                            .padding(.top, theme.space.x24)
                    }
                    Spacer().frame(height: theme.space.x32)
                }
                .padding(.horizontal, theme.space.gutter)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .background(theme.colors.bgPrimary)
            .scrollContentBackground(.hidden)
            #if targetEnvironment(simulator)
            // `-demoAddOption 1` opens the add sheet, as `-demoStream` opens this screen.
            .task {
                if UserDefaults.standard.bool(forKey: "demoAddOption") { addingOption = true }
                // `-demoOption 1` opens the first option's detail.
                if UserDefaults.standard.bool(forKey: "demoOption") { opened = state.stream.options.first }
            }
            #endif
            .sheet(item: $opened) { option in
                OptionDetailSheet(option: option, rewardIndex: state.stream.rewardIndex, onClaimed: onChanged, stream: stream,
                                  share: state.actualSlices.first { $0.optionID == option.id }?.percent ?? 0,
                                  mine: state.slices.first { $0.optionID == option.id }?.percent)
                    .earthThemed()
            }
            .sheet(isPresented: $addingOption) {
                AddCaretakerOptionSheet(onAdded: onChanged).earthThemed()
            }
            .sheet(isPresented: $editing) {
                AllocationEditSheet(stream: stream, state: state, onChanged: onChanged)
                    .earthThemed()
            }
        }
    }

    private var lensPicker: some View {
        HStack(spacing: 0) {
            ForEach(Lens.allCases, id: \.self) { option in
                Button { lens = option } label: {
                    Text(option.rawValue)
                        .font(EarthType.bodySmall)
                        .fontWeight(lens == option ? .semibold : .regular)
                        .foregroundStyle(lens == option
                                         ? theme.colors.secondaryButtonFg
                                         : theme.colors.textTertiary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, theme.space.x8)
                        .background(
                            lens == option ? theme.colors.secondaryButtonBg : theme.colors.bgSecondary,
                            in: .rect(cornerRadius: theme.space.x16)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(theme.space.x4)
        .background(theme.colors.bgSecondary, in: .rect(cornerRadius: theme.space.x20))
    }

    private var slices: [AllocationSlice] {
        lens == .actual ? state.actualSlices : state.slices
    }

    /// The tally needs the stream; your split needs the stream and the store.
    private var slicesLoaded: Bool {
        lens == .actual ? state.loaded : state.loaded && state.mineLoaded
    }

    /// Live options with no share, under Actual only: Preferred is your own
    /// split, where an option you gave nothing is not part of it.
    private var unallocated: [AllocationSlice] {
        guard lens == .actual else { return [] }
        let shown = Set(slices.compactMap(\.optionID))
        return state.stream.options.filter { !$0.removed && !shown.contains($0.id) }
            .map { AllocationSlice(name: $0.displayName, percent: 0, optionID: $0.id, detail: $0.source) }
    }

    /// One line, only when the chart cannot say it: why you cannot vote, or
    /// that you have not.
    private var caption: String? {
        if lens == .actual { return nil }
        if let eligibility { return eligibility }
        guard slicesLoaded else { return nil }
        return slices.isEmpty ? "Not allocated" : nil
    }
}

/// The Groundworks vote: Vote / Change, when it counts until, Renew when
/// due, Stop. Each is one confirmation; nothing renews on its own.
struct GroundworksVoteControls: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Environment(TxController.self) private var tx

    let state: StreamsModel.State
    let onChanged: () -> Void
    let edit: () -> Void

    var body: some View {
        let split = model.groundworksSplit
        VStack(spacing: theme.space.x12) {
            EarthPillButton(title: split.isEmpty ? "Vote" : "Change vote") { edit() }
            if !split.isEmpty, removedOption(split) {
                Text("An option was removed · vote again")
                    .font(EarthType.bodySmall).fontWeight(.semibold)
                    .foregroundStyle(theme.colors.warnInk)
                    .multilineTextAlignment(.center)
            } else if !split.isEmpty, model.balancesVisible {
                FigureText("Voting \(Figures.when(model.stakeValuesLoaded, Figures.whole(BigInt(voting)))) of \(Figures.when(model.stakeValuesLoaded, Figures.whole(BigInt(model.privateStakeValue)))) ERTH")
                    .font(EarthType.bodySmall)
                    .foregroundStyle(theme.colors.textTertiary)
            }
            if !split.isEmpty, let until = pendingUntil {
                Text("Moved stake counts from \(Date(timeIntervalSince1970: TimeInterval(until)).formatted(.dateTime.month(.abbreviated).day()))")
                    .font(EarthType.bodySmall)
                    .foregroundStyle(theme.colors.textTertiary)
            }
            if !split.isEmpty {
                Button("Stop voting") {
                    Self.cast([:], rows: [], action: "Stop Groundworks vote", tx: tx, model: model, onChanged: onChanged)
                }
                .font(EarthType.bodySmall).fontWeight(.semibold)
                .foregroundStyle(theme.colors.textTertiary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// What this wallet's live votes weigh, in ERTH at the live rates.
    /// Votes on the split chosen now that count (not stale since a stream
    /// reset), moved-in stake still pending included: the chain counts it by
    /// itself when its window closes.
    private var counted: [PrivacyWallet.GroundworksVoteView] {
        let split = model.groundworksSplit
        return model.groundworksVotes.filter { ($0.weight > 0 || $0.pending > 0) && $0.split == split }
    }

    private var voting: UInt64 {
        counted.reduce(UInt64(0)) {
            PrivateMsgs.saturatingAdd($0, model.derthValue(PrivateMsgs.saturatingAdd($1.derth, $1.pending), validator: $1.validator))
        }
    }

    /// When the last moved-in stake starts counting (nil: none pending).
    private var pendingUntil: Int64? { counted.filter { $0.pending > 0 }.map(\.maturesAt).max() }

    private func rows(_ split: [UInt64: UInt64]) -> [(String, String)] {
        split.sorted { $0.value > $1.value }.map { id, pct in
            return (state.stream.options.first { $0.id == id }?.displayName ?? "Option \(id)", "\(pct)%")
        }
    }

    /// The split names an option the fund no longer has: the chain refuses it as it is.
    /// Struck (still listed, removed) or pruned (gone).
    private func removedOption(_ split: [UInt64: UInt64]) -> Bool {
        let options = state.stream.options
        return !options.isEmpty && split.keys.contains { id in !options.contains { $0.id == id && !$0.removed } }
    }

    /// Votes all of this wallet's stake with `split` (empty: stops): one
    /// restake per validator, sent one after the other on this one confirmation.
    @MainActor
    static func cast(_ split: [UInt64: UInt64], rows: [(String, String)], action: String = "Vote in Groundworks",
                     tx: TxController, model: AppModel, onChanged: @escaping () -> Void) {
        // One restake per live vintage held (a retired one neither votes nor restakes).
        let vintages = model.stakeHoldings.reduce(0) { $0 + $1.vintages.filter { $0.derth > 0 }.count }
        let sends = vintages <= 1 ? "At least 1 transaction" : "At least \(vintages) transactions, one per validator and month"
        tx.requestPrivate(.private(action: action, rows: rows + [("Sends", sends)]), onSuccess: { onChanged() }) { w in
            guard let last = try await w.castGroundworks(split: split).last else {
                throw PrivacyError("Stake ERTH first: your stake is what votes.")
            }
            return last
        }
    }
}
