import BigInt
import CryptoKit
import Foundation

/// The wallet's privacy keys, all derived from the BIP-39 mnemonic so the
/// mnemonic stays the only backup. Ports `privacy/keys/PrivacyKeys.kt`; the
/// derivation is the wallet's own (PRIVACY_FORMATS.md §2), pinned by golden
/// tests on both platforms (earth-3 Orchard-grade viewing keys + HD sub-accounts):
///
///     m/2026'/118'/<account>'/0'   id_secret   (identity: idc = H(TAG_ID, id_secret))
///     m/2026'/118'/<account>'/1'   nk          (nullifier key)
///     m/2026'/118'/<account>'/2'   ek          (x25519 note-encryption key)
///     m/2026'/118'/<account>'/3'   ask         (Grumpkin spend-auth secret; ak = ask * G_SPEND)
///     m/2026'/118'/<account>'/4'   ovk         (32-byte outgoing viewing key)
///
///     owner_pk = H(TAG_OWNER, ak.x, ak.y, nk)
///
/// A child's 32-byte private key k becomes a secret by
/// HMAC-SHA512(key = "earth.privacy.v1", label || k): reduced mod p for field
/// secrets (id_secret, nk), mod n (Grumpkin scalar order, nonzero) for ask,
/// and its first 32 bytes for ek and ovk.
///
/// Identity generations: the chain accepts each idc once (personhood 1130),
/// so every registration after the first needs a new identity secret.
public final class PrivacyKeys: @unchecked Sendable {
    public static let purpose: UInt32 = 2026
    private static let coin: UInt32 = 118
    private static let hmacKey = Data("earth.privacy.v1".utf8)
    /// The highest identity generation a wallet derives: far past any lifetime of yearly registrations.
    public static let maxGeneration = 10_000

    /// The HD account index (0 = main account; 1+ = isolated sub-accounts).
    public let account: UInt32
    /// The identity child's 32-byte private key (m/2026'/118'/<account>'/0').
    private let idNode: Data
    /// Generation 0's identity secret and commitment (the first identity).
    public let idSecret: Fr
    /// Spend-authorization secret key on Grumpkin (never leaves spending device).
    public let ask: BigUInt
    /// Spend-authorization public key ak = ask * G_SPEND.
    public let ak: Grumpkin.Point
    /// Nullifier deriving key (part of FVK; not in IVK).
    public let nk: Fr
    /// X25519 incoming note decryption secret.
    private let ekSecret: Data
    /// 32-byte outgoing viewing key for Action.out_ciphertext.
    public let ovk: Data

    public let idc: Fr
    public let ownerPK: Fr
    public let ekPub: Data
    public let address: ShieldedAddress
    public let fullViewingKey: FullViewingKey
    public let incomingViewingKey: IncomingViewingKey
    public let outgoingViewingKey: OutgoingViewingKey

    private let idcLock = NSLock()
    private var idcs: [Int: Fr] = [:]

    private init(account: UInt32, idNode: Data, ask: BigUInt, nk: Fr, ekSecret: Data, ovk: Data) throws {
        self.account = account
        self.idNode = idNode
        self.idSecret = try Self.generationSecret(idNode, 0)
        self.ask = ask
        self.ak = Grumpkin.spendAuthKey(ask: ask)
        self.nk = nk
        self.ekSecret = ekSecret
        self.ovk = ovk
        idc = PrivacyHash.idc(idSecret)
        idcs[0] = idc
        ownerPK = PrivacyHash.ownerPK(ak: ak, nk: nk)
        ekPub = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: ekSecret).publicKey.rawRepresentation
        address = try ShieldedAddress(ownerPK: ownerPK, ekPub: ekPub)
        fullViewingKey = try FullViewingKey(ak: ak, nk: nk, ek: ekSecret, ovk: ovk)
        incomingViewingKey = fullViewingKey.incoming
        outgoingViewingKey = fullViewingKey.outgoing
    }

    public static func fromMnemonic(_ mnemonic: String, account: UInt32 = 0) throws -> PrivacyKeys {
        var seed = BIP39.seed(fromMnemonic: BIP39.canonical(mnemonic), passphrase: "")
        defer { seed.resetBytes(in: 0 ..< seed.count) }
        return try fromSeed(seed, account: account)
    }

    public static func fromSeed(_ seed: Data, account: UInt32 = 0) throws -> PrivacyKeys {
        let master = try HDKey(seed: seed)
        let coin = try master.child(index: purpose | 0x8000_0000).child(index: Self.coin | 0x8000_0000)
        let keys = try coin.child(index: account | 0x8000_0000)
        func secret(_ i: UInt32, _ label: String) throws -> Data {
            hmac(Data(label.utf8) + (try keys.child(index: i | 0x8000_0000)).privateKey)
        }
        var ask = BigUInt(try secret(3, "ask")) % Grumpkin.n
        if ask.isZero { ask = 1 }
        return try PrivacyKeys(
            account: account,
            idNode: try keys.child(index: 0x8000_0000).privateKey,
            ask: ask,
            nk: Fr.fromWideBytes(secret(1, "nk")),
            ekSecret: Data(try secret(2, "ek").prefix(32)),
            ovk: Data(try secret(4, "ovk").prefix(32))
        )
    }

    static func hmac(_ data: Data) -> Data { Hashes.hmacSHA512(key: hmacKey, message: data) }

    private static func generationSecret(_ idNode: Data, _ generation: Int) throws -> Fr {
        let g = UInt32(generation)
        let c = generation == 0 ? Data() : Data([UInt8(g >> 24 & 0xff), UInt8(g >> 16 & 0xff), UInt8(g >> 8 & 0xff), UInt8(g & 0xff)])
        return try Fr.fromWideBytes(hmac(Data("id_secret".utf8) + idNode + c))
    }

    /// Generation `generation`'s identity secret (see the type's comment).
    public func idSecret(_ generation: Int) -> Fr {
        precondition((0 ... Self.maxGeneration).contains(generation), "identity generation \(generation) is out of range")
        return try! Self.generationSecret(idNode, generation)
    }

    /// Generation `generation`'s idc = H(TAG_ID, id_secret_g).
    public func idc(_ generation: Int) -> Fr {
        idcLock.lock(); defer { idcLock.unlock() }
        if let c = idcs[generation] { return c }
        let c = PrivacyHash.idc(idSecret(generation))
        idcs[generation] = c
        return c
    }

    /// The x25519 secret, for trial decryption only.
    func ek() throws -> Curve25519.KeyAgreement.PrivateKey {
        try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: ekSecret)
    }
}
