import EarthCore
import SwiftUI

/// Choosing the PIN.
///
/// Asked twice because the PIN encrypts the phrase rather than merely gating
/// it: a typo here does not lock someone out of an account they can reset, it
/// encrypts their wallet under a PIN they do not know.
struct SetPinScreen: View {
    @Environment(\.earth) private var theme
    let error: String?
    let onChosen: (String) -> Void

    @State private var first: String?
    @State private var mismatch = false

    var body: some View {
        PinKeypad(
            title: first == nil ? "Choose a PIN" : "Enter it again",
            message: error
                ?? (mismatch ? "Those did not match. Start again."
                    : first == nil
                        ? "It encrypts your wallet on this device. There is no way to reset it."
                        : "Confirm your PIN"),
            isError: error != nil || mismatch,
            enabled: true,
            onComplete: { entered in
                mismatch = false
                if let chosen = first {
                    if chosen == entered {
                        onChosen(entered)
                    } else {
                        // Start over rather than clearing only the second
                        // entry: the one they meant is as likely to be the
                        // first as the second.
                        mismatch = true
                        first = nil
                    }
                } else {
                    first = entered
                }
            }
        )
    }
}

/// Four dots and a keypad.
///
/// Not a text field: a PIN that echoes its length is the point, and a field
/// would bring a cursor, a keyboard and a selection handle to suppress.
struct PinKeypad: View {
    @Environment(\.earth) private var theme

    let title: String
    let message: String
    let isError: Bool
    let enabled: Bool
    let onComplete: (String) -> Void

    @State private var pin = ""

    private let keys = [["1","2","3"], ["4","5","6"], ["7","8","9"], ["","0","⌫"]]

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            EarthAsset.logo?
                .resizable().scaledToFit()
                .frame(width: 64, height: 64)

            Spacer().frame(height: theme.space.x20)
            Text(title)
                .font(EarthType.headline)
                .foregroundStyle(theme.colors.textPrimary)
            Spacer().frame(height: theme.space.x4)
            Text(message)
                .font(EarthType.bodySmall)
                .foregroundStyle(isError ? theme.colors.textError : theme.colors.textTertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, theme.space.gutter)

            Spacer().frame(height: theme.space.x24)
            HStack(spacing: 16) {
                ForEach(0 ..< 4, id: \.self) { index in
                    let active = enabled && index < pin.count
                    Circle()
                        .fill(active ? theme.colors.brandButtonBg : theme.colors.bgTertiary)
                        .frame(width: 14, height: 14)
                }
            }

            Spacer()
            VStack(spacing: 10) {
                ForEach(keys, id: \.self) { row in
                    HStack(spacing: 24) {
                        ForEach(row, id: \.self) { key in
                            if key.isEmpty {
                                Color.clear.frame(width: 76, height: 68)
                            } else {
                                keycap(key)
                            }
                        }
                    }
                }
            }
            Spacer().frame(height: theme.space.x32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.colors.bgPrimary.ignoresSafeArea())
        .onChange(of: pin) { _, value in
            guard value.count == 4 else { return }
            let entered = value
            // Cleared before the callback so a rejected PIN leaves an empty
            // field rather than four dots the user has to erase.
            pin = ""
            onComplete(entered)
        }
    }

    private func dot(_ index: Int) -> Color {
        if !enabled { return theme.colors.strokeSecondary }
        return index < pin.count ? theme.colors.brandButtonBg : theme.colors.bgSecondary
    }

    private func keycap(_ key: String) -> some View {
        Button {
            if key == "⌫" {
                pin = String(pin.dropLast())
            } else if pin.count < 4 {
                pin += key
            }
        } label: {
            Text(key)
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(enabled ? theme.colors.textPrimary : theme.colors.textTertiary)
                .frame(width: 76, height: 68)
                .contentShape(.rect)
        }
        .buttonStyle(EarthPressStyle())
        .disabled(!enabled)
    }
}
