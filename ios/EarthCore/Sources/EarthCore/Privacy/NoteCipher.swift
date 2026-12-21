import CryptoKit
import Foundation

/// Note ciphertexts, in the canonical format shared with chain zk/privacy,
/// Android and the web app. Ports `privacy/note/NoteCipher.kt`; the chain
/// treats them as opaque bytes (at most 1024, bound into the signal so a relay
/// cannot swap them).
///
/// v1:
///
///     ct    = epk (32) || ChaCha20-Poly1305(key, nonce = 0^12, aad = empty, pt)      217 bytes
///     key   = HKDF-SHA256(ikm = X25519(esk, ek_pub), salt = "earth.note.v1", info = epk || cm)
///     pt    = 0x01 || asset_id (32) || value (u64 BE) || rho (32) || rcm (32) || memo (64, zero padded)
///
/// Every key is single-use (a fresh esk per note), so the zero nonce never
/// repeats under one key. cm in the info binds the ciphertext to its note's
/// commitment, and the recipient recomputes cm from the decrypted fields under
/// its own owner key before accepting. A dummy output (value 0) is encrypted
/// to a throwaway key: same length, openable by no one.
///
/// v2 (value-blind), for a note whose asset and value the chain decides when
/// the msg runs and publishes with the note (the mint event's amount):
///
///     ct    = epk (32) || ChaCha20-Poly1305(key, nonce = 0^12, aad = empty, pt)      177 bytes
///     key   = HKDF-SHA256(ikm = X25519(esk, ek_pub), salt = "earth.note.v2", info = epk)
///     pt    = 0x02 || rho (32) || rcm (32) || memo (64, zero padded)
///
/// The length alone tells the two apart. info cannot bind cm (the sender does
/// not know it), so the binding is the recipient's check that
/// CM(asset, value, PC(owner_pk, rho, rcm)) is the note's cm, with the asset
/// and value the chain published for that position.
///
/// "earth stake note v2", for every stake note (ORCHARD_DESIGN 8.1: each is
/// a stake proof's output; the chain mints none). Stake notes are
/// owner-locked, so it is always encrypted to the wallet's own address, for
/// its other devices and for recovery from the mnemonic:
///
///     ct    = epk (32) || ChaCha20-Poly1305(key, nonce = 0^12, aad = empty, pt)      201 bytes
///     key   = HKDF-SHA256(ikm = X25519(esk, ek_pub), salt = "earth.stake.v2", info = epk || cm)
///     pt    = 0x04 || asset_id (32) || amount (u64 BE) || rho (32) || rcm (32)
///             || move_key (32) || move_time (u64 BE) || exposed (u64 BE)
///
/// The label fields are zero for an unlabelled note, so the length says
/// nothing about a label. Accepted only if StakeCM(asset, amount,
/// StakePC(owner_pk, rho, rcm), label) is the note's cm.
public enum NoteCipher {
    public static let version: UInt8 = 1
    public static let memoBytes = 64
    public static let plaintextBytes = 1 + 32 + 8 + 32 + 32 + memoBytes
    public static let ciphertextBytes = 32 + plaintextBytes + 16
    private static let salt = Data("earth.note.v1".utf8)
    public static let blindVersion: UInt8 = 2
    public static let blindPlaintextBytes = 1 + 32 + 32 + memoBytes
    public static let blindCiphertextBytes = 32 + blindPlaintextBytes + 16
    private static let blindSalt = Data("earth.note.v2".utf8)
    public static let stakeVersion: UInt8 = 4
    public static let stakePlaintextBytes = 1 + 32 + 8 + 32 + 32 + 32 + 8 + 8
    /// The chain's WalletStakeCiphertextBytes (201): every stake proof output's.
    public static let stakeCiphertextBytes = 32 + stakePlaintextBytes + 16
    private static let stakeSalt = Data("earth.stake.v2".utf8)
    /// Outgoing viewing ciphertext ("earth.out.v1"): ChaCha20-Poly1305(recipient_ek_pub(32) || esk(32)) = 80 bytes.
    public static let outPlaintextBytes = 64
    public static let outCiphertextBytes = outPlaintextBytes + 16
    private static let outSalt = Data("earth.out.v1".utf8)

    public enum Error: Swift.Error {
        case lowOrderPoint
        case memoTooLong
        case badKey
    }

    typealias SecretKey = Curve25519.KeyAgreement.PrivateKey

