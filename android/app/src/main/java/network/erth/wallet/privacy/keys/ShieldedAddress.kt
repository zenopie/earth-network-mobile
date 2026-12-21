package network.erth.wallet.privacy.keys

import network.erth.wallet.privacy.zk.Fr
import network.erth.wallet.privacy.zk.Grumpkin
import network.erth.wallet.privacy.zk.Privacy
import org.bouncycastle.crypto.params.X25519PrivateKeyParameters

/**
 * A shielded address: what a sender needs to pay a note to its owner,
 * owner_pk (the note's pc commits to it) and ek_pub (the note's ciphertext is
 * encrypted to it).
 *
 * Canonical encoding (shared with chain zk/privacy and the web app):
 *
 *     bech32m( hrp "erthz", 8-to-5-bit( 0x01 || owner_pk (32, BE, < p) || ek_pub (32) ) )
 *
 * 65 payload bytes, so 116 characters, past BIP-173's 90-character cap (the
 * cap exists for error-location guarantees; the checksum still detects
 * errors, as with Zcash unified addresses). Unknown versions, any other
 * length and a non-canonical owner_pk are refused.
 */
data class ShieldedAddress(val ownerPk: Fr, val ekPub: ByteArray) {
    init { require(ekPub.size == 32) { "ek_pub is 32 bytes" } }

    /** The 65 payload bytes. */
    fun payload(): ByteArray = byteArrayOf(VERSION) + ownerPk.toBytes() + ekPub

    fun encode(): String = Bech32m.encode(HRP, convertBits(payload(), 8, 5, true))

    override fun toString(): String = encode()
    override fun equals(other: Any?): Boolean =
        other is ShieldedAddress && ownerPk == other.ownerPk && ekPub.contentEquals(other.ekPub)
    override fun hashCode(): Int = ownerPk.hashCode() * 31 + ekPub.contentHashCode()

    companion object {
        const val HRP = "erthz"
        const val VERSION: Byte = 1
        const val PAYLOAD_BYTES = 65

        fun decode(s: String): ShieldedAddress {
            val (hrp, data) = Bech32m.decode(s.trim())
            require(hrp == HRP) { "not a shielded earth address" }
            val payload = convertBits(data, 5, 8, false)
            require(payload.size == PAYLOAD_BYTES) { "bad shielded address length" }
            require(payload[0] == VERSION) { "unknown shielded address version" }
            return ShieldedAddress(Fr.fromBytes(payload.copyOfRange(1, 33)), payload.copyOfRange(33, 65))
        }

        fun isShielded(s: String): Boolean = runCatching { decode(s) }.isSuccess

        internal fun convertBits(data: ByteArray, from: Int, to: Int, pad: Boolean): ByteArray {
            var acc = 0
            var bits = 0
            val out = ArrayList<Byte>()
            val maxv = (1 shl to) - 1
            for (b in data) {
                val v = b.toInt() and 0xff
                require(v ushr from == 0) { "invalid data" }
                acc = ((acc shl from) or v) and 0xffff
                bits += from
                while (bits >= to) {
                    bits -= to
                    out.add(((acc ushr bits) and maxv).toByte())
                }
            }
            if (pad) {
                if (bits > 0) out.add(((acc shl (to - bits)) and maxv).toByte())
            } else {
                require(bits < from && ((acc shl (to - bits)) and maxv) == 0) { "invalid padding" }
            }
            return out.toByteArray()
        }
    }
}

/** BIP-350 bech32m, lowercase, without BIP-173's 90-character cap. */
// ---- Orchard-grade Viewing Keys (FVK / IVK / OVK) & Per-Tx Payment Disclosure ----

/**
 * Full Viewing Key (`erthfvk1...`): grants full read-only visibility
 * (incoming notes, spends via nullifiers, outgoing notes via ovk, address
 * derivation) WITHOUT spend authority (`ask`).
 *
 * Payload (161 bytes): `0x01 || ak_x(32) || ak_y(32) || nk(32) || ek(32) || ovk(32)`.
 */
data class FullViewingKey(val ak: Grumpkin.Point, val nk: Fr, val ek: ByteArray, val ovk: ByteArray) {
    init {
        require(ak.isOnCurve() && !ak.isInfinity) { "ak must be a non-infinity Grumpkin point" }
        require(ek.size == 32 && ovk.size == 32) { "bad full viewing key length" }
    }

    val ownerPk: Fr get() = Privacy.ownerPk(ak, nk)

    val incoming: IncomingViewingKey get() = IncomingViewingKey(ownerPk, ek.copyOf())

    val outgoing: OutgoingViewingKey get() = OutgoingViewingKey(ovk.copyOf())

    fun address(): ShieldedAddress {
        val pub = X25519PrivateKeyParameters(ek, 0).generatePublicKey().encoded
        return ShieldedAddress(ownerPk, pub)
    }

