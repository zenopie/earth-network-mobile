package network.erth.wallet.privacy.sync

import java.io.IOException
import network.erth.wallet.privacy.OutgoingNote
import network.erth.wallet.privacy.PrivateActivity
import network.erth.wallet.privacy.Vintages
import network.erth.wallet.privacy.keys.PrivacyKeys
import network.erth.wallet.privacy.note.AssetDenoms
import network.erth.wallet.privacy.note.Denoms
import network.erth.wallet.privacy.note.NoteCipher
import network.erth.wallet.privacy.note.NoteOrigin
import network.erth.wallet.privacy.note.NotePlaintext
import network.erth.wallet.privacy.note.OwnedNote
import network.erth.wallet.privacy.note.OwnedStakeNote
import network.erth.wallet.privacy.tx.PrivateTxEngine
import network.erth.wallet.privacy.zk.Fr
import network.erth.wallet.privacy.zk.Privacy

/**
 * Brings a wallet's [PrivacyStore] up to the indexer's tip:
 *
 *  1. `/privacy/status`: refuse a halted indexer or another chain; a new
 *     (chain id, genesis) wipes the local data;
 *  2. every note commitment, appended to the local note tree, every
 *     ciphertext trial-decrypted with this wallet's ek (v1, or v2 against
 *     the row's public amount: one note-discovery rule, no counters), and
 *     every open note (no ciphertext: the referral note) whose owner_pk is
 *     ours checked against its cm; a split payout's rows sharing one
 *     ciphertext are each a note of their own;
 *  3. every nullifier, up to the height the notes reached;
 *  4. the stake tree the same way (every stake note is a stake proof's
 *     output, carrying the wallet's own stake ciphertext);
 *  5. every identity leaf and zeroing up to the same height; registration
 *     record notes matched to their leaf (restore), a pending registration
 *     resolved;
 *  6. the local roots checked against the indexer's latest (repeating the
 *     pass while the indexer moves) and then against the chain's own.
 *
 * Nothing is ever requested about one note or one leaf: the trees, and with
 * them this wallet's Merkle paths, are built here from the full streams.
 */
