import BigInt
import CryptoKit
import Foundation

// The chain's private msgs: their wire encoding (field numbers from
// android/app/src/main/proto/earth/{shielded,personhood,assembly,
// shieldedstaking,dex}), their type URLs, their bundles, and the sighash
// every proof and binding signature of one binds, ported field for field
// from each msg's Go `SighashFields` and zk/orchard.Sighash via
// `privacy/tx/PrivateMsgs.kt`. PrivateMsgsTests pins every encoding and
// every sighash to the chain's output.
//
// Fields the chain parses as field elements (pcs, idc) must be canonical
// 32-byte values; `Fr(bytes:)` refuses anything else, as the chain does, so
// computing a sighash throws on them.

// MARK: - bundles

/// earth.shielded.v1.Action: one spend paired with one output.
public struct ShieldedAction: ProtoMessage, Equatable, Sendable {
    public var anchor: Data
    public var nullifier: Data
    public var commitment: Data
    public var cv: Data
    public var ciphertext: Data
    public var proof: Data
    public var rk: Data
    public var spendAuthSig: Data
    public var outCiphertext: Data

    public init(anchor: Data, nullifier: Data, commitment: Data, cv: Data, ciphertext: Data, proof: Data,
                rk: Data = Data(), spendAuthSig: Data = Data(), outCiphertext: Data = Data()) {
        self.anchor = anchor; self.nullifier = nullifier; self.commitment = commitment; self.cv = cv
        self.ciphertext = ciphertext; self.proof = proof
        self.rk = rk; self.spendAuthSig = spendAuthSig; self.outCiphertext = outCiphertext
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.bytes(1, anchor)
        w.bytes(2, nullifier)
        w.bytes(3, commitment)
        w.bytes(4, cv)
        w.bytes(5, ciphertext)
        w.bytes(6, proof)
        w.bytes(7, rk)
        w.bytes(8, spendAuthSig)
        w.bytes(9, outCiphertext)
        return w.data
    }

    public static func decode(_ d: Data) throws -> ShieldedAction {
        let f = try ProtoFields(d)
        return ShieldedAction(anchor: f.bytes(1), nullifier: f.bytes(2), commitment: f.bytes(3), cv: f.bytes(4),
                              ciphertext: f.bytes(5), proof: f.bytes(6),
                              rk: f.bytes(7), spendAuthSig: f.bytes(8), outCiphertext: f.bytes(9))
    }
}

/// earth.shielded.v1.ValueBalance: what a bundle releases of one denom.
public struct ValueBalance: ProtoMessage, Equatable, Sendable {
    public var denom: String
    public var amount: UInt64

    public init(denom: String, amount: UInt64) { self.denom = denom; self.amount = amount }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.string(1, denom)
        w.uint64(2, amount)
        return w.data
    }

    public static func decode(_ d: Data) throws -> ValueBalance {
        let f = try ProtoFields(d)
        return ValueBalance(denom: f.string(1), amount: f.uint64(2))
    }
}

/// earth.shielded.v1.ShieldedBundle: actions, the public balance per denom, and the
/// binding signature over the sighash.
public struct ShieldedBundle: ProtoMessage, Equatable, Sendable {
    public var actions: [ShieldedAction]
    public var balances: [ValueBalance]
    public var bindingSig: Data

    public init(actions: [ShieldedAction] = [], balances: [ValueBalance] = [], bindingSig: Data = Data()) {
        self.actions = actions; self.balances = balances; self.bindingSig = bindingSig
    }

    public func balance(_ denom: String) -> UInt64 { balances.first { $0.denom == denom }?.amount ?? 0 }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.repeatedMessage(1, actions)
        w.repeatedMessage(2, balances)
        w.bytes(3, bindingSig)
        return w.data
    }

    public static func decode(_ d: Data) throws -> ShieldedBundle {
        let f = try ProtoFields(d)
        return ShieldedBundle(actions: try f.repeatedMessage(1, ShieldedAction.decode), balances: try f.repeatedMessage(2, ValueBalance.decode),
                      bindingSig: f.bytes(3))
    }
}

