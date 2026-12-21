import XCTest
@testable import EarthCore

/// Ports KeysAndNotesTest.kt: the wallet's own derivations (PRIVACY_FORMATS.md),
/// pinned byte for byte to Android's values.
final class KeysAndNotesTests: XCTestCase {
    static let mnemonic = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about"
    let keys = try! PrivacyKeys.fromMnemonic(mnemonic)
    let other = try! PrivacyKeys.fromMnemonic("legal winner thank year wave sausage worth useful legal winner thank yellow")

    static let knownIDSecret = "059b96926ae7a563f2ddeb6fe425a6ccdd1c267f1d06d92457f1b6dba741fcba"
    static let knownNK = "0a67906d75dbdf06237678494da622b51aab4bcefea0134f5ead80d7c9440b81"
    static let knownEkPub = "c6327c6004804dce1fd6a876c9c983204cb251507a5da8ae845e52cde8585773"

    func testDerivationIsPinned() throws {
        XCTAssertEqual(Self.knownIDSecret, keys.idSecret.hex)
        XCTAssertEqual(Self.knownNK, keys.nk.hex)
        XCTAssertEqual(Self.knownEkPub, Vectors.hex(keys.ekPub))
        XCTAssertEqual(PrivacyHash.ownerPK(ak: keys.ak, nk: keys.nk), keys.ownerPK)
        XCTAssertEqual(PrivacyHash.idc(keys.idSecret), keys.idc)
        XCTAssertNotEqual(keys.idSecret, other.idSecret)
        // HD sub-account isolation: account 1 has distinct spend/view keys and address.
        let sub1 = try PrivacyKeys.fromMnemonic(Self.mnemonic, account: 1)
        XCTAssertNotEqual(keys.address, sub1.address)
        XCTAssertNotEqual(keys.ak, sub1.ak)
        XCTAssertNotEqual(keys.nk, sub1.nk)
        XCTAssertNotEqual(keys.ovk, sub1.ovk)
    }

    func testViewingKeysAndPaymentDisclosuresMatchChain() throws {
        let vk = Vectors.obj("viewing_keys")
        let ak = Grumpkin.Point(x: Vectors.fr(vk["ak_x"] as! String), y: Vectors.fr(vk["ak_y"] as! String))
        let nk = Vectors.fr(vk["nk"] as! String)
        let ek = Vectors.unhex(vk["ek"] as! String)
        let ovk = Vectors.unhex(vk["ovk"] as! String)
        let fvk = try FullViewingKey(ak: ak, nk: nk, ek: ek, ovk: ovk)
        let fvkAddr = try fvk.address()
        XCTAssertEqual(vk["fvk_bech32"] as? String, fvk.encode())
        XCTAssertEqual(fvk, try FullViewingKey.decode(fvk.encode()))
        XCTAssertEqual(vk["ivk_bech32"] as? String, fvk.incoming.encode())
        XCTAssertEqual(fvk.incoming, try IncomingViewingKey.decode(fvk.incoming.encode()))
        XCTAssertEqual(vk["ovk_bech32"] as? String, fvk.outgoing.encode())
        XCTAssertEqual(fvk.outgoing, try OutgoingViewingKey.decode(fvk.outgoing.encode()))
        XCTAssertEqual(vk["address"] as? String, fvkAddr.encode())

        let txHash = Vectors.unhex(vk["tx_hash"] as! String)
        let esk = Vectors.unhex(vk["esk"] as! String)
        let pd = try PaymentDisclosure(txHash: txHash, actionIdx: 2, recipient: fvkAddr, esk: esk)
        XCTAssertEqual(vk["pay_bech32"] as? String, pd.encode())
        XCTAssertEqual(pd, try PaymentDisclosure.decode(pd.encode()))

        let cm = Vectors.fr(vk["cm"] as! String)
        let cv = Vectors.unhex(vk["cv"] as! String)
        let epk = Vectors.unhex(vk["epk"] as! String)
        let outCt = try NoteCipher.encryptOutCiphertext(ovk: ovk, recipientEKPub: fvkAddr.ekPub, esk: esk, cm: cm, cv: cv, epk: epk)
        XCTAssertEqual(vk["out_ct"] as? String, Vectors.hex(outCt))
        let dec = try XCTUnwrap(NoteCipher.tryDecryptOutCiphertext(ovk: ovk, outCiphertext: outCt, cm: cm, cv: cv, epk: epk))
        XCTAssertEqual(fvkAddr.ekPub, dec.recipientEKPub)
        XCTAssertEqual(esk, dec.esk)
    }

    func testPaymentDisclosureEndToEndVerification() throws {
        let note = NotePlaintext.fresh("uanml", 5_000_000, memo: Data("lottery ticket".utf8))
        let (ct, esk) = try NoteCipher.encryptReturningEsk(note, to: other.address)
        let cm = note.cm(ownerPK: other.ownerPK)
        let pd = try PaymentDisclosure(txHash: Data(repeating: 0xab, count: 32), actionIdx: 0, recipient: other.address, esk: esk)
        let decoded = try PaymentDisclosure.decode(pd.encode())
        let verified = try XCTUnwrap(NoteCipher.verifyPaymentDisclosure(decoded, ciphertext: ct, cm: cm))
        XCTAssertEqual(note, verified)
        // Wrong recipient or wrong commitment fails verification.
        let badRecipient = try PaymentDisclosure(txHash: Data(repeating: 0xab, count: 32), actionIdx: 0, recipient: keys.address, esk: esk)
        XCTAssertNil(NoteCipher.verifyPaymentDisclosure(badRecipient, ciphertext: ct, cm: cm))
        XCTAssertNil(NoteCipher.verifyPaymentDisclosure(decoded, ciphertext: ct, cm: cm + .one))
    }

