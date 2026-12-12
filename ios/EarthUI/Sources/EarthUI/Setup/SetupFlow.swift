import EarthCore
import SwiftUI

/// First run: name the wallet, choose a PIN, then the phrase.
///
/// The PIN comes before the phrase because it is what the phrase will be
/// encrypted with — asking afterwards would mean holding an unprotected
/// mnemonic in the meantime, however briefly.
struct SetupFlow: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model

    @State private var route: Route?

    enum Route: Hashable { case create, restore }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: theme.space.x16) {
                Spacer()
                EarthAsset.logo?
                    .resizable().scaledToFit()
                    .frame(width: 72, height: 72)
                Text("Earth Wallet")
                    .font(EarthType.display)
                    .tracking(-1.2)
                    .foregroundStyle(theme.colors.textPrimary)
                Text("People are private; power and public money are public. Self-custody for \(Constants.chainID).")
                    .font(EarthType.body)
                    .foregroundStyle(theme.colors.textTertiary)
                Spacer()
                EarthButton(title: "Create a new wallet") { route = .create }
                EarthButton(title: "I have a recovery phrase", role: .secondary) { route = .restore }
            }
            .padding(theme.space.gutter)
            .background(theme.colors.bgPrimary.ignoresSafeArea())
            .navigationDestination(item: $route) { NewWalletFlow(restoring: $0 == .restore) }
        }
    }
}