/// earth.shieldedstaking.v1.StakeProof (circuits/stake v2): lane
/// A (asset; nullifiers, commitment) and the credit lane (credit_*), the
/// clear_before and debt root the proof reads. Every byte field is exactly 32
/// bytes (zero for none) but the proof and the ciphertexts. Fields 4, 5, 6 and
/// 8 (commitments, ciphertexts, spc_mint, spc_ciphertext) are retired.
public struct StakeProof: ProtoMessage, Equatable, Sendable {
    public var proof: Data
    public var anchor: Data
    /// Exactly two (lane A): the owner's note(s), or padding, or zero.
    public var nullifiers: [Data]
    /// Lane A's output (the merged note, the change or a zero note) and its
    /// 201-byte wallet stake ciphertext (empty iff the commitment is zero).
    public var commitment: Data
    public var ciphertext: Data
    /// The credit lane: the owner's note of the credited asset (or padding),
    /// the merged (labelled) note, its ciphertext; zero/empty when unused.
    public var creditNullifier: Data
    public var creditCommitment: Data
    public var creditCiphertext: Data
    /// A label with move_time < clear_before may clear (0: the proof clears
    /// nothing); debt_root is then the current slash debt root, else zero.
    public var clearBefore: UInt64
    public var debtRoot: Data
    /// Exactly two: lane A's inputs' Groundworks tags (padding its own);
    /// the credit lane's input's tag (zero when unused). The chain cancels
    /// the vote stored under each.
    public var groundworksTags: [Data]
    public var creditGroundworksTag: Data
    /// Each output's Groundworks vote: its tag and weight (its unexposed
    /// derth), zero and 0 when it does not vote.
    public var voteTag: Data
    public var voteWeight: UInt64
    public var creditVoteTag: Data
    public var creditVoteWeight: UInt64
    /// Lane A's voting output keeps a label: its exposure votes pending
    /// (the move's key and time, the exposed derth), counted by the chain
    /// once the move's window closes; zero and 0 otherwise.
    public var pendingKey: Data
    public var pendingTime: UInt64
    public var pendingExposed: UInt64
    /// Re-randomized spend-authorization key rk = ak + alpha*G_SPEND (64 bytes)
    /// and Grumpkin Schnorr signature over the msg's sighash (96 bytes).
    public var rk: Data
    public var spendAuthSig: Data

    public init(proof: Data, anchor: Data, nullifiers: [Data], commitment: Data, ciphertext: Data,
                creditNullifier: Data, creditCommitment: Data, creditCiphertext: Data, clearBefore: UInt64, debtRoot: Data,
                groundworksTags: [Data], creditGroundworksTag: Data, voteTag: Data, voteWeight: UInt64,
                creditVoteTag: Data, creditVoteWeight: UInt64,
                pendingKey: Data = Data(count: 32), pendingTime: UInt64 = 0, pendingExposed: UInt64 = 0,
                rk: Data = Data(), spendAuthSig: Data = Data()) {
        self.pendingKey = pendingKey; self.pendingTime = pendingTime; self.pendingExposed = pendingExposed
        self.rk = rk; self.spendAuthSig = spendAuthSig
        self.proof = proof; self.anchor = anchor; self.nullifiers = nullifiers
        self.commitment = commitment; self.ciphertext = ciphertext; self.creditNullifier = creditNullifier
        self.creditCommitment = creditCommitment; self.creditCiphertext = creditCiphertext; self.clearBefore = clearBefore; self.debtRoot = debtRoot
        self.groundworksTags = groundworksTags; self.creditGroundworksTag = creditGroundworksTag
        self.voteTag = voteTag; self.voteWeight = voteWeight; self.creditVoteTag = creditVoteTag; self.creditVoteWeight = creditVoteWeight
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.bytes(1, proof)
        w.bytes(2, anchor)
        w.repeatedBytes(3, nullifiers)
        w.bytes(9, commitment)
        w.bytes(10, ciphertext)
        w.bytes(11, creditNullifier)
        w.bytes(12, creditCommitment)
        w.bytes(13, creditCiphertext)
        w.uint64(14, clearBefore)
        w.bytes(15, debtRoot)
        w.repeatedBytes(16, groundworksTags)
        w.bytes(17, creditGroundworksTag)
        w.bytes(18, voteTag)
        w.uint64(19, voteWeight)
        w.bytes(20, creditVoteTag)
        w.uint64(21, creditVoteWeight)
        w.bytes(22, pendingKey)
        w.uint64(23, pendingTime)
        w.uint64(24, pendingExposed)
        w.bytes(25, rk)
        w.bytes(26, spendAuthSig)
        return w.data
    }

