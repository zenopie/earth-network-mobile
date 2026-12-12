package network.erth.wallet.privacy.sync

import network.erth.wallet.privacy.zk.FileNodeStore
import network.erth.wallet.privacy.zk.Fr
import network.erth.wallet.privacy.zk.MemNodeStore
import network.erth.wallet.privacy.zk.MerkleTree
import network.erth.wallet.privacy.zk.NodeStore
import org.json.JSONObject
import java.io.File

/**
 * The wallet's privacy data on disk (or in memory, for tests): [state] and the
 * trees. One directory per wallet, named by a hash of its owner key so
 * wallets in the same app never share notes. Three trees: the pool's notes,
 * the identity leaves and the stake notes.
 */
class PrivacyStore private constructor(
    private val dir: File?,
    /** The install's data key ([StateSeal]); null only for a store with no file. */
    private val key: ByteArray? = null,
    private val walletId: String = "",
) {
    private val noteNodes: NodeStore = dir?.let { FileNodeStore(File(it, "notes")) } ?: MemNodeStore()
    private val identityNodes: NodeStore = dir?.let { FileNodeStore(File(it, "identity")) } ?: MemNodeStore()
    private val stakeNodes: NodeStore = dir?.let { FileNodeStore(File(it, "stake")) } ?: MemNodeStore()

    /** state.json exists but does not parse: shown as an error, never silently replaced by an empty state. */
    class CorruptState(message: String, cause: Throwable?) : java.io.IOException(message, cause)

    /** What the file held: plaintext from before sealing (sealed on load), or another install's sealed data (dropped). */
    private var loadedAs: StateSeal.Contents? = null

    var state: PrivacyState = dir?.let { File(it, STATE).takeIf(File::exists) }?.let { f ->
        val contents = try {
            StateSeal.open(f.readBytes(), key, walletId)
        } catch (e: Exception) {
            throw CorruptState("this wallet's private data (${f.name}) is unreadable: ${e.javaClass.simpleName}", e)
        }
        loadedAs = contents
        when (contents) {
            is StateSeal.Contents.OtherKey -> null
            is StateSeal.Contents.Legacy -> parse(f, contents.json)
            is StateSeal.Contents.Opened -> parse(f, contents.json)
        }
    } ?: PrivacyState()
        private set

    private fun parse(f: File, json: JSONObject): PrivacyState = try {
        PrivacyState.fromJson(json)
    } catch (e: Exception) {
        throw CorruptState("this wallet's private data (${f.name}) is unreadable: ${e.message}", e)
    }

    val noteTree = MerkleTree(noteNodes, state.notesNext)
    val identityTree = MerkleTree(identityNodes, state.identityNext)
    val stakeTree = MerkleTree(stakeNodes, state.stakeNext)

    init {
        when (loadedAs) {
            // Sealed under an earlier install's key (the wallet storage, and
            // with it the key, was made anew): unreadable, and everything in
            // it is found again by a sync from the mnemonic. Its trees go too.
            is StateSeal.Contents.OtherKey -> { noteTree.clear(); identityTree.clear(); stakeTree.clear(); save() }
            // Plaintext from before sealing: sealed now, not at some later save,
            // and the plaintext's blocks overwritten.
            is StateSeal.Contents.Legacy -> if (key != null) save(scrubOld = true)
            else -> {}
        }
        loadedAs = null
    }

    /**
     * Persists state after the trees, so a crash between the two leaves state
     * behind (and resyncs) rather than ahead. The state is written to a temp
     * file, fsynced, then renamed over state.json (atomic on one filesystem)
     * and any failure throws (never silent).
     */
    @Synchronized
    fun save() = save(scrubOld = false)

    @Synchronized
    private fun save(scrubOld: Boolean) {
        noteTree.flush(); identityTree.flush(); stakeTree.flush()
        val d = dir ?: return
        val k = key ?: throw IllegalStateException("a stored wallet's private data needs the data key to be saved")
        writeState(d, StateSeal.seal(state.toJson().toString().toByteArray(Charsets.UTF_8), k, walletId), scrubOld)
    }

    /**
     * Forgets the synced data. On the same chain (an inconsistent sync, a
     * root mismatch) it keeps the Groundworks split, the registration (its
     * leaf only when it was matched against a verified tree, or the one
     * pending) and what the wallet itself cast (claims, caretaker split,
     * handle, the moves, its stake votes); a different chain or genesis (a
     * relaunch under the same chain id) keeps only the Groundworks split.
     */
    @Synchronized
    fun reset(chainId: String?, genesis: String? = state.genesis) {
        noteTree.clear()
        identityTree.clear()
        stakeTree.clear()
        val old = state
        state = PrivacyState().apply {
            this.chainId = chainId
            this.genesis = genesis
            groundworksSplit = old.groundworksSplit
            groundworksChosen = old.groundworksChosen
            if (old.chainId == chainId && old.genesis == genesis) {
                // Every generation's slot: registrations (verified ones), handles, splits, moves.
                keepSlots(old, this) { it.verified }
                pendingRegistration = old.pendingRegistration
                registrationKeepUntil = old.registrationKeepUntil
                claimedDays.addAll(old.claimedDays)
                keepHandleState(old, this)
                pendingUnbonds.addAll(old.pendingUnbonds)
                stakeVotes.addAll(old.stakeVotes)
                // What it sent and expects: the resync finds the notes again and folds them in.
                activity = old.activity.copy()
                baseVintage = old.baseVintage
                labelWindowSeconds = old.labelWindowSeconds
                // Notes a tx in flight spends stay unspendable through the resync.
                carriedMarks.putAll(old.carriedMarks)
                for (n in old.notes) if (n.unspent && n.pendingAt != null) carriedMarks[n.nf.toHex()] = CarriedMark(n.pendingAt, n.pendingUntil, n.pendingTx)
                for (n in old.stakeNotes) if (n.unspent && n.pendingAt != null) carriedMarks[n.nf.toHex()] = CarriedMark(n.pendingAt, n.pendingUntil, n.pendingTx)
            } else if (old.chainId == null) {
                // Never synced: what a switch moved to this identity was
                // recorded for the chain the app follows (PrivacySession.recorderFor).
                keepSlots(old, this) { false }
                keepHandleState(old, this)
                // A gas grant asked for before the first sync is still expected.
                activity = old.activity.copy()
            }
        }
        save()
    }

    /**
     * What a reset keeps of the moves and state records: the records already
     * applied are not applied again over what the wallet did since (a resync
     * reads them from the start), and moves in flight stay in flight.
     */
    private fun keepHandleState(old: PrivacyState, s: PrivacyState) {
        s.voidRecordHeights.addAll(old.voidRecordHeights)
        s.verifiedHeight = old.verifiedHeight
    }

    /**
     * Every generation's slot (what each identity holds and its moves, the
     * records applied: see [keepHandleState]), the generation the wallet
     * acts as and its floor; a registration only where [keepIdentity].
     */
    private fun keepSlots(old: PrivacyState, s: PrivacyState, keepIdentity: (IdentityRecord) -> Boolean) {
        s.generation = old.generation
        s.generationFloor = old.generationFloor
        old.slots.forEach { (g, slot) -> s.slots[g] = slot.copy(keepIdentity) }
    }

    /**
     * A relaunch of the same chain id under a new genesis, confirmed by the
     * LCD: the synced data goes, but the registration stays (the
     * identity record, its passport nullifier, a pending registration) and
     * so does the Groundworks split; the old chain's bookkeeping does not.
     */
    @Synchronized
    fun switchGenesis(genesis: String) {
        noteTree.clear()
        identityTree.clear()
        stakeTree.clear()
        val old = state
        state = PrivacyState().apply {
            chainId = old.chainId
            this.genesis = genesis
            groundworksSplit = old.groundworksSplit
            groundworksChosen = old.groundworksChosen
            // The registration stays: every generation's, and which the wallet acts as.
            generation = old.generation
            generationFloor = old.generationFloor
            old.slots.forEach { (g, slot) -> slot.identity?.let { id -> slot(g).identity = id } }
            pendingRegistration = old.pendingRegistration?.copy(failure = null)
            registrationKeepUntil = old.registrationKeepUntil
        }
        save()
    }

    companion object {
        private const val STATE = "state.json"

        fun memory(): PrivacyStore = PrivacyStore(null)

        /** [key]: the install's data key (SessionManager.dataKey), which seals state.json. */
        fun open(root: File, walletId: String, key: ByteArray): PrivacyStore =
            PrivacyStore(File(root, "privacy/$walletId").apply { mkdirs() }, key.copyOf(), walletId)

        /**
         * [bytes] (sealed) as dir/state.json: a temp file, fsynced, then
         * renamed over it (rename(2) is atomic within one filesystem;
         * java.nio.file needs API 26, minSdk is 24); any failure throws.
         * [scrubOld]: the file replaced is plaintext from before sealing, so
         * it is held open across the rename and its blocks overwritten with
         * zeros through that descriptor before it is let go. A crash before
         * the rename leaves the plaintext to migrate again, never a zeroed
         * state. Best effort: on flash the FTL may write the zeros elsewhere
         * and keep the old blocks until they are erased, and file-based
         * encryption is what really covers them.
         */
        private fun writeState(d: File, bytes: ByteArray, scrubOld: Boolean) {
            val tmp = File(d, "$STATE.tmp")
            java.io.FileOutputStream(tmp).use { out ->
                out.write(bytes)
                out.flush()
                out.fd.sync()
            }
            val target = File(d, STATE)
            val old = if (scrubOld && target.exists()) runCatching { java.io.RandomAccessFile(target, "rw") }.getOrNull() else null
            try {
                if (!tmp.renameTo(target)) throw java.io.IOException("could not save this wallet's private data")
                old?.let { r -> runCatching { zeroFill(r) } }
            } finally {
                old?.let { runCatching { it.close() } }
            }
        }

        private fun zeroFill(r: java.io.RandomAccessFile) {
            val zeros = ByteArray(64 * 1024)
            var left = r.length()
            r.seek(0)
            while (left > 0) { val n = minOf(left, zeros.size.toLong()).toInt(); r.write(zeros, 0, n); left -= n }
            r.fd.sync()
        }

        /**
         * Open stores by directory. [sharedStores] holds them while a
         * session is open; [lockAll] lets go of it, and only [liveStores]
         * (weak) still finds one that a tx finishing after the lock
         * holds, so the next unlock reopens that same instance and never a
         * second one beside it. One nothing holds is gone, key copy and
         * decrypted state with it.
         */
        private val sharedStores = HashMap<String, PrivacyStore>()
        private val liveStores = HashMap<String, java.lang.ref.WeakReference<PrivacyStore>>()

        /**
         * The process's one store for a wallet's directory:
         * two instances on one directory each save their whole state over
         * the other's. Every app path opens stores through this.
         */
        fun shared(root: File, walletId: String, key: ByteArray): PrivacyStore = synchronized(sharedStores) {
            val dir = File(root, "privacy/$walletId").canonicalPath
            sharedStores[dir]?.let { return it }
            val s = liveStores[dir]?.get() ?: open(root, walletId, key)
            sharedStores[dir] = s
            liveStores[dir] = java.lang.ref.WeakReference(s)
            s
        }

        /** At lock: the process stops holding any store (see [sharedStores]). */
        fun lockAll() = synchronized(sharedStores) {
            sharedStores.clear()
            liveStores.values.removeAll { it.get() == null }
        }

        /**
         * Seals every wallet's plaintext state.json from before sealing
         * under [key], not just the stores the user opens again: a wallet
         * never selected after the upgrade would otherwise keep its notes,
         * registration and handle in plaintext. The store id (the directory
         * name) is all the seal's AAD needs. A store open in this process is
         * skipped (opening one seals it); the lock is held per directory,
         * so none opens mid-seal. Returns how many were sealed; one that
         * fails is left for the next unlock.
         */
        fun sealLegacy(root: File, key: ByteArray): Int {
            val dirs = File(root, "privacy").listFiles { f -> f.isDirectory } ?: return 0
            var sealed = 0
            for (d in dirs) {
                val f = File(d, STATE)
                if (!f.isFile) continue
                synchronized(sharedStores) {
                    val path = d.canonicalPath
                    if (sharedStores.containsKey(path) || liveStores[path]?.get() != null) return@synchronized
                    runCatching {
                        val plain = f.readBytes()
                        val c = StateSeal.open(plain, key, d.name)
                        if (c is StateSeal.Contents.Legacy) {
                            writeState(d, StateSeal.seal(plain, key, d.name), scrubOld = true)
                            plain.fill(0)
                            sealed++
                        }
                    }
                }
            }
            return sealed
        }

        /**
         * Deletes a wallet's private data (notes, identity, records, trees)
         * when the wallet is forgotten: every file is overwritten
         * with zeros and synced before it is unlinked (best effort on flash,
         * where the FTL may keep old blocks; the app's sandbox is the real
         * boundary). [walletId] null: every wallet's.
         */
        fun delete(root: File, walletId: String? = null) {
            val target = if (walletId == null) File(root, "privacy") else File(root, "privacy/$walletId")
            synchronized(sharedStores) {
                val prefix = target.canonicalPath
                sharedStores.keys.removeAll { it == prefix || it.startsWith(prefix + File.separator) }
                liveStores.keys.removeAll { it == prefix || it.startsWith(prefix + File.separator) }
            }
            if (!target.exists()) return
            target.walkBottomUp().forEach { f ->
                if (f.isFile) runCatching { java.io.RandomAccessFile(f, "rw").use { zeroFill(it) } }
                if (!f.delete() && f.exists()) throw java.io.IOException("could not delete ${f.name}")
            }
        }
    }
}