    fun payload(): ByteArray = byteArrayOf(VERSION) + ak.x.toBytes() + ak.y.toBytes() + nk.toBytes() + ek + ovk

    fun encode(): String = Bech32m.encode(HRP, ShieldedAddress.convertBits(payload(), 8, 5, true))

    override fun toString(): String = encode()

    override fun equals(other: Any?): Boolean =
        other is FullViewingKey && ak == other.ak && nk == other.nk && ek.contentEquals(other.ek) && ovk.contentEquals(other.ovk)

    override fun hashCode(): Int {
        var r = ak.hashCode()
        r = 31 * r + nk.hashCode()
        r = 31 * r + ek.contentHashCode()
        r = 31 * r + ovk.contentHashCode()
        return r
    }

    companion object {
        const val HRP = "erthfvk"
        const val VERSION: Byte = 1
        const val PAYLOAD_BYTES = 161

        fun decode(s: String): FullViewingKey {
            val (hrp, data) = Bech32m.decode(s.trim())
            require(hrp == HRP) { "not a full viewing key" }
            val payload = ShieldedAddress.convertBits(data, 5, 8, false)
            require(payload.size == PAYLOAD_BYTES) { "bad full viewing key length" }
            require(payload[0] == VERSION) { "unknown full viewing key version" }
            val ak = Grumpkin.Point(Fr.fromBytes(payload.copyOfRange(1, 33)), Fr.fromBytes(payload.copyOfRange(33, 65)))
            val nk = Fr.fromBytes(payload.copyOfRange(65, 97))
            return FullViewingKey(ak, nk, payload.copyOfRange(97, 129), payload.copyOfRange(129, 161))
        }
    }
}

/**
 * Incoming Viewing Key (`erthivk1...`): detects incoming notes and derives
 * `erthz1...` without exposing `nk` (cannot link spends) or `ovk`.
 *
 * Payload (65 bytes): `0x01 || owner_pk(32) || ek(32)`.
 */
data class IncomingViewingKey(val ownerPk: Fr, val ek: ByteArray) {
    init {
        require(ek.size == 32) { "ek is 32 bytes" }
    }

    fun address(): ShieldedAddress {
        val pub = X25519PrivateKeyParameters(ek, 0).generatePublicKey().encoded
        return ShieldedAddress(ownerPk, pub)
    }

    fun payload(): ByteArray = byteArrayOf(VERSION) + ownerPk.toBytes() + ek

    fun encode(): String = Bech32m.encode(HRP, ShieldedAddress.convertBits(payload(), 8, 5, true))

    override fun toString(): String = encode()

    override fun equals(other: Any?): Boolean =
        other is IncomingViewingKey && ownerPk == other.ownerPk && ek.contentEquals(other.ek)

    override fun hashCode(): Int = ownerPk.hashCode() * 31 + ek.contentHashCode()

    companion object {
        const val HRP = "erthivk"
        const val VERSION: Byte = 1
        const val PAYLOAD_BYTES = 65

        fun decode(s: String): IncomingViewingKey {
            val (hrp, data) = Bech32m.decode(s.trim())
            require(hrp == HRP) { "not an incoming viewing key" }
            val payload = ShieldedAddress.convertBits(data, 5, 8, false)
            require(payload.size == PAYLOAD_BYTES) { "bad incoming viewing key length" }
            require(payload[0] == VERSION) { "unknown incoming viewing key version" }
            return IncomingViewingKey(Fr.fromBytes(payload.copyOfRange(1, 33)), payload.copyOfRange(33, 65))
        }
    }
}

/**
 * Outgoing Viewing Key (`erthovk1...`): recovers sent notes via Action.out_ciphertext.
 *
 * Payload (33 bytes): `0x01 || ovk(32)`.
 */
data class OutgoingViewingKey(val ovk: ByteArray) {
    init {
        require(ovk.size == 32) { "ovk is 32 bytes" }
    }

    fun payload(): ByteArray = byteArrayOf(VERSION) + ovk

    fun encode(): String = Bech32m.encode(HRP, ShieldedAddress.convertBits(payload(), 8, 5, true))

    override fun toString(): String = encode()

    override fun equals(other: Any?): Boolean =
        other is OutgoingViewingKey && ovk.contentEquals(other.ovk)

    override fun hashCode(): Int = ovk.contentHashCode()

    companion object {
        const val HRP = "erthovk"
        const val VERSION: Byte = 1
        const val PAYLOAD_BYTES = 33

        fun decode(s: String): OutgoingViewingKey {
            val (hrp, data) = Bech32m.decode(s.trim())
            require(hrp == HRP) { "not an outgoing viewing key" }
            val payload = ShieldedAddress.convertBits(data, 5, 8, false)
            require(payload.size == PAYLOAD_BYTES) { "bad outgoing viewing key length" }
            require(payload[0] == VERSION) { "unknown outgoing viewing key version" }
            return OutgoingViewingKey(payload.copyOfRange(1, 33))
        }
    }
}