    public static func decode(_ d: Data) throws -> StakeProof {
        let f = try ProtoFields(d)
        return StakeProof(proof: f.bytes(1), anchor: f.bytes(2), nullifiers: f.repeatedBytes(3),
                          commitment: f.bytes(9), ciphertext: f.bytes(10), creditNullifier: f.bytes(11), creditCommitment: f.bytes(12),
                          creditCiphertext: f.bytes(13), clearBefore: f.uint64(14), debtRoot: f.bytes(15),
                          groundworksTags: f.repeatedBytes(16), creditGroundworksTag: f.bytes(17), voteTag: f.bytes(18),
                          voteWeight: f.uint64(19), creditVoteTag: f.bytes(20), creditVoteWeight: f.uint64(21),
                          pendingKey: f.bytes(22), pendingTime: f.uint64(23), pendingExposed: f.uint64(24),
                          rk: f.bytes(25), spendAuthSig: f.bytes(26))
    }
}

/// earth.personhood.v1.Membership.
public struct Membership: ProtoMessage, Equatable, Sendable {
    public var proof: Data
    public var root: Data
    public var nullifier: Data

    public init(proof: Data, root: Data, nullifier: Data) {
        self.proof = proof; self.root = root; self.nullifier = nullifier
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.bytes(1, proof)
        w.bytes(2, root)
        w.bytes(3, nullifier)
        return w.data
    }

    public static func decode(_ d: Data) throws -> Membership {
        let f = try ProtoFields(d)
        return Membership(proof: f.bytes(1), root: f.bytes(2), nullifier: f.bytes(3))
    }
}

/// earth.personhood.v1.MoveProof: a move circuit proof (circuits/move). Its
/// prover knows the identity secrets of an identity and of the identity that
/// succeeded it under the same passport (the chain's succession leaf
/// H(TAG_SUCC, idc_old, idc_new) and the successor's live identity leaf are
/// both in the tree at root). Public inputs, in order: root, scope (the
/// msg's), old_nullifier, new_nullifier, signal (the msg's sighash).
public struct MoveProof: ProtoMessage, Equatable, Sendable {
    public var proof: Data
    public var root: Data
    public var oldNullifier: Data
    public var newNullifier: Data

    public init(proof: Data, root: Data, oldNullifier: Data, newNullifier: Data) {
        self.proof = proof; self.root = root; self.oldNullifier = oldNullifier; self.newNullifier = newNullifier
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.bytes(1, proof)
        w.bytes(2, root)
        w.bytes(3, oldNullifier)
        w.bytes(4, newNullifier)
        return w.data
    }

    public static func decode(_ d: Data) throws -> MoveProof {
        let f = try ProtoFields(d)
        return MoveProof(proof: f.bytes(1), root: f.bytes(2), oldNullifier: f.bytes(3), newNullifier: f.bytes(4))
    }
}

/// earth.personhood.v1.ClaimProof: a claim circuit proof (circuits/claim):
/// one live identity leaf's nullifiers in the claim scopes of a run of days,
/// one per day in day order. Public inputs, in order: root, scopes[7],
/// nullifiers[7] (the slots after the run 0 in both), signal (the msg's
/// sighash), max_activation.
public struct ClaimProof: ProtoMessage, Equatable, Sendable {
    public var proof: Data
    public var root: Data
    public var nullifiers: [Data]

    public init(proof: Data, root: Data, nullifiers: [Data]) {
        self.proof = proof; self.root = root; self.nullifiers = nullifiers
    }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.bytes(1, proof)
        w.bytes(2, root)
        w.repeatedBytes(3, nullifiers)
        return w.data
    }

    public static func decode(_ d: Data) throws -> ClaimProof {
        let f = try ProtoFields(d)
        return ClaimProof(proof: f.bytes(1), root: f.bytes(2), nullifiers: f.repeatedBytes(3))
    }
}

/// cosmos.gov.v1.WeightedVoteOption. `option` is cosmos.gov.v1.VoteOption
/// (1 yes, 2 abstain, 3 no, 4 no with veto); `weight` a decimal in (0, 1].
public struct WeightedVoteOption: ProtoMessage, Equatable, Sendable {
    public static let yes = 1, abstain = 2, no = 3, noWithVeto = 4
    public var option: Int
    public var weight: String