    /// Encrypts `note` to `to` and also returns the ephemeral secret `esk` (32 bytes)
    /// for building Action.out_ciphertext and per-tx `erthpay1...` disclosures.
    public static func encryptReturningEsk(_ note: NotePlaintext, to: ShieldedAddress) throws -> (ciphertext: Data, esk: Data) {
        let esk = SecretKey()
        let cm = note.cm(ownerPK: to.ownerPK)
        let ct = try seal(esk: esk, ekPub: to.ekPub, salt: salt, info: { $0 + cm.bytes }, pt: plaintext(note))
        return (ct, esk.rawRepresentation)
    }

    /// Encrypts `note` to `to`; cm is the note's commitment under to's owner key.
    public static func encrypt(_ note: NotePlaintext, to: ShieldedAddress) throws -> Data {
        try encrypt(note, ekPub: to.ekPub, cm: note.cm(ownerPK: to.ownerPK))
    }

    public static func encrypt(_ note: NotePlaintext, ekPub: Data, cm: Fr) throws -> Data {
        try seal(esk: SecretKey(), ekPub: ekPub, salt: salt, info: { $0 + cm.bytes }, pt: plaintext(note))
    }

    /// Deterministic encryption under a given ephemeral secret: for golden vectors only.
    static func encryptWith(esk: Data, _ note: NotePlaintext, to: ShieldedAddress) throws -> Data {
        let cm = note.cm(ownerPK: to.ownerPK)
        return try seal(esk: SecretKey(rawRepresentation: esk), ekPub: to.ekPub, salt: salt, info: { $0 + cm.bytes }, pt: plaintext(note))
    }

    private static func seal(esk: SecretKey, ekPub: Data, salt: Data, info: (Data) -> Data, pt: Data) throws -> Data {
        let epk = esk.publicKey.rawRepresentation
        let key = try kdf(esk: esk, peer: ekPub, salt: salt, info: info(epk))
        let box = try ChaChaPoly.seal(pt, using: key, nonce: zeroNonce, authenticating: Data())
        return epk + box.ciphertext + box.tag
    }

    private static let zeroNonce = try! ChaChaPoly.Nonce(data: Data(count: 12))