    func testAddressRoundTrip() throws {
        let s = keys.address.encode()
        XCTAssertTrue(s.hasPrefix("erthz1"))
        XCTAssertEqual(116, s.count)
        XCTAssertEqual(keys.address, try ShieldedAddress.decode(s))
        XCTAssertEqual(keys.address, try ShieldedAddress.decode(s.uppercased()))
        var chars = Array(s)
        chars[20] = chars[20] == "q" ? "p" : "q"
        XCTAssertThrowsError(try ShieldedAddress.decode(String(chars)))
        XCTAssertFalse(ShieldedAddress.isShielded("earth1qqqsyqcyq5rqwzqfpg9scrgwpugpzysncc2uls"))
    }

    func testAddressRejects() throws {
        func enc(_ payload: Data, hrp: String = "erthz") -> String {
            Bech32m.encode(hrp: hrp, data: try! Bech32m.convertBits([UInt8](payload), from: 8, to: 5, pad: true))
        }
        let good = keys.address.payload
        XCTAssertEqual(keys.address, try ShieldedAddress.decode(enc(good)))
        XCTAssertThrowsError(try ShieldedAddress.decode(enc(Data([2]) + good.suffix(64))))
        XCTAssertThrowsError(try ShieldedAddress.decode(enc(good.prefix(64))))
        let p = Fr.modulus.serialize()
        XCTAssertThrowsError(try ShieldedAddress.decode(enc(Data([1]) + p + good.suffix(32))))
        XCTAssertThrowsError(try ShieldedAddress.decode(enc(good, hrp: "erth")))
    }

    func testNoteEncryption() throws {
        let denom = "derth/earthvaloper1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq"
        let n = NotePlaintext.fresh(denom, 123_456_789, memo: Data("hi".utf8))
        let cm = n.cm(ownerPK: keys.ownerPK)
        let ct = try NoteCipher.encrypt(n, to: keys.address)
        XCTAssertEqual(217, ct.count)
        XCTAssertEqual(n, NoteCipher.tryDecrypt(ct, cm: cm, keys: keys, denoms: AssetDenoms([denom])))
        let unresolved = try XCTUnwrap(NoteCipher.tryDecrypt(ct, cm: cm, keys: keys))
        XCTAssertEqual("asset/" + PrivacyHash.assetID(denom).hex, unresolved.denom)
        XCTAssertEqual(cm, unresolved.cm(ownerPK: keys.ownerPK))
        XCTAssertNil(NoteCipher.tryDecrypt(ct, cm: cm, keys: other))
        XCTAssertNil(NoteCipher.tryDecrypt(ct, cm: PrivacyHash.cm(asset: n.asset, value: n.value + 1, pc: n.pc(ownerPK: keys.ownerPK)), keys: keys))
        for i in [0, 31, 32, 40, ct.count - 1] {
            var t = ct
            t[i] ^= 1
            XCTAssertNil(NoteCipher.tryDecrypt(t, cm: cm, keys: keys))
        }
        XCTAssertEqual(ct.count, NoteCipher.dummy().count)
    }

    func testNoteCiphertextDeterministicRoundTrip() throws {
        let n = NotePlaintext(denom: "uanml", value: 1_000_000, rho: Vectors.fe(7), rcm: Vectors.fe(8), memo: Data("memo".utf8))
        let esk = Data((0 ..< 32).map { UInt8($0 + 1) })
        let ct = try NoteCipher.encryptWith(esk: esk, n, to: keys.address)
        XCTAssertEqual(217, ct.count)
        XCTAssertEqual(n, NoteCipher.tryDecrypt(ct, cm: n.cm(ownerPK: keys.ownerPK), keys: keys))
        XCTAssertEqual(n, NoteCipher.tryDecrypt(ct, cm: n.cm(ownerPK: keys.ownerPK), ivk: keys.incomingViewingKey))
    }

    /// The wallet stake note v2 (PRIVACY_FORMATS.md section 5; its goldens in
    /// BlindNoteTests): a stake note opens for its owner only, only under its
    /// own cm, never as a pool note.
    func testStakeCiphertextRoundTrip() throws {
        let asset = PrivacyHash.assetID("derth/earthvaloper1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq")
        let o = NoteCipher.StakeOpening(asset: asset, amount: 1_800_000, rho: Fr(UInt64(0x11)), rcm: Fr(UInt64(0x13)),
                                        label: StakeLabel(moveKey: Fr(UInt64(5)), moveTime: 1_790_000_000, exposed: 400_000))
        let realCM = o.cm(ownerPK: keys.ownerPK)
        let real = try NoteCipher.encryptStake(o, ekPub: keys.ekPub, cm: realCM)
        XCTAssertEqual(NoteCipher.stakeCiphertextBytes, real.count)
        XCTAssertEqual(o, NoteCipher.tryDecryptStake(real, cm: realCM, keys: keys))
        XCTAssertNil(NoteCipher.tryDecryptStake(real, cm: realCM, keys: other))
        XCTAssertNil(NoteCipher.tryDecryptStake(real, cm: o.with(label: nil).cm(ownerPK: keys.ownerPK), keys: keys))
        // Neither of the pool's decryptors takes a stake ciphertext.
        XCTAssertNil(NoteCipher.tryDecrypt(real, cm: realCM, keys: keys))
    }
}
