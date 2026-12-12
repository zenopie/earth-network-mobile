import BigInt
import CryptoKit
import Foundation

// MARK: - fee-bundle msgs (x/personhood, x/assembly)

/// A msg paying its fee with one fee bundle (its whole uerth balance is the fee).
public protocol FeeBundleMsg: PrivateMsg {
    var feeBundle: ShieldedBundle { get }
}

public extension FeeBundleMsg {
    var bundles: [ShieldedBundle] { [feeBundle] }
}

public struct MsgRegisterPrivate: DecodablePrivateMsg, FeeBundleMsg, Equatable {
    public static let typeURL = "/earth.personhood.v1.MsgRegister"
    /// Absent only in the body /gas/register checks, which carries no fee.
    public var fee: ShieldedBundle?
    public var proof: Data
    public var publicSignals: [String]
    public var signatureAlgorithm: String
    public var dscDer: Data
    public var idc: Data
    public var pcAnml: Data
    public var ciphertextAnml: Data
    public var pcErth: Data
    public var ciphertextErth: Data
    /// The referrer: a live handle (15), empty for none. The chain mints the
    /// referrer's half itself, to the handle's address (ReferralOpening);
    /// affiliate_pc / affiliate_ciphertext (11, 12) are gone.
    public var affiliateHandle: String

    public init(fee: ShieldedBundle?, proof: Data, publicSignals: [String], signatureAlgorithm: String, dscDer: Data,
                idc: Data, pcAnml: Data, ciphertextAnml: Data, pcErth: Data, ciphertextErth: Data,
                affiliateHandle: String = "") {
        self.fee = fee; self.proof = proof; self.publicSignals = publicSignals; self.signatureAlgorithm = signatureAlgorithm
        self.dscDer = dscDer; self.idc = idc; self.pcAnml = pcAnml; self.ciphertextAnml = ciphertextAnml
        self.pcErth = pcErth; self.ciphertextErth = ciphertextErth
        self.affiliateHandle = affiliateHandle
    }

    public var feeBundle: ShieldedBundle { fee ?? ShieldedBundle() }

    public func encoded() -> Data {
        var w = ProtoWriter()
        if let fee { w.message(1, fee) }
        w.bytes(2, proof)
        w.repeatedString(3, publicSignals)
        w.string(4, signatureAlgorithm)
        w.bytes(5, dscDer)
        w.bytes(6, idc)
        w.bytes(7, pcAnml)
        w.bytes(8, ciphertextAnml)
        w.bytes(9, pcErth)
        w.bytes(10, ciphertextErth)
        w.string(15, affiliateHandle)
        return w.data
    }

    public static func decodeMsg(_ d: Data) throws -> Self {
        let f = try ProtoFields(d)
        return Self(fee: f.has(1) ? try f.message(1, ShieldedBundle.decode) : nil, proof: f.bytes(2), publicSignals: f.repeatedString(3),
                    signatureAlgorithm: f.string(4), dscDer: f.bytes(5), idc: f.bytes(6), pcAnml: f.bytes(7), ciphertextAnml: f.bytes(8),
                    pcErth: f.bytes(9), ciphertextErth: f.bytes(10),
                    affiliateHandle: f.string(15))
    }

    /// The binding's affiliate field: 0, or H(TAG_AFFILIATE, Bytes(handle)).
    public func affiliateField() throws -> Fr {
        try PrivateMsgs.affiliateField(handle: affiliateHandle)
    }

    /// The passport proof's `address` input this msg must carry on [chainID].
    public func binding(chainID: String) throws -> Fr {
        PrivacyHash.registrationBinding(chainID: chainID, idc: try PrivateMsgs.f(idc), pcAnml: try PrivateMsgs.f(pcAnml), ctAnml: ciphertextAnml,
                                        pcErth: try PrivateMsgs.f(pcErth), ctErth: ciphertextErth,
                                        affiliate: try affiliateField())
    }

    public func sighashFields() throws -> [Fr] {
        [
            try PrivateMsgs.f(idc), try PrivateMsgs.f(pcAnml), PrivateMsgs.bytes(ciphertextAnml), try PrivateMsgs.f(pcErth),
            PrivateMsgs.bytes(ciphertextErth), try affiliateField(), PrivateMsgs.bytes(signatureAlgorithm),
        ] + (try publicSignals.map(PrivateMsgs.decimalField))
    }
}

public struct MsgClaimAnmlPrivate: DecodablePrivateMsg, FeeBundleMsg, Equatable {
    public static let typeURL = "/earth.personhood.v1.MsgClaimAnml"
    public var fee: ShieldedBundle
    public var membership: Membership
    public var day: UInt64
    public var pc: Data
    public var ciphertext: Data

