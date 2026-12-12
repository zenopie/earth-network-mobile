package network.erth.wallet.privacy.sync

import network.erth.wallet.privacy.handles.Handles
import network.erth.wallet.privacy.note.NoteCipher
import network.erth.wallet.privacy.zk.Fr
import network.erth.wallet.privacy.zk.Privacy
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.security.MessageDigest

/**
 * Registration and state-record memo codecs, parsers and state appliers
 * (PRIVACY_FORMATS.md §6), delegated from [WalletSync.Companion].
 */
internal object SyncMemos {
    /** Entries of a recorded split: (option uvarint, percent u8)..., zero padded. */
    private const val SPLIT_AT = 8

    fun regTag(nk: Fr, dscKey: Fr, builtAt: Long, generation: Int = 0): ByteArray =
        (if (generation == 0) Privacy.h(Privacy.TAG_RECTAG, nk, dscKey, Privacy.u64(builtAt))
        else Privacy.h(Privacy.TAG_RECTAG, nk, dscKey, Privacy.u64(builtAt), Privacy.u64(generation.toLong())))
            .toBytes().copyOf(WalletSync.REG_TAG_BYTES)

    fun regMemo(nk: Fr, dscKey: Fr, country: String, builtAt: Long, generation: Int = 0): ByteArray {
        val b = ByteBuffer.allocate(NoteCipher.MEMO_BYTES)
        b.put(WalletSync.REG_MAGIC)
        val c = country.uppercase().takeIf { it.length == 2 && it.all { ch -> ch in 'A'..'Z' } }
        b.put(c?.toByteArray(Charsets.US_ASCII) ?: ByteArray(2))
        b.putLong(builtAt)
        b.put(dscKey.toBytes())
        b.put(regTag(nk, dscKey, builtAt, generation))
        return b.array()
    }

    fun parseRegMemo(nk: Fr, memo: ByteArray, maxGeneration: Int = 0): WalletSync.Companion.RegMemo? {
        val m = memo.copyOf(NoteCipher.MEMO_BYTES)
        if (!m.copyOf(3).contentEquals(WalletSync.REG_MAGIC)) return null
        val b = ByteBuffer.wrap(m, 3, m.size - 3)
        val c = ByteArray(2).also { b.get(it) }
        val country = when {
            c.all { it.toInt() == 0 } -> ""
            c.all { it in 'A'.code.toByte()..'Z'.code.toByte() } -> String(c, Charsets.US_ASCII)
            else -> return null
        }
        val builtAt = b.long
        val dsc = runCatching { Fr.fromBytes(ByteArray(32).also { b.get(it) }) }.getOrNull() ?: return null
        val tag = ByteArray(WalletSync.REG_TAG_BYTES).also { b.get(it) }
        if (m.copyOfRange(3 + 2 + 8 + 32 + WalletSync.REG_TAG_BYTES, m.size).any { it.toInt() != 0 }) return null
        val g = (0..maxGeneration).firstOrNull { MessageDigest.isEqual(tag, regTag(nk, dsc, builtAt, it)) } ?: return null
        return WalletSync.Companion.RegMemo(dsc, country, builtAt, g)
    }

    private fun stateTag(nk: Fr, body: ByteArray, generation: Int): ByteArray {
        val b = Privacy.bytes(body.copyOf(WalletSync.STATE_TAG_AT))
        return (if (generation == 0) Privacy.h(Privacy.TAG_STATETAG, nk, b)
        else Privacy.h(Privacy.TAG_STATETAG, nk, b, Privacy.u64(generation.toLong())))
            .toBytes().copyOf(WalletSync.REG_TAG_BYTES)
    }

    private fun sealState(nk: Fr, body: ByteArray, generation: Int): ByteArray {
        val m = body.copyOf(NoteCipher.MEMO_BYTES)
        stateTag(nk, m, generation).copyInto(m, WalletSync.STATE_TAG_AT)
        return m
    }

    fun handleMemo(nk: Fr, kind: Int, handle: String = "", generation: Int = 0): ByteArray {
        require(kind in WalletSync.RECORD_HOLDS..WalletSync.RECORD_MOVED_OUT)
        require(if (kind == WalletSync.RECORD_HOLDS) Handles.valid(handle) else handle.isEmpty())
        val b = ByteArray(WalletSync.STATE_TAG_AT)
        WalletSync.HANDLE_MAGIC.copyInto(b)
        b[3] = kind.toByte()
        handle.toByteArray(Charsets.US_ASCII).copyInto(b, 4)
        return sealState(nk, b, generation)
    }

