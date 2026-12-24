import BigInt
import EarthCore
import SwiftUI

/// Add to a pool, or start withdrawing from it.
///
/// Ports `ui/swap/LiquiditySheet.kt`. One sheet for both directions, for the
/// reason that one does: they are the same shape — an amount, what it converts
/// to, a confirm — and two screens would drift apart on the amount rules, which
/// are the part that matters.
struct PoolActionSheet: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Environment(TxController.self) private var tx
    @Environment(\.dismiss) private var dismiss

    let pool: Dex.Pool

    enum Action: Hashable { case add, withdraw }

    @State private var action = Action.add
    /// Deposit sides. Both are held because either can be typed and the other
    /// follows; see `setERTH`.
    @State private var erthText = ""
    @State private var tokenText = ""
    @State private var sharesText = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    HStack(spacing: 28) {
                        actionTab("Add", .add)
                        actionTab("Withdraw", .withdraw)
                    }
                    .padding(.top, 12)
                    .padding(.bottom, 22)

                    if action == .add { addFields } else { withdrawFields }
                }
                .padding(.horizontal, theme.space.gutter)
                .padding(.bottom, 24)
            }
            .safeAreaInset(edge: .bottom) {
                Group {
                    if action == .add {
                        EarthButton(title: "Review deposit") { reviewAdd() }
                            .disabled(erthUnits <= 0 || tokenUnits <= 0 || overERTH || overToken)
                    } else {
                        EarthButton(title: "Review withdrawal") { reviewWithdraw() }
                            .disabled(sharesUnits <= 0 || sharesUnits > shareBalance)
                    }
                }
                .padding(.horizontal, theme.space.gutter)
                .padding(.top, 12)
                .padding(.bottom, 16)
                .background(theme.colors.bgPrimary)
            }
            .navigationTitle("ERTH / \(token.symbol)")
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
            }
            .background(theme.colors.bgPrimary)
            .scrollContentBackground(.hidden)
        }
    }

    private func actionTab(_ title: String, _ target: Action) -> some View {
        let active = action == target
        return Button {
            action = target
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

    // MARK: - add

    private var addFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            depositField(
                label: "ERTH",
                text: erthText,
                available: erthAvailable,
                token: .erth,
                onChange: setERTH
            )
            depositField(
                label: token.symbol,
                text: tokenText,
                available: tokenAvailable,
                token: token,
                onChange: setToken
            )

            if overERTH || overToken {
                Text("Exceeds available \(overERTH ? "ERTH" : token.symbol). Both sides deposit at the pool's ratio.")
                    .font(EarthType.bodySmall)
                    .foregroundStyle(theme.colors.textError)
                    .padding(.top, 4)
            } else {
                Text("Both sides deposit together at the current pool ratio.")
                    .font(.system(size: 13))
                    .foregroundStyle(theme.colors.textTertiary)
                    .padding(.top, 4)
                    .padding(.horizontal, 4)
            }
        }
    }

    /// Typing one side derives the other from the pool's reserves.
    ///
    /// The chain pulls both sides in the pool's exact ratio whatever it is
    /// sent, so letting the pair be entered independently would accept a number
    /// that is then silently ignored. Derivation runs only outward from the
    /// side being typed — deriving both directions at once feeds each field its
    /// own rounded output and the two numbers walk away from each other.
    private func setERTH(_ raw: String) {
        erthText = Amounts.filterAmountInput(raw, previous: erthText)
        guard let units = Token.erth.parse(erthText), erthReserve > 0 else {
            tokenText = ""
            return
        }
        // Rounded up, as x/dex pulls each leg (min-shares maths).
        tokenText = Amounts.fromBaseUnits(SwapMath.depositLeg(units, from: erthReserve, to: tokenReserve), exponent: token.decimals)
    }

    private func setToken(_ raw: String) {
        tokenText = Amounts.filterAmountInput(raw, previous: tokenText)
        guard let units = token.parse(tokenText), tokenReserve > 0 else {
            erthText = ""
            return
        }
        erthText = Amounts.fromBaseUnits(SwapMath.depositLeg(units, from: tokenReserve, to: erthReserve))
    }

    // MARK: - withdraw

    private var withdrawFields: some View {
        VStack(spacing: 16) {
            VStack(spacing: 10) {
                TextField("0", text: $sharesText)
                    .font(.system(size: 52, weight: .bold).monospacedDigit())
                    .tracking(-1.4)
                    .foregroundStyle(theme.colors.textPrimary)
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .minimumScaleFactor(0.45)
                    .keyboardType(.decimalPad)
                    .onChange(of: sharesText) { previous, new in
                        sharesText = Amounts.filterAmountInput(new, previous: previous)
                    }

                HStack(spacing: 8) {
                    FigureText("\(Figures.when(holdingsLoaded, Figures.balance(shareBalance))) shares available")
                        .font(.system(size: 14, weight: .medium).monospacedDigit())
                        .foregroundStyle(theme.colors.textTertiary)
                    Button {
                        sharesText = Amounts.fromBaseUnits(shareBalance / 2)
                    } label: {
                        Text("50%")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.colors.textPrimary)
                            .padding(.horizontal, 10)
                            .frame(height: 24)
                            .background(theme.colors.bgSecondary, in: .capsule)
                    }
                    .buttonStyle(EarthPressStyle())
                    Button {
                        sharesText = Amounts.fromBaseUnits(shareBalance)
                    } label: {
                        Text("Max")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.colors.accentInk)
                            .padding(.horizontal, 10)
                            .frame(height: 24)
                            .background(theme.colors.accentTint, in: .capsule)
                    }
                    .buttonStyle(EarthPressStyle())
                }
            }
            .padding(.vertical, 8)

            EarthCard {
                FigureText("\(waitDescription.capitalized) unbonding wait")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.colors.textPrimary)
                Text("Your shares keep earning until maturity. Payout is priced when the wait ends and arrives automatically.")
                    .font(.system(size: 14))
                    .foregroundStyle(theme.colors.textTertiary)
            }
        }
    }

    // MARK: - figures

    private var token: Token {
        Token.named(pool.tokenDenom) ?? Token.unknown(denom: pool.tokenDenom)
    }

    private var erthReserve: BigInt { BigInt(pool.erthReserve) ?? 0 }
    private var tokenReserve: BigInt { BigInt(pool.tokenReserve) ?? 0 }

    /// ERTH is net of a gas reserve, not of a single fee: the deposit is paid
    /// for out of the same balance, and withdrawing this liquidity later is
    /// itself a transaction that has to remain payable.
    private var erthAvailable: BigInt {
        // M-3: shielded pools pay the private gas estimate (50,000 uerth).
        let reserve = shieldedPool
            ? (BigInt(Fees.forGas(PrivacyWallet.privateGasEstimate)) ?? 0)
            : (BigInt(TransactionSigner.gasReserveUerth) ?? 0)
        // Pool 1's token is ANML, which only notes hold: both legs and the
        // fee come from shielded balances there, in one bundle, and its LP
        // shares are share notes.
        let held = shieldedPool ? BigInt(model.shieldedErth) : model.balance(.erth)
        return max(0, held - reserve)
    }

    private var tokenAvailable: BigInt {
        shieldedPool ? BigInt(model.shielded[pool.tokenDenom] ?? 0) : model.balance(token)
    }

    /// ANML's pool: its legs are note paths (MsgAddLiquidityShielded, and a
    /// private withdrawal of share notes, both legs minted to notes).
    private var shieldedPool: Bool { pool.tokenDenom == Dex.shieldedOnly }
    /// Pool 1's shares are private: share notes (dexlp/<id>) in the pool.
    private var shareBalance: BigInt {
        shieldedPool ? model.privateLPShares(poolID: pool.id) : model.publicLPShares(poolID: pool.id)
    }

    private var erthUnits: BigInt { Token.erth.parse(erthText) ?? 0 }
    private var tokenUnits: BigInt { token.parse(tokenText) ?? 0 }
    private var sharesUnits: BigInt { Token.erth.parse(sharesText) ?? 0 }

    private var overERTH: Bool { erthUnits > erthAvailable }
    private var overToken: Bool { tokenUnits > tokenAvailable }

    /// What this pool's legs and shares are read from: notes, or the account.
    private var holdingsLoaded: Bool { model.has(shieldedPool ? .privacy : .balances) }

    private var waitDescription: String {
        guard model.has(.dexParams) else { return Figures.loading }
        let days = Double(model.lpUnbondingSeconds) / 86_400
        if model.lpUnbondingSeconds <= 0 { return "short" }
        if days < 1 { return "\(max(1, Int(Double(model.lpUnbondingSeconds) / 3_600)))-hour" }
        return "\(Int(days.rounded()))-day"
    }

    private func depositField(
        label: String,
        text: String,
        available: BigInt,
        token: Token,
        onChange: @escaping (String) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                CoinMark(token: token, size: 22)
                Text(label)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.colors.textPrimary)
                Spacer()
                Button {
                    onChange(Amounts.fromBaseUnits(available, exponent: token.decimals))
                } label: {
                    Text("Max")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.colors.accentInk)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(theme.colors.accentTint, in: .capsule)
                }
                .buttonStyle(EarthPressStyle())
            }
            TextField("0", text: Binding(get: { text }, set: onChange))
                .font(.system(size: 34, weight: .bold).monospacedDigit())
                .foregroundStyle(theme.colors.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .keyboardType(.decimalPad)
            FigureText("\(Figures.when(holdingsLoaded, Figures.balance(available, token))) available")
                .font(.system(size: 13, weight: .medium).monospacedDigit())
                .foregroundStyle(theme.colors.textTertiary)
        }
        .padding(16)
        .background(theme.colors.bgSecondary, in: .rect(cornerRadius: 20))
    }

    // MARK: - intents

    private func reviewAdd() {
        if shieldedPool { return reviewAddShielded() }
        let erthIn = erthUnits
        let tokenIn = tokenUnits
        let poolID = pool.id
        let tokenDenom = pool.tokenDenom
        let symbol = token.symbol
        let client = model.client
        let pubOpt = OptimisticEffect(
            publicDeltas: ["uerth": -erthIn, tokenDenom: -tokenIn],
            activityTitle: "Added liquidity",
            activityGlyph: .swap,
            activityCoins: [ActivityCoin("uerth", -Int64(clamping: erthIn))],
            activityCounterparty: "ERTH / \(symbol)",
            isPrivate: false
        )
        let tx = self.tx
        let details = TxController.Details(
            action: "Add liquidity",
            rows: [
                ("Deposit", "\(Figures.balance(erthIn)) ERTH + \(Figures.balance(tokenIn, token))"),
                ("Pool", "ERTH / \(symbol)"),
                ("Fee", "\(Token.erth.format(TransactionSigner.defaultFeeUerth)) ERTH"),
            ],
            optimistic: pubOpt
        )
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(260))
            tx.request(details) { key in
                // The same bound as the shielded deposit's, from fresh reads at confirm.
                let minShares = try await Self.minShares(client: client, poolID: poolID, erthIn: erthIn, tokenIn: tokenIn)
                return [client.msgAddLiquidity(
                    creator: key.address,
                    poolID: poolID,
                    denomA: Constants.gasDenom, amountA: String(erthIn),
                    denomB: tokenDenom, amountB: String(tokenIn),
                    minShares: minShares
                )]
            }
        }
    }

    /// Pool 1 from notes, in one bundle: the LP shares are private, minted
    /// as a share note to this wallet, and whatever the ratio does not take
    /// comes back as notes.
    private func reviewAddShielded() {
        guard let erthIn = UInt64(erthUnits.description), let tokenIn = UInt64(tokenUnits.description) else { return }
        let poolID = pool.id
        let tokenDenom = pool.tokenDenom
        let client = model.client
        let privOpt = OptimisticEffect(
            shieldedDeltas: ["uerth": -Int64(clamping: erthIn), tokenDenom: -Int64(clamping: tokenIn)],
            activityTitle: "Added liquidity",
            activityGlyph: .swap,
            activityCoins: [ActivityCoin("uerth", -Int64(clamping: erthIn))],
            activityCounterparty: "ERTH / \(token.symbol)",
            isPrivate: true
        )
        let tx = self.tx
        let details = TxController.Details.private(
            action: "Add liquidity",
            rows: [
                ("Deposit", "\(Figures.balance(erthUnits)) ERTH + \(Figures.balance(tokenUnits, token)) from shielded"),
                ("LP shares to", "your private balance"),
                ("Fee (estimate)", "\(Token.erth.format(Fees.forGas(PrivacyWallet.privateGasEstimate))) ERTH, shielded"),
            ],
            optimistic: privOpt
        )
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(260))
            tx.requestPrivate(details) { w in
                let minShares = try await Self.minShares(client: client, poolID: poolID, erthIn: BigInt(erthIn), tokenIn: BigInt(tokenIn))
                return try await w.addLiquidityShielded(poolID: poolID, token: tokenDenom, tokenAmount: tokenIn, erthAmount: erthIn,
                                                        minShares: minShares)
            }
        }
    }

    /// The fewest LP shares a pool deposit accepts (public and shielded
    /// alike): the shares the pool would mint now over fresh reserves and
    /// share supply, less 1% for trades landing first. "" (no bound) only for
    /// an empty pool. A pool or supply the node cannot read
    /// refuses the deposit rather than sending it unbounded, and the
    /// reserves are read with the supply, never the sheet's stale ones.
    static func minShares(client: EarthClient, poolID: UInt64, erthIn: BigInt, tokenIn: BigInt) async throws -> String {
        guard let pool = await client.pools().first(where: { $0.id == poolID }),
              let re = BigInt(pool.erthReserve), let rt = BigInt(pool.tokenReserve) else {
            throw PrivacyError("could not read pool \(poolID) to bound the deposit; try again")
        }
        let raw = try await PrivacyQueries(rest: client.rest).lpShareSupply(poolID: poolID)
        guard let supply = BigInt(raw) else { throw PrivacyError("could not read pool \(poolID)'s share supply; try again") }
        // Priced off the ERTH reserve the deposit will meet, pending LP
        // rewards settled in; the stored one when the node cannot simulate.
        let settled = await client.settledErthReserve(pool) ?? re
        return SwapMath.minShares(erthIn: erthIn, tokenIn: tokenIn, re: settled, rt: rt, supply: supply, bps: 100)
    }

    private func reviewWithdraw() {
        if shieldedPool { return reviewWithdrawShielded() }
        requestWithdraw(pc: Data())
    }

    /// Share notes: a private withdrawal, both legs paid as notes when it
    /// matures; no account appears anywhere.
    private func reviewWithdrawShielded() {
        guard let shares = UInt64(sharesUnits.description) else { return }
        let poolID = pool.id
        let tokenDenom = pool.tokenDenom
        let tx = self.tx
        let rest = model.client.rest
        let erthReserve = pool.erthReserve
        let tokenReserve = pool.tokenReserve
        let details = TxController.Details.private(
            action: "Withdraw liquidity",
            rows: [
                ("Shares", Figures.balance(sharesUnits)),
                ("Pool", "ERTH / \(token.symbol)"),
                ("Wait", waitDescription),
                ("Paid to", "your private balance"),
                ("Fee (estimate)", "\(Token.erth.format(Fees.forGas(PrivacyWallet.privateGasEstimate))) ERTH, shielded"),
            ]
        )
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(260))
            tx.requestPrivate(details) { w in
                // Both legs are notes: refused here, before proving, when too large.
                let supply = BigInt(try await PrivacyQueries(rest: rest).lpShareSupply(poolID: poolID)) ?? 0
                try PrivacyWallet.checkWithdrawalNoteLegs(shares: BigInt(shares), totalShares: supply, reserveErth: BigInt(erthReserve) ?? 0,
                                                          reserveToken: BigInt(tokenReserve) ?? 0, tokenDenom: tokenDenom, erthNote: true, tokenNote: true)
                return try await w.removeLiquidityShielded(poolID: poolID, token: tokenDenom, shares: shares)
            }
        }
    }

    private func requestWithdraw(pc: Data) {
        let shares = sharesUnits
        let poolID = pool.id
        let symbol = token.symbol
        let tx = self.tx
        let client = model.client
        let details = TxController.Details(
            action: "Withdraw liquidity",
            rows: [
                ("Shares", Figures.balance(shares)),
                ("Pool", "ERTH / \(symbol)"),
                ("Wait", waitDescription),
                ("Fee", "\(Token.erth.format(TransactionSigner.defaultFeeUerth)) ERTH"),
            ]
        )
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(260))
            tx.request(details) { key in
                [client.msgRemoveLiquidity(
                    creator: key.address,
                    poolID: poolID,
                    sharesDenom: Dex.shareDenom(poolID: poolID),
                    sharesAmount: String(shares),
                    pc: pc
                )]
            }
        }
    }
}