    public init(fee: ShieldedBundle, membership: Membership, day: UInt64, pc: Data, ciphertext: Data) {
        self.fee = fee; self.membership = membership; self.day = day; self.pc = pc; self.ciphertext = ciphertext
    }

    public var feeBundle: ShieldedBundle { fee }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.message(1, fee)
        w.message(2, membership)
        w.uint64(3, day)
        w.bytes(4, pc)
        w.bytes(5, ciphertext)
        return w.data
    }

    public static func decodeMsg(_ d: Data) throws -> Self {
        let f = try ProtoFields(d)
        return Self(fee: try f.message(1, ShieldedBundle.decode), membership: try f.message(2, Membership.decode),
                    day: f.uint64(3), pc: f.bytes(4), ciphertext: f.bytes(5))
    }

    public func sighashFields() throws -> [Fr] { [PrivateMsgs.u(day), try PrivateMsgs.f(pc), PrivateMsgs.bytes(ciphertext)] }
}

/// One ANML per day for the consecutive days first_day..day (day = today, at
/// most 7 days) in one note, with one claim proof. sighash fields:
/// first_day, day, pc, Bytes(ciphertext) (the claim proof binds the
/// sighash; its nullifiers are its own public inputs).
public struct MsgClaimAnmlDays: DecodablePrivateMsg, FeeBundleMsg, Equatable {
    public static let typeURL = "/earth.personhood.v1.MsgClaimAnmlDays"
    public var fee: ShieldedBundle
    public var claim: ClaimProof
    public var firstDay: UInt64
    public var day: UInt64
    public var pc: Data
    public var ciphertext: Data

    public init(fee: ShieldedBundle, claim: ClaimProof, firstDay: UInt64, day: UInt64, pc: Data, ciphertext: Data) {
        self.fee = fee; self.claim = claim; self.firstDay = firstDay; self.day = day; self.pc = pc; self.ciphertext = ciphertext
    }

    public var feeBundle: ShieldedBundle { fee }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.message(1, fee)
        w.message(2, claim)
        w.uint64(3, firstDay)
        w.uint64(4, day)
        w.bytes(5, pc)
        w.bytes(6, ciphertext)
        return w.data
    }

    public static func decodeMsg(_ d: Data) throws -> Self {
        let f = try ProtoFields(d)
        return Self(fee: try f.message(1, ShieldedBundle.decode), claim: try f.message(2, ClaimProof.decode),
                    firstDay: f.uint64(3), day: f.uint64(4), pc: f.bytes(5), ciphertext: f.bytes(6))
    }

    public func sighashFields() throws -> [Fr] {
        [
            PrivateMsgs.u(firstDay), PrivateMsgs.u(day), try PrivateMsgs.f(pc), PrivateMsgs.bytes(ciphertext),
            try PrivateMsgs.f(claim.root), PrivateMsgs.u(UInt64(claim.nullifiers.count)),
        ] + (try claim.nullifiers.map(PrivateMsgs.f))
    }
}

public struct MsgSetCaretaker: DecodablePrivateMsg, FeeBundleMsg, Equatable {
    public static let typeURL = "/earth.personhood.v1.MsgSetCaretaker"
    public var fee: ShieldedBundle
    public var membership: Membership
    public var percentages: [Msg.AllocationWeight]
    /// The membership proof's max_predecessor (field 5; max_activation 4 is reserved).
    public var maxPredecessor: UInt64

    public init(fee: ShieldedBundle, membership: Membership, percentages: [Msg.AllocationWeight], maxPredecessor: UInt64) {
        self.fee = fee; self.membership = membership; self.percentages = percentages; self.maxPredecessor = maxPredecessor
    }

    public var feeBundle: ShieldedBundle { fee }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.message(1, fee)
        w.message(2, membership)
        w.repeatedMessage(3, percentages)
        w.uint64(5, maxPredecessor)
        return w.data
    }

    public static func decodeMsg(_ d: Data) throws -> Self {
        let f = try ProtoFields(d)
        return Self(fee: try f.message(1, ShieldedBundle.decode), membership: try f.message(2, Membership.decode),
                    percentages: try f.repeatedMessage(3, Msg.AllocationWeight.decode), maxPredecessor: f.uint64(5))
    }

    public func sighashFields() throws -> [Fr] {
        percentages.flatMap { [PrivateMsgs.u($0.optionID), PrivateMsgs.u($0.percent)] } +
            [try PrivateMsgs.f(membership.root), try PrivateMsgs.f(membership.nullifier), PrivateMsgs.u(maxPredecessor)]
    }
}

