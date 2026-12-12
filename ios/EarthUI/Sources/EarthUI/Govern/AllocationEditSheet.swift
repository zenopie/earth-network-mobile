import BigInt
import EarthCore
import SwiftUI

/// Set the split. Percentages, and they must total 100.
struct AllocationEditSheet: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Environment(TxController.self) private var tx
    @Environment(\.dismiss) private var dismiss

    let stream: Msg.StreamID
    let state: StreamsModel.State
    let onChanged: () -> Void
    /// A split to start from, and a handler that takes the weights instead of
    /// the sheet raising the transaction itself.
    var initial: [UInt64: UInt64]? = nil
    var title = "Your allocation"
    var onSubmit: (([UInt64: UInt64]) -> Void)? = nil

    @State private var weights: [UInt64: Double] = [:]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: theme.space.x16) {
                    ForEach(state.stream.options.filter { !$0.removed }) { option in
                        VStack(alignment: .leading, spacing: theme.space.x4) {
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(option.displayName)
                                        .font(EarthType.body)
                                        .foregroundStyle(theme.colors.textPrimary)
                                        .lineLimit(3)
                                    Text(option.source)
                                        .font(EarthType.caption)
                                        .foregroundStyle(theme.colors.textTertiary)
                                }
                                Spacer()
                                Text("\(Int(weights[option.id] ?? 0))%")
                                    .font(EarthType.amount)
                                    .foregroundStyle(theme.colors.textPrimary)
                            }
                            Slider(
                                value: Binding(
                                    get: { weights[option.id] ?? 0 },
                                    set: { weights[option.id] = $0.rounded() }
                                ),
                                in: 0 ... 100,
                                step: 1
                            )
                            .tint(theme.colors.brandButtonBg)
                        }
                    }

                    HStack {
                        EarthLabel("Total")
                        Spacer()
                        Text("\(assigned)%")
                            .font(EarthType.body).fontWeight(.semibold)
                            .foregroundStyle(assigned == 100 ? theme.colors.accentInk : theme.colors.textError)
                    }

                    EarthPillButton(title: "Review") { review() }
                        .disabled(assigned != 100)
                }
                .padding(theme.space.gutter)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .background(theme.colors.bgPrimary)
            .scrollContentBackground(.hidden)
            .task {
                // A struck or pruned option is not offered, nor kept in the total.
                let live = Set(state.stream.options.filter { !$0.removed }.map(\.id))
                if let initial {
                    for (k, v) in initial where live.contains(k) { weights[k] = Double(v) }
                } else {
                    for weight in state.mine where live.contains(weight.optionID) { weights[weight.optionID] = Double(weight.percent) }
                }
            }
        }
    }

    private var assigned: Int { Int(weights.values.reduce(0, +)) }

    private func review() {
        // Zero-weight options are dropped rather than sent: the chain stores
        // the record verbatim, and a list of zeroes is noise in it.
        var split: [UInt64: UInt64] = [:]
        for (k, v) in weights where v > 0 { split[k] = UInt64(v) }
        if let onSubmit {
            dismiss()
            onSubmit(split)
            return
        }
        if stream == .groundworks {
            GroundworksVoteControls.cast(split, rows: split.sorted { $0.key < $1.key }.map { (label($0.key), "\($0.value)%") },
                                         tx: tx, model: model, onChanged: onChanged)
            dismiss()
            return
        }
        // The caretaker split is private: a membership proof in the
        // caretaker scope. The split is public, who cast it is not, and it
        // lapses after R (a year) unless its owner casts again: nothing
        // refreshes it on its own; a reminder comes before it lapses.
        tx.requestPrivate(
            .private(
                action: "Set caretaker split",
                rows: split.sorted { $0.key < $1.key }.map { (label($0.key), "\($0.value)%") }
            ),
            onSuccess: { onChanged() }
        ) { w in
            try await w.setCaretaker(split: split)
        }
        dismiss()
    }

    private func label(_ optionID: UInt64) -> String {
        state.stream.options.first { $0.id == optionID }?.displayName ?? "Option \(optionID)"
    }
}