    public init(option: Int, weight: String) { self.option = option; self.weight = weight }

    public func encoded() -> Data {
        var w = ProtoWriter()
        w.enumValue(1, option)
        w.string(2, weight)
        return w.data
    }

    public static func decode(_ d: Data) throws -> WeightedVoteOption {
        let f = try ProtoFields(d)
        return WeightedVoteOption(option: Int(f.uint64(1)), weight: f.string(2))
    }
}

extension Msg.AllocationWeight {
    public static func decode(_ d: Data) throws -> Msg.AllocationWeight {
        let f = try ProtoFields(d)
        return Msg.AllocationWeight(optionID: f.uint64(1), percent: f.uint64(2))
    }
}

/// x/assembly's two-sided ballot option (no abstain).
public enum AssemblyVoteOption: Int, Sendable {
    case yes = 1
    case no = 2
}

// MARK: - the private msg protocol

/// A msg the private ante takes: unsigned, its fee paid from shielded notes.
public protocol PrivateMsg: ProtoMessage {
    static var typeURL: String { get }
    /// Every bundle it spends, in sighash order (PrivateMsg.PrivateBundles).
    var bundles: [ShieldedBundle] { get }
    /// Its stake proof, if it carries one.
    var stakeProof: StakeProof? { get }
    /// The uerth the msg itself moves out of its bundles' uerth balance (a
    /// delegation's amount, a uerth swap's amount in, an LP deposit's ERTH
    /// leg): what the one fee rule does not count as fee.
    var movedUerth: UInt64 { get }
    /// The uerth the bundles pay to fee_collector (PrivateMsg.PrivateFee; the one fee rule by default).
    var privateFee: UInt64 { get }
    /// The msg's own fields, bound after the bundle digests (the msg's Go SighashFields).
    func sighashFields() throws -> [Fr]
}

public extension PrivateMsg {
    var stakeProof: StakeProof? { nil }
    var movedUerth: UInt64 { 0 }
    var typeURL: String { Self.typeURL }

    /// The bundles' summed uerth balance (shielded UerthBalance), saturating:
    /// a hostile or broken sum never wraps.
    var uerthBalance: UInt64 {
        bundles.reduce(UInt64(0)) { acc, b in
            b.balances.filter { $0.denom == "uerth" }.reduce(acc) { PrivateMsgs.saturatingAdd($0, $1.amount) }
        }
    }

    /// The uerth the bundles pay to fee_collector (PrivateMsg.PrivateFee):
    /// the one fee rule (shielded FeeAfter), every bundle's uerth balance
    /// less the uerth the msg moves itself, 0 if it moves more. MsgSend
    /// overrides it with its named fee.
    var privateFee: UInt64 {
        let (d, o) = uerthBalance.subtractingReportingOverflow(movedUerth)
        return o ? 0 : d
    }

    /// The whole fee the tx declares (types.TotalFee): the private fee.
    var totalFee: UInt64 { privateFee }
    func asAny() -> ProtoAny { asAny(typeURL: Self.typeURL) }

    /// The msg's sighash on `chainID` in a tx with fields `tx` (x/shielded
    /// types.Sighash): Signal(type URL, chain id, K, digest(bundle_0..K-1),
    /// Bytes(memo), timeout_height, gas_limit, fields...).
    func sighash(chainID: String, tx: PrivateMsgs.TxFields) throws -> Fr {
        let bs = bundles
        let txf = [PrivateMsgs.bytes(Data(tx.memo.utf8)), PrivateMsgs.u(tx.timeoutHeight), PrivateMsgs.u(tx.gasLimit)]
        return PrivacyHash.signal(msgType: Self.typeURL, chainID: chainID,
                                  fields: [PrivateMsgs.u(UInt64(bs.count))] + (try bs.map(PrivateMsgs.digest)) + txf + (try sighashFields()))
    }
}

public protocol DecodablePrivateMsg: PrivateMsg {
    static func decodeMsg(_ d: Data) throws -> Self
}

public enum PrivateMsgs {
    public enum Error: Swift.Error, Equatable {
        case shape(String)
        case badWeight(String)
        case badSignal(String)
        case unknownType(String)
    }

