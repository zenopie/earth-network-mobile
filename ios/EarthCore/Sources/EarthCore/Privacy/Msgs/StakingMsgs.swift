import BigInt
import CryptoKit
import Foundation

// MARK: - x/shieldedstaking

/// A staking msg: a bundle (the fee, or the delegated ERTH and the fee) and a
/// stake proof. No msg names a fee: it is the bundle's uerth balance less
/// what the msg moves (a delegation's amount).
public protocol StakingMsg: PrivateMsg {
    var bundle: ShieldedBundle { get }
    var stake: StakeProof { get }
}

public extension StakingMsg {
    var bundles: [ShieldedBundle] { [bundle] }
    var stakeProof: StakeProof? { stake }
}

/// The wallet names `derth` (the derth/<validator> credited to its note,
/// v_in); the chain refuses it unless `amount` buys it at the live rate, and
/// bonds the amount in the same block. `groundworksSplit`: the split the
/// output votes with (empty: it does not vote). `vintage`: the current month
/// (YYYYMM; 0 names the base vintage, as wallets before v1.3.0 did): the
/// credited note's asset is that vintage's denom. sighash fields:
/// StakeFields, Bytes(validator), amount, derth,
/// Bytes(SplitsBytes(groundworks_split)), then vintage when non-zero.
public struct MsgShieldedDelegate: DecodablePrivateMsg, StakingMsg, Equatable {
    public static let typeURL = "/earth.shieldedstaking.v1.MsgDelegate"
    public var bundle: ShieldedBundle
    public var validator: String
    public var stake: StakeProof
    public var amount: UInt64
    public var derth: UInt64
    public var groundworksSplit: [Msg.AllocationWeight]
    public var vintage: UInt32

    public init(bundle: ShieldedBundle, validator: String, amount: UInt64, derth: UInt64, stake: StakeProof,
                groundworksSplit: [Msg.AllocationWeight] = [], vintage: UInt32 = 0) {
        self.bundle = bundle; self.validator = validator; self.amount = amount; self.derth = derth; self.stake = stake
        self.groundworksSplit = groundworksSplit; self.vintage = vintage
    }

    public var movedUerth: UInt64 { amount }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.message(1, bundle)
        w.string(2, validator)
        w.message(4, stake)
        w.uint64(5, amount)
        w.uint64(6, derth)
        w.repeatedMessage(7, groundworksSplit)
        w.uint64(8, UInt64(vintage))
        return w.data
    }

    public static func decodeMsg(_ d: Data) throws -> Self {
        let f = try ProtoFields(d)
        return Self(bundle: try f.message(1, ShieldedBundle.decode), validator: f.string(2), amount: f.uint64(5), derth: f.uint64(6),
                    stake: try f.message(4, StakeProof.decode), groundworksSplit: try f.repeatedMessage(7, Msg.AllocationWeight.decode),
                    vintage: UInt32(truncatingIfNeeded: f.uint64(8)))
    }

    public func sighashFields() throws -> [Fr] {
        PrivateMsgs.withVintage(try PrivateMsgs.stakeFields(stake) + [PrivateMsgs.bytes(validator), PrivateMsgs.u(amount), PrivateMsgs.u(derth),
                                                                    PrivateMsgs.bytes(PrivateMsgs.splitsBytes(groundworksSplit))], vintage)
    }
}

/// Merges notes, or votes / changes / renews a note's Groundworks vote by
/// respending it onto itself with `groundworksSplit`, within one vintage
/// (`vintage`, a live month). sighash fields: StakeFields, Bytes(validator),
/// Bytes(SplitsBytes(groundworks_split)), then vintage when non-zero.
public struct MsgRestake: DecodablePrivateMsg, StakingMsg, Equatable {
    public static let typeURL = "/earth.shieldedstaking.v1.MsgRestake"
    public var bundle: ShieldedBundle
    public var validator: String
    public var stake: StakeProof
    public var groundworksSplit: [Msg.AllocationWeight]
    public var vintage: UInt32

