import SwiftUI

// The handful of pieces every screen needs. Deliberately small: SwiftUI already
// carries the general-purpose equivalents the Android side had to vendor —
// lists, sheets, buttons, dividers — so what is left here is Earth-shaped.

/// Uppercase eyebrow: "TOTAL BALANCE", "HOLDINGS".
///
/// Plain 14pt tertiary, uppercased — not a letter-spaced caption. Android sets
/// these in textSm and lets the capitals do the work.
struct EarthLabel: View {
    @Environment(\.earth) private var theme
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 11.5, weight: .semibold))
            .tracking(0.9)
            .foregroundStyle(theme.colors.textTertiary)
    }
}

/// The hairline between rows. How this app separates things — there are no
/// shadows in it, and cards are the exception rather than the rule.
struct EarthDivider: View {
    @Environment(\.earth) private var theme

    var body: some View {
        Rectangle()
            .fill(theme.colors.strokeSecondary)
            .frame(height: 1)
    }
}

/// A list row: a name over a subtitle, and a figure on the right.
///
/// Flat, divider-separated, no leading glyph. The Android holdings list is
/// built this way and it is most of why that screen reads as quiet — a column
/// of tinted circles turns a balance sheet into a menu.
struct EarthRow: View {
    @Environment(\.earth) private var theme
    let title: String
    var subtitle: String?
    var value: String?
    var valueMuted = false
    var action: (() -> Void)?

    var body: some View {
        let content = HStack(alignment: .center, spacing: theme.space.x12) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(EarthType.body)
                    .foregroundStyle(theme.colors.textPrimary)
                if let subtitle {
                    FigureText(subtitle)
                        .font(EarthType.bodySmall)
                        .foregroundStyle(theme.colors.textTertiary)
                }
            }
            Spacer(minLength: theme.space.x8)
            if let value {
                FigureText(value)
                    .font(EarthType.amount)
                    .foregroundStyle(valueMuted ? theme.colors.textTertiary : theme.colors.textPrimary)
            }
        }
        .padding(.vertical, theme.space.x12)
        .contentShape(.rect)

        if let action {
            Button(action: action) { content }.buttonStyle(.plain)
        } else {
            content
        }
    }
}

/// A label/value line — fee, amount, balance after.
struct EarthDetailRow: View {
    @Environment(\.earth) private var theme
    let label: String
    let value: String
    var emphasis: Bool = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(EarthType.body)
                .foregroundStyle(theme.colors.textTertiary)
            Spacer(minLength: theme.space.x12)
            FigureText(value)
                .font(emphasis ? EarthType.title : EarthType.amount)
                .foregroundStyle(theme.colors.textPrimary)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, theme.space.x8)
    }
}

/// A chain error or a transaction hash.
///
/// Selectable, because the whole point of showing it is that it can be taken
/// somewhere else. Never truncated: in "out of gas in location: ReadFlat;
/// gasWanted: 400000, gasUsed: 400324" the part that matters is the tail.
struct EarthCodeBlock: View {
    @Environment(\.earth) private var theme
    let text: String

    var body: some View {
        Text(text)
            .font(EarthType.mono)
            .foregroundStyle(theme.colors.textSecondary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(theme.space.x12)
            .background(theme.colors.bgSecondary, in: .rect(cornerRadius: theme.space.radiusSm))
            .overlay {
                RoundedRectangle(cornerRadius: theme.space.radiusSm)
                    .strokeBorder(theme.colors.strokeSecondary, lineWidth: theme.space.stroke)
            }
    }
}

/// Transaction and registration state, as colour *and* word — the colour alone
/// says nothing to a third of men with a red-green deficiency.
enum EarthStatus { case success, pending, failed, neutral }

struct EarthStatusPill: View {
    @Environment(\.earth) private var theme
    let status: EarthStatus
    let text: String