    /// The tx fields every private sighash binds (zk/orchard.TxFields): the
    /// body's memo and timeout_height (0: none) and the auth info's gas limit.
    public struct TxFields: Equatable, Sendable {
        public var memo: String
        public var timeoutHeight: UInt64
        public var gasLimit: UInt64
        public init(memo: String = "", timeoutHeight: UInt64 = 0, gasLimit: UInt64 = 0) {
            self.memo = memo; self.timeoutHeight = timeoutHeight; self.gasLimit = gasLimit
        }
    }

    /// a + b, clamped at UInt64.max (sums of chain-published amounts never trap or wrap).
    public static func saturatingAdd(_ a: UInt64, _ b: UInt64) -> UInt64 {
        let (s, o) = a.addingReportingOverflow(b)
        return o ? .max : s
    }

    /// zk/orchard.TagBundle.
    public static let tagBundle = Fr(BigUInt(Data("earth.bundle".utf8)))

    static func f(_ b: Data) throws -> Fr { try Fr(bytes: b) }
    static func fieldOrZero(_ b: Data?) throws -> Fr { (b == nil || b!.isEmpty) ? .zero : try Fr(bytes: b!) }
    static func bytes(_ b: Data) -> Fr { PrivacyHash.bytes(b) }
    static func bytes(_ s: String) -> Fr { PrivacyHash.bytes(s) }
    static func u(_ v: UInt64) -> Fr { PrivacyHash.u64(v) }

    /// zk/orchard ShieldedBundle.Digest:
    /// H(TAG_BUNDLE, N, [anchor_i, nf_i, cm_i, cvx_i, cvy_i, rkx_i, rky_i, Bytes(ct_i), Bytes(out_ct_i)]..., M, [AssetID(denom_j), amount_j]...).
    public static func digest(_ b: ShieldedBundle) throws -> Fr {
        var xs: [Fr] = [tagBundle, u(UInt64(b.actions.count))]
        xs.reserveCapacity(3 + 9 * b.actions.count + 2 * b.balances.count)
        for a in b.actions {
            guard a.cv.count == 64 else { throw Error.shape("cv is 64 bytes") }
            guard a.rk.count == 64 else { throw Error.shape("rk is 64 bytes") }
            let cv = Data(a.cv)
            let rk = Data(a.rk)
            xs += [
                try f(a.anchor), try f(a.nullifier), try f(a.commitment),
                try f(cv.prefix(32)), try f(cv.suffix(32)),
                try f(rk.prefix(32)), try f(rk.suffix(32)),
                bytes(a.ciphertext), bytes(a.outCiphertext),
            ]
        }
        xs.append(u(UInt64(b.balances.count)))
        for bal in b.balances { xs += [PrivacyHash.assetID(bal.denom), u(bal.amount)] }
        return Poseidon2.hash(xs)
    }

    /// bvk = sum cv_i - sum value_a * G_a: what `b`'s binding signature verifies under.
    public static func bindingKey(_ b: ShieldedBundle) throws -> Grumpkin.Point {
        var bvk = Grumpkin.Point.infinity
        for a in b.actions { bvk = bvk + (try Grumpkin.Point(bytes: a.cv)) }
        for bal in b.balances { bvk = bvk - Grumpkin.valueBase(PrivacyHash.assetID(bal.denom)) * BigUInt(bal.amount) }
        return bvk
    }

    /// Whether `b`'s binding signature holds over `sighash` (the chain's CheckBalance).
    public static func checkBalance(_ b: ShieldedBundle, sighash: Fr) -> Bool {
        guard let bvk = try? bindingKey(b) else { return false }
        return Grumpkin.verifyBinding(bvk: bvk, sighash: sighash, sig: b.bindingSig)
    }

    /// Whether every action's spend-authorization signature holds over `sighash` (the chain's CheckSpendAuths).
    public static func checkSpendAuths(_ b: ShieldedBundle, sighash: Fr) -> Bool {
        for a in b.actions {
            guard let rk = try? Grumpkin.Point(bytes: a.rk),
                  Grumpkin.verifySpendAuth(rk: rk, sighash: sighash, sig: a.spendAuthSig) else { return false }
        }
        return true
    }