    public init(bundle: ShieldedBundle, validator: String, stake: StakeProof, groundworksSplit: [Msg.AllocationWeight] = [], vintage: UInt32 = 0) {
        self.bundle = bundle; self.validator = validator; self.stake = stake; self.groundworksSplit = groundworksSplit; self.vintage = vintage
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.message(1, bundle)
        w.string(2, validator)
        w.message(4, stake)
        w.repeatedMessage(5, groundworksSplit)
        w.uint64(6, UInt64(vintage))
        return w.data
    }

    public static func decodeMsg(_ d: Data) throws -> Self {
        let f = try ProtoFields(d)
        return Self(bundle: try f.message(1, ShieldedBundle.decode), validator: f.string(2), stake: try f.message(4, StakeProof.decode),
                    groundworksSplit: try f.repeatedMessage(5, Msg.AllocationWeight.decode), vintage: UInt32(truncatingIfNeeded: f.uint64(6)))
    }

    public func sighashFields() throws -> [Fr] {
        PrivateMsgs.withVintage(try PrivateMsgs.stakeFields(stake) + [PrivateMsgs.bytes(validator), PrivateMsgs.bytes(PrivateMsgs.splitsBytes(groundworksSplit))],
                                vintage)
    }
}

/// The chain pays the undelegation out by itself at maturity: value x
/// payout / requested uerth as pool notes to `pc` with `ciphertext` (several notes sharing it past 2^63-1). The proof creates the
/// change, or a zero note when nothing is left. `vintage`: the notes'
/// (live), or a retired one: a withdrawal of the vintage's held value, with
/// no split and no vote. sighash fields: StakeFields, Bytes(validator),
/// amount, pc, Bytes(ciphertext), Bytes(SplitsBytes(groundworks_split)),
/// then vintage when non-zero.
public struct MsgShieldedUndelegate: DecodablePrivateMsg, StakingMsg, Equatable {
    public static let typeURL = "/earth.shieldedstaking.v1.MsgUndelegate"
    public var bundle: ShieldedBundle
    public var validator: String
    public var amount: UInt64
    public var stake: StakeProof
    /// The payout notes' pc (32 bytes) and v2 amount-blind ciphertext (177 bytes).
    public var pc: Data
    public var ciphertext: Data
    public var groundworksSplit: [Msg.AllocationWeight]
    public var vintage: UInt32

    public init(bundle: ShieldedBundle, validator: String, amount: UInt64, stake: StakeProof, pc: Data, ciphertext: Data,
                groundworksSplit: [Msg.AllocationWeight] = [], vintage: UInt32 = 0) {
        self.bundle = bundle; self.validator = validator; self.amount = amount; self.stake = stake
        self.pc = pc; self.ciphertext = ciphertext; self.groundworksSplit = groundworksSplit; self.vintage = vintage
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.message(1, bundle)
        w.string(2, validator)
        w.uint64(3, amount)
        w.message(5, stake)
        w.bytes(6, pc)
        w.bytes(7, ciphertext)
        w.repeatedMessage(8, groundworksSplit)
        w.uint64(9, UInt64(vintage))
        return w.data
    }

    public static func decodeMsg(_ d: Data) throws -> Self {
        let f = try ProtoFields(d)
        return Self(bundle: try f.message(1, ShieldedBundle.decode), validator: f.string(2), amount: f.uint64(3),
                    stake: try f.message(5, StakeProof.decode), pc: f.bytes(6), ciphertext: f.bytes(7),
                    groundworksSplit: try f.repeatedMessage(8, Msg.AllocationWeight.decode), vintage: UInt32(truncatingIfNeeded: f.uint64(9)))
    }

    public func sighashFields() throws -> [Fr] {
        PrivateMsgs.withVintage(try PrivateMsgs.stakeFields(stake) + [PrivateMsgs.bytes(validator), PrivateMsgs.u(amount), try PrivateMsgs.f(pc),
                                                                    PrivateMsgs.bytes(ciphertext), PrivateMsgs.bytes(PrivateMsgs.splitsBytes(groundworksSplit))],
                                vintage)
    }
}

