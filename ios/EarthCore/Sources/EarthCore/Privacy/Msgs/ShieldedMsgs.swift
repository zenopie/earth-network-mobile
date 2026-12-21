import BigInt
import CryptoKit
import Foundation

// MARK: - x/shielded

/// earth.shielded.v1.MsgSend: a private send, a merge, or an unshield (receiver set).
public struct MsgSend: DecodablePrivateMsg, Equatable {
    public static let typeURL = "/earth.shielded.v1.MsgSend"
    public var bundle: ShieldedBundle
    public var receiver: String
    public var fee: UInt64

    public init(bundle: ShieldedBundle, receiver: String = "", fee: UInt64) {
        self.bundle = bundle; self.receiver = receiver; self.fee = fee
    }

    public var bundles: [ShieldedBundle] { [bundle] }
    public var privateFee: UInt64 { fee }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.message(1, bundle)
        w.string(2, receiver)
        w.uint64(3, fee)
        return w.data
    }

    public static func decodeMsg(_ d: Data) throws -> Self {
        let f = try ProtoFields(d)
        return Self(bundle: try f.message(1, ShieldedBundle.decode), receiver: f.string(2), fee: f.uint64(3))
    }

    public func sighashFields() throws -> [Fr] { [try PrivateMsgs.addressField(receiver), PrivateMsgs.u(fee)] }
}

/// earth.shielded.v1.MsgShield: transparent coins into the pool. Signed, not private.
public struct MsgShield: ProtoMessage, Equatable {
    public static let typeURL = "/earth.shielded.v1.MsgShield"
    public var sender: String
    public var amount: Coin
    public var pc: Data
    public var ciphertext: Data

    public init(sender: String, amount: Coin, pc: Data, ciphertext: Data) {
        self.sender = sender; self.amount = amount; self.pc = pc; self.ciphertext = ciphertext
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.string(1, sender)
        w.message(2, amount)
        w.bytes(3, pc)
        w.bytes(4, ciphertext)
        return w.data
    }
}

/// earth.shielded.v1.MsgExecuteContractPrivate: anonymous shielded CosmWasm contract execution.
public struct MsgExecuteContractPrivate: DecodablePrivateMsg, Equatable {
    public static let typeURL = "/earth.shielded.v1.MsgExecuteContractPrivate"
    public var bundle: ShieldedBundle
    public var contract: String
    public var msg: Data
    public var wasmGasLimit: UInt64
    public var fee: UInt64
    public var refundPC: Data
    public var refundCiphertext: Data

    public init(bundle: ShieldedBundle, contract: String, msg: Data, wasmGasLimit: UInt64, fee: UInt64,
                refundPC: Data = Data(), refundCiphertext: Data = Data()) {
        self.bundle = bundle; self.contract = contract; self.msg = msg
        self.wasmGasLimit = wasmGasLimit; self.fee = fee
        self.refundPC = refundPC; self.refundCiphertext = refundCiphertext
    }

    public var bundles: [ShieldedBundle] { [bundle] }
    public var privateFee: UInt64 { fee }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.message(1, bundle)
        w.string(2, contract)
        w.bytes(3, msg)
        w.uint64(4, wasmGasLimit)
        w.uint64(5, fee)
        w.bytes(6, refundPC)
        w.bytes(7, refundCiphertext)
        return w.data
    }

    public static func decodeMsg(_ d: Data) throws -> Self {
        let f = try ProtoFields(d)
        return Self(bundle: try f.message(1, ShieldedBundle.decode), contract: f.string(2), msg: f.bytes(3),
                    wasmGasLimit: f.uint64(4), fee: f.uint64(5), refundPC: f.bytes(6), refundCiphertext: f.bytes(7))
    }

    public func sighashFields() throws -> [Fr] {
        [
            try PrivateMsgs.addressField(contract),
            PrivateMsgs.bytes(msg),
            PrivateMsgs.u(wasmGasLimit),
            PrivateMsgs.u(fee),
            PrivateMsgs.bytes(refundPC),
            PrivateMsgs.bytes(refundCiphertext),
        ]
    }
}

extension Coin: Equatable {
    public static func == (a: Coin, b: Coin) -> Bool { a.denom == b.denom && a.amount == b.amount }
}

