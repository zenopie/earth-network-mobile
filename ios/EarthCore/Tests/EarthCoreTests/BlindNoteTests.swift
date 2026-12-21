import BigInt
import CryptoKit
import XCTest
@testable import EarthCore

/// The value-blind note ciphertext (v2) against chain zk/privacy's golden
/// (formats_test.go goldenKeys / goldenBlindCT), with v1's golden for the same
/// keys alongside (ports BlindNoteTest.kt).
final class BlindNoteTests: XCTestCase {
    let ek = try! Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data((0 ..< 32).map { UInt8($0 + 1) }))
    let esk = Data((0 ..< 32).map { UInt8(0x40 + $0) })
    let ak = Grumpkin.spendAuthKey(ask: BigUInt(7))
    lazy var owner = try! ShieldedAddress(ownerPK: PrivacyHash.ownerPK(ak: ak, nk: Fr(UInt64(7))), ekPub: ek.publicKey.rawRepresentation)
    let note = NotePlaintext(denom: "uerth", value: 1_234_567, rho: Fr(UInt64(11)), rcm: Fr(UInt64(13)), memo: Data("golden memo".utf8))

    func testV1RoundTripAndChainParity() throws {
        let ct = try NoteCipher.encryptWith(esk: esk, note, to: owner)
        XCTAssertEqual(217, ct.count)
        let cm = note.cm(ownerPK: owner.ownerPK)
        XCTAssertEqual(note, NoteCipher.tryDecrypt(ct, cm: cm, ivk: try IncomingViewingKey(ownerPK: owner.ownerPK, ek: ek.rawRepresentation)))
    }

    func testV2MatchesTheChainsGolden() throws {
        let v = Vectors.obj("blind")
        let ct = try NoteCipher.encryptBlindWith(esk: esk, note, ekPub: owner.ekPub)
        XCTAssertEqual(177, ct.count)
        XCTAssertEqual(v["note_ct"] as? String, Vectors.hex(ct))
        let cm = note.cm(ownerPK: owner.ownerPK)
        XCTAssertEqual(note, NoteCipher.tryDecryptBlind(ct, cm: cm, denom: "uerth", value: 1_234_567, ek: ek, ownerPK: owner.ownerPK))
    }

    func testV2IsBoundByTheCmCheck() throws {
        let ct = try NoteCipher.encryptBlindWith(esk: esk, note, ekPub: owner.ekPub)
        let cm = note.cm(ownerPK: owner.ownerPK)
        XCTAssertNil(NoteCipher.tryDecryptBlind(ct, cm: cm, denom: "uerth", value: 1_234_568, ek: ek, ownerPK: owner.ownerPK))
        XCTAssertNil(NoteCipher.tryDecryptBlind(ct, cm: cm, denom: "uanml", value: 1_234_567, ek: ek, ownerPK: owner.ownerPK))
        XCTAssertNil(NoteCipher.tryDecryptBlind(ct, cm: .one, denom: "uerth", value: 1_234_567, ek: ek, ownerPK: owner.ownerPK))
        let wrong = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 9, count: 32))
        XCTAssertNil(NoteCipher.tryDecryptBlind(ct, cm: cm, denom: "uerth", value: 1_234_567, ek: wrong, ownerPK: owner.ownerPK))
        var bad = ct
        bad[100] ^= 1
        XCTAssertNil(NoteCipher.tryDecryptBlind(bad, cm: cm, denom: "uerth", value: 1_234_567, ek: ek, ownerPK: owner.ownerPK))
        XCTAssertNil(NoteCipher.tryDecryptBlind(try NoteCipher.encryptWith(esk: esk, note, to: owner), cm: cm, denom: "uerth", value: 1_234_567, ek: ek, ownerPK: owner.ownerPK))
    }

    /// The wallet stake note v2 (wallet-defined, PRIVACY_FORMATS 5: 201
    /// bytes, the label inside) under the same keys, byte for byte Android's
    /// goldens (BlindNoteTest.kt, cross-checked by an independent Python
    /// decryption): an unlabelled note (the cm the chain's vectors pin) and a
    /// labelled one.
    func testWalletStakeNoteMatchesItsGolden() throws {
        let v = Vectors.obj("blind")
        XCTAssertEqual(v["wallet_stake_ciphertext_bytes"] as? String, String(NoteCipher.stakeCiphertextBytes))
        let asset = PrivacyHash.assetID(Vectors.json["derth_denom"] as! String)
        let plain = NoteCipher.StakeOpening(asset: asset, amount: 1_800_000, rho: Fr(UInt64(11)), rcm: Fr(UInt64(13)))
        let cm = plain.cm(ownerPK: owner.ownerPK)
        XCTAssertEqual(v["stake_cm_derth_1800000"] as? String, cm.hex)
        let ct = try NoteCipher.encryptStakeWith(esk: esk, plain, ekPub: owner.ekPub, cm: cm)
        XCTAssertEqual(201, ct.count)
        XCTAssertEqual(plain, NoteCipher.tryDecryptStake(ct, cm: cm, ek: ek, ownerPK: owner.ownerPK))

        let labelled = plain.with(label: StakeLabel(moveKey: Fr(UInt64(0x4d4b)), moveTime: 1000, exposed: 200))
        let lcm = labelled.cm(ownerPK: owner.ownerPK)
        XCTAssertEqual(v["stake_cm_derth_1800000_labelled"] as? String, lcm.hex)
        let lct = try NoteCipher.encryptStakeWith(esk: esk, labelled, ekPub: owner.ekPub, cm: lcm)
        XCTAssertEqual(201, lct.count)
        XCTAssertEqual(labelled, NoteCipher.tryDecryptStake(lct, cm: lcm, ek: ek, ownerPK: owner.ownerPK))
        // The label is bound by the cm: the same body under the unlabelled cm opens as nothing.
        XCTAssertNil(NoteCipher.tryDecryptStake(lct, cm: cm, ek: ek, ownerPK: owner.ownerPK))
        let wrong = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 9, count: 32))
        XCTAssertNil(NoteCipher.tryDecryptStake(ct, cm: cm, ek: wrong, ownerPK: owner.ownerPK))
        var bad = ct
        bad[150] ^= 1
        XCTAssertNil(NoteCipher.tryDecryptStake(bad, cm: cm, ek: ek, ownerPK: owner.ownerPK))
        // A v2 pool ciphertext never opens as a stake note (another length and salt).
        XCTAssertNil(NoteCipher.tryDecryptStake(try NoteCipher.encryptBlindWith(esk: esk, note, ekPub: owner.ekPub), cm: cm, ek: ek, ownerPK: owner.ownerPK))
    }

    /// A low-order public key (all zeros) yields an all-zero shared secret:
    /// refused on encrypt and silently not ours on decrypt, as on Android.
    func testLowOrderPointIsRefused() throws {
        XCTAssertThrowsError(try NoteCipher.encrypt(note, ekPub: Data(count: 32), cm: .one))
        var ct = try NoteCipher.encrypt(note, to: owner)
        ct.replaceSubrange(0 ..< 32, with: Data(count: 32))
        XCTAssertNil(NoteCipher.tryDecryptBlind(ct, cm: .one, denom: "uerth", value: 1, ek: ek, ownerPK: owner.ownerPK))
    }
}