/// Up to two stake notes of one owner at one validator vote with ONE weight,
/// without being spent (ORCHARD_DESIGN 8.5): `proof` is circuits/vote
/// against the proposal's snapshot and the CURRENT slash debt root (a
/// labelled note votes its value after slashes); `voteNullifiers` is exactly
/// two, the used slots' H(TAG_VNF, nk, rho, position, proposal_id) first
/// (distinct), then zeros, each refused a second time on the proposal (code
/// 1119). No stake proof, nothing spent or minted (fields 7, the old stake
/// proof, and 9, the single vote nullifier, are reserved). sighash fields:
/// proposal_id, Bytes(validator), Bytes(OptionsBytes(options)), weight,
/// vote_nullifiers[0..1], debt_root, then vintage (the voted notes', whose
/// asset the proof names) when non-zero.
public struct MsgStakeVote: DecodablePrivateMsg, Equatable {
    public static let typeURL = "/earth.shieldedstaking.v1.MsgStakeVote"
    /// Vote nullifier slots in every msg (x/shieldedstaking MaxVoteNotes, circuits/vote MAX_NOTES).
    public static let maxVoteNotes = 2
    public var bundle: ShieldedBundle
    public var proposalID: UInt64
    public var validator: String
    public var options: [WeightedVoteOption]
    public var weight: UInt64
    public var proof: Data
    public var voteNullifiers: [Data]
    public var debtRoot: Data
    public var vintage: UInt32
    public var rk: Data
    public var spendAuthSig: Data

    public init(bundle: ShieldedBundle, proposalID: UInt64, validator: String, options: [WeightedVoteOption], weight: UInt64,
                proof: Data = Data(), voteNullifiers: [Data] = [], debtRoot: Data = Data(), vintage: UInt32 = 0,
                rk: Data = Data(), spendAuthSig: Data = Data()) {
        self.bundle = bundle; self.proposalID = proposalID; self.validator = validator; self.options = options
        self.weight = weight; self.proof = proof; self.voteNullifiers = voteNullifiers; self.debtRoot = debtRoot; self.vintage = vintage
        self.rk = rk; self.spendAuthSig = spendAuthSig
    }

    public var bundles: [ShieldedBundle] { [bundle] }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.message(1, bundle)
        w.uint64(2, proposalID)
        w.string(3, validator)
        w.repeatedMessage(4, options)
        w.uint64(5, weight)
        w.bytes(8, proof)
        w.repeatedBytes(10, voteNullifiers)
        w.bytes(11, debtRoot)
        w.uint64(12, UInt64(vintage))
        w.bytes(13, rk)
        w.bytes(14, spendAuthSig)
        return w.data
    }

    public static func decodeMsg(_ d: Data) throws -> Self {
        let f = try ProtoFields(d)
        return Self(bundle: try f.message(1, ShieldedBundle.decode), proposalID: f.uint64(2), validator: f.string(3),
                    options: try f.repeatedMessage(4, WeightedVoteOption.decode), weight: f.uint64(5),
                    proof: f.bytes(8), voteNullifiers: f.repeatedBytes(10), debtRoot: f.bytes(11), vintage: UInt32(truncatingIfNeeded: f.uint64(12)),
                    rk: f.bytes(13), spendAuthSig: f.bytes(14))
    }

    public func sighashFields() throws -> [Fr] {
        guard voteNullifiers.count == Self.maxVoteNotes else {
            throw PrivateMsgs.Error.shape("a stake vote carries exactly \(Self.maxVoteNotes) vote nullifiers")
        }
        guard rk.count == 64 else {
            throw PrivateMsgs.Error.shape("vote rk is 64 bytes")
        }
        let rkBytes = Data(rk)
        let base = [
            PrivateMsgs.u(proposalID), PrivateMsgs.bytes(validator), PrivacyHash.bytes(try PrivateMsgs.optionsBytes(options)),
            PrivateMsgs.u(weight),
        ] + (try voteNullifiers.map(PrivateMsgs.f)) + [
            try PrivateMsgs.f(debtRoot),
            try PrivateMsgs.f(rkBytes.prefix(32)),
            try PrivateMsgs.f(rkBytes.suffix(32)),
        ]
        return PrivateMsgs.withVintage(base, vintage)
    }
}

