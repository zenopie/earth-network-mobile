package network.erth.wallet.crypto

/**
 * Minimal Bech32 codec with convertBits helper (BIP-0173).
 * Supports lowercase HRP only.
 */
object Bech32 {

    private const val CHARSET = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
    private val GENERATORS = intArrayOf(
        0x3b6a57b2,
        0x26508e6d,
        0x1ea119fa,
        0x3d4233dd,
        0x2a1462b3
    )

    fun encode(hrp: String?, data: ByteArray?): String {
        require(!hrp.isNullOrEmpty()) { "hrp required" }
        requireNotNull(data) { "data required" }

        val hrpLower = hrp.lowercase()
        val checksum = createChecksum(hrpLower, data)
        val combined = ByteArray(data.size + checksum.size)
        System.arraycopy(data, 0, combined, 0, data.size)
        System.arraycopy(checksum, 0, combined, data.size, checksum.size)

        val sb = StringBuilder(hrpLower.length + 1 + combined.size)
        sb.append(hrpLower)
        sb.append('1')
        for (b in combined) {
            require((b.toInt() and 0xFF) < CHARSET.length) { "data value out of range" }
            sb.append(CHARSET[b.toInt()])
        }
        return sb.toString()
    }

    private fun hrpExpand(hrp: String): ByteArray {
        val len = hrp.length
        val ret = ByteArray(len * 2 + 1)
        for (i in 0 until len) {
            ret[i] = (hrp[i].code shr 5).toByte()
        }
        ret[len] = 0
        for (i in 0 until len) {
            ret[len + 1 + i] = (hrp[i].code and 0x1f).toByte()
        }
        return ret
    }

    private fun polymod(values: ByteArray): Int {
        var chk = 1
        for (v in values) {
            val top = chk ushr 25
            chk = (chk and 0x1ffffff) shl 5 xor (v.toInt() and 0xff)
            for (i in 0 until 5) {
                if (((top shr i) and 1) == 1) {
                    chk = chk xor GENERATORS[i]
                }
            }
        }
        return chk
    }

    private fun createChecksum(hrp: String, data: ByteArray): ByteArray {
        val hrpExp = hrpExpand(hrp)
        val values = ByteArray(hrpExp.size + data.size + 6)
        System.arraycopy(hrpExp, 0, values, 0, hrpExp.size)
        System.arraycopy(data, 0, values, hrpExp.size, data.size)
        values.fill(0, hrpExp.size + data.size, values.size)
        val mod = polymod(values) xor 1
        val ret = ByteArray(6)
        for (i in 0 until 6) {
            ret[i] = ((mod shr (5 * (5 - i))) and 31).toByte()
        }
        return ret
    }

    /**
     * Convert groups of bits. For Bech32, fromBits=8, toBits=5 with padding.
     * Ported from reference implementation.
     */
    fun convertBits(data: ByteArray, fromBits: Int, toBits: Int, pad: Boolean): ByteArray {
        var acc = 0
        var bits = 0
        val maxv = (1 shl toBits) - 1
        val maxAcc = (1 shl (fromBits + toBits - 1)) - 1

        val ret = mutableListOf<Byte>()
        for (value in data) {
            val b = value.toInt() and 0xFF
            require((b ushr fromBits) == 0) { "input value out of range" }
            acc = ((acc shl fromBits) or b) and maxAcc
            bits += fromBits
            while (bits >= toBits) {
                bits -= toBits
                ret.add(((acc shr bits) and maxv).toByte())
            }
        }
        if (pad) {
            if (bits > 0) {
                ret.add(((acc shl (toBits - bits)) and maxv).toByte())
            }
        } else if (bits >= fromBits || ((acc shl (toBits - bits)) and maxv) != 0) {
            throw IllegalArgumentException("Could not convert bits without padding")
        }

        return ret.toByteArray()
    }

    /** Decoded bech32 string with its verified lowercase HRP and payload bytes. */
    data class Decoded(val hrp: String, val data: ByteArray) {
        override fun equals(other: Any?): Boolean =
            this === other || (other is Decoded && hrp == other.hrp && data.contentEquals(other.data))

        override fun hashCode(): Int = 31 * hrp.hashCode() + data.contentHashCode()
    }

    /**
     * Decodes a bech32 address to its HRP and payload bytes, verifying the checksum.
     */
    fun decodeWithHrp(addr: String): Decoded {
        require(addr == addr.lowercase()) { "bech32 must be lowercase" }
        val sep = addr.lastIndexOf('1')
        require(sep >= 1 && sep + 7 <= addr.length) { "malformed bech32: no separator" }

        val hrp = addr.substring(0, sep)
        for (c in hrp) {
            require(c.code in 33..126) { "invalid bech32 hrp character" }
        }
        val dataPart = addr.substring(sep + 1)
        val data = ByteArray(dataPart.length)
        for (i in dataPart.indices) {
            val v = CHARSET.indexOf(dataPart[i])
            require(v >= 0) { "invalid bech32 character '${dataPart[i]}'" }
            data[i] = v.toByte()
        }

        val values = hrpExpand(hrp) + data
        require(polymod(values) == 1) { "bad bech32 checksum" }

        // Drop the 6-character checksum, then 5-bit groups back to bytes. No
        // padding on the way back: convertBits(pad = false) rejects a payload
        // whose leftover bits are non-zero, which is what makes a truncated
        // address fail rather than silently decode short.
        return Decoded(hrp, convertBits(data.copyOfRange(0, data.size - 6), 5, 8, false))
    }

    /**
     * Decodes a bech32 address to its payload bytes, verifying the checksum.
     *
     * Private msgs carry raw address bytes (an unshield's receiver, a module
     * account check), not the bech32 string the rest of the app passes
     * around, and a wrong address does not fail loudly, so the checksum is
     * verified rather than assumed.
     */
    fun decode(addr: String): ByteArray = decodeWithHrp(addr).data
}