/// Hands the live caretaker split of move.old_nullifier, percentages and
/// expiry unchanged, to move.new_nullifier, its successor under the same
/// passport, in the caretaker scope. sighash fields: none beyond the fee
/// bundle's (the move proof binds the sighash).
public struct MsgMoveCaretaker: DecodablePrivateMsg, FeeBundleMsg, Equatable {
    public static let typeURL = "/earth.personhood.v1.MsgMoveCaretaker"
    public var fee: ShieldedBundle
    public var move: MoveProof

    public init(fee: ShieldedBundle, move: MoveProof) {
        self.fee = fee; self.move = move
    }

    public var feeBundle: ShieldedBundle { fee }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.message(1, fee)
        w.message(2, move)
        return w.data
    }

    public static func decodeMsg(_ d: Data) throws -> Self {
        let f = try ProtoFields(d)
        return Self(fee: try f.message(1, ShieldedBundle.decode), move: try f.message(2, MoveProof.decode))
    }

    public func sighashFields() throws -> [Fr] {
        [try PrivateMsgs.f(move.root), try PrivateMsgs.f(move.oldNullifier), try PrivateMsgs.f(move.newNullifier)]
    }
}

/// Claims, renews, changes or (both empty) releases the prover's handle.
/// sighash fields: Bytes(handle), owner_pk, Bytes(ek_pub) of the address
/// (Bytes of nothing, 0 and Bytes of nothing for a release).
public struct MsgBindHandle: DecodablePrivateMsg, FeeBundleMsg, Equatable {
    public static let typeURL = "/earth.personhood.v1.MsgBindHandle"
    public var fee: ShieldedBundle
    public var membership: Membership
    public var handle: String
    /// The shielded address, canonical lowercase "erthz1...".
    public var address: String
    /// The membership proof's max_predecessor (field 6; max_activation 5 is reserved).
    public var maxPredecessor: UInt64

    public init(fee: ShieldedBundle, membership: Membership, handle: String, address: String, maxPredecessor: UInt64) {
        self.fee = fee; self.membership = membership; self.handle = handle; self.address = address; self.maxPredecessor = maxPredecessor
    }

    public var feeBundle: ShieldedBundle { fee }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.message(1, fee)
        w.message(2, membership)
        w.string(3, handle)
        w.string(4, address)
        w.uint64(6, maxPredecessor)
        return w.data
    }

    public static func decodeMsg(_ d: Data) throws -> Self {
        let f = try ProtoFields(d)
        return Self(fee: try f.message(1, ShieldedBundle.decode), membership: try f.message(2, Membership.decode),
                    handle: f.string(3), address: f.string(4), maxPredecessor: f.uint64(6))
    }

    public func sighashFields() throws -> [Fr] {
        guard handle.isEmpty == address.isEmpty else { throw PrivateMsgs.Error.shape("a bind names a handle and an address; a release neither") }
        let tail = [try PrivateMsgs.f(membership.root), try PrivateMsgs.f(membership.nullifier), PrivateMsgs.u(maxPredecessor)]
        if address.isEmpty { return [PrivateMsgs.bytes(Data()), .zero, PrivateMsgs.bytes(Data())] + tail }
        guard Handles.valid(handle) else { throw PrivateMsgs.Error.shape("\(handle) is not a handle") }
        let a = try ShieldedAddress.decode(address)
        guard a.encode() == address else { throw PrivateMsgs.Error.shape("the address is not in its canonical form") }
        return [PrivateMsgs.bytes(handle), a.ownerPK, PrivateMsgs.bytes(a.ekPub)] + tail
    }
}

/// Hands a live handle, lease unchanged, from move.old_nullifier to
/// move.new_nullifier, its successor under the same passport, in the handle
/// scope. sighash fields: Bytes(handle).
public struct MsgMoveHandle: DecodablePrivateMsg, FeeBundleMsg, Equatable {
    public static let typeURL = "/earth.personhood.v1.MsgMoveHandle"
    public var fee: ShieldedBundle
    public var move: MoveProof
    public var handle: String

    public init(fee: ShieldedBundle, move: MoveProof, handle: String) {
        self.fee = fee; self.move = move; self.handle = handle
    }

    public var feeBundle: ShieldedBundle { fee }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.message(1, fee)
        w.message(2, move)
        w.string(3, handle)
        return w.data
    }

    public static func decodeMsg(_ d: Data) throws -> Self {
        let f = try ProtoFields(d)
        return Self(fee: try f.message(1, ShieldedBundle.decode), move: try f.message(2, MoveProof.decode), handle: f.string(3))
    }

    public func sighashFields() throws -> [Fr] {
        [PrivateMsgs.bytes(handle), try PrivateMsgs.f(move.root), try PrivateMsgs.f(move.oldNullifier), try PrivateMsgs.f(move.newNullifier)]
    }
}