    fun caretakerMemo(nk: Fr, kind: Int, expiresAt: Long = 0, split: Map<Long, Long> = emptyMap(), generation: Int = 0): ByteArray {
        require(kind in WalletSync.RECORD_HOLDS..WalletSync.RECORD_MOVED_OUT)
        val b = ByteArray(WalletSync.STATE_TAG_AT)
        WalletSync.CARETAKER_MAGIC.copyInto(b)
        var k = kind
        if (kind == WalletSync.RECORD_HOLDS) {
            ByteBuffer.wrap(b, 4, 4).putInt(expiresAt.coerceIn(1, 0xffffffffL).toInt())
            val entries = ByteArrayOutputStream()
            var fits = split.isNotEmpty() && split.size <= WalletSync.MAX_SPLIT_OPTIONS
            for ((option, percent) in split.toSortedMap()) {
                if (option < 0 || percent !in 1..100) fits = false
                var v = option
                while (v >= 0x80) { entries.write(((v and 0x7f) or 0x80).toInt()); v = v ushr 7 }
                entries.write(v.toInt())
                entries.write(percent.toInt())
            }
            val e = entries.toByteArray()
            if (!fits || e.size > WalletSync.STATE_TAG_AT - SPLIT_AT) k = kind or WalletSync.SPLIT_UNRECORDED
            else e.copyInto(b, SPLIT_AT)
        }
        b[3] = k.toByte()
        return sealState(nk, b, generation)
    }

    fun parseStateMemo(nk: Fr, memo: ByteArray, maxGeneration: Int = 0): WalletSync.Companion.StateRecord? {
        val m = memo.copyOf(NoteCipher.MEMO_BYTES)
        val head = m.copyOf(3)
        val isHandle = head.contentEquals(WalletSync.HANDLE_MAGIC)
        if (!isHandle && !head.contentEquals(WalletSync.CARETAKER_MAGIC)) return null
        val tag = m.copyOfRange(WalletSync.STATE_TAG_AT, WalletSync.STATE_TAG_AT + WalletSync.REG_TAG_BYTES)
        val g = (0..maxGeneration).firstOrNull { MessageDigest.isEqual(tag, stateTag(nk, m, it)) } ?: return null
        return parseStateBody(m, isHandle)?.let {
            when (it) {
                is WalletSync.Companion.StateRecord.Handle -> it.copy(generation = g)
                is WalletSync.Companion.StateRecord.Caretaker -> it.copy(generation = g)
            }
        }
    }

    private fun parseStateBody(m: ByteArray, isHandle: Boolean): WalletSync.Companion.StateRecord? {
        if (m.copyOfRange(WalletSync.STATE_TAG_AT + WalletSync.REG_TAG_BYTES, m.size).any { it.toInt() != 0 }) return null
        val kind = m[3].toInt() and 0xff
        if (isHandle) {
            if (kind !in WalletSync.RECORD_HOLDS..WalletSync.RECORD_MOVED_OUT) return null
            val raw = m.copyOfRange(4, 36)
            if (m.copyOfRange(36, WalletSync.STATE_TAG_AT).any { it.toInt() != 0 }) return null
            val len = raw.indexOfFirst { it.toInt() == 0 }.let { if (it < 0) raw.size else it }
            if (raw.copyOfRange(len, raw.size).any { it.toInt() != 0 }) return null
            val h = String(raw, 0, len, Charsets.US_ASCII)
            if (if (kind == WalletSync.RECORD_HOLDS) !Handles.valid(h) else h.isNotEmpty()) return null
            return WalletSync.Companion.StateRecord.Handle(kind, h)
        }
        val base = kind and WalletSync.SPLIT_UNRECORDED.inv()
        if (base !in WalletSync.RECORD_HOLDS..WalletSync.RECORD_MOVED_OUT || (kind != base && base != WalletSync.RECORD_HOLDS)) return null
        val exp = ByteBuffer.wrap(m, 4, 4).int.toLong() and 0xffffffffL
        val entries = m.copyOfRange(SPLIT_AT, WalletSync.STATE_TAG_AT)
        if (base != WalletSync.RECORD_HOLDS) {
            if (exp != 0L || entries.any { it.toInt() != 0 }) return null
            return WalletSync.Companion.StateRecord.Caretaker(base, 0, emptyMap())
        }
        if (exp == 0L) return null
        if (kind != base) {
            if (entries.any { it.toInt() != 0 }) return null
            return WalletSync.Companion.StateRecord.Caretaker(base, exp, null)
        }
        val split = LinkedHashMap<Long, Long>()
        var i = 0
        var sum = 0L
        while (i < entries.size && entries.copyOfRange(i, entries.size).any { it.toInt() != 0 }) {
            var v = 0L
            var shift = 0
            while (true) {
                if (i >= entries.size || shift > 56) return null
                val byte = entries[i++].toInt() and 0xff
                v = v or ((byte and 0x7f).toLong() shl shift)
                if (byte < 0x80) break
                shift += 7
            }
            if (i >= entries.size || v < 0) return null
            val pct = (entries[i++].toInt() and 0xff).toLong()
            if (pct !in 1L..100L || split.containsKey(v)) return null
            split[v] = pct; sum += pct
        }
        if (split.isEmpty() || split.size > WalletSync.MAX_SPLIT_OPTIONS || sum != 100L) return null
        return WalletSync.Companion.StateRecord.Caretaker(base, exp, split)
    }