/// Moves `amount` derth/<src> to `dstValidator` with no unbonding gap
/// (ORCHARD_DESIGN 8.3, 8.7): lane A spends derth/<src> (v_out = amount,
/// the change or a zero note back); the credit lane merges `dstDerth` into
/// the owner's unlabelled derth/<dst> note (or pads), labelled with the move
/// (move_key = credit_nullifier, move_time, exposed = dst_derth). `moveTime`:
/// unix seconds, within 600 s before the block time. `vintage`: the source
/// notes' (live). `creditVintage`: the vintage of dst's asset the credit lane
/// proves and the credit lands in (0: the current month; non-zero: the current
/// month, or the previous one in a month's first hour; it needs a non-zero
/// vintage). sighash fields: StakeFields, Bytes(src_validator),
/// Bytes(dst_validator), amount, dst_derth, move_time,
/// Bytes(SplitsBytes(groundworks_split)), then vintage when non-zero, then
/// credit_vintage when non-zero.
public struct MsgRedelegate: DecodablePrivateMsg, StakingMsg, Equatable {
    public static let typeURL = "/earth.shieldedstaking.v1.MsgRedelegate"
    public var bundle: ShieldedBundle
    public var srcValidator: String
    public var dstValidator: String
    public var amount: UInt64
    public var stake: StakeProof
    public var dstDerth: UInt64
    public var moveTime: UInt64
    public var groundworksSplit: [Msg.AllocationWeight]
    public var vintage: UInt32
    public var creditVintage: UInt32

    public init(bundle: ShieldedBundle, srcValidator: String, dstValidator: String, amount: UInt64, stake: StakeProof,
                dstDerth: UInt64, moveTime: UInt64, groundworksSplit: [Msg.AllocationWeight] = [], vintage: UInt32 = 0,
                creditVintage: UInt32 = 0) {
        self.bundle = bundle; self.srcValidator = srcValidator; self.dstValidator = dstValidator; self.amount = amount
        self.stake = stake; self.dstDerth = dstDerth; self.moveTime = moveTime; self.groundworksSplit = groundworksSplit
        self.vintage = vintage; self.creditVintage = creditVintage
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.message(1, bundle)
        w.string(2, srcValidator)
        w.string(3, dstValidator)
        w.uint64(4, amount)
        w.message(5, stake)
        w.uint64(6, dstDerth)
        w.uint64(7, moveTime)
        w.repeatedMessage(8, groundworksSplit)
        w.uint64(9, UInt64(vintage))
        w.uint64(10, UInt64(creditVintage))
        return w.data
    }

    public static func decodeMsg(_ d: Data) throws -> Self {
        let f = try ProtoFields(d)
        return Self(bundle: try f.message(1, ShieldedBundle.decode), srcValidator: f.string(2), dstValidator: f.string(3),
                    amount: f.uint64(4), stake: try f.message(5, StakeProof.decode), dstDerth: f.uint64(6), moveTime: f.uint64(7),
                    groundworksSplit: try f.repeatedMessage(8, Msg.AllocationWeight.decode), vintage: UInt32(truncatingIfNeeded: f.uint64(9)),
                    creditVintage: UInt32(truncatingIfNeeded: f.uint64(10)))
    }

    public func sighashFields() throws -> [Fr] {
        // credit_vintage needs an explicit vintage, so the two never hash alike (ValidateBasic).
        guard creditVintage == 0 || vintage != 0 else { throw PrivateMsgs.Error.shape("a credit_vintage needs an explicit vintage") }
        return PrivateMsgs.withVintage(PrivateMsgs.withVintage(try PrivateMsgs.stakeFields(stake) + [
            PrivateMsgs.bytes(srcValidator), PrivateMsgs.bytes(dstValidator), PrivateMsgs.u(amount),
            PrivateMsgs.u(dstDerth), PrivateMsgs.u(moveTime), PrivateMsgs.bytes(PrivateMsgs.splitsBytes(groundworksSplit)),
        ], vintage), creditVintage)
    }
}

