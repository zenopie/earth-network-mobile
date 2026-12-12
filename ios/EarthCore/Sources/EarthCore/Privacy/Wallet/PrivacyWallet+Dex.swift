import BigInt
import Foundation

extension PrivacyWallet {
    // MARK: - dex

    /// Swaps `amountIn` `denomIn` from notes for at least `minOut` `denomOut`
    /// (any pools, through the ERTH hub), the output minted to us or to `to`
    /// with a value-blind (v2) ciphertext opened against the amount the chain
    /// publishes. The fee comes from the bundle's ERTH balance (the one fee
    /// rule: a swap of ANML into ERTH needs an ERTH note for it too).
    public func noteSwap(denomIn: String, amountIn: UInt64, denomOut: String, minOut: UInt64, to: ShieldedAddress? = nil,
                         counterparty: String = "") async throws -> TxResult {
        try require(denomIn != denomOut && amountIn > 0 && minOut > 0, "a swap needs two denoms and positive amounts")
        try Self.requireTransferable(denomIn)
        let mx = await maxActions()
        return try await locked {
            let out = try payout(denomOut, to: to)
            let mine = to.map { $0.ownerPK == keys.ownerPK } ?? true
            return try await run(Act(kind: mine ? .swap : .send, counterparty: counterparty, receives: mine ? [out] : [])) { fee in
                let b = try self.bundle(release: try Self.plus([denomIn: amountIn], Self.fee, fee), maxActions: mx)
                return Assembled(bundles: [b]) { bs, _, _ in
                    MsgNoteSwap(bundle: bs[0], denomIn: denomIn, amountIn: amountIn, denomOut: denomOut, minAmountOut: minOut,
                                pc: out.pc.bytes, ciphertext: out.ciphertext)
                }
            }
        }
    }

    /// Deposits `tokenAmount` `token` and `erthAmount` uerth from notes into
    /// `poolID`, in one bundle (its token balance the token leg, its uerth
    /// balance less the fee the ERTH leg, named as erth_amount). The LP
    /// shares are private: minted as a dexlp/<pool> note to a pc of ours.
    /// Whatever the pool ratio does not take is minted back to one refund pc
    /// (a note per asset, both opened by the one v2 refund ciphertext).
    public func addLiquidityShielded(poolID: UInt64, token: String, tokenAmount: UInt64, erthAmount: UInt64,
                                     minShares: String) async throws -> TxResult {
        try require(tokenAmount > 0 && erthAmount > 0 && token != Self.fee, "both legs must be positive")
        let mx = await maxActions()
        return try await locked {
            let refund = try mint(token)
            let shares = try mint(Self.lpDenom(poolID))
            return try await run(Act(kind: .addLiquidity, counterparty: "pool \(poolID)", receives: [refund, shares])) { fee in
                let b = try self.bundle(release: try Self.plus([token: tokenAmount, Self.fee: erthAmount], Self.fee, fee), maxActions: mx)
                return Assembled(bundles: [b]) { bs, _, _ in
                    MsgAddLiquidityShielded(bundle: bs[0], poolID: poolID, minShares: minShares, refundPC: refund.pc.bytes,
                                            refundCiphertext: refund.ciphertext, sharePC: shares.pc.bytes,
                                            shareCiphertext: shares.ciphertext, erthAmount: erthAmount)
                }
            }
        }
    }

