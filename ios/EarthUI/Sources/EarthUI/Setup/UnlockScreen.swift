import EarthCore
import SwiftUI

/// Unlock, or choose a PIN — the same keypad either way.
struct UnlockScreen: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model

    @State private var status = UnlockAttempts.status()
    @State private var error: String?
    /// Ticks only while a lockout is running, so the message counts down.
    @State private var now = Date()
    /// The prompt is raised once per appearance, not once per `task`.
    @State private var prompted = false
    @State private var confirmingRestore = false

    /// Shown in place of the usual line once the biometric secret is known to
    /// be gone. Nothing typed here can help after that.
    private var invalidated: String? {
        model.biometricsInvalidated ? model.describe(WalletStore.Error.biometricsInvalidated) : nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.method.usesPin {
                PinKeypad(
                    title: "Welcome back",
                    message: invalidated ?? status.message ?? error ?? (model.method == .both
                        ? "Enter your PIN, then \(WalletStore.biometryName)"
                        : "Enter your PIN to continue"),
                    isError: invalidated != nil || status.message != nil || error != nil,
                    enabled: !status.lockedOut && invalidated == nil,
                    onComplete: submit
                )
            } else {
                Spacer()
                EarthAsset.logo?
                    .resizable().scaledToFit()
                    .frame(width: 88, height: 88)
                Spacer().frame(height: theme.space.x24)
                Text("Welcome back")
                    .font(EarthType.headline)
                    .foregroundStyle(theme.colors.textPrimary)
                Text(invalidated ?? error ?? "Unlock with \(WalletStore.biometryName).")
                    .font(EarthType.bodySmall)
                    .foregroundStyle((invalidated ?? error) != nil ? theme.colors.textError : theme.colors.textTertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, theme.space.gutter)
                Spacer()
            }

            if invalidated != nil {
                // Without this the lock screen is a dead end: iOS keeps the
                // vault across a reinstall, and nothing else here leads back
                // to setup.
                Button("Restore from recovery phrase") { confirmingRestore = true }
                    .font(EarthType.body)
                    .foregroundStyle(theme.colors.accentInk)
                    .padding(.bottom, theme.space.x32)
                    .confirmationDialog(
                        "Remove this wallet from the device?",
                        isPresented: $confirmingRestore,
                        titleVisibility: .visible
                    ) {
                        Button("Remove and restore", role: .destructive) { model.forget() }
                    } message: {
                        Text("It can no longer be opened here. You will need its recovery phrase to restore it.")
                    }
            } else if model.method == .biometrics {
                // Only where the prompt is a way in by itself. On a two-factor
                // wallet it is raised after the PIN instead, so a button
                // offering it here would promise a door that does not exist.
                Button("Use \(WalletStore.biometryName)") {
                    Task { show(await model.unlockWithBiometrics()) }
                }
                .font(EarthType.body)
                .foregroundStyle(theme.colors.accentInk)
                .padding(.bottom, theme.space.x32)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.colors.bgPrimary)
        .task {
            // Offered without being asked for: a wallet that unlocks by face
            // should not need a tap to say so. Two-factor is excluded — its
            // prompt belongs after the PIN, not instead of it.
            //
            // Latched, because `task` restarts when this view is re-created —
            // which happens on the way out of the settings sheet that locked
            // the app — and a second prompt would stack on the first.
            if model.method == .biometrics, !prompted {
                prompted = true
                show(await model.unlockWithBiometrics())
            }
            // The lockout starts partway through this loop's life, so the
            // loop cannot be conditional on it — but the state it writes can
            // be. An idle unlock screen is then not re-rendered every second,
            // and a counting-down one is.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                let latest = UnlockAttempts.status()
                if latest.lockedOut || status.lockedOut {
                    now = Date()
                    status = latest
                }
            }
        }
    }

    private func submit(_ pin: String) {
        Task { show(await model.unlock(pin: pin)) }
    }

    /// Only a wrong PIN is reported as one: a cancelled prompt or a vault
    /// that will not open says so, and costs no attempt.
    private func show(_ outcome: AppModel.UnlockOutcome) {
        status = UnlockAttempts.status()
        switch outcome {
        case .unlocked, .invalidated, .busy:
            error = nil
        case .wrongPin:
            error = status.lockedOut ? nil : "Incorrect PIN. \(status.attemptsLeft) attempts left."
        case .cancelled:
            error = model.method.usesPin ? "Not confirmed. Enter your PIN to try again." : nil
        case let .failed(message):
            error = message
        }
    }
}

/// The wallet's own unlock, asked for again inside an unlocked session.
///
/// In front of revealing a phrase and changing the unlock method, so an
/// unlocked phone is not enough for either. The same keypad and prompt as the
/// lock screen, so it reads as the familiar thing rather than a new flow, and
/// a wrong PIN here counts toward the same lockout.
struct ConfirmIdentity: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model

    /// What is being confirmed, as the biometric prompt's reason.
    let reason: String
    let onConfirmed: (AppModel.Confirmation) -> Void

    @State private var status = UnlockAttempts.status()
    @State private var error: String?
    @State private var prompted = false

    var body: some View {
        VStack(spacing: 0) {
            if model.method.usesPin {
                PinKeypad(
                    title: "Confirm it's you",
                    message: status.message ?? error ?? (model.method == .both
                        ? "Enter your PIN, then \(WalletStore.biometryName)"
                        : "Enter your PIN to continue"),
                    isError: status.message != nil || error != nil,
                    enabled: !status.lockedOut && !model.biometricsInvalidated,
                    onComplete: { attempt(pin: $0) }
                )
            } else {
                Spacer()
                Text(error ?? "Confirm with \(WalletStore.biometryName) to continue.")
                    .font(EarthType.bodySmall)
                    .foregroundStyle(error != nil ? theme.colors.textError : theme.colors.textTertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, theme.space.gutter)
                Spacer()
                if !model.biometricsInvalidated {
                    Button("Use \(WalletStore.biometryName)") { attempt(pin: nil) }
                        .font(EarthType.body)
                        .foregroundStyle(theme.colors.accentInk)
                        .padding(.bottom, theme.space.x32)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.colors.bgPrimary)
        .task {
            if model.method == .biometrics, !prompted {
                prompted = true
                attempt(pin: nil)
            }
            // A lockout tripped here leaves the keypad disabled, so re-read
            // it until it clears, as the lock screen does.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                let latest = UnlockAttempts.status()
                if latest.lockedOut || status.lockedOut { status = latest }
            }
        }
    }

    private func attempt(pin: String?) {
        Task {
            do {
                onConfirmed(try await model.reauthenticate(pin: pin, reason: reason))
            } catch {
                status = UnlockAttempts.status()
                self.error = switch error {
                case WalletStore.Error.wrongPin:
                    status.lockedOut ? nil : "Incorrect PIN. \(status.attemptsLeft) attempts left."
                case WalletStore.Error.authenticationFailed:
                    status.lockedOut ? nil : "Not confirmed. Try again."
                default:
                    model.describe(error)
                }
            }
        }
    }
}
