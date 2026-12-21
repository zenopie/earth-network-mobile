import EarthCore
import SwiftUI

/// Orchard-grade viewing keys (`erthfvk1...`, `erthivk1...`, `erthovk1...`) and
/// zero-trust per-transaction payment disclosure (`erthpay1...`) verification.
struct ViewingKeysScreen: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var revealed: Set<String> = []
    @State private var copied: String?
    @State private var disclosureInput = ""
    @State private var decodedDisclosure: PaymentDisclosure?
    @State private var decodeError: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: theme.space.x20) {
                    Text("Viewing keys let watch-only wallets, apps, or auditors read shielded history without ever being able to spend your funds.")
                        .font(EarthType.body)
                        .foregroundStyle(theme.colors.textSecondary)

                    if let privacy = model.privacy {
                        keyCard(
                            id: "fvk",
                            title: "Full Viewing Key",
                            badge: "erthfvk1…",
                            detail: "Sees live balances, incoming notes, spends, and outgoing payments. Cannot spend funds.",
                            value: privacy.fullViewingKey.encode()
                        )
                        keyCard(
                            id: "ivk",
                            title: "Incoming Viewing Key",
                            badge: "erthivk1…",
                            detail: "Sees incoming shielded notes only. Cannot detect spends or outgoing payments.",
                            value: privacy.incomingViewingKey.encode()
                        )
                        keyCard(
                            id: "ovk",
                            title: "Outgoing Viewing Key",
                            badge: "erthovk1…",
                            detail: "Recovers payments you sent (recipients, amounts, memos). Cannot see incoming funds.",
                            value: privacy.outgoingViewingKey.encode()
                        )
                    } else {
                        Text("Unlock your wallet to view keys.")
                            .font(EarthType.body)
                            .foregroundStyle(theme.colors.textTertiary)
                    }

                    EarthDivider()

                    verifySection
                }
                .padding(.horizontal, theme.space.gutter)
                .padding(.vertical, theme.space.x20)
            }
            .background(theme.colors.bgPrimary)
            .navigationTitle("Viewing Keys")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func keyCard(id: String, title: String, badge: String, detail: String, value: String) -> some View {
        let isShown = revealed.contains(id)
        return VStack(alignment: .leading, spacing: theme.space.x12) {
            HStack {
                Text(title)
                    .font(EarthType.body).fontWeight(.semibold)
                    .foregroundStyle(theme.colors.textPrimary)
                Spacer()
                Text(badge)
                    .font(EarthType.bodySmall.monospaced())
                    .foregroundStyle(theme.colors.accentInk)
            }
            Text(detail)
                .font(EarthType.bodySmall)
                .foregroundStyle(theme.colors.textSecondary)

            if isShown {
                Text(value)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(theme.colors.textPrimary)
                    .textSelection(.enabled)
                    .padding(theme.space.x12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.colors.bgPrimary, in: .rect(cornerRadius: theme.space.radiusMd))
            }

            HStack(spacing: theme.space.x8) {
                Button {
                    if isShown { revealed.remove(id) } else { revealed.insert(id) }
                } label: {
                    Text(isShown ? "Hide" : "Reveal")
                        .font(EarthType.bodySmall).fontWeight(.semibold)
                        .foregroundStyle(theme.colors.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(theme.colors.bgPrimary, in: .capsule)
                }
                .buttonStyle(.plain)

                Button {
                    Clipboard.copy(value)
                    copied = id
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        if copied == id { copied = nil }
                    }
                } label: {
                    Text(copied == id ? "Copied" : "Copy")
                        .font(EarthType.bodySmall).fontWeight(.semibold)
                        .foregroundStyle(theme.colors.accentInk)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(theme.colors.accentTint, in: .capsule)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(theme.space.x16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.colors.bgSecondary, in: .rect(cornerRadius: theme.space.radiusLg))
    }

    private var verifySection: some View {
        VStack(alignment: .leading, spacing: theme.space.x12) {
            Text("Inspect Payment Proof")
                .font(EarthType.body).fontWeight(.semibold)
                .foregroundStyle(theme.colors.textPrimary)

            Text("Paste an erthpay1… per-transaction payment disclosure to inspect its transaction hash, action index, and recipient address without revealing any account viewing key.")
                .font(EarthType.bodySmall)
                .foregroundStyle(theme.colors.textSecondary)

            TextField("erthpay1…", text: $disclosureInput, axis: .vertical)
                .font(.system(size: 13, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(theme.space.x12)
                .background(theme.colors.bgSecondary, in: .rect(cornerRadius: theme.space.radiusMd))
                .onChange(of: disclosureInput) { _, newVal in
                    let trimmed = newVal.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        decodedDisclosure = nil
                        decodeError = nil
                        return
                    }
                    do {
                        decodedDisclosure = try PaymentDisclosure.decode(trimmed)
                        decodeError = nil
                    } catch {
                        decodedDisclosure = nil
                        decodeError = "Invalid payment proof (\(error.localizedDescription))"
                    }
                }

            if let decodeError {
                Text(decodeError)
                    .font(EarthType.bodySmall)
                    .foregroundStyle(theme.colors.textError)
            }

            if let d = decodedDisclosure {
                EarthCard {
                    EarthDetailRow(label: "Tx Hash", value: d.txHash.map { String(format: "%02x", $0) }.joined())
                    EarthDetailRow(label: "Action Index", value: "#\(d.actionIdx)")
                    EarthDetailRow(label: "Recipient", value: d.recipient.encode())
                }
            }
        }
    }
}