    /// StakeFields: anchor, nf_0, nf_1, cm, Bytes(ct), credit_nf, credit_cm,
    /// Bytes(credit_ct), clear_before, debt_root, gw_0, gw_1, credit_gw,
    /// vote_tag, vote_weight, credit_vote_tag, credit_vote_weight,
    /// pending_key, pending_time, pending_exposed, rk_x, rk_y.
    public static func stakeFields(_ p: StakeProof) throws -> [Fr] {
        func at(_ xs: [Data], _ i: Int) -> Data? { i < xs.count ? xs[i] : nil }
        let rkX: Fr
        let rkY: Fr
        if p.rk.count == 64 {
            let rk = Data(p.rk)
            rkX = try fieldOrZero(rk.prefix(32))
            rkY = try fieldOrZero(rk.suffix(32))
        } else {
            rkX = .zero
            rkY = .zero
        }
        return [
            try fieldOrZero(p.anchor), try fieldOrZero(at(p.nullifiers, 0)), try fieldOrZero(at(p.nullifiers, 1)),
            try fieldOrZero(p.commitment), bytes(p.ciphertext),
            try fieldOrZero(p.creditNullifier), try fieldOrZero(p.creditCommitment), bytes(p.creditCiphertext),
            u(p.clearBefore), try fieldOrZero(p.debtRoot),
            try fieldOrZero(at(p.groundworksTags, 0)), try fieldOrZero(at(p.groundworksTags, 1)), try fieldOrZero(p.creditGroundworksTag),
            try fieldOrZero(p.voteTag), u(p.voteWeight), try fieldOrZero(p.creditVoteTag), u(p.creditVoteWeight),
            try fieldOrZero(p.pendingKey), u(p.pendingTime), u(p.pendingExposed),
            rkX, rkY,
        ]
    }

    /// A stake msg's sighash fields with its vintage appended when non-zero
    /// (types withVintage): vintage 0 names the base vintage and hashes as
    /// before v1.3.0, so 0 and the base month sign differently.
    static func withVintage(_ fields: [Fr], _ vintage: UInt32) -> [Fr] { vintage == 0 ? fields : fields + [u(UInt64(vintage))] }

    /// A bech32 address's raw bytes, as the chain's address codec gives them.
    public static func addressBytes(_ bech32: String) throws -> Data { Data(try Bech32.decode(bech32).data) }

    /// Bytes(address bytes), or Bytes of nothing for none.
    static func addressField(_ a: String) throws -> Fr { bytes(a.isEmpty ? Data() : try addressBytes(a)) }

    /// The registration binding's affiliate field (personhood
    /// MsgRegister.AffiliateField): 0 when the registration names no
    /// referrer, else H(TAG_AFFILIATE, Bytes(affiliate_handle)).
    public static func affiliateField(handle: String) throws -> Fr {
        if handle.isEmpty { return .zero }
        guard Handles.valid(handle) else { throw Error.shape("affiliate_handle \(handle) is not a handle") }
        return PrivacyHash.affiliateField(handle: handle)
    }

    /// SplitsBytes: option_id then percent, big-endian u64, per entry.
    public static func splitsBytes(_ splits: [Msg.AllocationWeight]) -> Data {
        var out = Data()
        for s in splits { out += be64(s.optionID) + be64(s.percent) }
        return out
    }

    static func be64(_ v: UInt64) -> Data { Data((0 ..< 8).map { UInt8(truncatingIfNeeded: v >> UInt64(56 - 8 * $0)) }) }
    static func be32(_ v: UInt32) -> Data { Data((0 ..< 4).map { UInt8(truncatingIfNeeded: v >> UInt32(24 - 8 * $0)) }) }

    /// math.LegacyDec.String: the canonical 18-place decimal of a weight in (0, 1].
    public static func legacyDec(_ weight: String) throws -> String {
        let s = weight.trimmingCharacters(in: .whitespaces)
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (1 ... 2).contains(parts.count), parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              !(parts[0].isEmpty && (parts.count == 1 || parts[1].isEmpty))
        else { throw Error.badWeight(weight) }
        var intPart = String(parts[0].drop { $0 == "0" })
        if intPart.isEmpty { intPart = "0" }
        var frac = parts.count == 2 ? String(parts[1]) : ""
        while frac.count > 18, frac.last == "0" { frac.removeLast() }
        guard frac.count <= 18 else { throw Error.badWeight(weight) }
        frac += String(repeating: "0", count: 18 - frac.count)
        // ASCII digits only (Character.isNumber takes "٥", which BigUInt would not parse).
        guard let scaled = BigUInt(intPart + frac, radix: 10) else { throw Error.badWeight(weight) }
        let one = BigUInt(10).power(18)
        guard scaled > 0, scaled <= one else { throw Error.badWeight(weight) }
        return intPart + "." + frac
    }