    /// Withdraws `shares` dexlp/`poolID` from share notes: escrowed for the
    /// dex's LP unbonding period with no account named, then both legs (ERTH
    /// and `token`) minted to pcs of ours as notes (v2 ciphertexts).
    public func removeLiquidityShielded(poolID: UInt64, token: String, shares: UInt64) async throws -> TxResult {
        try require(shares > 0, "the shares must be positive")
        let mx = await maxActions()
        return try await locked {
            let erth = try mint(Self.fee)
            let tok = try mint(token)
            // Both legs are minted once the LP unbonding ends: received rows of their own.
            store.mutate { s in for n in [erth, tok] { if let rho = n.note?.rho { s.activity.expect(rho, .lpPayout) } } }
            return try await run(Act(kind: .removeLiquidity, counterparty: "pool \(poolID)")) { fee in
                let b = try self.bundle(release: [Self.lpDenom(poolID): shares, Self.fee: fee], maxActions: mx)
                return Assembled(bundles: [b]) { bs, _, _ in
                    MsgRemoveLiquidityShielded(bundle: bs[0], poolID: poolID, erthPC: erth.pc.bytes, erthCiphertext: erth.ciphertext,
                                               tokenPC: tok.pc.bytes, tokenCiphertext: tok.ciphertext)
                }
            }
        }
    }

    /// A withdrawal whose note-paid leg is too large to start (nothing was sent).
    public struct WithdrawalTooLarge: Swift.Error, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// The most a withdrawal's note-paid leg may be worth when it starts: a
    /// quarter of one note this wallet can hold (2^63 - 1), so the pool can
    /// move 4x against the provider before maturity, as x/dex allows for its
    /// own cap. Exactly x/dex's maxWithdrawalNoteLeg:
    /// MaxSplitNotes / 4 = 32 notes of MaxNoteValue (2^63 - 1), paid as
    /// several notes, each one this wallet can hold. As Android.
    public static let maxWithdrawalNoteLeg = BigInt(Int64.max) * 32

    /// Refuses, before anything is proven or signed, a withdrawal of `shares`
    /// of `totalShares` whose note legs (`erthNote`, `tokenNote`) at the
    /// pool's reserves now are above `maxWithdrawalNoteLeg` (x/dex
    /// checkWithdrawalNoteLegs: floor(shares x reserve / total)).
    public static func checkWithdrawalNoteLegs(shares: BigInt, totalShares: BigInt, reserveErth: BigInt, reserveToken: BigInt,
                                               tokenDenom: String, erthNote: Bool, tokenNote: Bool) throws {
        guard totalShares > 0 else { return }
        for (on, reserve, denom) in [(erthNote, reserveErth, fee), (tokenNote, reserveToken, tokenDenom)] where on {
            let v = shares * reserve / totalShares
            if v > maxWithdrawalNoteLeg {
                throw WithdrawalTooLarge(message: "this withdrawal's \(denom) leg (\(v)) is more than one withdrawal can pay as private notes; withdraw in smaller parts")
            }
        }
    }

    /// Private LP shares per pool id (dexlp/<id> notes).
    public func lpShares() -> [UInt64: UInt64] { snapshot.lpShares }

    /// The note a pool-1 MsgRemoveLiquidity names for its ANML leg (signed
    /// by the provider's transparent key): pc and v2 ciphertext to us, since
    /// the payout is priced when the withdrawal matures.
    public func withdrawalNote() async throws -> NoteOut {
        try await locked {
            let n = try payout("uanml", to: nil)
            store.mutate { s in if let rho = n.note?.rho { s.activity.expect(rho, .lpPayout) } }
            persistNoThrow()
            return n
        }
    }

    /// Where a chain-priced payment goes (a swap's or a MsgBuyAnml's output,
    /// a withdrawal's token leg): a pc of fresh secrets, ours or `to`'s, with
    /// a value-blind (v2) ciphertext the owner opens once the chain publishes
    /// the amount.
    func payout(_ denom: String, to: ShieldedAddress?) throws -> NoteOut {
        if let to, to.ownerPK != keys.ownerPK { return try NoteOut.blindTo(to, denom: denom) }
        return try mint(denom)
    }

    /// The note a MsgShield mints to `to` (paying a handle from the public
    /// balance): a pc of its owner_pk and a blind ciphertext to its ek_pub;
    /// the shield's amount is public, its recipient is not.
    public func shieldOutput(denom: String, to: ShieldedAddress) throws -> NoteOut { try payout(denom, to: to) }

}
