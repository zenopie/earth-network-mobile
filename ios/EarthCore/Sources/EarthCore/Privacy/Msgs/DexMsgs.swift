import BigInt
import CryptoKit
import Foundation

// MARK: - x/dex

/// The bundle releases amount_in of denom_in into the dex plus the uerth fee
/// (the bundle's uerth balance, less amount_in when denom_in is uerth),
/// swapped for denom_out and minted to pc with a 177-byte blind ciphertext.
/// sighash fields: Bytes(denom_in), amount_in, Bytes(denom_out),
/// min_amount_out, pc, Bytes(ciphertext).
public struct MsgNoteSwap: DecodablePrivateMsg, Equatable {
    public static let typeURL = "/earth.dex.v1.MsgNoteSwap"
    public var bundle: ShieldedBundle
    public var denomIn: String
    public var amountIn: UInt64
    public var denomOut: String
    public var minAmountOut: UInt64
    public var pc: Data
    public var ciphertext: Data

    public init(bundle: ShieldedBundle, denomIn: String, amountIn: UInt64, denomOut: String, minAmountOut: UInt64, pc: Data, ciphertext: Data = Data()) {
        self.bundle = bundle; self.denomIn = denomIn; self.amountIn = amountIn; self.denomOut = denomOut
        self.minAmountOut = minAmountOut; self.pc = pc; self.ciphertext = ciphertext
    }

    public var bundles: [ShieldedBundle] { [bundle] }
    public var movedUerth: UInt64 { denomIn == "uerth" ? amountIn : 0 }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.message(1, bundle)
        w.string(2, denomOut)
        w.uint64(3, minAmountOut)
        w.bytes(4, pc)
        w.bytes(5, ciphertext)
        w.string(8, denomIn)
        w.uint64(9, amountIn)
        return w.data
    }

    public static func decodeMsg(_ d: Data) throws -> Self {
        let f = try ProtoFields(d)
        return Self(bundle: try f.message(1, ShieldedBundle.decode), denomIn: f.string(8), amountIn: f.uint64(9), denomOut: f.string(2),
                    minAmountOut: f.uint64(3), pc: f.bytes(4), ciphertext: f.bytes(5))
    }

    public func sighashFields() throws -> [Fr] {
        [
            PrivateMsgs.bytes(denomIn), PrivateMsgs.u(amountIn), PrivateMsgs.bytes(denomOut), PrivateMsgs.u(minAmountOut),
            try PrivateMsgs.f(pc), PrivateMsgs.bytes(ciphertext),
        ]
    }
}

/// One bundle: its token balance the token leg, erth_amount the ERTH leg,
/// the rest of its uerth balance the fee; the LP shares (dexlp/<pool_id>)
/// minted as a note to share_pc, what the ratio does not take minted back to
/// refund_pc. sighash fields: pool_id, Bytes(min_shares), share_pc,
/// Bytes(share_ciphertext), refund_pc, Bytes(refund_ciphertext), erth_amount.
public struct MsgAddLiquidityShielded: DecodablePrivateMsg, Equatable {
    public static let typeURL = "/earth.dex.v1.MsgAddLiquidityShielded"
    public var bundle: ShieldedBundle
    public var poolID: UInt64
    public var minShares: String
    public var refundPC: Data
    public var refundCiphertext: Data
    public var sharePC: Data
    public var shareCiphertext: Data
    public var erthAmount: UInt64

    public init(bundle: ShieldedBundle, poolID: UInt64, minShares: String, refundPC: Data, refundCiphertext: Data = Data(),
                sharePC: Data, shareCiphertext: Data = Data(), erthAmount: UInt64) {
        self.bundle = bundle; self.poolID = poolID; self.minShares = minShares; self.refundPC = refundPC
        self.refundCiphertext = refundCiphertext; self.sharePC = sharePC; self.shareCiphertext = shareCiphertext
        self.erthAmount = erthAmount
    }

