import BigInt
import EarthCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Swap A — Cash App-inspired full-stage numpad swap against Earth's shielded ERTH/ANML pool.
///
/// Zero stacked gray boxes, zero empty bottom void, zero keyboard popup lag:
/// - Single direction pill (`ERTH ⇄ ANML`) + always-visible live exchange rate
/// - Giant centered amount with live converted output and available balance beneath
/// - Quick percentage + slippage cycle pills (`25% · 50% · Max · 1% slip`)
/// - Built-in tactile keypad right above a full-width vibrant Earth green CTA
struct SwapScreen: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Environment(TxController.self) private var tx

    @State private var erthIn = true
    @State private var amount = ""
    @State private var slippageBps = SwapScreen.defaultSlippageBps
    @State private var simulated: (key: String, value: Dex.Simulated)?

    private static var feeUerth: BigInt {
        BigInt(Fees.forGas(PrivacyWallet.privateGasEstimate)) ?? 0
    }
    private static let slippageChoices = [50, 100, 300]
    private static let defaultSlippageBps = 100

    var body: some View {
        VStack(spacing: 0) {
            // Top direction toggle pill + always-visible live pool rate
            VStack(spacing: 8) {
                directionPill
                if let rateLine = liveRateLine {
                    FigureText(rateLine)
                        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(theme.colors.textTertiary)
                }
            }
            .padding(.top, 10)

            Spacer(minLength: 10)

            // Hero centered amount + live converted preview + available balance
            VStack(spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(formattedDisplayAmount)
                        .font(.system(size: 56, weight: .bold).monospacedDigit())
                        .foregroundStyle(amount.isEmpty ? theme.colors.textDisabled : theme.colors.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.42)
                    Text(fromToken.symbol)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(theme.colors.textTertiary)
                }
                .padding(.horizontal, 24)

                // Live converted output
                Group {
                    if let quote, quote.amountOut > 0 {
                        FigureText("≈ \(Amounts.fromBaseUnits(quote.amountOut)) \(toToken.symbol)")
                            .font(.system(size: 17, weight: .bold).monospacedDigit())
                            .foregroundStyle(theme.colors.accentInk)
                    } else {
                        FigureText("≈ 0 \(toToken.symbol)")
                            .font(.system(size: 16, weight: .semibold).monospacedDigit())
                            .foregroundStyle(theme.colors.textDisabled)
                    }
                }

                FigureText("Available: \(balanceText) \(fromToken.symbol)")
                    .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(theme.colors.textTertiary)
                    .padding(.top, 2)

                if let warning = warningMessage {
                    Text(warning)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(theme.colors.textError)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .padding(.top, 2)
                }
            }

            Spacer(minLength: 10)

            // Quick fraction + slippage cycle pills
            HStack(spacing: 8) {
                quickChip("25%", disabled: spendable <= 0) { fillFraction(1, 4) }
                quickChip("50%", disabled: spendable <= 0) { fillFraction(1, 2) }
                quickChip("Max", disabled: spendable <= 0) { fillFraction(1, 1) }
                quickChip("\(slippageLabel) slip") { cycleSlippage() }
            }
            .padding(.horizontal, theme.space.gutter)

            Spacer().frame(height: 14)

            // Built-in Cash App tactile numpad
            SwapKeypad(
                onDigit: appendKey,
                onBackspace: backspaceKey,
                onClear: { amount = "" }
            )
            .padding(.horizontal, 12)

            Spacer().frame(height: 14)

            // Full-width vibrant green CTA pinned cleanly at bottom
            Button {
                review()
            } label: {
                Text("Review Swap")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(canSubmit ? .white : theme.colors.textDisabled)
                    .frame(maxWidth: .infinity)
                    .frame(height: 54)
                    .background(
                        canSubmit ? Palette.Brand.b500 : theme.colors.bgSecondary,
                        in: Capsule()
                    )
            }
            .buttonStyle(EarthPressStyle())
            .disabled(!canSubmit)
            .padding(.horizontal, theme.space.gutter)
            .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.colors.bgPrimary)
        .task(id: simulationKey) {
            guard let input = Token.erth.parse(amount), input > 0 else { return }
            try? await Task.sleep(for: .milliseconds(350))
            if Task.isCancelled { return }
            let key = simulationKey
            if let sim = await model.client.simulateSwapExactIn(
                offerDenom: fromToken.denom,
                offerAmount: input,
                askDenom: toToken.denom
            ) {
                simulated = (key, sim)
            }
        }
    }

    // MARK: - Direction Pill

    private var directionPill: some View {
        Button {
            #if os(iOS)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            #endif
            withAnimation(.easeInOut(duration: 0.16)) {
                erthIn.toggle()
                amount = ""
                simulated = nil
            }
        } label: {
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    tokenIcon(fromToken)
                    Text(fromToken.symbol)
                        .font(.system(size: 14.5, weight: .bold))
                        .foregroundStyle(theme.colors.textPrimary)
                }

                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(theme.colors.accentInk)

                HStack(spacing: 6) {
                    tokenIcon(toToken)
                    Text(toToken.symbol)
                        .font(.system(size: 14.5, weight: .bold))
                        .foregroundStyle(theme.colors.textPrimary)
                }
            }
            .padding(.horizontal, 18)
            .frame(height: 42)
            .background(theme.colors.bgSecondary, in: Capsule())
        }
        .buttonStyle(EarthPressStyle())
    }

    @ViewBuilder
    private func tokenIcon(_ token: Token) -> some View {
        (token == .erth ? EarthAsset.erthLogo : EarthAsset.anml)?
            .resizable()
            .scaledToFit()
            .frame(width: 21, height: 21)
    }

    private func quickChip(_ label: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            #if os(iOS)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            #endif
            action()
        } label: {
            Text(label)
                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(disabled ? theme.colors.textDisabled : theme.colors.textPrimary)
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background(theme.colors.bgSecondary, in: Capsule())
        }
        .buttonStyle(EarthPressStyle())
        .disabled(disabled)
    }

    // MARK: - Keypad Editing

    private func appendKey(_ key: String) {
        if key == "." {
            if amount.contains(".") { return }
            amount = amount.isEmpty ? "0." : amount + "."
            return
        }
        if amount == "0" {
            amount = key
            return
        }
        if let dotIdx = amount.firstIndex(of: ".") {
            let decimals = amount.distance(from: amount.index(after: dotIdx), to: amount.endIndex)
            if decimals >= 6 { return }
        }
        if amount.count >= 14 { return }
        amount = Amounts.filterAmountInput(amount + key, previous: amount)
    }

    private func backspaceKey() {
        guard !amount.isEmpty else { return }
        amount.removeLast()
    }

    private func fillFraction(_ numerator: Int, _ denominator: Int) {
        let units = spendable * BigInt(numerator) / BigInt(denominator)
        amount = units > 0 ? Amounts.fromBaseUnits(units) : ""
    }

    private func cycleSlippage() {
        if let idx = Self.slippageChoices.firstIndex(of: slippageBps) {
            slippageBps = Self.slippageChoices[(idx + 1) % Self.slippageChoices.count]
        } else {
            slippageBps = Self.defaultSlippageBps
        }
    }

    // MARK: - Formatting & Quote

    private var formattedDisplayAmount: String {
        guard !amount.isEmpty else { return "0" }
        let parts = amount.split(separator: ".", omittingEmptySubsequences: false)
        let wholeRaw = String(parts.first ?? "0")
        let wholeFormatted: String
        if let n = Int64(wholeRaw) {
            wholeFormatted = Figures.grouped(n)
        } else {
            wholeFormatted = wholeRaw
        }
        if parts.count > 1 {
            return "\(wholeFormatted).\(parts[1])"
        }
        return wholeFormatted
    }

    private var balanceText: String {
        model.balancesVisible ? Figures.when(model.has(.privacy), Figures.plain(fromUnits)) : "---"
    }

    private var slippageLabel: String {
        slippageBps % 100 == 0 ? "\(slippageBps / 100)%" : String(format: "%.1f%%", Double(slippageBps) / 100)
    }

    private var liveRateLine: String? {
        guard let pool,
              let erth = BigInt(pool.erthReserve), erth > 0,
              let token = BigInt(pool.tokenReserve), token > 0
        else { return nil }
        let wholeErth = (erth + token / 2) / token
        let rateStr = wholeErth > 0
            ? Figures.grouped(Int64(clamping: wholeErth))
            : Figures.plain(erth * 1_000_000 / token)
        let feePct = NSDecimalNumber(decimal: model.swapFeePercent).doubleValue
        let feeStr = String(format: "%.1f%%", feePct)
        return "1 ANML ≈ \(rateStr) ERTH · \(feeStr) fee"
    }

    private var warningMessage: String? {
        if noErthForFee, quote != nil {
            return "Network fee is paid in private ERTH — insufficient ERTH balance."
        }
        if let input = Token.erth.parse(amount), input > spendable, model.has(.privacy) {
            return "Exceeds spendable \(fromToken.symbol) balance."
        }
        if let input = Token.erth.parse(amount), input > 0, let quote, quote.amountOut == 0 {
            return "Amount too small for current pool rate."
        }
        if let quote, quote.priceImpact >= 0.05 {
            return String(
                format: "High price impact (%.1f%%) relative to pool depth.",
                quote.priceImpact * 100
            )
        }
        return nil
    }

    private var canSubmit: Bool {
        guard let input = Token.erth.parse(amount), input > 0,
              let quote, quote.amountOut > 0,
              !noErthForFee
        else { return false }
        if model.has(.privacy), input > spendable { return false }
        return true
    }

    private var fromToken: Token { erthIn ? .erth : .anml }
    private var toToken: Token { erthIn ? .anml : .erth }
    private var fromUnits: BigInt { BigInt(model.displayShielded(fromToken.denom)) }
    private var simulationKey: String {
        "\(erthIn)/\(amount)/\(pool?.erthReserve ?? "")/\(pool?.tokenReserve ?? "")"
    }

    private var spendable: BigInt {
        erthIn ? max(0, fromUnits - Self.feeUerth) : fromUnits
    }

    private var noErthForFee: Bool { !erthIn && BigInt(model.shieldedErth) < Self.feeUerth }
    private var pool: Dex.Pool? { model.pool(for: .anml) }

    private var quote: SwapQuote? {
        guard let pool,
              let input = Token.erth.parse(amount), input > 0,
              let erth = BigInt(pool.erthReserve),
              let token = BigInt(pool.tokenReserve)
        else { return nil }

        let local = erthIn
            ? SwapMath.hubForToken(reserveErth: erth, reserveToken: token,
                                   amountIn: input, feePercent: model.swapFeePercent)
            : SwapMath.tokenForHub(reserveErth: erth, reserveToken: token,
                                   amountIn: input, feePercent: model.swapFeePercent)
        let chain = simulated?.key == simulationKey ? simulated?.value : nil
        return SwapMath.withChain(local, chainOut: chain?.amountOut, chainFee: chain?.feeErth)
    }

    private var minimumOut: BigInt {
        guard let quote else { return 0 }
        return quote.amountOut * BigInt(10_000 - slippageBps) / BigInt(10_000)
    }

    private func review() {
        guard let input = Token.erth.parse(amount), let quote, quote.amountOut > 0 else { return }
        let inDenom = fromToken.denom
        let outDenom = toToken.denom
        let floor = minimumOut
        let paying = "\(Figures.balance(input)) \(fromToken.symbol)"

        let opt = OptimisticEffect(
            shieldedDeltas: [
                inDenom: -Int64(clamping: input),
                outDenom: Int64(clamping: quote.amountOut),
            ],
            activityTitle: "Swapped",
            activityGlyph: .swap,
            activityCoins: [
                ActivityCoin(inDenom, -Int64(clamping: input)),
                ActivityCoin(outDenom, Int64(clamping: quote.amountOut)),
            ],
            isPrivate: true
        )

        tx.requestPrivate(.private(
            action: "Swap",
            rows: [
                ("You pay", paying),
                ("You receive", "\(Amounts.fromBaseUnits(quote.amountOut)) \(toToken.symbol)"),
                ("Minimum (\(slippageLabel) slip)", "\(Amounts.fromBaseUnits(floor)) \(toToken.symbol)"),
                ("Price impact", String(format: "%.2f%%", quote.priceImpact * 100)),
                ("Pool fee", "\(Amounts.fromBaseUnits(quote.feeErth)) ERTH"),
                ("Network fee (estimate)", "\(Token.erth.format(Fees.forGas(PrivacyWallet.privateGasEstimate))) ERTH, shielded"),
            ],
            optimistic: opt
        ), onSuccess: { amount = "" }) { w in
            guard let amountIn = UInt64(input.description), amountIn <= UInt64(Int64.max),
                  let minOut = UInt64(floor.description), minOut <= UInt64(Int64.max) else {
                throw PrivacyError("that amount is more than one note can hold")
            }
            return try await w.noteSwap(denomIn: inDenom, amountIn: amountIn, denomOut: outDenom, minOut: minOut)
        }
    }
}