/**
 * Per-Transaction Payment Disclosure (`erthpay1...`): proves a single shielded
 * payment `(txHash, actionIdx)` to [recipient] by disclosing only that output's
 * ephemeral secret [esk], without revealing any viewing key.
 *
 * Payload (132 bytes): `0x01 || tx_hash(32) || action_idx(u16 BE) || recipient.payload(65) || esk(32)`.
 */
data class PaymentDisclosure(val txHash: ByteArray, val actionIdx: Int, val recipient: ShieldedAddress, val esk: ByteArray) {
    init {
        require(txHash.size == 32 && esk.size == 32) { "bad payment disclosure length" }
        require(actionIdx in 0..0xffff) { "action_idx is a u16" }
    }

    fun payload(): ByteArray =
        byteArrayOf(VERSION) + txHash + byteArrayOf(((actionIdx ushr 8) and 0xff).toByte(), (actionIdx and 0xff).toByte()) +
            recipient.payload() + esk

    fun encode(): String = Bech32m.encode(HRP, ShieldedAddress.convertBits(payload(), 8, 5, true))

    override fun toString(): String = encode()

    override fun equals(other: Any?): Boolean =
        other is PaymentDisclosure && txHash.contentEquals(other.txHash) && actionIdx == other.actionIdx &&
            recipient == other.recipient && esk.contentEquals(other.esk)

    override fun hashCode(): Int {
        var r = txHash.contentHashCode()
        r = 31 * r + actionIdx
        r = 31 * r + recipient.hashCode()
        r = 31 * r + esk.contentHashCode()
        return r
    }

    companion object {
        const val HRP = "erthpay"
        const val VERSION: Byte = 1
        const val PAYLOAD_BYTES = 132

        fun decode(s: String): PaymentDisclosure {
            val (hrp, data) = Bech32m.decode(s.trim())
            require(hrp == HRP) { "not a payment disclosure" }
            val payload = ShieldedAddress.convertBits(data, 5, 8, false)
            require(payload.size == PAYLOAD_BYTES) { "bad payment disclosure length" }
            require(payload[0] == VERSION) { "unknown payment disclosure version" }
            require(payload[35] == ShieldedAddress.VERSION) { "unknown shielded address version" }
            val txHash = payload.copyOfRange(1, 33)
            val actionIdx = ((payload[33].toInt() and 0xff) shl 8) or (payload[34].toInt() and 0xff)
            val ownerPk = Fr.fromBytes(payload.copyOfRange(36, 68))
            val recipient = ShieldedAddress(ownerPk, payload.copyOfRange(68, 100))
            val esk = payload.copyOfRange(100, 132)
            return PaymentDisclosure(txHash, actionIdx, recipient, esk)
        }
    }
}

/** BIP-350 bech32m, lowercase, without BIP-173's 90-character cap. */
internal object Bech32m {
    private const val CHARSET = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
    private const val CONST = 0x2bc830a3
    private val GEN = intArrayOf(0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3)

    private fun polymod(values: IntArray): Int {
        var chk = 1
        for (v in values) {
            val top = chk ushr 25
            chk = ((chk and 0x1ffffff) shl 5) xor v
            for (i in 0 until 5) if ((top ushr i) and 1 == 1) chk = chk xor GEN[i]
        }
        return chk
    }

    private fun hrpExpand(hrp: String): IntArray =
        (hrp.map { it.code ushr 5 } + 0 + hrp.map { it.code and 31 }).toIntArray()

    fun encode(hrp: String, data: ByteArray): String {
        val d = data.map { it.toInt() }.toIntArray()
        val mod = polymod(hrpExpand(hrp) + d + IntArray(6)) xor CONST
        val sb = StringBuilder(hrp).append('1')
        d.forEach { sb.append(CHARSET[it]) }
        for (i in 0 until 6) sb.append(CHARSET[(mod ushr (5 * (5 - i))) and 31])
        return sb.toString()
    }

    fun decode(s: String): Pair<String, ByteArray> {
        require(s == s.lowercase() || s == s.uppercase()) { "mixed case" }
        val str = s.lowercase()
        val pos = str.lastIndexOf('1')
        require(pos >= 1 && pos + 7 <= str.length) { "malformed bech32m" }
        val hrp = str.substring(0, pos)
        val d = str.substring(pos + 1).map { c -> CHARSET.indexOf(c).also { require(it >= 0) { "bad character" } } }.toIntArray()
        require(polymod(hrpExpand(hrp) + d) == CONST) { "bad checksum" }
        return hrp to d.copyOf(d.size - 6).map { it.toByte() }.toByteArray()
    }
}