class WalletSync(
    private val indexer: PrivacyIndexer,
    private val store: PrivacyStore,
    private val keys: PrivacyKeys,
    private val chainId: String,
    private val chain: ChainRoots,
    /** The wallet's clock (unix seconds): what pending marks are stamped with. */
    private val now: () -> Long = { System.currentTimeMillis() / 1000 },
    /** Leaf hashes the record fallback search may spend this sync. */
    private val searchBudget: Long = SYNC_SEARCH_BUDGET,
    /** The most one sync (its retries included) may take before it gives up. */
    private val syncTimeoutMs: Long = SYNC_TIMEOUT_MS,
    /** A monotonic clock in milliseconds (tests pass their own). */
    private val monoMs: () -> Long = { System.nanoTime() / 1_000_000 },
    /** Draws the LCD cover set of block heights (tests pass a seeded one). */
    private val rng: java.util.Random = sampleRng,
) {
    class Inconsistent(message: String) : Exception(message)

    /** The sync ran past [SYNC_TIMEOUT_MS]: an indexer that never stops serving, or one far too slow. */
    class SyncTimeout(message: String) : java.io.IOException(message)

    private var deadline = Long.MAX_VALUE

    /** The chain's tip (LCD) every indexer height and row time this sync is bounded by. */
    private var tip: ChainTip? = null

    /** Our own tx landed but the indexer never reported its spend: what it served is not the chain's. */
    private var ownSpendMissing = false

    /**
     * The asset-id lookup, built once per sync from the
     * persisted denoms and grown as notes of our own name new ones.
     */
    private var assetDenoms = AssetDenoms()

    /** Whether this sync has read the chain's asset list (at most once a sync, and only when a note of ours needs it). */
    private var chainAssetsRead = false
    private var validatorsRead = false

    private fun readTip(): ChainTip =
        (runCatching { chain.latestBlock() }.getOrNull() ?: throw java.io.IOException("the node did not say its latest height; nothing was synced"))
            .also { tip = it }

    /**
     * [h], an indexer's height (a row's, a cursor, a synced_height), at most
     * the chain's tip plus [TIP_SLACK]: past it the tip is read
     * again once (the chain moved), then the page is Inconsistent.
     */
    private fun bounded(name: String, h: Long): Long {
        if (h < 0) throw Inconsistent("the indexer's $name height $h")
        val t = tip ?: readTip()
        if (h <= t.height + TIP_SLACK) return h
        if (h <= readTip().height + TIP_SLACK) return h
        throw Inconsistent("the indexer's $name height $h is past the chain's tip ${tip?.height}")
    }

    /** A height page's heights and cursors, bounded by the tip. */
    private fun bounded(name: String, page: HeightPage<*>) {
        bounded("$name synced", page.syncedHeight)
        bounded("$name next", maxOf(0L, page.nextHeight - 1))
        page.blocks.forEach { bounded(name, it.first) }
    }

    /** The latest block time an indexer row may carry: the tip's (or, unknown, the wallet's clock) plus [TIME_SLACK]. */
    private fun maxTime(): Long = (tip?.time ?: now()).let { if (it > Long.MAX_VALUE - TIME_SLACK) Long.MAX_VALUE else it + TIME_SLACK }

    /** Whether [t] can be a block time of this chain: never 0, never before [MIN_BLOCK_TIME], never past the tip. */
    private fun timeOk(t: Long): Boolean = t in MIN_BLOCK_TIME..maxTime()

    private fun tick() {
        if (monoMs() > deadline) throw SyncTimeout("the privacy sync did not finish in ${syncTimeoutMs / 1000}s")
    }

    /** A uniform sample of up to [n] of everything offered (reservoir): nothing about which are ours. */
    private class Reservoir(private val n: Int) {
        val items = ArrayList<Fr>()
        private var seen = 0L
        fun offer(x: Fr) {
            seen++
            if (items.size < n) items.add(x)
            else (sampleRng.nextDouble() * seen).toLong().let { j -> if (j < n) items[j.toInt()] = x }
        }
    }

    private val poolSample = Reservoir(NULLIFIER_SAMPLE)
    private val stakeSample = Reservoir(NULLIFIER_SAMPLE)

    /** The chain disagrees with what the indexer served: nothing synced is trusted. */
    class ChainMismatch(message: String) : Exception(message)

    /** The indexer names another genesis the LCD does not confirm: nothing is wiped, nothing synced. */
    class GenesisUnverified(message: String) : Exception(message)

    data class Result(
        val syncedHeight: Long,
        val newNotes: List<OwnedNote>,
        val spent: List<OwnedNote>,
        val noteRoot: Fr,
        val newStake: List<OwnedStakeNote> = emptyList(),
        val identityStatus: IdentityStatus,
        /** Whether every root matched the chain's (false: the indexer moved too fast to pin; sync again). */
        val verified: Boolean = true,
    )

    enum class IdentityStatus { NONE, LIVE, ZEROED }

    companion object {
        /**
         * The earliest suffixed vintage a stake note is looked for in before
         * the base vintage is known: earth-3's genesis month.
         */
        const val VINTAGE_FLOOR = 202611

        /** Pending marks made before txs carried a timeout_height are released after this long (wall clock). */
        const val PENDING_TIMEOUT_S = 15 * 60L

        /** One sync's time limit, its retries included. */
        const val SYNC_TIMEOUT_MS = 10 * 60 * 1000L

        /** What rootsError says while a sync has not finished. */
        const val SYNC_UNFINISHED = "unverified: the last sync did not finish; sync again"

        /** Block heights asked of the LCD with a record's own when the indexer serves no block time. */
        const val COVER_SET = 16

        /** LCD cover-set fetches a record may make. */
        const val MAX_COVER_TRIES = 3

        /**
         * The page size every stream is asked with (the backend's paging
         * rule: `limit` is 100 or 1000, a position or index cursor a
         * multiple of it). Every wallet asks for the same URLs, so a CDN keeps
         * one copy of each page.
         */
        const val PAGE_SIZE = 1000

        /** A height page never splits a block, so one block may bring more than the limit; never more than this. */
        const val MAX_HEIGHT_PAGE_ROWS = 5000

        /** The page sizes the backend serves (PRIVACY_PAGE_SIZES). */
        val PAGE_SIZES = setOf(100, 1000)

        /** The aligned page holding [cursor]: page k is positions [k*limit, (k+1)*limit). */
        fun aligned(cursor: Long, limit: Int): Long = cursor - cursor % limit

        /** Passes over the streams while the indexer keeps moving, before giving up on pinning a height. */
        private const val MAX_PASSES = 4

        /** Nullifiers of this sync's streams (pool, stake) spot-checked against the chain. */
        const val NULLIFIER_SAMPLE = 4

        /** Blocks the indexer may trail the chain by before what it served is labelled stale. */
        const val STALE_BLOCKS = 30L

        /**
         * Blocks an indexer height may run past the chain's tip as the LCD
         * reports it (the indexer's node may be a block or two ahead of the
         * LCD's). Anything further is Inconsistent: a height past
         * the tip would poison the persisted cursors for good.
         */
        const val TIP_SLACK = 10L

        /** Seconds an indexer row's block time may run past the tip's time (or the wallet's clock). */
        const val TIME_SLACK = 3_600L

        /**
         * No block time before this (2025-01-01 UTC) is the chain's: an
         * indexer row time, a record's candidate activated_at below it is
         * refused (its genesis is later still).
         */
        const val MIN_BLOCK_TIME = 1_735_689_600L

        /** Identity row heights kept (a uniform sample) to draw a record's LCD cover set from. */
        const val IDENTITY_HEIGHT_SAMPLE = 256

        private val sampleRng = java.security.SecureRandom()

        /** The largest tree position the circuits take (u32). */
        private const val MAX_POSITION = 0xffffffffL


        /** Registration record memo: "ER", version 2 (PRIVACY_FORMATS.md §6). Version 1 (untagged) is ignored. */
        val REG_MAGIC = byteArrayOf(0x45, 0x52, 0x02)

        /** Bytes of the record memo's tag. */
        const val REG_TAG_BYTES = 16

        /** A registration record: what the leaf is matched by, and the identity generation it registered. */
        data class RegMemo(val dscKey: Fr, val country: String, val builtAt: Long, val generation: Int = 0)

        fun regTag(nk: Fr, dscKey: Fr, builtAt: Long, generation: Int = 0): ByteArray =
            SyncMemos.regTag(nk, dscKey, builtAt, generation)

        fun regMemo(nk: Fr, dscKey: Fr, country: String, builtAt: Long, generation: Int = 0): ByteArray =
            SyncMemos.regMemo(nk, dscKey, country, builtAt, generation)

        fun parseRegMemo(nk: Fr, memo: ByteArray, maxGeneration: Int = 0): RegMemo? =
            SyncMemos.parseRegMemo(nk, memo, maxGeneration)

        /** State records (PRIVACY_FORMATS.md §6): "EH" handle, "EC" caretaker, version 1. */
        val HANDLE_MAGIC = byteArrayOf(0x45, 0x48, 0x01)
        val CARETAKER_MAGIC = byteArrayOf(0x45, 0x43, 0x01)

        /** The tag sits at [STATE_TAG_AT] and covers every byte before it. */
        const val STATE_TAG_AT = 48

        const val RECORD_HOLDS = 1
        /** Handle released / caretaker split cleared. */
        const val RECORD_NONE = 2
        const val RECORD_MOVED_OUT = 3
        /** OR'd into a caretaker HOLDS kind: the split did not fit the memo and is not recorded. */
        const val SPLIT_UNRECORDED = 0x80

        /** The most options a caretaker split names (x/allocation MaxVoterOptions). */
        const val MAX_SPLIT_OPTIONS = 20

        /** [generation]: the identity generation the record is about, from its tag. */
        sealed interface StateRecord {
            val generation: Int
            data class Handle(val kind: Int, val handle: String, override val generation: Int = 0) : StateRecord
            /** [split] null: held, but the split was not recorded. */
            data class Caretaker(val kind: Int, val expiresAt: Long, val split: Map<Long, Long>?, override val generation: Int = 0) : StateRecord
        }

        fun handleMemo(nk: Fr, kind: Int, handle: String = "", generation: Int = 0): ByteArray =
            SyncMemos.handleMemo(nk, kind, handle, generation)

        fun caretakerMemo(nk: Fr, kind: Int, expiresAt: Long = 0, split: Map<Long, Long> = emptyMap(), generation: Int = 0): ByteArray =
            SyncMemos.caretakerMemo(nk, kind, expiresAt, split, generation)

        fun parseStateMemo(nk: Fr, memo: ByteArray, maxGeneration: Int = 0): StateRecord? =
            SyncMemos.parseStateMemo(nk, memo, maxGeneration)

        fun applyStateRecord(st: PrivacyState, position: Long, height: Long, rec: StateRecord, now: Long) =
            SyncMemos.applyStateRecord(st, position, height, rec, now)

        /** Record notes kept (newest first); only this wallet's own registrations carry a valid tag. */
        const val MAX_RECORDS = 32

        /**
         * Generations past the highest the wallet knows whose record tags
         * are tried (N): the scan stops after N consecutive generations with
         * no record. A registration's record lands in its own tx, so an
         * honest wallet leaves no gap; a gap comes only from the generation
         * floor, raised by a structured 1130 refusal of a generation with
         * no record (PrivacyWallet.identityRefused), and the floor never goes
         * more than N past the highest recorded generation. So every
         * registration is within N of the one before it, and a restore that
         * looks N past each record it finds reaches them all. 8 absorbs
         * seven record-less refusals in a row, which honest use never meets,
         * at up to (highest + N + 1) tag hashes per value-0 record note.
         */
        const val GENERATION_LOOKAHEAD = 8

        /** Record rescans (see [rescanRecords]) one sync runs before leaving the rest to the next. */
        const val MAX_RECORD_RESCANS = 4

        /** Whether [memo] carries a registration or state record's magic (its tag not yet checked). */
        fun recordCandidate(memo: ByteArray): Boolean {
            if (memo.size < 3) return false
            val head = memo.copyOf(3)
            return head.contentEquals(REG_MAGIC) || head.contentEquals(HANDLE_MAGIC) || head.contentEquals(CARETAKER_MAGIC)
        }

        /** The highest generation whose record tags [s]'s sync tries. */
        fun maxRecordGeneration(s: PrivacyState): Int =
            minOf(PrivacyKeys.MAX_GENERATION, maxOf(s.generation, s.nextGeneration()) + GENERATION_LOOKAHEAD)

        /** Identity leaves kept per record (registrations sharing its block). */
        const val MAX_RECORD_LEAVES = 64

        /**
         * Leaf hashes the fallback search may spend in one sync, across all
         * records: bounds how long a sync holds the wallet lock (a few
         * seconds on a phone at ~50-100 us a Poseidon2 hash).
         */
        const val SYNC_SEARCH_BUDGET = 50_000L

        /** Leaf hashes the fallback search may spend on one record before it is given up (two predecessor_at candidates a time). */
        const val RECORD_SEARCH_CAP = 8_000_000L

        /** predecessor_at candidates per (country, time): 0, or the time itself (a switch or re-entry). */
        const val PREDECESSORS = 2L

        /** The fallback windows around built_at (seconds before, after): hinted countries, then every other. */
        const val NARROW_BEFORE = 3_600L
        const val NARROW_AFTER = 86_400L
        const val WIDE_BEFORE = 600L
        const val WIDE_AFTER = 3_600L

        /**
         * The [i]th offset of an outward walk over [-before, after]: 0, +1,
         * -1, +2, -2, ..., then the longer side alone.
         */
        internal fun offsetAt(i: Long, before: Long, after: Long): Long {
            val m = minOf(before, after)
            return if (i <= 2 * m) {
                if (i == 0L) 0L else if (i % 2 == 1L) (i + 1) / 2 else -(i / 2)
            } else {
                val k = m + (i - 2 * m)
                if (after >= before) k else -k
            }
        }

        /** Every country the chain's leaf may commit to: unknown (0), then each A..Z pair. */
        private val ALL_COUNTRIES: List<Fr> by lazy {
            listOf(Fr.ZERO) + ('A'..'Z').flatMap { a -> ('A'..'Z').map { b -> Privacy.countryField("$a$b") } }
        }

        private fun countryOrZero(c: String): Fr = if (c.isEmpty()) Fr.ZERO else Privacy.countryField(c)
    }

    /**
     * Syncs; on an inconsistency with the indexer, starts over once from an
     * empty store. The whole of it, retries included, is bounded by
     * [syncTimeoutMs].
     */
    fun sync(pageLimit: Int = PAGE_SIZE): Result {
        deadline = monoMs().let { if (it > Long.MAX_VALUE - syncTimeoutMs) Long.MAX_VALUE else it + syncTimeoutMs }
        return try {
            syncRetryingBase(pageLimit)
        } catch (e: Inconsistent) {
            store.reset(chainId)
            syncRetryingBase(pageLimit)
        }
    }

    /**
     * Before a sync's first request the roots are unverified, and
     * persisted so: a sync that fails part way (an indexer that serves forged
     * notes and then breaks a later stream) leaves nothing labelled verified.
     * Only [verifyRoots] at the end of this same sync sets the new generation
     * verified.
     */
    private fun markSyncing() {
        val s = store.state
        s.syncGeneration++
        s.rootsVerified = false
        s.rootsError = SYNC_UNFINISHED
        store.save()
    }

    /** A 404 means the indexer's base moved (a relaunch): read the status again, once. */
    private fun syncRetryingBase(pageLimit: Int): Result = try {
        syncOnce(pageLimit)
    } catch (e: IndexerBaseMoved) {
        syncOnce(pageLimit)
    }

    private fun syncOnce(pageLimit: Int): Result {
        markSyncing()
        tick()
        val status = indexer.status()
        status.halted?.let { throw IndexerHalted(it) }
        if (status.chainId == null) throw IllegalStateException("the privacy indexer names no chain yet")
        if (status.chainId != chainId) throw IllegalStateException("the privacy indexer follows ${status.chainId}, not $chainId")
        if (store.state.chainId != chainId || store.state.genesis != status.genesis) {
            switchChain(status.genesis)
            markSyncing()
        }
        readTip()
        ownSpendMissing = false
        val s = store.state
        beginDenoms(s)
        val newNotes = ArrayList<OwnedNote>()
        val spent = ArrayList<OwnedNote>()
        val newStake = ArrayList<OwnedStakeNote>()
        var roots: LatestRoots
        var pass = 0
        while (true) {
            newNotes += syncNotes(s, pageLimit)
            spent += syncNullifiers(s, pageLimit)
            newStake += syncStakeNotes(s, pageLimit)
            syncStakeNullifiers(s, pageLimit)
            syncIdentity(s, pageLimit)
            tick()
            roots = indexer.rootsLatest()
            boundRoots(roots)
            if (atIndexerTip(roots) || ++pass >= MAX_PASSES) break
        }
        rescanRecords(s, pageLimit)
        releaseStalePending(s)
        // The activity list's clock (the tip this sync read anyway) and its sent txs in a block.
        tip?.let { s.activity.tick(it.height, it.time) }
        PrivateActivity.settle(s)
        val verified = verifyRoots(s, roots)
        // A registration is matched only against an identity
        // tree this same sync verified against the chain's; an unverified one
        // waits (its leaves are kept) for a sync that verifies. Once a sync,
        // after every pass: the record search is budgeted per sync.
        if (verified) {
            // The resync reached the verified tip: a carried mark whose note
            // it did not find again has nothing left to hold.
            s.carriedMarks.clear()
            matchRecords(s)
            resolvePending(s)
            // An identity from before (or a reset) whose leaf this verified tree holds is verified now.
            s.identity?.let { id -> if (!id.verified && identityStatus() == IdentityStatus.LIVE) s.identity = id.copy(verified = true) }
        }
        store.save()
        return Result(s.notesHeight, newNotes, spent, store.noteTree.root(), newStake, identityStatus(), verified)
    }

    /**
     * The indexer names a (chain id, genesis) other than the store's.
     * The LCD must confirm it (its chain id, its block 1 hash) before
     * anything is wiped; an indexer's word alone never drops the identity.
     * A first sync goes ahead when the LCD cannot say (the root checks still
     * guard it) but not when it says otherwise. A confirmed relaunch keeps
     * the identity record (its leaf is re-verified against the new tree by
     * [identityStatus]), the pending registration and the passport
     * nullifier; everything else is the old chain's and goes.
     */
    private fun switchChain(genesis: String?) {
        val old = store.state
        val switching = old.chainId == chainId && old.genesis != null
        val id = runCatching { chain.chainIdentity() }.getOrNull()
        val confirmed = id != null && id.chainId == chainId && id.genesis != null && id.genesis == genesis
        val contradicted = id != null && (id.chainId != chainId || (id.genesis != null && id.genesis != genesis))
        if (genesis == null || contradicted || (switching && !confirmed)) {
            old.rootsVerified = false
            old.rootsError = "unverified: the indexer names genesis ${genesis ?: "none"}, which the chain does not confirm" +
                (id?.let { " (the LCD serves ${it.chainId}, genesis ${it.genesis ?: "unknown"})" } ?: " (the LCD could not say)")
            store.save()
            throw GenesisUnverified(old.rootsError!!)
        }
        // A store from an older version (same chain id, no genesis recorded) is
        // treated like a switch: the synced data goes, the registration stays.
        val noGenesis = old.chainId == chainId && old.genesis == null
        if (switching || noGenesis) store.switchGenesis(genesis) else store.reset(chainId, genesis)
    }

    /** Every height /roots/latest names, bounded by the chain's tip. */
    private fun boundRoots(roots: LatestRoots) {
        bounded("roots synced", roots.syncedHeight)
        listOfNotNull(roots.note, roots.identity, roots.stake).forEach { bounded("root", it.height) }
    }

    /**
     * Whether every local tree is the indexer's latest; a tree of the same
     * size with another root, or a larger one, is inconsistent (the stream
     * and the roots disagree), a smaller one just means the indexer moved on.
     */
    private fun atIndexerTip(roots: LatestRoots): Boolean {
        var tip = true
        fun check(name: String, r: RootRecord?, tree: network.erth.wallet.privacy.zk.MerkleTree) {
            val size = r?.treeSize ?: 0L
            // More than the indexer now says it has: what it served before is not its tree.
            if (tree.size > size) throw Inconsistent("$name tree holds ${tree.size} leaves, the indexer's latest $size")
            if (size != tree.size) { tip = false; return }
            if (r != null && r.root != tree.root()) throw Inconsistent("$name tree root differs from the indexer's at $size")
        }
        check("note", roots.note, store.noteTree)
        check("identity", roots.identity, store.identityTree)
        check("stake", roots.stake, store.stakeTree)
        return tip
    }

    /**
     * Every local root against the chain's own (the LCD: PRIVACY_FORMATS
     * §18 says what that trusts). Only a positive contradiction is a mismatch,
     * which wipes the synced data and throws [ChainMismatch]: a note root the
     * chain recorded at another tree size, or an identity or stake tree that
     * differs from the chain's read at exactly the indexer's root height (the
     * node echoed that height). Everything that cannot be established leaves
     * the roots unverified, and the wallet builds nothing on them and labels
     * what it shows until a later sync verifies them: a note root the
     * chain no longer holds (pruned after its retention window: an indexer far
     * behind, or a forged root; the two look the same), a tree read at another
     * height, the indexer still moving, a sampled nullifier the chain does not
     * hold spent, or the indexer trailing the chain's tip.
     */
    private fun verifyRoots(s: PrivacyState, roots: LatestRoots): Boolean {
        val problems = ArrayList<String>()
        var mismatch: String? = null
        if (store.noteTree.size > 0) {
            val rec = chain.noteRoot(store.noteTree.root())
            when {
                rec == null -> problems.add("unverified: the chain no longer holds the indexer's note root (the indexer is behind, or its notes are not the chain's)")
                rec.treeSize != store.noteTree.size ->
                    mismatch = "the chain recorded the indexer's note root at ${rec.treeSize} notes, not ${store.noteTree.size}"
                !rec.valid -> problems.add("unverified: the indexer is too far behind the chain (its note root is no longer an anchor)")
            }
            // The indexer dates its root as the chain does.
            val h = rec?.height
            if (h != null && roots.note != null && h != roots.note.height) {
                problems.add("unverified: the indexer dates its note root at height ${roots.note.height}, the chain at $h")
            }
        }
        val tip = atIndexerTip(roots)
        if (!tip) problems.add("unverified: the indexer kept moving; sync again")
        // The height the indexer claims to be synced to is
        // checked, not taken: the chain's note tree at exactly that height
        // (pinned) must be the one served. A stale indexer naming the
        // current height is caught here (every spend appends notes).
        if (mismatch == null && tip && roots.syncedHeight > 0) {
            val t = runCatching { chain.noteTree(roots.syncedHeight) }.getOrNull()
            if (t != null && t.pinned && t.size != store.noteTree.size) {
                problems.add("unverified: the chain's note tree at the indexer's height ${roots.syncedHeight} holds ${t.size} notes, the indexer served ${store.noteTree.size}")
            }
        }
        fun tree(name: String, local: network.erth.wallet.privacy.zk.MerkleTree, r: RootRecord?, read: (Long?) -> TreeState) {
            // Pinned to the indexer's root height, which is only the local
            // tree's when the local tree is the indexer's latest.
            if (mismatch != null || !tip) return
            val height = r?.height?.takeIf { it > 0 } ?: roots.syncedHeight.takeIf { it > 0 }
            val t = read(height)
            val localRoot = if (local.size == 0L) null else local.root()
            when {
                // Two empty trees agree whatever root the chain names for
                // its empty tree: an empty tree has exactly one root.
                t.size == local.size && (t.root == localRoot || local.size == 0L) -> {}
                t.pinned -> mismatch = "the chain's $name tree (${t.size}) at height $height differs from the indexer's (${local.size})"
                else -> problems.add("unverified: the $name tree could not be read at the indexer's height $height")
            }
        }
        tree("identity", store.identityTree, roots.identity, chain::identityTree)
        tree("stake", store.stakeTree, roots.stake, chain::stakeTree)
        mismatch?.let {
            store.reset(chainId)
            store.state.rootsVerified = false
            store.state.rootsError = it
            store.save()
            throw ChainMismatch(it)
        }
        // A sample of the spends this sync read, asked of the chain: an
        // indexer inventing spends is caught without asking about ours.
        if (poolSample.items.any { chain.nullifierSpent(it) == false } || stakeSample.items.any { chain.stakeNullifierSpent(it) == false }) {
            problems.add("unverified: the indexer reported a spend the chain does not hold")
        }
        if (ownSpendMissing) problems.add("unverified: a tx of this wallet is in a block but the indexer did not report its spend")
        // Behind the chain's tip as the LCD says it, the indexer's
        // height having been checked against the chain's note tree above.
        val tipHeight = runCatching { readTip().height }.getOrNull()
        if (tipHeight == null) problems.add("unverified: the node did not say its latest height")
        else {
            val behind = tipHeight - roots.syncedHeight
            if (behind > STALE_BLOCKS) problems.add("unverified: the indexer is $behind blocks behind the chain")
        }
        s.rootsVerified = problems.isEmpty()
        s.rootsError = problems.firstOrNull()
        if (s.rootsVerified) {
            s.verifiedGeneration = s.syncGeneration
            s.verifiedHeight = maxOf(s.verifiedHeight, roots.syncedHeight)
        }
        return s.rootsVerified
    }

    private fun checkPage(n: Int, limit: Int) {
        if (n > limit) throw Inconsistent("the indexer sent $n rows in a page of $limit")
    }

    /**
     * A position page must say where it ends (next = from + rows)
     * and a page that says more follows must carry rows; otherwise the same
     * page could be asked for forever while the wallet lock is held.
     */
    private fun checkPositions(name: String, from: Long, rows: Int, next: Long, complete: Boolean) {
        if (next != from + rows) throw Inconsistent("a $name page from $from with $rows rows names next $next")
        if (complete && rows == 0) throw Inconsistent("an empty $name page from $from says more follows")
    }

    /** A height page never moves backwards, and one that says more follows moves forwards. */
    private fun checkHeights(name: String, from: Long, page: HeightPage<*>) {
        bounded(name, page)
        if (page.nextHeight < from || (page.complete && page.nextHeight <= from)) {
            throw Inconsistent("a $name page from height $from names next ${page.nextHeight}")
        }
        if (page.blocks.any { it.first < from }) throw Inconsistent("a $name page from height $from holds an earlier height")
    }

    /**
     * The rows of an aligned position page past [held] (the backend's paging
     * rule): the page starts at [from], so the rows before [held] are ones the
     * wallet holds already, and each must be the very leaf it holds.
     */
    private fun <R> fresh(name: String, rows: List<R>, from: Long, held: Long, position: (R) -> Long, same: (R) -> Boolean): List<R> {
        rows.forEachIndexed { i, r ->
            if (position(r) != from + i) throw Inconsistent("$name at position ${position(r)}, expected ${from + i}")
            if (position(r) > MAX_POSITION) throw Inconsistent("$name position ${position(r)} beyond the tree")
        }
        val n = (held - from).toInt()
        if (rows.size < n) throw Inconsistent("a $name page from $from ends before the $held held")
        for (r in rows.take(n)) if (!same(r)) throw Inconsistent("$name ${position(r)} differs from the one held")
        return rows.drop(n)
    }

    private fun syncNotes(s: PrivacyState, limit: Int): List<OwnedNote> {
        val found = ArrayList<OwnedNote>()
        while (true) {
            tick()
            val from = aligned(s.notesNext, limit)
            val page = indexer.notes(from, limit)
            checkPage(page.rows.size, limit)
            bounded("note synced", page.syncedHeight)
            page.rows.forEach { bounded("note", it.height) }
            checkPositions("note", from, page.rows.size, page.nextPos, page.complete)
            val rows = fresh("note", page.rows, from, s.notesNext, { it.position }) { store.noteTree.leaf(it.position) == it.cm }
            if (rows.isNotEmpty()) {
                // Every row is opened before the tree grows, and
                // a row that cannot be opened is skipped, never thrown on: a
                // throw between the append and the cursor would add the
                // page's notes again on the retry.
                val mine = ArrayList<OwnedNote>()
                val outgoing = ArrayList<OutgoingNote>()
                for (r in rows) {
                    val m = openTotal(r)
                    if (m != null) {
                        mine.add(m)
                    } else {
                        openOutgoingTotal(r)?.let { outgoing.add(it) }
                    }
                }
                store.noteTree.appendAll(rows.map { it.cm })
                for (m in mine) {
                    val n = s.carriedMarks.remove(m.nf.toHex())?.let { c -> m.copy(pendingAt = c.at, pendingUntil = c.until, pendingTx = c.tx) } ?: m
                    found.add(n); s.notes.add(n)
                }
                for (o in outgoing) {
                    if (s.outgoingNotes.none { it.position == o.position }) s.outgoingNotes.add(o)
                }
                s.notesNext += rows.size
            }
            s.notesHeight = maxOf(s.notesHeight, page.syncedHeight)
            if (!page.complete) break
        }
        return found
    }

    /**
     * A restore's record scan grew its window (it found a record near the
     * top of it) after notes it had already passed carried a record's magic
     * and no tag it tried: those notes are tried again, from the earliest,
     * with the wider window, so a record past the old window is not missed
     * for good. Only the record side of [open] runs (its state is keyed by
     * note position, so a record seen again changes nothing); the notes are
     * the ones held, each checked against the local tree. Repeats while the
     * window keeps growing, up to [MAX_RECORD_RESCANS] a sync.
     */
    private fun rescanRecords(s: PrivacyState, limit: Int) {
        var rounds = 0
        while (s.unmatchedRecordFrom in 0 until s.notesNext && maxRecordGeneration(s) > s.unmatchedRecordWindow && rounds++ < MAX_RECORD_RESCANS) {
            val end = s.notesNext
            var pos = s.unmatchedRecordFrom
            // Found again by this pass, with the window it tries them with.
            s.unmatchedRecordFrom = -1
            s.unmatchedRecordWindow = 0
            while (pos < end) {
                tick()
                val from = aligned(pos, limit)
                val page = indexer.notes(from, limit)
                checkPage(page.rows.size, limit)
                checkPositions("note", from, page.rows.size, page.nextPos, page.complete)
                if (page.rows.isEmpty()) throw Inconsistent("a note page from $from ends before the $end held")
                page.rows.forEachIndexed { i, r ->
                    if (r.position != from + i) throw Inconsistent("note at position ${r.position}, expected ${from + i}")
                    if (r.position in pos until end) {
                        if (store.noteTree.leaf(r.position) != r.cm) throw Inconsistent("note ${r.position} differs from the one held")
                        // Value-0 rows are all [open] keeps; a note with value is held already.
                        openTotal(r)
                    }
                }
                pos = from + page.rows.size
            }
        }
    }

    /** [open], total: a row it cannot read is not ours. */
    private fun openTotal(r: NoteRow): OwnedNote? = try {
        open(r)
    } catch (e: RuntimeException) {
        null
    }

    private fun openOutgoingTotal(r: NoteRow): OutgoingNote? = try {
        openOutgoing(r)
    } catch (e: RuntimeException) {
        null
    }

    /**
     * Outgoing note recovery via our OutgoingViewingKey (`ovk`): opens the
     * action's 80-byte `out_ciphertext` to recover `(recipientEkPub, esk)`,
     * then opens the note's 217-byte v1 ciphertext to recover amount/denom/memo.
     */
    internal fun openOutgoing(r: NoteRow): OutgoingNote? {
        if (r.ciphertext.size != NoteCipher.CIPHERTEXT_BYTES) return null
        val cv = r.cv ?: return null
        val outCt = r.outCiphertext ?: return null
        if (cv.size != 64 || outCt.size != NoteCipher.OUT_CIPHERTEXT_BYTES) return null
        val cvPoint = runCatching { network.erth.wallet.privacy.zk.Grumpkin.Point.fromBytes(cv) }.getOrNull() ?: return null
        if (cvPoint.isInfinity) return null
        val epk = r.ciphertext.copyOf(32)
        val (recEk, esk) = NoteCipher.tryDecryptOutCiphertext(keys.ovk, outCt, r.cm, cv, epk) ?: return null
        val note = NoteCipher.tryDecryptWithEsk(r.ciphertext, r.cm, recEk, esk, assetDenoms) ?: return null
        if (note.value <= 0L) return null
        return OutgoingNote(
            position = r.position,
            height = r.height,
            denom = note.denom,
            value = note.value,
            recipientEkPubHex = recEk.joinToString("") { "%02x".format(it.toInt() and 0xff) },
            eskHex = esk.joinToString("") { "%02x".format(it.toInt() and 0xff) },
            memo = note.memo,
        )
    }

    /**
     * A note row is ours if its ciphertext opens with our ek and the opening
     * reproduces the cm under our owner key: a v1 ciphertext (217 bytes,
     * value inside), or a value-blind v2 one (177 bytes) against the asset and
     * value the chain published on the row. Every note the chain mints carries
     * v2, so the mnemonic alone finds everything. A value-0 v1 note is kept
     * only as a registration record (its memo).
     */
    internal fun open(r: NoteRow): OwnedNote? {
        val s = store.state
        // The row's amount is only checked here, never
        // learned from: a denom is learned once a note of ours reproduces
        // its cm with it.
        val amount = publicAmount(r.amount)
        val origin = when (r.ciphertext.size) {
            0 -> NoteOrigin.OPEN
            NoteCipher.BLIND_CIPHERTEXT_BYTES -> NoteOrigin.BLIND
            else -> NoteOrigin.OUTPUT
        }
        val opened: NotePlaintext = when (r.ciphertext.size) {
            // An open mint (the referral note to a handle we
            // hold): no ciphertext, the opening on the row. Ours if its
            // owner_pk is ours and the opening with the public amount
            // recomputes the row's cm (which the tree check pins to the
            // chain's root). Matched here, over the whole stream: no query
            // ever names our owner_pk.
            0 -> {
                val (v, denom) = amount ?: return null
                val owner = r.ownerPk ?: return null
                val rho = r.rho ?: return null
                val rcm = r.rcm ?: return null
                if (owner != keys.ownerPk) return null
                NotePlaintext(denom, v, rho, rcm).takeIf { it.cm(keys.ownerPk) == r.cm } ?: return null
            }
            NoteCipher.BLIND_CIPHERTEXT_BYTES -> {
                val (v, denom) = amount ?: return null
                NoteCipher.tryDecryptBlind(r.ciphertext, r.cm, denom, v, keys) ?: return null
            }
            NoteCipher.CIPHERTEXT_BYTES -> NoteCipher.tryDecrypt(r.ciphertext, r.cm, keys, assetDenoms) ?: return null
            else -> return null
        }
        val note = if (opened.value > 0L) resolved(s, opened) else opened
        // A value past 2^63-1 is not one the wallet can hold (Amounts).
        if (note.value < 0L) return null
        if (note.value == 0L) {
            val gens = maxRecordGeneration(s)
            val reg = parseRegMemo(keys.nk, note.memo, gens)?.also { (dsc, country, builtAt, generation) ->
                if (s.regRecords.none { it.position == r.position }) {
                    s.regRecords.add(RegRecord(r.height, r.position, dsc, country, builtAt, generation = generation))
                    if (s.regRecords.size > MAX_RECORDS) s.regRecords.remove(s.regRecords.minBy { it.height })
                }
            }
            val state = parseStateMemo(keys.nk, note.memo, gens)?.also { applyStateRecord(s, r.position, r.height, it, now()) }
            // A record's magic and none of the tags tried: perhaps a generation past
            // the window, tried again if the window grows ([rescanRecords]).
            if (reg == null && state == null && recordCandidate(note.memo)) {
                if (s.unmatchedRecordFrom < 0 || r.position < s.unmatchedRecordFrom) s.unmatchedRecordFrom = r.position
                s.unmatchedRecordWindow = if (s.unmatchedRecordWindow <= 0) gens else minOf(s.unmatchedRecordWindow, gens)
            }
            return null
        }
        return OwnedNote(r.position, r.height, note, r.cm, Privacy.nf(keys.nk, note.rho, r.position), origin = origin)
    }

    private fun publicAmount(amount: String?): Pair<Long, String>? {
        if (amount == null) return null
        val digits = amount.takeWhile { it in '0'..'9' }
        val denom = amount.substring(digits.length)
        // An SDK denom only; never the wallet's own "asset/" name.
        if (digits.isEmpty() || !Denoms.valid(denom)) return null
        return (network.erth.wallet.privacy.Amounts.parseU64(digits) ?: return null) to denom
    }

    /**
     * The persisted denoms are the ones of notes this wallet
     * holds (anything else a store learned before is dropped), at most
     * [Denoms.MAX], and the lookup is built from them once for the sync.
     * A held note named "asset/<hex>" whose id is now known is renamed
     * (same asset, same cm), which also undoes an older version's relabel.
     */
    private fun beginDenoms(s: PrivacyState) {
        chainAssetsRead = false
        validatorsRead = false
        stakeCandidates = null
        val own = (s.notes.map { it.note.denom } + s.stakeNotes.map { it.denom }).filterTo(sortedSetOf(), Denoms::valid)
        s.denoms.clear()
        own.take(Denoms.MAX).forEach { s.denoms.add(it) }
        assetDenoms = AssetDenoms(s.denoms)
        for (i in s.notes.indices) {
            val n = s.notes[i]
            if (n.note.denom.startsWith(NotePlaintext.UNRESOLVED_PREFIX)) {
                val r = resolved(s, n.note)
                if (r.denom != n.note.denom) s.notes[i] = n.copy(note = r)
            }
        }
    }

    /**
     * A note of ours, its denom resolved: one already a denom is learned
     * (its cm, checked by the caller, binds it); an "asset/<hex>" one is
     * looked up in the chain's asset list, read at most once a sync.
     */
    private fun resolved(s: PrivacyState, n: NotePlaintext): NotePlaintext {
        if (!n.denom.startsWith(NotePlaintext.UNRESOLVED_PREFIX)) {
            if (assetDenoms.learn(n.denom) && s.denoms.size < Denoms.MAX) s.denoms.add(n.denom)
            return n
        }
        val asset = runCatching { n.asset }.getOrNull() ?: return n
        if (!chainAssetsRead) {
            chainAssetsRead = true
            runCatching { chain.assets() }.getOrNull()?.forEach { (d, id) -> assetDenoms.learn(d, id) }
        }
        val d = assetDenoms.resolve(asset)
        if (d.startsWith(NotePlaintext.UNRESOLVED_PREFIX)) return n
        if (s.denoms.size < Denoms.MAX) s.denoms.add(d)
        return n.copy(denom = d)
    }

    private fun syncNullifiers(s: PrivacyState, limit: Int): List<OwnedNote> {
        val mine = s.notes.withIndex().filter { it.value.unspent }.associate { it.value.nf to it.index }
        // The spot-check sample never holds one of ours (spent or not): asking
        // the chain about it would name our note (PRIVACY_FORMATS §18).
        val own = s.notes.mapTo(HashSet()) { it.nf }
        val spent = ArrayList<OwnedNote>()
        // Only up to the height the note stream reached: a note found next
        // time could otherwise have been spent in a block this pass skipped.
        val ceiling = s.notesHeight
        while (s.nullifiersNext <= ceiling) {
            tick()
            val page = indexer.nullifiers(s.nullifiersNext, limit)
            checkPage(page.blocks.sumOf { it.second.size }, maxOf(limit, MAX_HEIGHT_PAGE_ROWS))
            checkHeights("nullifier", s.nullifiersNext, page)
            for ((h, nfs) in page.blocks) {
                if (h > ceiling) break
                for (nf in nfs) if (nf !in own) poolSample.offer(nf)
                for (nf in nfs) mine[nf]?.let { i ->
                    val n = s.notes[i].copy(spentHeight = h)
                    s.notes[i] = n
                    spent.add(n)
                }
            }
            s.nullifiersNext = minOf(page.nextHeight, ceiling + 1)
            if (!page.complete) break
        }
        return spent
    }

    /**
     * A note marked pending by a broadcast is released (spendable again) only
     * once its tx can no longer land: the chain's tip (LCD) is past
     * the tx's timeout_height and this wallet has read the nullifier stream
     * through that height without seeing its nullifier. Never by the wall
     * clock, which says nothing about the chain. A mark from an older version
     * (no pendingUntil) is released by a 15-minute rule.
     */
    private fun releaseStalePending(s: PrivacyState) {
        val now = now()
        val tipHeight by lazy { runCatching { readTip().height }.getOrNull() }
        val status = HashMap<String, TxStatus?>()
        fun release(pendingAt: Long?, until: Long?, hash: String?, readThrough: Long): Boolean = when {
            pendingAt == null -> false
            until == null -> now - pendingAt > PENDING_TIMEOUT_S
            // A timeout no sane tip gives (a node inflated the
            // tip at send) is never reached: the tx's status alone settles
            // it, after the mempool's grace.
            !PrivateTxEngine.timeoutSane(until, s.verifiedHeight) -> hash != null && now - pendingAt > PENDING_TIMEOUT_S &&
                status.getOrPut(hash) { runCatching { chain.txStatus(hash) }.getOrNull() }.let { it == TxStatus.MISSING || it == TxStatus.FAILED }
            readThrough < until || tipHeight?.let { it > until } != true -> false
            // Marks from an older version carry no hash: the timeout alone.
            hash == null -> true
            // The chain itself says the tx did not land (or failed in its block).
            else -> when (status.getOrPut(hash) { runCatching { chain.txStatus(hash) }.getOrNull() }) {
                TxStatus.MISSING, TxStatus.FAILED -> true
                TxStatus.COMMITTED -> { ownSpendMissing = true; false }
                null -> false
            }
        }
        // A tx whose marks go is one the chain says did not land, or failed: its activity row says so.
        fun failed(hash: String?) {
            if (hash == null) return
            s.activity.fail(hash, if (status[hash] == TxStatus.FAILED) PrivateActivity.FAILED_IN_BLOCK else PrivateActivity.NEVER_LANDED)
        }
        for (i in s.notes.indices) {
            val n = s.notes[i]
            if (n.unspent && release(n.pendingAt, n.pendingUntil, n.pendingTx, s.nullifiersNext - 1)) {
                failed(n.pendingTx)
                s.notes[i] = n.copy(pendingAt = null, pendingUntil = null, pendingTx = null)
            }
        }
        for (i in s.stakeNotes.indices) {
            val n = s.stakeNotes[i]
            if (n.unspent && release(n.pendingAt, n.pendingUntil, n.pendingTx, s.stakeNullifiersNext - 1)) {
                failed(n.pendingTx)
                s.stakeNotes[i] = n.copy(pendingAt = null, pendingUntil = null, pendingTx = null)
            }
        }
    }

    private fun syncStakeNotes(s: PrivacyState, limit: Int): List<OwnedStakeNote> {
        val found = ArrayList<OwnedStakeNote>()
        while (true) {
            tick()
            val from = aligned(s.stakeNext, limit)
            val page = indexer.stakeNotes(from, limit)
            checkPage(page.rows.size, limit)
            bounded("stake note synced", page.syncedHeight)
            page.rows.forEach { bounded("stake note", it.height) }
            checkPositions("stake note", from, page.rows.size, page.nextPos, page.complete)
            val rows = fresh("stake note", page.rows, from, s.stakeNext, { it.position }) { store.stakeTree.leaf(it.position) == it.cm }
            if (rows.isNotEmpty()) {
                // As syncNotes: opened first, a bad row skipped.
                val mine = rows.mapNotNull { r -> try { openStake(r) } catch (e: RuntimeException) { null } }
                store.stakeTree.appendAll(rows.map { it.cm })
                for (m in mine) {
                    val n = s.carriedMarks.remove(m.nf.toHex())?.let { c -> m.copy(pendingAt = c.at, pendingUntil = c.until, pendingTx = c.tx) } ?: m
                    found.add(n); s.stakeNotes.add(n)
                }
                s.stakeNext += rows.size
            }
            s.stakeHeight = maxOf(s.stakeHeight, page.syncedHeight)
            if (!page.complete) break
        }
        return found
    }

    /**
     * A stake row is ours if its ciphertext opens (the wallet stake note,
     * 201 bytes, label inside): every stake note is a stake proof's output.
     * A zero note (a full exit's padding output) is dropped.
     */
    internal fun openStake(r: StakeNoteRow): OwnedStakeNote? {
        val s = store.state
        val o = NoteCipher.tryDecryptStake(r.ciphertext, r.cm, keys) ?: return null
        // Zero, or past 2^63-1 (negative as a Long): nothing the wallet holds (Amounts).
        if (o.amount <= 0L) return null
        val denom = stakeDenom(o.asset) ?: return null
        if (s.denoms.size < Denoms.MAX) s.denoms.add(denom)
        return OwnedStakeNote(r.position, r.height, denom, o.amount, o.rho, o.rcm, r.cm, Privacy.stakeNf(keys.nk, o.rho, r.position), label = o.label)
    }

    /**
     * A stake note's denom for its asset id: known already, or found among
     * the chain's validators (read at most once a sync) in every vintage a
     * note can carry: derth/<valoper> (the base vintage, and every note from
     * before v1.3.0) and derth/<valoper>/<YYYYMM> from [VINTAGE_FLOOR] (the
     * base vintage once known) to next month. Only the denom that hashes to
     * the id is learned. Null: no validator's (a stake note of an asset the
     * wallet cannot name is not one it can use). A list that cannot be read
     * throws an IOException, which the row loop does not swallow: the sync
     * fails before the cursor passes a note it could not name.
     */
    private fun stakeDenom(asset: Fr): String? {
        assetDenoms.resolve(asset).takeIf { !it.startsWith(NotePlaintext.UNRESOLVED_PREFIX) }?.let { return it }
        if (!validatorsRead) {
            val ops = runCatching { chain.validatorOperators() }.getOrNull()
                ?: throw IOException("the validator list could not be read, so a stake note of this wallet cannot be named yet")
            validatorsRead = true
            stakeCandidates = null
            // Bound validator count from an untrusted node so candidate expansion cannot exhaust memory.
            stakeOps = ops.take(MAX_STAKE_OPS)
            stakeOps.forEach { op -> assetDenoms.learn("derth/$op") }
        }
        assetDenoms.resolve(asset).takeIf { !it.startsWith(NotePlaintext.UNRESOLVED_PREFIX) }?.let { return it }
        val candidates = stakeCandidates ?: HashMap<Fr, String>().also { m ->
            val nowTime = now()
            val chainTime = runCatching { chain.latestBlock()?.time }.getOrNull() ?: 0L
            // Ignore an untrusted node claiming a block time far in the future (or past).
            val t = if (chainTime in nowTime..(nowTime + 366L * 86_400L)) chainTime else nowTime
            val first = store.state.baseVintage.takeIf { Vintages.valid(it) }?.let { minOf(it, VINTAGE_FLOOR) } ?: VINTAGE_FLOOR
            val last = minOf(
                Vintages.addMonths(Vintages.monthOf(t), 1),
                Vintages.addMonths(first, MAX_VINTAGE_MONTHS),
            )
            for (op in stakeOps) {
                var mo = first
                while (Vintages.index(mo) <= Vintages.index(last)) {
                    val d = Vintages.denom(op, mo, 0)
                    m[network.erth.wallet.privacy.zk.Privacy.assetId(d)] = d
                    mo = Vintages.addMonths(mo, 1)
                }
            }
            stakeCandidates = m
        }
        val d = candidates[asset] ?: return null
        assetDenoms.learn(d)
        return d
    }

    /** Bounds on untrusted-node validator & vintage expansion in [stakeDenom]. */
    private val MAX_STAKE_OPS = 512
    private val MAX_VINTAGE_MONTHS = 120L

    /** This sync's validator list and the vintaged stake denoms it gives, by asset id (built once, on a note no known denom names). */
    private var stakeOps: List<String> = emptyList()
    private var stakeCandidates: Map<Fr, String>? = null

    private fun syncStakeNullifiers(s: PrivacyState, limit: Int) {
        val mine = s.stakeNotes.withIndex().filter { it.value.unspent }.associate { it.value.nf to it.index }
        val own = s.stakeNotes.mapTo(HashSet()) { it.nf }
        val ceiling = s.stakeHeight
        while (s.stakeNullifiersNext <= ceiling) {
            tick()
            val page = indexer.stakeNullifiers(s.stakeNullifiersNext, limit)
            checkPage(page.blocks.sumOf { it.second.size }, maxOf(limit, MAX_HEIGHT_PAGE_ROWS))
            checkHeights("stake nullifier", s.stakeNullifiersNext, page)
            for ((h, nfs) in page.blocks) {
                if (h > ceiling) break
                for (nf in nfs) if (nf !in own) stakeSample.offer(nf)
                for (nf in nfs) mine[nf]?.let { i -> s.stakeNotes[i] = s.stakeNotes[i].copy(spentHeight = h) }
            }
            s.stakeNullifiersNext = minOf(page.nextHeight, ceiling + 1)
            if (!page.complete) break
        }
    }

    /**
     * Identity leaves and zeroings, up to the height the notes reached (so a
     * registration's record note is always seen no later than its leaf).
     * Each appended leaf at the height of an unmatched record note is tried
     * against it: that is how a wallet restored from the mnemonic finds its
     * registration, with no query naming it.
     */
    private fun syncIdentity(s: PrivacyState, limit: Int) {
        val ceiling = s.notesHeight
        // Zeroings of leaves already held, first: a leaf appended below
        // carries its own zeroed_height.
        while (s.zeroedNext <= ceiling) {
            tick()
            val page = indexer.identityZeroed(s.zeroedNext, limit)
            checkPage(page.blocks.sumOf { it.second.size }, maxOf(limit, MAX_HEIGHT_PAGE_ROWS))
            checkHeights("identity zeroing", s.zeroedNext, page)
            val updates = HashMap<Long, Fr>()
            for ((h, idxs) in page.blocks) {
                if (h > ceiling) break
                for (i in idxs) if (i < store.identityTree.size) updates[i] = Fr.ZERO
            }
            store.identityTree.updateAll(updates)
            s.zeroedNext = minOf(page.nextHeight, ceiling + 1)
            if (!page.complete) break
        }
        val recordHeights = s.regRecords.map { it.height }.toSet()
        outer@ while (true) {
            tick()
            val from = aligned(s.identityNext, limit)
            val page = indexer.identity(from, limit)
            checkPage(page.rows.size, limit)
            bounded("identity synced", page.syncedHeight)
            for (r in page.rows) {
                bounded("identity", r.height)
                r.zeroedHeight?.let { bounded("identity zeroing", it) }
                // A row's block time is one of this chain's.
                if (r.time != null && r.time != 0L && !timeOk(r.time)) throw Inconsistent("identity leaf ${r.index} carries block time ${r.time}, outside the chain's")
            }
            // Rows already held are dropped unchecked: a leaf zeroed since reads differently.
            val rest = fresh("identity leaf", page.rows, from, s.identityNext, { it.index }) { true }
            if (rest.isEmpty()) break
            val take = rest.takeWhile { it.height <= ceiling }
            // A leaf zeroed at or below the ceiling is zero here; one zeroed
            // later is zeroed by a later pass's zeroed stream.
            store.identityTree.appendAll(take.map { if (it.zeroedHeight != null && it.zeroedHeight <= ceiling) Fr.ZERO else it.leaf })
            // Each record keeps the leaves of its block as they pass (persisted:
            // never streamed again), and the block's time if the row carries it.
            for (r in take) offerIdentityHeight(s, r.height)
            for (r in take) if (r.height in recordHeights) {
                val leaf = store.identityTree.leaf(r.index)
                for (k in s.regRecords.indices) {
                    var rec = s.regRecords[k]
                    if (rec.height != r.height) continue
                    if (rec.leaves.size < MAX_RECORD_LEAVES && rec.leaves.none { it.first == r.index }) {
                        rec = rec.copy(leaves = rec.leaves + (r.index to leaf))
                    }
                    if (r.time != null && r.time > 0 && rec.time == null) rec = rec.copy(time = r.time)
                    s.regRecords[k] = rec
                }
            }
            s.identityNext += take.size
            if (take.size < rest.size || s.identityNext >= page.size || page.rows.size < limit) break@outer
        }
    }

    /** A uniform sample of identity row heights (registration blocks), the cover set's decoys. */
    private fun offerIdentityHeight(s: PrivacyState, h: Long) {
        s.identityRowsSeen++
        if (s.identityHeights.size < IDENTITY_HEIGHT_SAMPLE) s.identityHeights.add(h)
        else (rng.nextDouble() * s.identityRowsSeen).toLong().let { j -> if (j < IDENTITY_HEIGHT_SAMPLE) s.identityHeights[j.toInt()] = h }
    }

    /**
     * Matches record notes to the leaves appended at their heights (several
     * registrations may share a block), newest record first, stopping at the
     * newest that matched (it is the identity). Bounded, and
     * never asking the LCD about this wallet's own registration block alone:
     *
     *  1. activated_at is the registration block's time. The indexer's
     *     identity rows carry it (the record keeps it as the leaves pass):
     *     every country (hint, unknown, then A..Z) at exactly that time, at
     *     most 677 hashes a leaf.
     *  2. When the rows carry no time (or it did not match), the LCD is asked
     *     for the block times of a cover set: the record's height among
     *     [COVER_SET] - 1 others drawn uniformly from the chain so far, in a
     *     shuffled order, the same set on every retry. Its time is tried the
     *     same way; known and unmatched, the record is given up.
     *  3. Only when no block time can be had, the device clock's built_at is
     *     searched outward, hinted countries over [-1h, +24h], then every
     *     other over [-10min, +1h], resumably: the cursor and the hashes
     *     spent are persisted, each sync spends at most [SYNC_SEARCH_BUDGET]
     *     hashes over all records and a record at most [RECORD_SEARCH_CAP].
     *
     * A time already tried is not tried again; a new one (or new leaves at
     * the record's height) is, even after the record was given up.
     */
    private fun matchRecords(s: PrivacyState) {
        var budget = searchBudget
        for (rec0 in s.regRecords.sortedByDescending { it.height }) {
            if (rec0.status == RecordStatus.MATCHED) return
            val leaves = rec0.leaves.filter { it.second != Fr.ZERO }
            if (leaves.isEmpty()) continue
            val k = s.regRecords.indexOfFirst { it.position == rec0.position }
            var rec = rec0
            // New leaves since the last attempt: every time is worth trying again.
            if (leaves.size > rec.leavesTried) rec = rec.copy(tried = emptyList(), leavesTried = leaves.size,
                status = if (rec.status == RecordStatus.EXHAUSTED) RecordStatus.OPEN else rec.status, cursor = 0)
            var found: LeafMatch? = null
            var lcdTime: Long? = null
            // 1. The indexer's block time (bounded by the chain's tip as it streamed).
            rec.time?.takeIf(::timeOk)?.let { t -> if (t !in rec.tried) { found = tryTime(rec, leaves, t); rec = rec.copy(tried = rec.tried + t, work = rec.work + PREDECESSORS * ALL_COUNTRIES.size.toLong() * leaves.size) } }
            // 2. The LCD's, asked with a cover set.
            if (found == null && rec.tried.containsAll(listOfNotNull(rec.time?.takeIf(::timeOk)))) {
                val (t0, r) = coverTime(rec)
                val t = t0?.takeIf(::timeOk)
                rec = r
                lcdTime = t
                if (t != null && t !in rec.tried) {
                    found = tryTime(rec, leaves, t)
                    rec = rec.copy(tried = rec.tried + t, work = rec.work + PREDECESSORS * ALL_COUNTRIES.size.toLong() * leaves.size)
                }
                if (found == null && t != null) rec = rec.copy(status = RecordStatus.EXHAUSTED)
            }
            // 3. The bounded fallback, only while no chain time is known.
            if (found == null && lcdTime == null && rec.status == RecordStatus.OPEN) {
                val before = rec.work
                val r = search(rec, leaves, budget)
                budget -= r.second.work - before
                found = r.first
                rec = r.second
            }
            if (found != null) rec = rec.copy(status = RecordStatus.MATCHED)
            s.regRecords[k] = rec
            found?.let { (index, country, at, pred) ->
                // The newest match is the identity: its generation's, which the wallet acts as from now on.
                val slot = s.slot(rec.generation)
                val cur = slot.identity
                // At an index at least the identity's: a match there replaces
                // one made before (an identity from an unverified
                // tree, or another time, is re-matched rather than kept).
                if (cur == null || index >= cur.leafIndex) {
                    slot.identity = IdentityRecord(index, rec.dscKey, country, at, cur?.takeIf { it.leafIndex == index }?.passportNullifier ?: "", verified = true, predecessorAt = pred)
                }
                s.actAs(rec.generation)
                return
            }
            if (budget <= 0) return
        }
    }

    /** A leaf matched: its index, country, activated_at and predecessor_at. */
    internal data class LeafMatch(val index: Long, val country: Fr, val at: Long, val pred: Long)

    /**
     * The predecessor_at with which [leaf] is ours at ([dscKey], [country],
     * activated_at [t]), or null. The chain sets it to the registration's
     * own block time for a switch or re-entry, 0 for a passport never seen
     * before, so those are the only two values to try.
     */
    private fun predecessorOf(idc: Fr, leaf: Fr, dscKey: Fr, country: Fr, t: Long): Long? =
        (if (t == 0L) listOf(0L) else listOf(0L, t)).firstOrNull { Privacy.identityLeaf(idc, dscKey, country, t, it) == leaf }

    /** The match if a leaf of [rec] is ours (its generation's idc) at activated_at = [t]. */
    private fun tryTime(rec: RegRecord, leaves: List<Pair<Long, Fr>>, t: Long): LeafMatch? {
        val countries = (listOf(countryOrZero(rec.country)) + ALL_COUNTRIES).distinct()
        val idc = keys.idc(rec.generation)
        return leaves.firstNotNullOfOrNull { (i, leaf) ->
            countries.firstNotNullOfOrNull { c -> predecessorOf(idc, leaf, rec.dscKey, c, t)?.let { LeafMatch(i, c, t, it) } }
        }
    }

    /**
     * [rec]'s block time from the LCD, asked together with a cover set of
     * other heights (chosen once, uniformly over the chain so far, persisted
     * with the record so a retry asks the same set), in a shuffled order. At
     * most [MAX_COVER_TRIES] fetches; once the LCD answered, its answer is
     * kept and never asked again.
     */
    private fun coverTime(rec: RegRecord): Pair<Long?, RegRecord> {
        rec.chainTime?.let { return it to rec }
        if (rec.coverTries >= MAX_COVER_TRIES) return null to rec
        // Never past the chain's tip: a decoy the chain has not
        // reached yet is no decoy, the LCD sees which height is real.
        val tipHeight = tip?.height ?: readTip().height
        val top = minOf(maxOf(store.state.notesHeight, rec.height), tipHeight).coerceAtLeast(1)
        val cover = rec.cover.ifEmpty {
            val set = LinkedHashSet<Long>().apply { add(rec.height) }
            // Decoys are other registrations' blocks first (a block time is
            // asked for exactly those when restoring), then any height.
            store.state.identityHeights.filter { it in 1..top && it != rec.height }.distinct().shuffled(rng)
                .take(COVER_SET - 1).forEach { set.add(it) }
            val want = minOf(COVER_SET.toLong(), top).toInt()
            while (set.size < want) set.add(1 + (rng.nextDouble() * top).toLong().coerceIn(0, top - 1))
            set.toList()
        }
        var t: Long? = null
        for (h in cover.shuffled(rng)) {
            val x = runCatching { chain.blockTime(h) }.getOrNull()
            if (h == rec.height) t = x
        }
        return t to rec.copy(cover = cover, coverTries = rec.coverTries + 1, chainTime = t)
    }

    /**
     * The fallback search for [rec] from its persisted cursor, spending at
     * most [budget] hashes (and the record's cap): (index, country,
     * activated_at) if found, with the record's new state.
     */
    private fun search(rec: RegRecord, leaves: List<Pair<Long, Fr>>, budget: Long): Pair<LeafMatch?, RegRecord> {
        val hinted = listOf(countryOrZero(rec.country), Fr.ZERO).distinct()
        val others = ALL_COUNTRIES - hinted.toSet()
        val narrowSteps = NARROW_BEFORE + NARROW_AFTER + 1
        val total = narrowSteps + WIDE_BEFORE + WIDE_AFTER + 1
        var cursor = rec.cursor
        var work = rec.work
        var spent = 0L
        val idc = keys.idc(rec.generation)
        while (cursor < total) {
            val narrow = cursor < narrowSteps
            val countries = if (narrow) hinted else others
            val cost = PREDECESSORS * countries.size.toLong() * leaves.size
            if (spent > 0 && spent + cost > budget) break
            if (work + cost > RECORD_SEARCH_CAP) return null to rec.copy(status = RecordStatus.EXHAUSTED, cursor = cursor, work = work)
            val off = if (narrow) offsetAt(cursor, NARROW_BEFORE, NARROW_AFTER) else offsetAt(cursor - narrowSteps, WIDE_BEFORE, WIDE_AFTER)
            cursor++
            work += cost
            spent += cost
            // Checked: a candidate that wraps, or that cannot be a block time, is skipped.
            val t = runCatching { Math.addExact(rec.builtAt, off) }.getOrNull() ?: continue
            if (!timeOk(t)) continue
            for ((i, leaf) in leaves) for (c in countries) {
                predecessorOf(idc, leaf, rec.dscKey, c, t)?.let { pred ->
                    return LeafMatch(i, c, t, pred) to rec.copy(status = RecordStatus.MATCHED, cursor = cursor, work = work)
                }
            }
        }
        return null to rec.copy(status = if (cursor >= total) RecordStatus.EXHAUSTED else RecordStatus.OPEN, cursor = cursor, work = work)
    }

    /**
     * A committed registration whose leaf the wallet has not matched
     * yet. Once the local identity tree holds its index, the leaf is
     * recomputed for the hinted country, unknown, and every A..Z pair; the
     * identity record replaces the pending one. It is never dropped
     * unmatched: a failure is recorded for the UI and retried.
     */
    private fun resolvePending(s: PrivacyState) {
        val p = s.pendingRegistration ?: return
        // Not committed yet as far as the wallet knows (PrivacyWallet.sync looks it up by hash).
        val index = p.leafIndex ?: return
        val activatedAt = p.activatedAt ?: return
        if (index >= store.identityTree.size) {
            s.pendingRegistration = p.copy(failure = null)
            return
        }
        val leaf = store.identityTree.leaf(index)
        val m = countryFor(leaf, p.dscKey, activatedAt, p.countryHint, p.generation)
        if (m != null) {
            // The registration's generation: the wallet acts as it from now on.
            s.slot(p.generation).identity = IdentityRecord(index, p.dscKey, m.first, activatedAt, p.passportNullifier, verified = true, predecessorAt = m.second)
            s.actAs(p.generation)
            s.pendingRegistration = null
        } else {
            s.pendingRegistration = p.copy(
                failure = if (leaf == Fr.ZERO) "the registration's leaf $index has been zeroed"
                else "leaf $index does not match this registration",
            )
        }
    }

    /** (country, predecessor_at) with which [leaf] is ours at [activatedAt], or null. */
    internal fun countryFor(leaf: Fr, dscKey: Fr, activatedAt: Long, hint: String = "", generation: Int = 0): Pair<Fr, Long>? {
        if (leaf == Fr.ZERO) return null
        val hinted = listOf(countryOrZero(hint))
        val idc = keys.idc(generation)
        return (hinted + ALL_COUNTRIES).firstNotNullOfOrNull { c -> predecessorOf(idc, leaf, dscKey, c, activatedAt)?.let { c to it } }
    }

    /** Whether the identity the wallet acts as is registered: its leaf is in the tree as recorded (LIVE), zeroed since, or none. */
    fun identityStatus(): IdentityStatus {
        val s = store.state
        val id = s.identity ?: return IdentityStatus.NONE
        if (id.leafIndex >= store.identityTree.size) return IdentityStatus.NONE
        val want = Privacy.identityLeaf(keys.idc(s.generation), id.dscKey, id.country, id.activatedAt, id.predecessorAt)
        return if (store.identityTree.leaf(id.leafIndex) == want) IdentityStatus.LIVE else IdentityStatus.ZEROED
    }
}
