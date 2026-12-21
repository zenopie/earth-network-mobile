package network.erth.wallet.privacy

import network.erth.wallet.privacy.keys.FullViewingKey
import network.erth.wallet.privacy.keys.IncomingViewingKey
import network.erth.wallet.privacy.keys.OutgoingViewingKey
import network.erth.wallet.privacy.keys.PaymentDisclosure
import network.erth.wallet.privacy.keys.PrivacyKeys
import network.erth.wallet.privacy.keys.ShieldedAddress
import network.erth.wallet.privacy.note.AssetDenoms
import network.erth.wallet.privacy.note.NoteCipher
import network.erth.wallet.privacy.note.NotePlaintext
import network.erth.wallet.privacy.zk.Fr
import network.erth.wallet.privacy.zk.Grumpkin
import network.erth.wallet.privacy.zk.Privacy
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class KeysAndNotesTest {
    private val mnemonic = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about"
    private val keys = PrivacyKeys.fromMnemonic(mnemonic)
    private val other = PrivacyKeys.fromMnemonic("legal winner thank year wave sausage worth useful legal winner thank yellow")

    /**
     * Pinned: these are the wallet's own definitions (PRIVACY_FORMATS.md), and
     * a change here strands every user's notes and registration. The iOS port
     * must produce the same values from the same words.
     */
    @Test
    fun derivationIsPinned() {
        assertEquals(KNOWN_ID_SECRET, keys.idSecret.toHex())
        assertEquals(KNOWN_NK, keys.nk.toHex())
        assertEquals(KNOWN_EK_PUB, Vectors.hex(keys.ekPub))
        assertEquals(Privacy.ownerPk(keys.ak, keys.nk), keys.ownerPk)
        assertEquals(Privacy.idc(keys.idSecret), keys.idc)
        assertNotEquals(keys.idSecret, other.idSecret)
        // HD sub-account isolation: account 1 has distinct spend/view keys and address.
        val sub1 = PrivacyKeys.fromMnemonic(mnemonic, account = 1)
        assertNotEquals(keys.address, sub1.address)
        assertNotEquals(keys.ak, sub1.ak)
        assertNotEquals(keys.nk, sub1.nk)
        assertFalse(keys.ovk.contentEquals(sub1.ovk))
    }

    @Test
    fun viewingKeysAndPaymentDisclosuresMatchChain() {
        val vk = Vectors.json.getJSONObject("viewing_keys")
        val ak = Grumpkin.Point(Vectors.fr(vk.getString("ak_x")), Vectors.fr(vk.getString("ak_y")))
        val nk = Vectors.fr(vk.getString("nk"))
        val ek = Vectors.unhex(vk.getString("ek"))
        val ovk = Vectors.unhex(vk.getString("ovk"))
        val fvk = FullViewingKey(ak, nk, ek, ovk)
        assertEquals(vk.getString("fvk_bech32"), fvk.encode())
        assertEquals(fvk, FullViewingKey.decode(fvk.encode()))
        assertEquals(vk.getString("ivk_bech32"), fvk.incoming.encode())
        assertEquals(fvk.incoming, IncomingViewingKey.decode(fvk.incoming.encode()))
        assertEquals(vk.getString("ovk_bech32"), fvk.outgoing.encode())
        assertEquals(fvk.outgoing, OutgoingViewingKey.decode(fvk.outgoing.encode()))
        assertEquals(vk.getString("address"), fvk.address().encode())

        val txHash = Vectors.unhex(vk.getString("tx_hash"))
        val esk = Vectors.unhex(vk.getString("esk"))
        val pd = PaymentDisclosure(txHash, 2, fvk.address(), esk)
        assertEquals(vk.getString("pay_bech32"), pd.encode())
        assertEquals(pd, PaymentDisclosure.decode(pd.encode()))

        val cm = Vectors.fr(vk.getString("cm"))
        val cv = Vectors.unhex(vk.getString("cv"))
        val epk = Vectors.unhex(vk.getString("epk"))
        val outCt = NoteCipher.encryptOutCiphertext(ovk, fvk.address().ekPub, esk, cm, cv, epk)
        assertEquals(vk.getString("out_ct"), Vectors.hex(outCt))
        val dec = NoteCipher.tryDecryptOutCiphertext(ovk, outCt, cm, cv, epk)
        assertNotNull(dec)
        assertArrayEquals(fvk.address().ekPub, dec!!.first)
        assertArrayEquals(esk, dec.second)
    }

    @Test
    fun paymentDisclosureEndToEndVerification() {
        val note = NotePlaintext.fresh("uanml", 5_000_000, "lottery ticket".toByteArray())
        val (ct, esk) = NoteCipher.encryptReturningEsk(note, other.address)
        val cm = note.cm(other.ownerPk)
        val pd = PaymentDisclosure(ByteArray(32) { 0xab.toByte() }, 0, other.address, esk)
        val decoded = PaymentDisclosure.decode(pd.encode())
        val verified = NoteCipher.verifyPaymentDisclosure(decoded, ct, cm)
        assertEquals(note, verified)
        // Wrong recipient or wrong commitment fails verification.
        val badRecipient = PaymentDisclosure(ByteArray(32) { 0xab.toByte() }, 0, keys.address, esk)
        assertNull(NoteCipher.verifyPaymentDisclosure(badRecipient, ct, cm))
        assertNull(NoteCipher.verifyPaymentDisclosure(decoded, ct, cm + Fr.ONE))
    }

    @Test
    fun addressRoundTrip() {
        val s = keys.address.encode()
        assertTrue(s.startsWith("erthz1"))
        assertEquals(116, s.length)
        assertEquals(keys.address, ShieldedAddress.decode(s))
        assertEquals(keys.address, ShieldedAddress.decode(s.uppercase()))
        // A flipped character fails the checksum.
        val bad = s.substring(0, 20) + (if (s[20] == 'q') 'p' else 'q') + s.substring(21)
        assertThrows(IllegalArgumentException::class.java) { ShieldedAddress.decode(bad) }
        assertTrue(!ShieldedAddress.isShielded("earth1qqqsyqcyq5rqwzqfpg9scrgwpugpzysncc2uls"))
    }

    @Test
    fun addressRejects() {
        fun enc(payload: ByteArray) = network.erth.wallet.privacy.keys.Bech32m.encode(
            "erthz", ShieldedAddress.convertBits(payload, 8, 5, true))
        val good = keys.address.payload()
        assertEquals(keys.address, ShieldedAddress.decode(enc(good)))
        // Unknown version.
        assertThrows(IllegalArgumentException::class.java) { ShieldedAddress.decode(enc(byteArrayOf(2) + good.copyOfRange(1, 65))) }
        // Wrong length.
        assertThrows(IllegalArgumentException::class.java) { ShieldedAddress.decode(enc(good.copyOf(64))) }
        // Non-canonical owner_pk (the modulus itself).
        val p = Fr.MODULUS.toByteArray().let { it.copyOfRange(it.size - 32, it.size) }
        assertThrows(IllegalArgumentException::class.java) { ShieldedAddress.decode(enc(byteArrayOf(1) + p + good.copyOfRange(33, 65))) }
        // Another hrp.
        assertThrows(IllegalArgumentException::class.java) {
            ShieldedAddress.decode(network.erth.wallet.privacy.keys.Bech32m.encode("erth", ShieldedAddress.convertBits(good, 8, 5, true)))
        }
    }

    @Test
    fun noteEncryption() {
        val denom = "derth/earthvaloper1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq"
        val n = NotePlaintext.fresh(denom, 123_456_789, "hi".toByteArray())
        val cm = n.cm(keys.ownerPk)
        val ct = NoteCipher.encrypt(n, keys.address)
        assertEquals(NoteCipher.CIPHERTEXT_BYTES, ct.size)
        assertEquals(217, ct.size)
        assertEquals(n, NoteCipher.tryDecrypt(ct, cm, keys, AssetDenoms(listOf(denom))))
        // Unknown denom: kept by asset id, same note otherwise.
        val unresolved = NoteCipher.tryDecrypt(ct, cm, keys)!!
        assertEquals("asset/" + Privacy.assetId(denom).toHex(), unresolved.denom)
        assertEquals(cm, unresolved.cm(keys.ownerPk))
        assertNull(NoteCipher.tryDecrypt(ct, cm, other))
        // Bound to its cm.
        assertNull(NoteCipher.tryDecrypt(ct, Privacy.cm(n.asset, n.value + 1, n.pc(keys.ownerPk)), keys))
        // Tampering anywhere fails the tag.
        for (i in listOf(0, 31, 32, 40, ct.size - 1)) {
            val t = ct.copyOf(); t[i] = (t[i].toInt() xor 1).toByte()
            assertNull(NoteCipher.tryDecrypt(t, cm, keys))
        }
        assertEquals(ct.size, NoteCipher.dummy().size)
        assertTrue(ct.size <= 1024) // x/shielded MaxCiphertextBytes
    }

    @Test
    fun noteCiphertextDeterministicRoundTrip() {
        val n = NotePlaintext("uanml", 1_000_000, Vectors.fe(7), Vectors.fe(8), "memo".toByteArray())
        val esk = ByteArray(32) { (it + 1).toByte() }
        val ct = NoteCipher.encryptWith(esk, n, keys.address)
        assertEquals(217, ct.size)
        assertEquals(n, NoteCipher.tryDecrypt(ct, n.cm(keys.ownerPk), keys))
        assertEquals(n, NoteCipher.tryDecrypt(ct, n.cm(keys.ownerPk), keys.incomingViewingKey))
    }

    companion object {
        // Cross-checked against an independent Python BIP-32/HMAC/x25519
        // derivation when first pinned.
        const val KNOWN_ID_SECRET =
            "059b96926ae7a563f2ddeb6fe425a6ccdd1c267f1d06d92457f1b6dba741fcba"
        const val KNOWN_NK =
            "0a67906d75dbdf06237678494da622b51aab4bcefea0134f5ead80d7c9440b81"
        const val KNOWN_EK_PUB =
            "c6327c6004804dce1fd6a876c9c983204cb251507a5da8ae845e52cde8585773"
    }
}
