package network.erth.wallet.privacy

import network.erth.wallet.privacy.keys.IncomingViewingKey
import network.erth.wallet.privacy.keys.ShieldedAddress
import network.erth.wallet.privacy.note.NoteCipher
import network.erth.wallet.privacy.note.NotePlaintext
import network.erth.wallet.privacy.zk.Fr
import network.erth.wallet.privacy.zk.Grumpkin
import network.erth.wallet.privacy.zk.Privacy
import org.bouncycastle.crypto.params.X25519PrivateKeyParameters
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.math.BigInteger

/**
 * The value-blind note ciphertext (v2) against chain zk/privacy's golden
 * (formats_test.go goldenKeys / goldenBlindCT), with v1's round-trip for the same
 * keys alongside: ek = 01..20, esk = 40..5f, ak = 7*G_SPEND, owner_pk = OwnerPK(ak, 7),
 * note (uerth, 1234567, rho 11, rcm 13, memo "golden memo").
 */
class BlindNoteTest {
    private val ek = X25519PrivateKeyParameters(ByteArray(32) { (it + 1).toByte() }, 0)
    private val esk = ByteArray(32) { (0x40 + it).toByte() }
    private val ak = Grumpkin.spendAuthKey(BigInteger.valueOf(7))
    private val owner = ShieldedAddress(Privacy.ownerPk(ak, Fr.of(7)), ek.generatePublicKey().encoded)
    private val note = NotePlaintext("uerth", 1_234_567, Fr.of(11), Fr.of(13), "golden memo".toByteArray())

    @Test
    fun v1RoundTripAndChainParity() {
        val ct = NoteCipher.encryptWith(esk, note, owner)
        assertEquals(217, ct.size)
        val cm = note.cm(owner.ownerPk)
        assertEquals(note, NoteCipher.tryDecrypt(ct, cm, IncomingViewingKey(owner.ownerPk, ek.encoded)))
    }

    @Test
    fun v2MatchesTheChainsGolden() {
        val v = Vectors.json.getJSONObject("blind")
        val ct = NoteCipher.encryptBlindWith(esk, note, owner.ekPub)
        assertEquals(177, ct.size)
        assertEquals(v.getString("note_ct"), Vectors.hex(ct))
        val cm = note.cm(owner.ownerPk)
        assertEquals(note, NoteCipher.tryDecryptBlind(ct, cm, "uerth", 1_234_567, ek, owner.ownerPk))
    }

    @Test
    fun v2IsBoundByTheCmCheck() {
        val ct = NoteCipher.encryptBlindWith(esk, note, owner.ekPub)
        val cm = note.cm(owner.ownerPk)
        // Another published value or asset, another note's cm, another key, a tampered body.
        assertNull(NoteCipher.tryDecryptBlind(ct, cm, "uerth", 1_234_568, ek, owner.ownerPk))
        assertNull(NoteCipher.tryDecryptBlind(ct, cm, "uanml", 1_234_567, ek, owner.ownerPk))
        assertNull(NoteCipher.tryDecryptBlind(ct, Fr.ONE, "uerth", 1_234_567, ek, owner.ownerPk))
        assertNull(NoteCipher.tryDecryptBlind(ct, cm, "uerth", 1_234_567, X25519PrivateKeyParameters(ByteArray(32) { 9 }, 0), owner.ownerPk))
        val bad = ct.copyOf().also { it[100] = (it[100].toInt() xor 1).toByte() }
        assertNull(NoteCipher.tryDecryptBlind(bad, cm, "uerth", 1_234_567, ek, owner.ownerPk))
        // v1 and v2 never open as each other.
        assertNull(NoteCipher.tryDecryptBlind(NoteCipher.encryptWith(esk, note, owner), cm, "uerth", 1_234_567, ek, owner.ownerPk))
    }

    @Test
    fun walletStakeNoteMatchesItsGolden() {
        val v = Vectors.json.getJSONObject("blind")
        assertEquals(v.getString("wallet_stake_ciphertext_bytes"), NoteCipher.STAKE_CIPHERTEXT_BYTES.toString())
        val asset = Privacy.assetId(Vectors.json.getString("derth_denom"))
        val plain = NoteCipher.StakeOpening(asset, 1_800_000, Fr.of(11), Fr.of(13))
        val cm = plain.cm(owner.ownerPk)
        assertEquals(v.getString("stake_cm_derth_1800000"), cm.toHex())
        val ct = NoteCipher.encryptStakeWith(esk, plain, owner.ekPub, cm)
        assertEquals(201, ct.size)
        assertEquals(plain, NoteCipher.tryDecryptStake(ct, cm, ek, owner.ownerPk))

        val labelled = plain.copy(label = network.erth.wallet.privacy.note.StakeLabel(Fr.of(0x4d4b), 1000, 200))
        val lcm = labelled.cm(owner.ownerPk)
        assertEquals(v.getString("stake_cm_derth_1800000_labelled"), lcm.toHex())
        val lct = NoteCipher.encryptStakeWith(esk, labelled, owner.ekPub, lcm)
        assertEquals(201, lct.size)
        assertEquals(labelled, NoteCipher.tryDecryptStake(lct, lcm, ek, owner.ownerPk))
        // The label is bound by the cm: the same body under the unlabelled cm opens as nothing.
        assertNull(NoteCipher.tryDecryptStake(lct, cm, ek, owner.ownerPk))
        assertNull(NoteCipher.tryDecryptStake(ct, cm, X25519PrivateKeyParameters(ByteArray(32) { 9 }, 0), owner.ownerPk))
        val bad = ct.copyOf().also { it[150] = (it[150].toInt() xor 1).toByte() }
        assertNull(NoteCipher.tryDecryptStake(bad, cm, ek, owner.ownerPk))
        // A v2 pool ciphertext never opens as a stake note (another length and salt).
        assertNull(NoteCipher.tryDecryptStake(NoteCipher.encryptBlindWith(esk, note, owner.ekPub), cm, ek, owner.ownerPk))
    }
}