// MARK: - Cash App-Style Tactile Numpad

private struct SwapKeypad: View {
    @Environment(\.earth) private var theme
    let onDigit: (String) -> Void
    let onBackspace: () -> Void
    let onClear: () -> Void

    private let rows: [[String]] = [
        ["1", "2", "3"],
        ["4", "5", "6"],
        ["7", "8", "9"],
        [".", "0", "⌫"],
    ]

    var body: some View {
        VStack(spacing: 4) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 4) {
                    ForEach(row, id: \.self) { key in
                        if key == "⌫" {
                            Button {
                                tapHaptic()
                                onBackspace()
                            } label: {
                                Image(systemName: "delete.left")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(theme.colors.textPrimary)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 54)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(EarthPressStyle())
                            .simultaneousGesture(
                                LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                                    tapHaptic()
                                    onClear()
                                }
                            )
                            .accessibilityLabel("Delete")
                        } else {
                            Button {
                                tapHaptic()
                                onDigit(key)
                            } label: {
                                Text(key)
                                    .font(.system(size: 26, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(theme.colors.textPrimary)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 54)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(EarthPressStyle())
                        }
                    }
                }
            }
        }
    }

    private func tapHaptic() {
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }
}

struct AmountChip: View {
    @Environment(\.earth) private var theme
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(EarthType.caption).fontWeight(.semibold)
                .foregroundStyle(theme.colors.secondaryButtonFg)
                .padding(.horizontal, theme.space.x12)
                .padding(.vertical, theme.space.x4)
                .background(theme.colors.secondaryButtonBg, in: .capsule)
        }
        .buttonStyle(.plain)
    }
}