    private static func kdf(esk: SecretKey, peer: Data, salt: Data, info: Data) throws -> SymmetricKey {
        guard let pub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: peer) else { throw Error.badKey }
        let shared: SharedSecret
        do { shared = try esk.sharedSecretFromKeyAgreement(with: pub) } catch { throw Error.lowOrderPoint }
        let raw = shared.withUnsafeBytes { Data($0) }
        guard raw.contains(where: { $0 != 0 }) else { throw Error.lowOrderPoint }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: raw), salt: salt, info: info, outputByteCount: 32)
    }

    private static func open(_ body: Data, key: SymmetricKey) throws -> Data {
        let b = Data(body)
        guard b.count >= 16 else { throw Error.badKey }
        let box = try ChaChaPoly.SealedBox(nonce: zeroNonce, ciphertext: b.prefix(b.count - 16), tag: b.suffix(16))
        return try ChaChaPoly.open(box, using: key, authenticating: Data())
    }

    /// A ciphertext for a dummy output: well formed, and openable by no one.
    public static func dummy() -> Data {
        let throwaway = SecretKey().publicKey.rawRepresentation
        return try! encrypt(NotePlaintext.fresh("uerth", 0), ekPub: throwaway, cm: NotePlaintext.randomField())
    }

    /// The note if `ct` opens with our ek for commitment `cm` and its fields
    /// recompute `cm` under our owner key; else nil. Never throws.
    public static func tryDecrypt(_ ct: Data, cm: Fr, keys: PrivacyKeys, denoms: AssetDenoms = AssetDenoms()) -> NotePlaintext? {
        tryDecrypt(ct, cm: cm, ivk: keys.incomingViewingKey, denoms: denoms)
    }

    /// Watch-only trial decryption using an IncomingViewingKey (no `nk` or `ask` required).
    public static func tryDecrypt(_ ct: Data, cm: Fr, ivk: IncomingViewingKey, denoms: AssetDenoms = AssetDenoms()) -> NotePlaintext? {
        guard ct.count == ciphertextBytes, let ek = try? SecretKey(rawRepresentation: ivk.ek) else { return nil }
        let c = Data(ct)
        let epk = c.prefix(32)
        guard let key = try? kdf(esk: ek, peer: epk, salt: salt, info: epk + cm.bytes),
              let pt = try? open(c.suffix(from: 32), key: key),
              let (asset, note) = parse(pt, denoms: denoms)
        else { return nil }
        guard PrivacyHash.cm(asset: asset, value: note.value, pc: note.pc(ownerPK: ivk.ownerPK)) == cm else { return nil }
        return note
    }

    // MARK: - outgoing viewing ciphertext ("earth.out.v1") & erthpay1... verification

    private static func outKey(ovk: Data, cm: Fr, cv: Data, epk: Data) throws -> SymmetricKey {
        guard ovk.count == 32, cv.count == 64, epk.count == 32 else { throw Error.badKey }
        let info = cm.bytes + cv + epk
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ovk), salt: outSalt, info: info, outputByteCount: 32)
    }

    /// Encrypts `(recipientEKPub || esk)` under `ovk` bound to `(cm, cv, epk)` (80 bytes).
    public static func encryptOutCiphertext(ovk: Data, recipientEKPub: Data, esk: Data, cm: Fr, cv: Data, epk: Data) throws -> Data {
        guard recipientEKPub.count == 32, esk.count == 32 else { throw Error.badKey }
        let key = try outKey(ovk: ovk, cm: cm, cv: cv, epk: epk)
        let box = try ChaChaPoly.seal(recipientEKPub + esk, using: key, nonce: zeroNonce, authenticating: Data())
        return box.ciphertext + box.tag
    }

    /// 80 random bytes for a dummy action's out_ciphertext (indistinguishable).
    public static func dummyOutCiphertext() -> Data { NotePlaintext.randomBytes(outCiphertextBytes) }

    /// Opens an 80-byte out_ciphertext with `ovk`; nil if not ours.
    public static func tryDecryptOutCiphertext(ovk: Data, outCiphertext: Data, cm: Fr, cv: Data, epk: Data) -> (recipientEKPub: Data, esk: Data)? {
        guard outCiphertext.count == outCiphertextBytes,
              let key = try? outKey(ovk: ovk, cm: cm, cv: cv, epk: epk),
              let pt = try? open(outCiphertext, key: key),
              pt.count == outPlaintextBytes
        else { return nil }
        return (Data(pt.prefix(32)), Data(pt.suffix(32)))
    }

    /// Opens a v1 note ciphertext using the sender's ephemeral secret `esk` and
    /// `recipientEKPub`, verifying `X25519(esk, G) == epk` (used by OVK recovery
    /// and `erthpay1...` per-tx payment disclosure verification).
    public static func tryDecryptWithEsk(_ ct: Data, cm: Fr, recipientEKPub: Data, esk: Data, denoms: AssetDenoms = AssetDenoms()) -> NotePlaintext? {
        guard ct.count == ciphertextBytes, recipientEKPub.count == 32, esk.count == 32,
              let sk = try? SecretKey(rawRepresentation: esk)
        else { return nil }
        let c = Data(ct)
        let epk = c.prefix(32)
        guard sk.publicKey.rawRepresentation == epk else { return nil }
        guard let key = try? kdf(esk: sk, peer: recipientEKPub, salt: salt, info: epk + cm.bytes),
              let pt = try? open(c.suffix(from: 32), key: key),
              let (_, note) = parse(pt, denoms: denoms)
        else { return nil }
        return note
    }

    /// Verifies a per-tx `erthpay1...` payment disclosure against the on-chain
    /// action's `(ciphertext, cm)`: confirms `esk` matches `epk`, decrypts the
    /// note, and verifies `cm == CM(asset, value, PC(recipient.ownerPK, rho, rcm))`.
    public static func verifyPaymentDisclosure(_ disclosure: PaymentDisclosure, ciphertext: Data, cm: Fr, denoms: AssetDenoms = AssetDenoms()) -> NotePlaintext? {
        guard let note = tryDecryptWithEsk(ciphertext, cm: cm, recipientEKPub: disclosure.recipient.ekPub, esk: disclosure.esk, denoms: denoms) else {
            return nil
        }
        return note.cm(ownerPK: disclosure.recipient.ownerPK) == cm ? note : nil
    }

    // MARK: - v2 (value-blind)

    /// Encrypts `note`'s secrets (rho, rcm, memo; not its asset or value) to `to`.
    public static func encryptBlind(_ note: NotePlaintext, to: ShieldedAddress) throws -> Data {
        try seal(esk: SecretKey(), ekPub: to.ekPub, salt: blindSalt, info: { $0 }, pt: blindPlaintext(note))
    }

    /// Deterministic v2 encryption: for golden vectors only.
    static func encryptBlindWith(esk: Data, _ note: NotePlaintext, ekPub: Data) throws -> Data {
        try seal(esk: SecretKey(rawRepresentation: esk), ekPub: ekPub, salt: blindSalt, info: { $0 }, pt: blindPlaintext(note))
    }

    private static func blindPlaintext(_ n: NotePlaintext) throws -> Data {
        try blindPlaintext(rho: n.rho, rcm: n.rcm, memo: n.memo, version: blindVersion)
    }

    private static func blindPlaintext(rho: Fr, rcm: Fr, memo: Data, version: UInt8) throws -> Data {
        guard memo.count <= memoBytes else { throw Error.memoTooLong }
        return Data([version]) + rho.bytes + rcm.bytes + memo + Data(count: memoBytes - memo.count)
    }

    /// Opens a 177-byte blind ciphertext under `salt` and `version`: (rho, rcm, memo with its padding dropped).
    private static func openBlind(_ ct: Data, ek: SecretKey, salt: Data, version: UInt8) -> (rho: Fr, rcm: Fr, memo: Data)? {
        guard ct.count == blindCiphertextBytes else { return nil }
        let c = Data(ct)
        let epk = c.prefix(32)
        guard let key = try? kdf(esk: ek, peer: epk, salt: salt, info: epk),
              let pt = try? open(c.suffix(from: 32), key: key),
              pt.count == blindPlaintextBytes, pt[pt.startIndex] == version
        else { return nil }
        let p = [UInt8](pt)
        guard let rho = try? Fr(bytes: Data(p[1 ..< 33])), let rcm = try? Fr(bytes: Data(p[33 ..< 65])) else { return nil }
        return (rho, rcm, trimMemo(Array(p[65...])))
    }

    /// A v2 note: opens `ct` with our ek, and accepts it only if the secrets
    /// with the chain-published `denom` and `value` recompute `cm` under our
    /// owner key. Nil otherwise; never throws.
    public static func tryDecryptBlind(_ ct: Data, cm: Fr, denom: String, value: UInt64, keys: PrivacyKeys) -> NotePlaintext? {
        tryDecryptBlind(ct, cm: cm, denom: denom, value: value, ivk: keys.incomingViewingKey)
    }

    public static func tryDecryptBlind(_ ct: Data, cm: Fr, denom: String, value: UInt64, ivk: IncomingViewingKey) -> NotePlaintext? {
        guard let ek = try? SecretKey(rawRepresentation: ivk.ek) else { return nil }
        return tryDecryptBlind(ct, cm: cm, denom: denom, value: value, ek: ek, ownerPK: ivk.ownerPK)
    }

    static func tryDecryptBlind(_ ct: Data, cm: Fr, denom: String, value: UInt64, ek: SecretKey, ownerPK: Fr) -> NotePlaintext? {
        guard let o = openBlind(ct, ek: ek, salt: blindSalt, version: blindVersion) else { return nil }
        let n = NotePlaintext(denom: denom, value: value, rho: o.rho, rcm: o.rcm, memo: o.memo)
        return n.cm(ownerPK: ownerPK) == cm ? n : nil
    }

    // MARK: - stake notes (v4)

    /// A stake note's opening, as its stake ciphertext carries it: `label` nil for an unlabelled note.
    public struct StakeOpening: Equatable, Sendable {
        public let asset: Fr
        public let amount: UInt64
        public let rho: Fr
        public let rcm: Fr
        public let label: StakeLabel?
        public init(asset: Fr, amount: UInt64, rho: Fr, rcm: Fr, label: StakeLabel? = nil) {
            self.asset = asset; self.amount = amount; self.rho = rho; self.rcm = rcm; self.label = label
        }

        public func cm(ownerPK: Fr) -> Fr {
            PrivacyHash.stakeCM(asset: asset, amount: amount, spc: PrivacyHash.stakePC(ownerPK: ownerPK, rho: rho, rcm: rcm), label: StakeLabel.hash(label))
        }

        public func with(label: StakeLabel?) -> StakeOpening { StakeOpening(asset: asset, amount: amount, rho: rho, rcm: rcm, label: label) }
    }

    /// Encrypts a stake note to `ekPub` (the wallet's own); cm is its stake commitment.
    public static func encryptStake(_ o: StakeOpening, ekPub: Data, cm: Fr) throws -> Data {
        try seal(esk: SecretKey(), ekPub: ekPub, salt: stakeSalt, info: { $0 + cm.bytes }, pt: stakePlaintext(o))
    }

    /// Deterministic stake encryption: for golden vectors only.
    static func encryptStakeWith(esk: Data, _ o: StakeOpening, ekPub: Data, cm: Fr) throws -> Data {
        try seal(esk: SecretKey(rawRepresentation: esk), ekPub: ekPub, salt: stakeSalt, info: { $0 + cm.bytes }, pt: stakePlaintext(o))
    }

    static func stakePlaintext(_ o: StakeOpening) -> Data {
        Data([stakeVersion]) + o.asset.bytes + PrivateMsgs.be64(o.amount) + o.rho.bytes + o.rcm.bytes
            + (o.label?.moveKey ?? .zero).bytes + PrivateMsgs.be64(o.label?.moveTime ?? 0) + PrivateMsgs.be64(o.label?.exposed ?? 0)
    }

    /// The stake note if `ct` opens with our ek for `cm` and recomputes it under our owner key; else nil.
    public static func tryDecryptStake(_ ct: Data, cm: Fr, keys: PrivacyKeys) -> StakeOpening? {
        guard let ek = try? keys.ek() else { return nil }
        return tryDecryptStake(ct, cm: cm, ek: ek, ownerPK: keys.ownerPK)
    }

    static func tryDecryptStake(_ ct: Data, cm: Fr, ek: SecretKey, ownerPK: Fr) -> StakeOpening? {
        guard ct.count == stakeCiphertextBytes else { return nil }
        let c = Data(ct)
        let epk = c.prefix(32)
        guard let key = try? kdf(esk: ek, peer: epk, salt: stakeSalt, info: epk + cm.bytes),
              let pt = try? open(c.suffix(from: 32), key: key),
              pt.count == stakePlaintextBytes, pt[pt.startIndex] == stakeVersion
        else { return nil }
        let p = [UInt8](pt)
        func u64(_ r: Range<Int>) -> UInt64 { p[r].reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
        guard let asset = try? Fr(bytes: Data(p[1 ..< 33])),
              let rho = try? Fr(bytes: Data(p[41 ..< 73])), let rcm = try? Fr(bytes: Data(p[73 ..< 105])),
              let moveKey = try? Fr(bytes: Data(p[105 ..< 137]))
        else { return nil }
        let amount = u64(33 ..< 41)
        let moveTime = u64(137 ..< 145)
        let exposed = u64(145 ..< 153)
        // An unlabelled note carries zeros; a label names its move and a
        // positive exposure within the note (as the circuit requires).
        let label: StakeLabel?
        if moveKey.isZero && moveTime == 0 && exposed == 0 {
            label = nil
        } else if moveKey.isZero || moveTime == 0 || exposed == 0 || amount < exposed {
            return nil
        } else {
            label = StakeLabel(moveKey: moveKey, moveTime: moveTime, exposed: exposed)
        }
        let o = StakeOpening(asset: asset, amount: amount, rho: rho, rcm: rcm, label: label)
        return o.cm(ownerPK: ownerPK) == cm ? o : nil
    }

    // MARK: - plaintext

    static func plaintext(_ n: NotePlaintext) throws -> Data {
        guard n.memo.count <= memoBytes else { throw Error.memoTooLong }
        var v = Data(count: 8)
        for i in 0 ..< 8 { v[i] = UInt8(truncatingIfNeeded: n.value >> UInt64(56 - 8 * i)) }
        return Data([version]) + n.asset.bytes + v + n.rho.bytes + n.rcm.bytes + n.memo + Data(count: memoBytes - n.memo.count)
    }

    private static func trimMemo(_ memo: [UInt8]) -> Data {
        let end = (memo.lastIndex { $0 != 0 }).map { $0 + 1 } ?? 0
        return Data(memo[0 ..< end])
    }

    /// (asset id, note). The memo's trailing zero padding is dropped.
    static func parse(_ pt: Data, denoms: AssetDenoms) -> (Fr, NotePlaintext)? {
        let p = [UInt8](pt)
        guard p.count == plaintextBytes, p[0] == version else { return nil }
        guard let asset = try? Fr(bytes: Data(p[1 ..< 33])) else { return nil }
        var value: UInt64 = 0
        for b in p[33 ..< 41] { value = value << 8 | UInt64(b) }
        guard let rho = try? Fr(bytes: Data(p[41 ..< 73])), let rcm = try? Fr(bytes: Data(p[73 ..< 105])) else { return nil }
        let memo = trimMemo(Array(p[105 ..< 169]))
        return (asset, NotePlaintext(denom: denoms.resolve(asset), value: value, rho: rho, rcm: rcm, memo: memo))
    }
}