    public var bundles: [ShieldedBundle] { [bundle] }
    public var movedUerth: UInt64 { erthAmount }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.message(1, bundle)
        w.uint64(3, poolID)
        w.string(5, minShares)
        w.bytes(6, refundPC)
        w.bytes(7, refundCiphertext)
        w.bytes(9, sharePC)
        w.bytes(10, shareCiphertext)
        w.uint64(11, erthAmount)
        return w.data
    }

    public static func decodeMsg(_ d: Data) throws -> Self {
        let f = try ProtoFields(d)
        return Self(bundle: try f.message(1, ShieldedBundle.decode), poolID: f.uint64(3), minShares: f.string(5), refundPC: f.bytes(6),
                    refundCiphertext: f.bytes(7), sharePC: f.bytes(9), shareCiphertext: f.bytes(10), erthAmount: f.uint64(11))
    }

    public func sighashFields() throws -> [Fr] {
        [
            PrivateMsgs.u(poolID), PrivateMsgs.bytes(minShares), try PrivateMsgs.f(sharePC), PrivateMsgs.bytes(shareCiphertext),
            try PrivateMsgs.f(refundPC), PrivateMsgs.bytes(refundCiphertext), PrivateMsgs.u(erthAmount),
        ]
    }
}

/// Begins a private withdrawal: the bundle releases dexlp/<pool_id> shares
/// and the uerth fee (its whole uerth balance); at maturity both legs are
/// minted as notes to erth_pc and token_pc. sighash fields: pool_id, erth_pc,
/// Bytes(erth_ciphertext), token_pc, Bytes(token_ciphertext).
public struct MsgRemoveLiquidityShielded: DecodablePrivateMsg, Equatable {
    public static let typeURL = "/earth.dex.v1.MsgRemoveLiquidityShielded"
    public var bundle: ShieldedBundle
    public var poolID: UInt64
    public var erthPC: Data
    public var erthCiphertext: Data
    public var tokenPC: Data
    public var tokenCiphertext: Data

    public init(bundle: ShieldedBundle, poolID: UInt64, erthPC: Data, erthCiphertext: Data = Data(), tokenPC: Data, tokenCiphertext: Data = Data()) {
        self.bundle = bundle; self.poolID = poolID; self.erthPC = erthPC; self.erthCiphertext = erthCiphertext
        self.tokenPC = tokenPC; self.tokenCiphertext = tokenCiphertext
    }

    public var bundles: [ShieldedBundle] { [bundle] }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.message(1, bundle)
        w.uint64(2, poolID)
        w.bytes(4, erthPC)
        w.bytes(5, erthCiphertext)
        w.bytes(6, tokenPC)
        w.bytes(7, tokenCiphertext)
        return w.data
    }

    public static func decodeMsg(_ d: Data) throws -> Self {
        let f = try ProtoFields(d)
        return Self(bundle: try f.message(1, ShieldedBundle.decode), poolID: f.uint64(2), erthPC: f.bytes(4),
                    erthCiphertext: f.bytes(5), tokenPC: f.bytes(6), tokenCiphertext: f.bytes(7))
    }

    public func sighashFields() throws -> [Fr] {
        [
            PrivateMsgs.u(poolID), try PrivateMsgs.f(erthPC), PrivateMsgs.bytes(erthCiphertext), try PrivateMsgs.f(tokenPC),
            PrivateMsgs.bytes(tokenCiphertext),
        ]
    }
}

/// earth.dex.v1.MsgBuyAnml (signed): transparent ERTH, or a token through
/// ERTH, into an ANML note.
public struct MsgBuyAnml: ProtoMessage, Equatable {
    public static let typeURL = "/earth.dex.v1.MsgBuyAnml"
    public var creator: String
    public var tokenIn: Coin
    public var minAmountOut: String
    public var pc: Data
    public var ciphertext: Data

    public init(creator: String, tokenIn: Coin, minAmountOut: String, pc: Data, ciphertext: Data = Data()) {
        self.creator = creator; self.tokenIn = tokenIn; self.minAmountOut = minAmountOut; self.pc = pc; self.ciphertext = ciphertext
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.string(1, creator)
        w.message(2, tokenIn)
        w.string(3, minAmountOut)
        w.bytes(4, pc)
        w.bytes(5, ciphertext)
        return w.data
    }
}

extension Msg.AllocationWeight: Equatable {
    public static func == (a: Msg.AllocationWeight, b: Msg.AllocationWeight) -> Bool {
        a.optionID == b.optionID && a.percent == b.percent
    }
}