    /// OptionsBytes: per option, u64 BE option, u32 BE length, the weight's LegacyDec string.
    /// `opts` with every weight in its canonical LegacyDec form ("1" -> "1.000000000000000000"): the only form the chain takes.
    public static func canonicalOptions(_ opts: [WeightedVoteOption]) throws -> [WeightedVoteOption] {
        try opts.map { WeightedVoteOption(option: $0.option, weight: try legacyDec($0.weight)) }
    }

    /// Every module account the chain declares (app_config moduleAccPerms):
    /// an unshield to one is refused. Address = the first 20
    /// bytes of SHA-256(name) (authtypes.NewModuleAddress).
    public static let moduleAccounts = [
        "fee_collector", "distribution", "mint", "bonded_tokens_pool", "not_bonded_tokens_pool", "gov", "nft", "transfer",
        "interchainaccounts", "shielded", "shieldedstaking", "dex", "allocation", "personhood", "earth", "wasm",
        "wasm_vault", "wasm_private_caller",
    ]

    public static func moduleAddress(_ name: String) -> Data { Data(SHA256.hash(data: Data(name.utf8))).prefix(20) }

    /// The module whose account `address` (20 raw bytes) is, or nil.
    public static func moduleAccount(of address: Data) -> String? { moduleAccounts.first { moduleAddress($0) == address } }

    /// Whether YYMMDD `s` is a real calendar date (the chain refuses 250231).
    public static func isCalendarDate(_ s: String) -> Bool {
        guard s.count == 6, s.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(s) else { return false }
        let y = 2000 + n / 10000, m = n / 100 % 100, d = n % 100
        guard (1 ... 12).contains(m), d >= 1 else { return false }
        let leap = (y % 4 == 0 && y % 100 != 0) || y % 400 == 0
        return d <= [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][m - 1]
    }

    /// YYMMDD `s` as unix seconds at midnight UTC (the chain's yymmddToUnix), or nil when it is no calendar date.
    public static func calendarDateUnix(_ s: String) -> Int64? {
        guard isCalendarDate(s), let n = Int64(s) else { return nil }
        let y = 2000 + n / 10000, m = n / 100 % 100, d = n % 100
        // Days from the civil date (Hinnant), so no calendar API is involved.
        let yy = m <= 2 ? y - 1 : y
        let era = yy / 400, yoe = yy - era * 400
        let doy = (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return (era * 146_097 + doe - 719_468) * 86_400
    }

    public static func optionsBytes(_ opts: [WeightedVoteOption]) throws -> Data {
        var out = Data()
        for o in opts {
            let ws = Data(try legacyDec(o.weight).utf8)
            out += be64(UInt64(o.option)) + be32(UInt32(ws.count)) + ws
        }
        return out
    }

    /// A passport public signal (decimal) as a canonical field element (personhood ParseSignal).
    public static func decimalField(_ s: String) throws -> Fr {
        guard let n = BigUInt(s, radix: 10), n < Fr.modulus, !s.isEmpty, s.allSatisfy({ $0.isASCII && $0.isNumber }) else { throw Error.badSignal(s) }
        return Fr(n)
    }

    /// Decodes a private msg from its Any (the in-memory chain, reading a tx back).
    public static func decode(typeURL: String, value: Data) throws -> any PrivateMsg {
        let types: [any DecodablePrivateMsg.Type] = [
            MsgSend.self, MsgExecuteContractPrivate.self, MsgRegisterPrivate.self, MsgClaimAnmlPrivate.self, MsgClaimAnmlDays.self, MsgSetCaretaker.self, MsgMoveCaretaker.self,
            MsgBindHandle.self, MsgMoveHandle.self,
            MsgVoteProposalPrivate.self, MsgProposeRemoval.self, MsgVoteRemoval.self, MsgShieldedDelegate.self, MsgRestake.self,
            MsgShieldedUndelegate.self, MsgStakeVote.self, MsgRedelegate.self, MsgCheckIn.self, MsgNoteSwap.self, MsgAddLiquidityShielded.self,
            MsgRemoveLiquidityShielded.self,
        ]
        guard let t = types.first(where: { $0.typeURL == typeURL }) else { throw Error.unknownType(typeURL) }
        return try t.decodeMsg(value)
    }
}

