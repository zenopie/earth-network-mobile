import CoreImage.CIFilterBuiltins
import EarthCore
import SwiftUI

struct ReceiveSheet: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    /// Shielded by default: holding is private, and a payment to the shielded
    /// address arrives as a note nobody else can see. The transparent address
    /// is for exchanges, LP and anything signed.
    @State private var shielded = true

    private var shown: String { shielded && !model.shieldedAddress.isEmpty ? model.shieldedAddress : model.address }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    HStack(spacing: 28) {
                        modeTab("Private", isShielded: true)
                        modeTab("Public", isShielded: false)
                    }
                    .padding(.top, 12)

                    if let qr = QRCode.image(for: shown) {
                        ZStack {
                            Image(uiImage: qr)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 236, height: 236)
                            if let logo = EarthAsset.erthLogo {
                                logo.resizable().scaledToFit()
                                    .frame(width: 44, height: 44)
                                    .padding(6)
                                    .background(Palette.Base.bone, in: .circle)
                            }
                        }
                        .padding(16)
                        .background(Palette.Base.bone, in: .rect(cornerRadius: 24))
                    }

                    Button {
                        Clipboard.copy(shown)
                        copied = true
                    } label: {
                        VStack(spacing: 6) {
                            Text(shown)
                                .font(.system(size: 13, weight: .medium, design: .monospaced))
                                .foregroundStyle(theme.colors.textPrimary)
                                .multilineTextAlignment(.center)
                                .lineLimit(3)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                        .background(theme.colors.bgSecondary, in: .rect(cornerRadius: 16))
                    }
                    .buttonStyle(EarthPressStyle())
                    .padding(.horizontal, theme.space.gutter)

                    Text(shielded
                         ? "Private notes — sender and amount stay off the public record."
                         : "Public account — use for exchanges and liquidity.")
                        .font(.system(size: 14))
                        .foregroundStyle(theme.colors.textTertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }
                .padding(.bottom, 24)
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    Clipboard.copy(shown)
                    copied = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 15, weight: .semibold))
                        Text(copied ? "Copied" : "Copy address")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .foregroundStyle(copied ? theme.colors.brandButtonFg : theme.colors.bgPrimary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 54)
                    .background(copied ? theme.colors.brandButtonBg : theme.colors.textPrimary, in: .capsule)
                }
                .buttonStyle(EarthPressStyle())
                .padding(.horizontal, theme.space.gutter)
                .padding(.top, 12)
                .padding(.bottom, 16)
                .background(theme.colors.bgPrimary)
            }
            .navigationTitle("Receive")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(theme.colors.textPrimary)
                    }
                    .accessibilityLabel("Close")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: shown) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(theme.colors.textPrimary)
                    }
                    .accessibilityLabel("Share address")
                }
            }
            .earthBackground()
            .scrollContentBackground(.hidden)
        }
    }

    private func modeTab(_ title: String, isShielded: Bool) -> some View {
        let active = shielded == isShielded
        return Button {
            shielded = isShielded
            copied = false
        } label: {
            VStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 16, weight: active ? .bold : .semibold))
                    .foregroundStyle(active ? theme.colors.textPrimary : theme.colors.textDisabled)
                Capsule()
                    .fill(active ? theme.colors.textPrimary : Color.clear)
                    .frame(width: 24, height: 2.5)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// A QR of the address.
///
/// Generated rather than fetched — an address is the one thing in a wallet that
/// must never make a network round trip to be displayed.
enum QRCode {
    static func image(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        // High correction: this gets scanned off a screen at an angle, in a
        // café, by a camera that is not holding still.
        filter.correctionLevel = "H"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