    var body: some View {
        let (bg, fg): (Color, Color) = switch status {
        case .success: (theme.colors.accentTint, theme.colors.accentInk)
        case .pending: (theme.colors.warnTint, theme.colors.warnInk)
        case .failed: (theme.colors.errorTint, theme.colors.errorInk)
        case .neutral: (theme.colors.bgTertiary, theme.colors.textTertiary)
        }
        Text(text)
            .font(EarthType.bodySmall)
            .foregroundStyle(fg)
            .padding(.horizontal, theme.space.x12)
            .padding(.vertical, theme.space.x4)
            .background(bg, in: .capsule)
    }
}

/// A row led by an initial in a rounded badge.
///
/// The badge carries a letter rather than a glyph because these rows name
/// validators, and one shield repeated down a list identifies nothing.
struct EarthListRow: View {
    @Environment(\.earth) private var theme
    let initial: String
    let name: String
    var subtitle: String?
    var value: String?
    var badgeBackground: Color?
    var badgeForeground: Color?
    var action: (() -> Void)?

    var body: some View {
        let content = HStack(spacing: 0) {
            Text(initial)
                .font(EarthType.bodySmall)
                .foregroundStyle(badgeForeground ?? theme.colors.textPrimary)
                .frame(width: 32, height: 32)
                .background(
                    badgeBackground ?? theme.colors.bgSecondary,
                    in: .rect(cornerRadius: theme.space.radiusSm)
                )
            VStack(alignment: .leading, spacing: 0) {
                Text(name)
                    .font(EarthType.body)
                    .foregroundStyle(theme.colors.textPrimary)
                    .lineLimit(1)
                if let subtitle {
                    FigureText(subtitle)
                        .font(EarthType.bodySmall)
                        .foregroundStyle(theme.colors.textTertiary)
                        .lineLimit(1)
                }
            }
            .padding(.leading, theme.space.x12)
            Spacer(minLength: theme.space.x8)
            if let value {
                FigureText(value)
                    .font(EarthType.amount)
                    .foregroundStyle(theme.colors.textPrimary)
            }
        }
        .padding(.vertical, theme.space.x12)
        .contentShape(.rect)

        if let action {
            Button(action: action) { content }.buttonStyle(.plain)
        } else {
            content
        }
    }
}

/// A borderless tonal block: soft fill, generous corners, zero stroke clutter.
struct EarthCard<Content: View>: View {
    @Environment(\.earth) private var theme
    var padding: CGFloat?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space.x8) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding ?? theme.space.x16)
            .background(theme.colors.bgSecondary, in: .rect(cornerRadius: theme.space.radiusLg))
    }
}

/// Full-capsule Cash App-style action pill: zero borders, bold label, tactile press.
struct EarthButton: View {
    @Environment(\.earth) private var theme
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    var role: Role = .primary
    var busy = false
    let action: () -> Void

    enum Role { case primary, secondary, destructive }

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.space.x8) {
                if busy { ProgressView().controlSize(.small).tint(foreground) }
                Text(title).font(.system(size: 16, weight: .semibold))
            }
            .frame(maxWidth: .infinity, minHeight: theme.space.buttonHeight)
            .foregroundStyle(foreground)
            .background(background, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(EarthPressStyle())
        .disabled(busy || !isEnabled)
    }

    /// Disabled is its own pair of colours rather than the enabled pair at half
    /// opacity. Fading a white label on brand green gives white-on-pale-green,
    /// which is unreadable — the label has to get darker as the ground gets
    /// lighter, and opacity moves them the same way.
    private var foreground: Color {
        guard isEnabled, !busy else { return theme.colors.buttonDisabledFg }
        switch role {
        case .primary: return theme.colors.brandButtonFg
        case .secondary: return theme.colors.secondaryButtonFg
        case .destructive: return Palette.Base.bone
        }
    }

    private var background: Color {
        guard isEnabled, !busy else { return theme.colors.buttonDisabledBg }
        switch role {
        case .primary: return theme.colors.brandButtonBg
        case .secondary: return theme.colors.secondaryButtonBg
        case .destructive: return Palette.Error.e600
        }
    }
}