    fun applyStateRecord(st: PrivacyState, position: Long, height: Long, rec: WalletSync.Companion.StateRecord, now: Long) {
        if (height in st.voidRecordHeights) return
        st.actAs(rec.generation)
        val s = st.slot(rec.generation)
        when (rec) {
            is WalletSync.Companion.StateRecord.Handle -> {
                if (position <= s.handleRecordPos) return
                s.handleRecordPos = position
                when (rec.kind) {
                    WalletSync.RECORD_HOLDS -> if (!s.handleMovedOut) s.handle = rec.handle
                    WalletSync.RECORD_NONE -> s.handle = ""
                    WalletSync.RECORD_MOVED_OUT -> { s.handle = ""; s.handleMovedOut = true }
                }
                s.handleSetAt = now
                settleMoves(s, PendingMove.HANDLE, rec.kind) { it.handle == rec.handle }
            }
            is WalletSync.Companion.StateRecord.Caretaker -> {
                if (position <= s.caretakerRecordPos) return
                s.caretakerRecordPos = position
                when (rec.kind) {
                    WalletSync.RECORD_HOLDS -> if (!s.caretakerMovedOut) {
                        val exp = minOf(rec.expiresAt, Handles.satAdd(now, Handles.MAX_AHEAD_SECONDS))
                        val same = rec.split != null && rec.split == s.caretakerSplit
                        s.caretakerExpiresAt = if (same && s.caretakerExpiresAt > exp) s.caretakerExpiresAt else exp
                        s.caretakerSplit = rec.split ?: emptyMap()
                        s.caretakerSplitUnknown = rec.split == null
                    }
                    else -> {
                        s.caretakerSplit = emptyMap(); s.caretakerExpiresAt = 0; s.caretakerSplitUnknown = false
                        if (rec.kind == WalletSync.RECORD_MOVED_OUT) s.caretakerMovedOut = true
                    }
                }
                settleMoves(s, PendingMove.CARETAKER, rec.kind) { true }
            }
        }
    }

    private fun settleMoves(s: IdentitySlot, kind: String, recordKind: Int, matches: (PendingMove) -> Boolean) {
        val incoming = when (recordKind) {
            WalletSync.RECORD_HOLDS -> true
            WalletSync.RECORD_MOVED_OUT -> false
            else -> return
        }
        s.pendingMoves.replaceAll { if (it.kind == kind && it.incoming == incoming && matches(it)) it.copy(confirmed = true) else it }
        if (!incoming && s.switchTarget.isEmpty()) {
            s.pendingMoves.firstOrNull { !it.incoming && it.confirmed && it.target.isNotEmpty() }?.let { s.switchTarget = it.target }
        }
        s.pendingMoves.removeAll { it.confirmed && (it.incoming || it.recorded) }
    }
}