/// Name, PIN, phrase — in that order, on one screen at a time.
struct NewWalletFlow: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model

    let restoring: Bool

    @State private var step = Step.name
    @State private var name = ""
    @State private var method = WalletStore.Method.pin
    @State private var pin = ""
    @State private var phrase = ""
    @State private var written = false
    @State private var error: String?
    @State private var saving = false

    enum Step { case name, method, pin, phrase }

    var body: some View {
        Group {
            switch step {
            case .name: nameStep
            case .method: methodStep
            case .pin:
                SetPinScreen(error: error) { chosen in
                    pin = chosen
                    step = .phrase
                }
            case .phrase: phraseStep
            }
        }
        .background(theme.colors.bgPrimary)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var title: String {
        switch step {
        case .name: restoring ? "Restore" : "New wallet"
        case .method: "How to unlock"
        case .pin: "PIN"
        case .phrase: restoring ? "Recovery phrase" : "Write these down"
        }
    }

    private var nameStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: theme.space.x16) {
                EarthLabel("Wallet name")
                TextField(defaultName, text: $name)
                    .font(EarthType.body)
                    .padding(theme.space.x12)
                    .background(theme.colors.bgSecondary, in: .rect(cornerRadius: theme.space.radiusMd))
                Text("Only you see this. It names the wallet in the app, and you can hold more than one.")
                    .font(EarthType.bodySmall)
                    .foregroundStyle(theme.colors.textTertiary)
                EarthButton(title: "Continue") { step = .method }
            }
            .padding(theme.space.gutter)
        }
    }

    /// PIN, biometrics, or both.
    ///
    /// Not three ways of gating the same readable secret — the choice decides
    /// what the wallet is *encrypted* with. A PIN wallet is sealed by the PIN;
    /// a biometrics wallet is sealed by a random key only the biometric prompt
    /// can fetch; both means the PIN seals it and that prompt holds a copy.
    private var methodStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: theme.space.x12) {
                Text("However you unlock it, the recovery phrase is the only way back if this device is lost.")
                    .font(EarthType.bodySmall)
                    .foregroundStyle(theme.colors.textTertiary)

                methodRow(.pin, "PIN", "Four digits. Asked for when you return after a minute away, and before your recovery phrase is shown.")
                if WalletStore.biometricsAvailable {
                    methodRow(.biometrics, WalletStore.biometryName,
                              "No PIN to remember. If \(WalletStore.biometryName) stops working, only your recovery phrase gets you back in.")
                    methodRow(.both, "Both",
                              "Both are required every time. Neither one opens the wallet on its own.")
                } else {
                    // Deliberately unnamed. When the hardware exists but is not
                    // enrolled, biometryType still reports it and naming it
                    // would be right; when there is no such hardware it reports
                    // nothing, and "biometrics is not set up" reads as a broken
                    // sentence. One line covers both.
                    Text("No biometric unlock is available on this device, so a PIN is the only option.")
                        .font(EarthType.bodySmall)
                        .foregroundStyle(theme.colors.textTertiary)
                }

                Spacer().frame(height: theme.space.x8)
                EarthButton(title: "Continue") {
                    step = method.usesPin ? .pin : .phrase
                }
            }
            .padding(theme.space.gutter)
        }
    }

    private func methodRow(_ option: WalletStore.Method, _ title: String, _ detail: String) -> some View {
        Button { method = option } label: {
            HStack(alignment: .top, spacing: theme.space.x12) {
                Image(systemName: method == option ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(method == option ? theme.colors.accentInk : theme.colors.textDisabled)
                VStack(alignment: .leading, spacing: theme.space.x2) {
                    Text(title)
                        .font(EarthType.body).fontWeight(.semibold)
                        .foregroundStyle(theme.colors.textPrimary)
                    Text(detail)
                        .font(EarthType.bodySmall)
                        .foregroundStyle(theme.colors.textTertiary)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
            }
            .padding(theme.space.x16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.colors.bgSecondary, in: .rect(cornerRadius: theme.space.radiusMd))
        }
        .buttonStyle(.plain)
    }

    private var phraseStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: theme.space.x16) {
                if restoring {
                    EarthLabel("Recovery phrase")
                    TextEditor(text: $phrase)
                        .font(EarthType.mono)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .frame(minHeight: 140)
                        .scrollContentBackground(.hidden)
                        .padding(theme.space.x8)
                        .background(theme.colors.bgSecondary, in: .rect(cornerRadius: theme.space.radiusMd))
                    // Checked as typed. BIP-39's checksum catches a wrong or
                    // transposed word here, where it is fixable, rather than
                    // silently restoring a different empty wallet.
                    if !phrase.isEmpty, !BIP39.isValid(mnemonic: phrase) {
                        Text("That is not a valid recovery phrase yet.")
                            .font(EarthType.bodySmall)
                            .foregroundStyle(theme.colors.textError)
                    }
                } else {
                    Text("Write these words down, in order, on paper. They are the only way to recover this wallet — nobody can reset them for you, and anyone who has them has the wallet.")
                        .font(EarthType.body)
                        .foregroundStyle(theme.colors.textSecondary)
                    SeedGrid(words: phrase.split(separator: " ").map(String.init))
                    Toggle(isOn: $written) {
                        Text("I have written them down.")
                            .font(EarthType.body)
                            .foregroundStyle(theme.colors.textSecondary)
                    }
                    .tint(theme.colors.brandButtonBg)
                }

                if let error {
                    Text(error)
                        .font(EarthType.bodySmall)
                        .foregroundStyle(theme.colors.textError)
                }

                EarthButton(title: restoring ? "Restore" : "Create wallet", busy: saving) { save() }
                    .disabled(!ready)
            }
            .padding(theme.space.gutter)
        }
        .task {
            // Generated on arrival rather than on tap, so the words are on
            // screen for as long as the user is looking at this page.
            if !restoring, phrase.isEmpty {
                phrase = (try? BIP39.generateMnemonic()) ?? ""
            }
        }
    }

    private var defaultName: String { "Wallet 1" }

    private var ready: Bool {
        guard BIP39.isValid(mnemonic: phrase) else { return false }
        return restoring || written
    }

    private func save() {
        saving = true
        Task {
            do {
                // Canonical, not as typed: the checksum ignores case but the
                // seed does not, so "Abandon" would restore a different wallet.
                try await model.adopt(
                    mnemonic: BIP39.canonical(phrase),
                    name: name.trimmingCharacters(in: .whitespaces).isEmpty ? defaultName : name,
                    method: method,
                    pin: method.usesPin ? pin : nil
                )
            } catch {
                self.error = model.describe(error)
            }
            saving = false
        }
    }
}

/// The phrase, numbered, two columns.
///
/// Numbered because order is half the secret, and a phrase copied out of order
/// restores nothing while looking exactly right.
struct SeedGrid: View {
    @Environment(\.earth) private var theme
    let words: [String]

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: theme.space.x8) {
            ForEach(Array(words.enumerated()), id: \.offset) { index, word in
                HStack(spacing: theme.space.x8) {
                    Text("\(index + 1)")
                        .font(EarthType.bodySmall)
                        .foregroundStyle(theme.colors.textDisabled)
                        .frame(width: 18, alignment: .trailing)
                    Text(word)
                        .font(EarthType.label)
                        .foregroundStyle(theme.colors.textPrimary)
                    Spacer()
                }
                .padding(.vertical, theme.space.x8)
                .padding(.horizontal, theme.space.x12)
                .background(theme.colors.bgSecondary, in: .rect(cornerRadius: theme.space.radiusSm))
            }
        }
    }
}
