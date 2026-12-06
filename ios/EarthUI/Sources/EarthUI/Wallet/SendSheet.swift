import BigInt
import EarthCore
import SwiftUI

struct SendSheet: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Environment(TxController.self) private var tx
    @Environment(\.dismiss) private var dismiss

    @State private var token = Token.erth
    @State private var recipient = ""
    @State private var amount = ""
    @State private var scanning = false
    /// Where the coins come from. A shielded (erthz1) recipient is always paid
    /// privately from notes; a transparent one from the account, or from notes
    /// as an unshield (the amount is public as it leaves the pool, the sender
    /// is not).
    @State private var source = Source.shielded

    enum Source: Hashable { case account, shielded }

    /// A handle ("@alice" or "alice") is looked up in the whole directory,
    /// downloaded in full and cached, never asked about alone: the node must
    /// not learn who is about to pay whom. Re-read fresh at review.
    @State private var resolution: HandleDirectory.Resolution?
    @State private var resolving = false

    private var toHandle: Bool { Handles.looksLikeHandle(recipient) }
    private var handleTarget: (entry: HandleEntry, address: ShieldedAddress)? {
        if case let .payable(e, a) = resolution { return (e, a) }
        return nil
    }

    private var toShielded: Bool { recipient.hasPrefix(ShieldedAddress.hrp + "1") }
    private var fromNotes: Bool { toShielded || source == .shielded }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    Spacer().frame(height: 12)
                    amountHero
                    Spacer().frame(height: 20)
                    selectorRow
                    Spacer().frame(height: 28)
                    recipientField
                    Spacer().frame(height: 24)
                }
                .padding(.horizontal, theme.space.gutter)
            }
            .safeAreaInset(edge: .bottom) {
                EarthButton(title: "Review") { review() }
                    .disabled(!isValid)
                    .padding(.horizontal, theme.space.gutter)
                    .padding(.top, 12)
                    .padding(.bottom, 16)
                    .background(theme.colors.bgPrimary)
            }
            .sheet(isPresented: $scanning) {
                QRScanSheet { recipient = $0 }.earthThemed()
            }
            .onChange(of: source) { _, _ in
                if !tokens.contains(token), let first = tokens.first { token = first }
            }
            .task(id: recipient) {
                resolution = nil
                guard toHandle, Handles.parse(recipient) != nil else { return }
                try? await Task.sleep(for: .milliseconds(400))
                if Task.isCancelled { return }
                resolving = true
                let r = await model.resolveHandle(recipient)
                if !Task.isCancelled { resolution = r }
                resolving = false
            }
            .navigationTitle("Send")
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
                    Button { scanning = true } label: {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(theme.colors.textPrimary)
                    }
                    .accessibilityLabel("Scan QR code")
                }
            }
            .earthBackground()
            .scrollContentBackground(.hidden)
        }
    }

    private var amountHero: some View {
        VStack(spacing: 10) {
            TextField("0", text: $amount)
                .font(.system(size: 56, weight: .bold).monospacedDigit())
                .tracking(-1.5)
                .foregroundStyle(theme.colors.textPrimary)
                .multilineTextAlignment(.center)
                .lineLimit(1)
                .minimumScaleFactor(0.45)
                .keyboardType(.decimalPad)
                .onChange(of: amount) { previous, new in
                    amount = Amounts.filterAmountInput(new, previous: previous)
                }

            HStack(spacing: 8) {
                FigureText("\(Figures.when(model.has(fromNotes ? .privacy : .balances), token.format(available(token)))) \(token.symbol) available")
                    .font(.system(size: 14, weight: .medium).monospacedDigit())
                    .foregroundStyle(theme.colors.textTertiary)
                Button {
                    amount = maxSendable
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
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private var selectorRow: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                ForEach(tokens) { t in
                    let active = t == token
                    Button { token = t } label: {
                        HStack(spacing: 6) {
                            CoinMark(token: t, size: 18)
                            Text(t.symbol)
                                .font(.system(size: 14, weight: .semibold))
                        }
                        .foregroundStyle(active ? theme.colors.bgPrimary : theme.colors.textPrimary)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(active ? theme.colors.textPrimary : theme.colors.bgSecondary, in: .capsule)
                    }
                    .buttonStyle(EarthPressStyle())
                }

                if !toShielded {
                    Spacer().frame(width: 4)
                    sourceTogglePill
                }
            }

            if toShielded {
                HStack(spacing: 5) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 11))
                    Text("Private transfer — nothing public")
                        .font(.system(size: 13, weight: .medium))
                }
                .foregroundStyle(theme.colors.accentInk)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var sourceTogglePill: some View {
        Button {
            source = source == .shielded ? .account : .shielded
        } label: {
            HStack(spacing: 5) {
                Image(systemName: source == .shielded ? "lock.fill" : "globe")
                    .font(.system(size: 12, weight: .semibold))
                Text(source == .shielded ? "Private" : "Public")
                    .font(.system(size: 14, weight: .semibold))
            }
            .foregroundStyle(source == .shielded ? theme.colors.accentInk : theme.colors.textSecondary)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(source == .shielded ? theme.colors.accentTint : theme.colors.bgSecondary, in: .capsule)
        }
        .buttonStyle(EarthPressStyle())
        .accessibilityLabel("Switch between private and public balance")
    }

    /// The tokens this source holds: shielded ERTH and ANML from notes, every
    /// held token from the account (ANML exists only shielded).
    private var tokens: [Token] {
        let list = fromNotes ? [.erth, .anml] : model.holdings.map(\.token).filter { $0 != .anml }
        return list.isEmpty ? [.erth] : list
    }

    private func available(_ t: Token) -> BigInt {
        fromNotes ? BigInt(model.shielded[t.denom] ?? 0) : model.balance(t)
    }

    private var recipientField: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                Text("To")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.colors.textTertiary)
                TextField("@handle, erthz1… or earth1…", text: $recipient, axis: .vertical)
                    .font(.system(size: 16))
                    .foregroundStyle(theme.colors.textPrimary)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !recipient.isEmpty {
                    Button { recipient = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 17))
                            .foregroundStyle(theme.colors.textDisabled)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 15)
            .background(theme.colors.bgSecondary, in: .rect(cornerRadius: 16))

            if toHandle {
                if let h = handleTarget {
                    Text("@\(h.entry.handle) → \(Handles.truncate(h.entry.address)) · " + (fromNotes ? "sent privately" : "shielded from your public balance"))
                        .font(EarthType.bodySmall)
                        .foregroundStyle(theme.colors.accentInk)
                        .padding(.horizontal, 4)
                } else if resolving {
                    Text("Looking up handle…")
                        .font(EarthType.bodySmall)
                        .foregroundStyle(theme.colors.textTertiary)
                        .padding(.horizontal, 4)
                } else if let why = handleError {
                    Text(why)
                        .font(EarthType.bodySmall)
                        .foregroundStyle(theme.colors.textError)
                        .padding(.horizontal, 4)
                }
            } else if !recipient.isEmpty, !recipientValid {
                Text(toShielded ? "Not a valid shielded address." : "Not a valid earth address.")
                    .font(EarthType.bodySmall)
                    .foregroundStyle(theme.colors.textError)
                    .padding(.horizontal, 4)
            }
        }
    }

    /// The whole balance, less the fee when sending the fee's own denom —
    /// otherwise "Max" builds a transaction the account cannot pay for.
    private var maxSendable: String {
        let balance = available(token)
        guard token == .erth else { return token.format(balance) }
        let fee = BigInt(fromNotes ? Fees.forGas(PrivacyWallet.privateGasEstimate) : TransactionSigner.defaultFeeUerth) ?? 0
        return token.format(max(0, balance - fee))
    }

    private var parsedAmount: BigInt? {
        guard let value = token.parse(amount), value > 0 else { return nil }
        return value <= available(token) ? value : nil
    }

    private var handleError: String? {
        if Handles.parse(recipient) == nil { return "A handle is 3-32 of a-z, 0-9 and -." }
        if case let .notPayable(why) = resolution { return why }
        if let h = handleTarget, h.address.encode() == model.shieldedAddress { return "@\(h.entry.handle) names this wallet's own address." }
        return nil
    }

    private var recipientValid: Bool {
        if toHandle { return handleTarget != nil && handleError == nil && !resolving }
        if toShielded {
            guard let a = try? ShieldedAddress.decode(recipient) else { return false }
            return a.encode() != model.shieldedAddress
        }
        return EarthKey.isValidAddress(recipient)
    }

    private var isValid: Bool {
        recipientValid && parsedAmount != nil && (!fromNotes || model.shieldedErth > 0)
    }

    private func review() {
        guard let value = parsedAmount else { return }
        let to = recipient
        let denom = token.denom
        if toHandle {
            payHandle(value)
            return
        }
        if fromNotes {
            let amount = UInt64(value)
            let shieldedTo = toShielded ? try? ShieldedAddress.decode(to) : nil
            let signedDelta = -Int64(clamping: amount)
            let opt = OptimisticEffect(
                shieldedDeltas: [denom: signedDelta],
                activityTitle: shieldedTo != nil ? "Sent" : "Unshielded",
                activityGlyph: .send,
                activityCoins: [ActivityCoin(denom, signedDelta)],
                activityCounterparty: Handles.truncate(to),
                isPrivate: true
            )
            tx.requestPrivate(.private(
                action: shieldedTo != nil ? "Send \(token.symbol) privately" : "Unshield \(token.symbol)",
                rows: [
                    ("Amount", "\(token.format(value)) \(token.symbol)"),
                    ("To", to),
                    ("Fee (estimate)", "\(Token.erth.format(Fees.forGas(PrivacyWallet.privateGasEstimate))) ERTH, shielded"),
                ],
                optimistic: opt
            )) { w in
                if let shieldedTo { return try await w.send(to: shieldedTo, denom: denom, amount: amount, counterparty: Handles.truncate(to)) }
                return try await w.unshield(receiver: to, denom: denom, amount: amount)
            }
            dismiss()
            return
        }
        let pubOpt = OptimisticEffect(
            publicDeltas: [denom: -value],
            activityTitle: "Sent",
            activityGlyph: .send,
            activityCoins: [ActivityCoin(denom, -Int64(clamping: value))],
            activityCounterparty: Handles.truncate(to),
            isPrivate: false
        )
        tx.request(.init(
            action: "Send",
            rows: [
                ("Amount", "\(token.format(value)) \(token.symbol)"),
                ("To", to),
                ("Fee", "\(Token.erth.format(TransactionSigner.defaultFeeUerth)) ERTH"),
            ],
            optimistic: pubOpt
        )) { key in
            [model.client.msgSend(from: key.address, to: to, denom: denom, amount: String(value))]
        }
        dismiss()
    }

    /// Pays a handle: the directory read again (fresh) so a handle that
    /// lapsed or changed hands since the preview is never paid, then the
    /// confirm shows the handle and the address it names now. From notes, a
    /// private send; from the account, MsgShield minting the note straight to
    /// the handle's address (the amount is public, who it pays is not).
    private func payHandle(_ value: BigInt) {
        let input = recipient, denom = token.denom, symbol = token.symbol, fromNotes = fromNotes
        let display = "\(token.format(value)) \(token.symbol)"
        Task {
            let r = await model.resolveHandle(input)
            guard case let .payable(entry, address) = r else { resolution = r; return }
            // The whole address the note goes to, under the handle that named it.
            let label = entry.address, labelTitle = "To @\(entry.handle)"
            if fromNotes {
                let amount = UInt64(value)
                tx.requestPrivate(.private(action: "Pay @\(entry.handle) privately", rows: [
                    ("Amount", display), (labelTitle, label),
                    ("Fee (estimate)", "\(Token.erth.format(Fees.forGas(PrivacyWallet.privateGasEstimate))) ERTH, shielded"),
                ])) { w in
                    try await w.send(to: address, denom: denom, amount: amount, counterparty: "@\(entry.handle)")
                }
            } else {
                // A note that cannot be built is said, not dropped.
                guard let w = model.privacy else { resolution = .notPayable("This wallet's private side is not open; unlock and try again."); return }
                let out: NoteOut
                do { out = try w.shieldOutput(denom: denom, to: address) } catch {
                    resolution = .notPayable("Couldn't make the note to @\(entry.handle): \(model.describe(error))"); return
                }
                tx.request(.init(action: "Pay @\(entry.handle) from your public balance", rows: [
                    ("Amount", display), (labelTitle, label), ("Fee", "\(Token.erth.format(TransactionSigner.defaultFeeUerth)) ERTH"),
                ])) { key in
                    [MsgShield(sender: key.address, amount: Coin(denom: denom, amount: String(value)),
                               pc: out.pc.bytes, ciphertext: out.ciphertext).asAny(typeURL: MsgShield.typeURL)]
                }
            }
            _ = symbol
            dismiss()
        }
    }
}