/// A big capsule action: the Stake screen's two headline buttons and its
/// sheets' one confirm. Taller and bolder than `EarthButton` because on those
/// screens the button is most of what there is.
struct EarthPillButton: View {
    @Environment(\.earth) private var theme
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    var role: EarthButton.Role = .primary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            FigureText(title)
                .font(.system(size: 17, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 56)
                .foregroundStyle(foreground)
                .background(background, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(EarthPressStyle())
    }

    private var foreground: Color {
        guard isEnabled else { return theme.colors.buttonDisabledFg }
        return role == .secondary ? theme.colors.secondaryButtonFg : theme.colors.brandButtonFg
    }

    private var background: Color {
        guard isEnabled else { return theme.colors.buttonDisabledBg }
        return role == .secondary ? theme.colors.secondaryButtonBg : theme.colors.brandButtonBg
    }
}

/// A circular glyph on the accent tint — the leading element of every row in
/// the app that names a thing rather than a number.
struct EarthGlyph: View {
    @Environment(\.earth) private var theme
    let systemName: String
    var size: CGFloat = 40

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(theme.colors.accentInk)
            .frame(width: size, height: size)
            .background(theme.colors.accentTint, in: .circle)
    }
}

/// Tactile press scale for primary buttons and home action tiles.
struct EarthPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

/// What a screen shows when a query came back with nothing.
///
/// Distinguished from a failure on purpose: an empty pool list on a young chain
/// is a fact about the chain, and showing an error for it would be a lie.
struct EarthEmpty: View {
    @Environment(\.earth) private var theme
    let systemName: String
    let title: String
    var detail: String?

    var body: some View {
        VStack(spacing: theme.space.x8) {
            Image(systemName: systemName)
                .font(.system(size: 28))
                .foregroundStyle(theme.colors.textDisabled)
            Text(title)
                .font(EarthType.title)
                .foregroundStyle(theme.colors.textSecondary)
            if let detail {
                FigureText(detail)
                    .font(EarthType.bodySmall)
                    .foregroundStyle(theme.colors.textTertiary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, theme.space.x32)
    }
}

/// Pure clean screen background (white in light mode, true black in dark mode).
struct EarthBackground: ViewModifier {
    @Environment(\.earth) private var theme

    func body(content: Content) -> some View {
        content.background(theme.colors.bgPrimary.ignoresSafeArea())
    }
}

extension View {
    func earthBackground() -> some View { modifier(EarthBackground()) }
}

/// The whole in display size, the fraction one step down.
struct SplitAmount: View {
    @Environment(\.earth) private var theme
    let amount: String

    var body: some View {
        let parts = amount.split(separator: ".", maxSplits: 1)
        HStack(alignment: .top, spacing: 0) {
            FigureText(parts.first.map(String.init) ?? amount)
                .font(EarthType.header2)
                .tracking(-1.4)
                .foregroundStyle(theme.colors.textPrimary)
            if parts.count > 1 {
                Text(".\(parts[1])")
                    .font(.system(size: 17, weight: .semibold).monospacedDigit())
                    .foregroundStyle(theme.colors.textTertiary)
                    .padding(.top, 9)
            }
        }
    }
}

/// Cash App-style full-capsule action pill: zero borders, clean typography, crisp fill.
struct ActionPillButton: View {
    @Environment(\.earth) private var theme
    let label: String
    var image: Image? = nil
    var style: Style = .neutral
    var height: CGFloat = 50
    var enabled = true
    let action: () -> Void

    enum Style { case neutral, primaryDark, brandGreen }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let image {
                    image.resizable().scaledToFit()
                        .frame(width: 22, height: 22)
                }
                FigureText(label)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(ink)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(fill, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(EarthPressStyle())
        .disabled(!enabled)
    }

    private var fill: Color {
        guard enabled else { return theme.colors.buttonDisabledBg }
        switch style {
        case .neutral: return theme.colors.secondaryButtonBg
        case .primaryDark: return theme.colors.textPrimary
        case .brandGreen: return theme.colors.brandButtonBg
        }
    }

    private var ink: Color {
        guard enabled else { return theme.colors.buttonDisabledFg }
        switch style {
        case .neutral: return theme.colors.secondaryButtonFg
        case .primaryDark: return theme.colors.bgPrimary
        case .brandGreen: return theme.colors.brandButtonFg
        }
    }
}

struct ActivityPlaceholder: View {
    @Environment(\.earth) private var theme

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(theme.colors.bgTertiary).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 4).fill(theme.colors.bgTertiary)
                    .frame(width: 96, height: 14)
                RoundedRectangle(cornerRadius: 4).fill(theme.colors.bgTertiary)
                    .frame(width: 140, height: 12)
            }
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }
}