public struct MsgVoteProposalPrivate: DecodablePrivateMsg, FeeBundleMsg, Equatable {
    public static let typeURL = "/earth.assembly.v1.MsgVoteProposal"
    public var fee: ShieldedBundle
    public var membership: Membership
    public var proposalID: UInt64
    public var option: AssemblyVoteOption

    public init(fee: ShieldedBundle, membership: Membership, proposalID: UInt64, option: AssemblyVoteOption) {
        self.fee = fee; self.membership = membership; self.proposalID = proposalID; self.option = option
    }

    public var feeBundle: ShieldedBundle { fee }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.message(1, fee)
        w.message(2, membership)
        w.uint64(3, proposalID)
        w.enumValue(4, option.rawValue)
        return w.data
    }

    public static func decodeMsg(_ d: Data) throws -> Self {
        let f = try ProtoFields(d)
        return Self(fee: try f.message(1, ShieldedBundle.decode), membership: try f.message(2, Membership.decode),
                    proposalID: f.uint64(3), option: AssemblyVoteOption(rawValue: Int(f.uint64(4))) ?? .yes)
    }

    public func sighashFields() throws -> [Fr] {
        [PrivateMsgs.u(proposalID), PrivateMsgs.u(UInt64(option.rawValue)), try PrivateMsgs.f(membership.root), try PrivateMsgs.f(membership.nullifier)]
    }
}

public struct MsgProposeRemoval: DecodablePrivateMsg, FeeBundleMsg, Equatable {
    public static let typeURL = "/earth.assembly.v1.MsgProposeRemoval"
    public var fee: ShieldedBundle
    public var membership: Membership
    public var optionID: UInt64

    public init(fee: ShieldedBundle, membership: Membership, optionID: UInt64) {
        self.fee = fee; self.membership = membership; self.optionID = optionID
    }

    public var feeBundle: ShieldedBundle { fee }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.message(1, fee)
        w.message(2, membership)
        w.uint64(3, optionID)
        return w.data
    }

    public static func decodeMsg(_ d: Data) throws -> Self {
        let f = try ProtoFields(d)
        return Self(fee: try f.message(1, ShieldedBundle.decode), membership: try f.message(2, Membership.decode), optionID: f.uint64(3))
    }

    public func sighashFields() throws -> [Fr] {
        [PrivateMsgs.u(optionID), try PrivateMsgs.f(membership.root), try PrivateMsgs.f(membership.nullifier)]
    }
}

public struct MsgVoteRemoval: DecodablePrivateMsg, FeeBundleMsg, Equatable {
    public static let typeURL = "/earth.assembly.v1.MsgVoteRemoval"
    public var fee: ShieldedBundle
    public var membership: Membership
    public var optionID: UInt64
    public var option: AssemblyVoteOption

    public init(fee: ShieldedBundle, membership: Membership, optionID: UInt64, option: AssemblyVoteOption) {
        self.fee = fee; self.membership = membership; self.optionID = optionID; self.option = option
    }

    public var feeBundle: ShieldedBundle { fee }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.message(1, fee)
        w.message(2, membership)
        w.uint64(3, optionID)
        w.enumValue(4, option.rawValue)
        return w.data
    }

    public static func decodeMsg(_ d: Data) throws -> Self {
        let f = try ProtoFields(d)
        return Self(fee: try f.message(1, ShieldedBundle.decode), membership: try f.message(2, Membership.decode),
                    optionID: f.uint64(3), option: AssemblyVoteOption(rawValue: Int(f.uint64(4))) ?? .yes)
    }

    public func sighashFields() throws -> [Fr] {
        [PrivateMsgs.u(optionID), PrivateMsgs.u(UInt64(option.rawValue)), try PrivateMsgs.f(membership.root), try PrivateMsgs.f(membership.nullifier)]
    }
}

/// The membership a personhood or assembly msg carries.
public protocol MembershipMsg: PrivateMsg {
    var membership: Membership { get }
}

extension MsgClaimAnmlPrivate: MembershipMsg {}
extension MsgSetCaretaker: MembershipMsg {}
extension MsgBindHandle: MembershipMsg {}
extension MsgVoteProposalPrivate: MembershipMsg {}
extension MsgProposeRemoval: MembershipMsg {}
extension MsgVoteRemoval: MembershipMsg {}

/// A move msg: its move proof, set by the engine once proven.
public protocol MoveMsg: PrivateMsg {
    var move: MoveProof { get set }
}

extension MsgMoveCaretaker: MoveMsg {}
extension MsgMoveHandle: MoveMsg {}