/// Moves `amount` derth of `validator` from the live vintage `fromVintage`
/// (strictly before the current month; never 0: the base vintage by its
/// month) into the current vintage (chain v1.3.0, ORCHARD_DESIGN 8.9), so it
/// earns and votes for another year. Nothing moves in x/staking and the rate
/// does not change. Lane A spends the old notes (v_out = amount; the change,
/// a kept label's exposure included, stays in fromVintage); the credit lane
/// (the current vintage's asset, cr_v_in = amount, cr_move_time 0: the
/// credit is unlabelled) merges into our unlabelled current-vintage note or
/// pads. Every input's Groundworks vote is cancelled; the outputs may vote
/// with `groundworksSplit`. The bundle pays the fee only. `creditVintage`:
/// the vintage the credit lane proves and the stake moves into (0: the
/// current month; non-zero: the current month, or the previous one in a
/// month's first hour; `fromVintage` is before it). sighash fields:
/// StakeFields, Bytes(validator), from_vintage, amount,
/// Bytes(SplitsBytes(groundworks_split)), then credit_vintage when non-zero.
public struct MsgCheckIn: DecodablePrivateMsg, StakingMsg, Equatable {
    public static let typeURL = "/earth.shieldedstaking.v1.MsgCheckIn"
    public var bundle: ShieldedBundle
    public var validator: String
    public var fromVintage: UInt32
    public var amount: UInt64
    public var stake: StakeProof
    public var groundworksSplit: [Msg.AllocationWeight]
    public var creditVintage: UInt32

    public init(bundle: ShieldedBundle, validator: String, fromVintage: UInt32, amount: UInt64, stake: StakeProof,
                groundworksSplit: [Msg.AllocationWeight] = [], creditVintage: UInt32 = 0) {
        self.bundle = bundle; self.validator = validator; self.fromVintage = fromVintage; self.amount = amount
        self.stake = stake; self.groundworksSplit = groundworksSplit; self.creditVintage = creditVintage
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.message(1, bundle)
        w.string(2, validator)
        w.uint64(3, UInt64(fromVintage))
        w.uint64(4, amount)
        w.message(5, stake)
        w.repeatedMessage(6, groundworksSplit)
        w.uint64(7, UInt64(creditVintage))
        return w.data
    }

    public static func decodeMsg(_ d: Data) throws -> Self {
        let f = try ProtoFields(d)
        return Self(bundle: try f.message(1, ShieldedBundle.decode), validator: f.string(2), fromVintage: UInt32(truncatingIfNeeded: f.uint64(3)),
                    amount: f.uint64(4), stake: try f.message(5, StakeProof.decode),
                    groundworksSplit: try f.repeatedMessage(6, Msg.AllocationWeight.decode),
                    creditVintage: UInt32(truncatingIfNeeded: f.uint64(7)))
    }

    public func sighashFields() throws -> [Fr] {
        guard Vintage.valid(fromVintage) else { throw PrivateMsgs.Error.shape("from_vintage \(fromVintage) is not a vintage (YYYYMM)") }
        guard creditVintage == 0 || Vintage.valid(creditVintage) else {
            throw PrivateMsgs.Error.shape("credit_vintage \(creditVintage) is not a vintage (YYYYMM)")
        }
        return PrivateMsgs.withVintage(try PrivateMsgs.stakeFields(stake) + [
            PrivateMsgs.bytes(validator), PrivateMsgs.u(UInt64(fromVintage)), PrivateMsgs.u(amount),
            PrivateMsgs.bytes(PrivateMsgs.splitsBytes(groundworksSplit)),
        ], creditVintage)
    }
}

