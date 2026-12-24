package network.erth.wallet.privacy

import com.google.protobuf.ByteString
import cosmos.gov.v1.WeightedVoteOption
import network.erth.earth.proto.allocation.AllocationWeight
import network.erth.earth.proto.assembly.MsgProposeRemoval
import network.erth.earth.proto.assembly.MsgVoteProposal
import network.erth.earth.proto.assembly.MsgVoteRemoval
import network.erth.earth.proto.assembly.VoteOption
import network.erth.earth.proto.dex.MsgAddLiquidityShielded
import network.erth.earth.proto.dex.MsgNoteSwap
import network.erth.earth.proto.dex.MsgRemoveLiquidityShielded
import network.erth.earth.proto.personhood.MsgBindHandle
import network.erth.earth.proto.personhood.MsgClaimAnml
import network.erth.earth.proto.personhood.MsgClaimAnmlDays
import network.erth.earth.proto.personhood.MsgMoveCaretaker
import network.erth.earth.proto.personhood.MsgMoveHandle
import network.erth.earth.proto.personhood.MsgRegister
import network.erth.earth.proto.personhood.MsgSetCaretaker
import network.erth.earth.proto.shielded.MsgSend
import network.erth.earth.proto.shieldedstaking.MsgCheckIn
import network.erth.earth.proto.shieldedstaking.MsgDelegate
import network.erth.earth.proto.shieldedstaking.MsgRedelegate
import network.erth.earth.proto.shieldedstaking.MsgRestake
import network.erth.earth.proto.shieldedstaking.MsgStakeVote
import network.erth.earth.proto.shieldedstaking.MsgUndelegate
import network.erth.wallet.chain.math.StakingApr
import network.erth.wallet.privacy.keys.FullViewingKey
import network.erth.wallet.privacy.keys.IncomingViewingKey
import network.erth.wallet.privacy.keys.OutgoingViewingKey
import network.erth.wallet.privacy.keys.PaymentDisclosure
import network.erth.wallet.privacy.keys.PrivacyKeys
import network.erth.wallet.privacy.keys.ShieldedAddress
import network.erth.wallet.privacy.note.OwnedNote
import network.erth.wallet.privacy.note.OwnedStakeNote
import network.erth.wallet.privacy.note.StakeLabel
import network.erth.wallet.privacy.prove.MembershipWitness
import network.erth.wallet.privacy.prove.VoteLayout
import network.erth.wallet.privacy.prove.VoteSlot
import network.erth.wallet.privacy.prove.VoteWitness
import network.erth.wallet.privacy.sync.PendingUnbond
import network.erth.wallet.privacy.sync.StakeVoteRecord
import network.erth.wallet.privacy.sync.ChainRoots
import network.erth.wallet.privacy.sync.IdentityRecord
import network.erth.wallet.privacy.sync.IdentitySlot
import network.erth.wallet.privacy.sync.PendingMove
import network.erth.wallet.privacy.tx.MoveWitnessSpec
import network.erth.wallet.privacy.prove.MoveWitness
import network.erth.wallet.privacy.sync.PendingRegistration
import network.erth.wallet.privacy.sync.PrivacyIndexer
import network.erth.wallet.privacy.sync.PrivacyStore
import network.erth.wallet.privacy.sync.WalletSync
import network.erth.wallet.privacy.tx.Assembled
import network.erth.wallet.privacy.tx.BundleBuilder
import network.erth.wallet.privacy.tx.BundlePlan
import network.erth.wallet.privacy.tx.MembershipWitnessSpec
import network.erth.wallet.privacy.tx.ClaimWitnessSpec
import network.erth.wallet.privacy.prove.ClaimWitness
import network.erth.wallet.privacy.tx.NoteOut
import network.erth.wallet.privacy.tx.NoteSelection
import network.erth.wallet.privacy.tx.PrivateChain
import network.erth.wallet.privacy.tx.PrivateMsgs
import network.erth.wallet.privacy.tx.PrivateTxEngine
import network.erth.wallet.privacy.tx.Prover
import network.erth.wallet.privacy.tx.StakePlan
import network.erth.wallet.privacy.tx.StakeSelection
import network.erth.wallet.privacy.tx.TxResult
import network.erth.wallet.privacy.tx.VoteWitnessSpec
import network.erth.wallet.privacy.zk.IndexedTree
import network.erth.wallet.privacy.zk.DebtTree
import network.erth.wallet.privacy.zk.Merkle
import network.erth.wallet.privacy.chain.PrivacyQueries
import network.erth.wallet.privacy.zk.Fr
import network.erth.wallet.privacy.zk.Privacy
import network.erth.wallet.privacy.handles.HandleEntry
import network.erth.wallet.privacy.handles.Handles
import java.math.BigDecimal


/**
 * One wallet's private side: its notes, stake notes and registration, kept in
 * sync with the chain through the indexer, and every private action the chain
 * offers, laid out as Orchard-style bundles (any number of notes, any asset,
 * padded to at least two actions), proven, signed and broadcast as an
 * unsigned tx whose fee comes out of the bundle's ERTH balance.
 *
 * Blocking throughout: call from an IO thread.
 */
class PrivacyWallet(
    val keys: PrivacyKeys,
    val store: PrivacyStore,
    internal val indexer: PrivacyIndexer,
    internal val chain: PrivateChain,
    internal val reads: PrivacyChainReads,
    prover: Prover,
    val chainId: String,
    /** The chain's own trees, every synced root is checked against. */
    internal val roots: ChainRoots,
    internal val now: () -> Long = { System.currentTimeMillis() / 1000 },
    /**
     * Whether a tx result's code and codespace can be taken as the chain's,
     * given the LCD that answered it: the node is reached over https. An own
     * node over plain http answers for anyone on its network, so its codes
     * move nothing persistent.
     */
    internal val chainCodesTrusted: (lcd: String) -> Boolean = { true },
) {
    internal val engine = PrivateTxEngine(chainId, chain, prover, verifiedHeight = { store.state.verifiedHeight })

    val address: ShieldedAddress get() = keys.address
    val fullViewingKey: FullViewingKey get() = keys.fullViewingKey
    val incomingViewingKey: IncomingViewingKey get() = keys.incomingViewingKey
    val outgoingViewingKey: OutgoingViewingKey get() = keys.outgoingViewingKey

    /** Per-transaction `erthpay1...` payment disclosures recorded for a sent tx hash. */
    fun paymentDisclosures(txHash: String): List<Pair<PaymentProofRecord, PaymentDisclosure>> {
        val sent = synchronized(store) {
            store.state.activity.sent.firstOrNull { it.hash.equals(txHash, ignoreCase = true) }
        } ?: return emptyList()
        return sent.paymentProofs.mapNotNull { rec ->
            runCatching { rec to rec.disclosure(sent.hash) }.getOrNull()
        }
    }

    /**
     * The identity generation this wallet acts as (PrivacyKeys): its
     * registration, handle, split and votes are that identity's. A
     * registration of a later one moves it up once it lands.
     */
    val generation: Int get() = store.state.generation

    /** The idc of the identity this wallet acts as. */
    val idc: Fr get() = keys.idc(generation)

    @Synchronized
    fun sync(): WalletSync.Result {
        val r = syncOnce()
        lastSyncAt = System.currentTimeMillis()
        lastSync = r
        return r
    }

    @Volatile private var lastSyncAt = 0L
    private var lastSync: WalletSync.Result? = null

    /**
     * [sync], unless one finished in the last [maxAgeMs]. Screens that read
     * the store ask for this before reading, and the lock does the rest: a
     * reader that waited on a sync another screen started gets that sync's
     * notes rather than starting a second round of the same reads.
     */
    @Synchronized
    fun syncIfStale(maxAgeMs: Long = 3_000): WalletSync.Result =
        lastSync?.takeIf { System.currentTimeMillis() - lastSyncAt < maxAgeMs } ?: sync()

    private fun syncOnce(): WalletSync.Result {
        fillPendingRegistration()
        runCatching { resolvePendingMoves() }
        // The validator list (Query/Validators, whole) is read again with
        // every sync, as with every quote: what pickers and stake values
        // show, and the derth denoms sync names stake notes by. A failed read
        // keeps the last one.
        runCatching { reads.validators() }
        return WalletSync(indexer, store, keys, chainId, roots, now).sync().also { runCatching { resolveUnbonds() } }
    }

    /**
     * A registration recorded at acceptance whose block the wallet has
     * not seen (the wait timed out, the app was killed) is looked up by its
     * hash: committed, it gets its leaf index and activated_at; failed in its
     * block, the failure is kept for the UI (a new registration replaces it).
     */
    private fun fillPendingRegistration() {
        val p = store.state.pendingRegistration ?: return
        if (p.leafIndex != null || p.failure?.startsWith(TX_FAILED) == true) return
        val r = runCatching { chain.tx(p.txHash) }.getOrNull() ?: return
        store.state.pendingRegistration = if (r.code != 0) {
            store.state.activity.fail(p.txHash, "failed in its block (code ${r.code})", r.height.takeIf { it > 0 })
            p.copy(failure = "$TX_FAILED (code ${r.code}): ${r.log.take(200)}")
        } else {
            val index = r.attr("register", "leaf_index")?.toLongOrNull() ?: return
            p.copy(leafIndex = index, activatedAt = r.time, failure = null)
        }
        store.save()
    }

    @Synchronized
    fun identityStatus(): WalletSync.IdentityStatus = WalletSync(indexer, store, keys, chainId, roots, now).identityStatus()

    /** A committed registration whose leaf is not matched yet (null: none), and why, if it failed. */
    val pendingRegistration: PendingRegistration? get() = store.state.pendingRegistration

    val notes: List<OwnedNote> get() = store.state.notes.toList()

    val stakeNotes: List<OwnedStakeNote> get() = synchronized(this) { store.state.stakeNotes.toList() }

    /** Spendable pool balance per denom (pending spends excluded). */
    fun poolBalances(): Map<String, Long> =
        store.state.notes.filter { it.unspent && it.pendingAt == null }
            .groupBy { it.note.denom }.mapValues { (_, ns) -> Amounts.satSum(ns) { it.note.value } }

    /** Stake (derth/<valoper>) per denom: owner-locked, never sendable. */
    fun stakeBalances(): Map<String, Long> =
        store.state.stakeNotes.filter { it.spendable }.groupBy { it.denom }.mapValues { (_, ns) -> Amounts.satSum(ns) { it.amount } }

    /** Everything held privately: the pool's denoms and the stake denoms. */
    fun balances(): Map<String, Long> = poolBalances() + stakeBalances()

    /** x/shielded max_actions_per_bundle: the most notes (and outputs) one bundle carries. */
    fun maxActions(): Int = chain.maxActionsPerBundle()

    /** A note the chain will mint to us: fresh secrets, their v2 ciphertext to our own address. */
    internal fun mint(denom: String): NoteOut = NoteOut.mintToSelf(keys, denom)

    internal fun today(): Long = now() / SECONDS_PER_DAY

    /**
     * The chain's time, the LCD tip's block time, for what the
     * chain checks against its own clock (predecessor bounds, the removal
     * day); the device clock only when the node cannot say.
     */
    internal fun chainNow(): Long = runCatching { roots.latestBlock()?.time }.getOrNull()?.takeIf { it > 0 } ?: now()

    // ---- running ------------------------------------------------------------

    /**
     * Proves and broadcasts. Only on trees the chain itself vouched for at
     * the last sync: a proof over an indexer's forged tree is refused by
     * the chain anyway, and its notes may not exist.
     */
    @Synchronized
    internal fun run(
        act: Act,
        memo: String = "",
        accepted: (hash: String, timeoutHeight: Long) -> Unit = { _, _ -> },
        rejected: (hash: String) -> Unit = {},
        assemble: (fee: Long) -> Assembled,
    ): TxResult {
        requireVerified()
        requireFreshAnchor()
        // The spent notes are marked before the tx is sent,
        // under its hash: a wait that times out (the tx may still land), a
        // lost answer or a killed app never leaves them spendable. They stay
        // pending until the chain is past the tx's timeout_height and says the
        // tx is not in a block (WalletSync.releaseStalePending).
        var sent: String? = null
        val (result, _) = try {
            tipChecked {
                engine.run(assemble, memo, shownFee.get(), accepted = { hash, a, timeout ->
                    markPending(a.spends, a.stakeSpends, timeout, hash)
                    recordSent(act, hash, a)
                    sent = hash
                    accepted(hash, timeout)
                }, rejected = { hash, a ->
                    unmarkPending(a.spends, a.stakeSpends, hash)
                    synchronized(store) { store.state.activity.drop(hash); store.save() }
                    sent = null
                    rejected(hash)
                })
            }
        } catch (e: Exception) {
            // The broadcast's own wait saw it fail in its block: the activity row says why.
            sent?.let { h -> if (e is java.io.IOException && e.message?.startsWith(TX_FAILED_PREFIX) == true) noteOutcome(h) { it.fail(h, e.message!!.take(200)) } }
            throw e
        }
        noteOutcome(result.hash) { it.confirm(result.hash, result.height, result.time.takeIf { t -> t > 0 }) }
        return result
    }

    /**
     * What a private tx is, for the activity list ([PrivateActivity]):
     * its kind, who it is with where the wallet knows (a handle, its own new
     * identity), and the notes the chain mints to this wallet in the same tx
     * (shown as what came in). Its coins and fee are read from the tx itself.
     */
    class Act(val kind: PrivateActivityKind, val counterparty: String = "", val receives: List<NoteOut> = emptyList())

    /** Records a tx the node took in the sealed store's activity: never looked up by hash for it. */
    internal fun recordSent(act: Act, hash: String, a: Assembled) {
        val own = keys.ownerPk
        val outs = a.bundles.flatMap { b -> b.actions.map { it.out } }
        val back = outs.filter { o -> o.note != null && o.note.pc(own) == o.pc }
        val stakeBack = listOfNotNull(
            a.stake?.let { p -> ActivityCoin(p.denom, p.out.amount) },
            a.stake?.credit?.let { c -> ActivityCoin(c.denom, c.out.amount) },
        )
        val (o, i) = PrivateActivity.coins(
            PrivateActivity.ofNotes(a.spends), back.map { ActivityCoin(it.denom, it.value) },
            PrivateActivity.ofStake(a.stakeSpends), stakeBack, a.fee,
        )
        val change = back.map { it.note!!.rho.toHex() } +
            listOfNotNull(a.stake?.out?.rho?.toHex(), a.stake?.credit?.out?.rho?.toHex())
        val proofs = ArrayList<PaymentProofRecord>()
        a.bundles.firstOrNull()?.let { firstBundle ->
            firstBundle.actions.forEachIndexed { idx, actAction ->
                if (idx <= 0xffff) {
                    val out = actAction.out
                    val recipient = out.recipient
                    val esk = out.esk
                    if (recipient != null && esk != null && out.value > 0 && recipient.ownerPk != own) {
                        val memoStr = out.note?.memo?.let { String(it, Charsets.UTF_8) } ?: ""
                        proofs.add(
                            PaymentProofRecord(
                                actionIndex = idx,
                                recipient = recipient.encode(),
                                eskHex = esk.joinToString("") { "%02x".format(it.toInt() and 0xff) },
                                denom = out.denom,
                                value = out.value,
                                memo = memoStr,
                            ),
                        )
                    }
                }
            }
        }
        val tx = SentPrivateTx(
            hash = hash, kind = act.kind, generation = generation, counterparty = act.counterparty, fee = a.fee, submittedAt = now(),
            outs = o, ins = i, change = change, receives = act.receives.mapNotNull { it.note?.rho?.toHex() },
            spent = (a.spends.map { it.nf } + a.stakeSpends.map { it.nf }).map { it.toHex() },
            paymentProofs = proofs,
        )
        synchronized(store) { store.state.activity.record(tx); store.save() }
    }

    /** A tx an existing check already looked up (a move, an undelegation, a vote): its activity row takes the outcome. */
    internal fun outcome(r: TxResult) = noteOutcome(r.hash) {
        if (r.code == 0) it.confirm(r.hash, r.height, r.time.takeIf { t -> t > 0 })
        else it.fail(r.hash, "${PrivateActivity.FAILED_IN_BLOCK} (code ${r.code})", r.height.takeIf { h -> h > 0 })
    }

    internal fun noteOutcome(hash: String, f: (ActivityLog) -> Unit) = runCatching {
        synchronized(store) { f(store.state.activity); store.save() }
    }

    /**
     * Notes the chain will mint to this wallet later, by what they are
     * (a gas grant, an unbonding payout, a withdrawal's legs, a shield's
     * note): their received row says so. Local, like the rest of the activity.
     */
    fun expect(kind: PrivateActivityKind, vararg notes: NoteOut) {
        if (notes.isEmpty()) return
        runCatching { synchronized(store) { notes.forEach { n -> n.note?.let { store.state.activity.expect(it.rho, kind) } }; store.save() } }
    }

    /** Private activity rows, newest first (local: [PrivateActivity.rows]). */
    fun activity(): List<PrivateActivityRow> = synchronized(store) { PrivateActivity.rows(store.state) }

    /**
     * A tip far past the last verified sync height is either a
     * stale sync (sync, and try once more) or a node lying about the tip
     * (refused again: nothing was laid out, proven or sent).
     */
    internal fun <T> tipChecked(block: () -> T): T = try {
        block()
    } catch (e: PrivateTxEngine.TipOutOfRange) {
        sync()
        requireVerified()
        try {
            block()
        } catch (e: PrivateTxEngine.TipOutOfRange) {
            throw SyncFirst("the node says the chain is at height ${e.tip}, far past the ${e.verified} this wallet verified; try another node or sync again")
        }
    }

    /**
     * Only on roots verified by the last sync, in that sync's own
     * generation (a sync that failed part way leaves them unverified).
     */
    internal fun requireVerified() {
        val s = store.state
        check(s.rootsVerified && s.verifiedGeneration == s.syncGeneration) {
            s.rootsError ?: "the wallet has not checked its notes against the chain yet; sync again"
        }
    }

    /**
     * Whether the local note tree's root, every bundle's anchor, stays an
     * anchor long enough: CheckTx refuses one lapsing within
     * 120 s of the last block, and a proposer leaves out a tx whose anchor
     * lapsed by its block. [ANCHOR_MARGIN] covers proving and the tx's
     * timeout_height on top. Null: the node could not say (the chain's own
     * check stands).
     */
    internal fun anchorFresh(): Boolean? {
        if (store.noteTree.size == 0L) return true
        val rec = runCatching { roots.noteRoot(store.noteTree.root()) }.getOrNull() ?: return null
        if (!rec.valid) return false
        val exp = rec.expiresAt ?: return null
        return exp == 0L || exp >= Handles.satAdd(chainNow(), ANCHOR_MARGIN)
    }

    /**
     * A root lapsing soon is replaced by a newer one before anything is laid
     * out: sync (newer notes, a newer root), and refuse if it is still too
     * old (an indexer behind the chain).
     */
    internal fun requireFreshAnchor() {
        if (anchorFresh() != false) return
        sync()
        requireVerified()
        if (anchorFresh() == false) {
            throw SyncFirst("this wallet's notes are anchored to a note tree the chain stops accepting within ${ANCHOR_MARGIN / 60} minutes; sync again and retry")
        }
    }

    /** What [run] would charge, without proving (placeholder nullifiers): for a confirm sheet. */
    fun quote(assemble: (fee: Long) -> Assembled): PrivateTxEngine.Quote = tipChecked { engine.quote(assemble) }

    internal fun markPending(spent: List<OwnedNote>, stake: List<OwnedStakeNote>, timeoutHeight: Long, hash: String) {
        val positions = spent.map { it.position }.toSet()
        val stakePositions = stake.map { it.position }.toSet()
        val s = store.state
        val t = now()
        for (i in s.notes.indices) if (s.notes[i].position in positions) s.notes[i] = s.notes[i].copy(pendingAt = t, pendingUntil = timeoutHeight, pendingTx = hash)
        for (i in s.stakeNotes.indices) if (s.stakeNotes[i].position in stakePositions) {
            s.stakeNotes[i] = s.stakeNotes[i].copy(pendingAt = t, pendingUntil = timeoutHeight, pendingTx = hash)
        }
        store.save()
    }

    /** A broadcast refused outright (in no mempool): the notes it marked are spendable again. */
    internal fun unmarkPending(spent: List<OwnedNote>, stake: List<OwnedStakeNote>, hash: String) {
        val positions = spent.map { it.position }.toSet()
        val stakePositions = stake.map { it.position }.toSet()
        val s = store.state
        for (i in s.notes.indices) if (s.notes[i].position in positions && s.notes[i].pendingTx == hash) {
            s.notes[i] = s.notes[i].copy(pendingAt = null, pendingUntil = null, pendingTx = null)
        }
        for (i in s.stakeNotes.indices) if (s.stakeNotes[i].position in stakePositions && s.stakeNotes[i].pendingTx == hash) {
            s.stakeNotes[i] = s.stakeNotes[i].copy(pendingAt = null, pendingUntil = null, pendingTx = null)
        }
        store.save()
    }

    /**
     * A bundle releasing [release] (per denom, the fee included in uerth) and
     * paying [outputs], from whichever notes cover it; [forced] are spent
     * whatever (a merge), their surplus coming back as change.
     */
    internal fun bundle(outputs: List<NoteOut> = emptyList(), release: Map<String, Long>, forced: List<OwnedNote> = emptyList()): BundlePlan =
        BundleBuilder.plan(keys, store.noteTree, store.state.notes, outputs, release, maxActions(), forced = forced)

    /** A bundle whose only balance is [fee] uerth: a private action's fee. */
    internal fun feeBundle(fee: Long): BundlePlan = bundle(release = mapOf(FEE to fee))

    internal fun plus(a: Map<String, Long>, d: String, v: Long): Map<String, Long> = a + (d to Math.addExact(a[d] ?: 0L, v))

    // ---- membership ---------------------------------------------------------

    internal fun identity(): IdentityRecord {
        val id = store.state.identity ?: throw IllegalStateException("this wallet has no registration")
        check(identityStatus() == WalletSync.IdentityStatus.LIVE) { "this wallet's registration is no longer live; register again" }
        return id
    }

    /**
     * A membership proof's witness for [scope] under the chain's statement:
     * activated_at <= [maxActivation], predecessor_at <= [maxPredecessor]
     * (Privacy.NO_BOUND: none).
     */
    @Synchronized
    internal fun membership(scope: Fr, excludedDsc: Fr, excludedCountry: Fr, maxActivation: Long, maxPredecessor: Long): MembershipWitnessSpec {
        val id = identity()
        if (id.activatedAt > maxActivation) {
            throw NotYet(maxOf(0, id.activatedAt - maxActivation))
        }
        if (id.predecessorAt > maxPredecessor) {
            throw NotYet(maxOf(0, id.predecessorAt - maxPredecessor))
        }
        val tree = store.identityTree
        val path = tree.path(id.leafIndex)
        val root = tree.root()
        return MembershipWitnessSpec { signal ->
            MembershipWitness(
                idSecret = keys.idSecret(generation), dscKey = id.dscKey, country = id.country, activatedAt = id.activatedAt,
                predecessorAt = id.predecessorAt,
                leafIndex = id.leafIndex, siblings = path, root = root, scope = scope, signal = signal,
                excludedDsc = excludedDsc, excludedCountry = excludedCountry, maxActivation = maxActivation,
                maxPredecessor = maxPredecessor,
            )
        }
    }

    /** The chain is ahead of the local trees for what is asked: sync, then try again. */
    class SyncFirst(message: String) : IllegalStateException(message)

    /** The identity is too recent for this action (or replaced another too recently); it opens [waitSeconds] from now. */
    open class NotYet(val waitSeconds: Long, message: String = notYetText(waitSeconds)) : Exception(message)

    /**
     * A renewal or refresh sent with no bound, by an identity
     * whose own bound has not passed, which the chain refused (in its ante,
     * before any fee): this identity holds nothing there.
     */
    class NotHeld(waitSeconds: Long) : NotYet(
        waitSeconds,
        "the chain says this identity holds nothing live here (nothing was charged): a lapsed one renews only as a new claim, " +
            "and this identity replaced another too recently to make one; that opens in ${waitSeconds / SECONDS_PER_DAY + 1} days",
    )

    /**
     * [handle] is in its renewal period, so renewing or
     * changing it is bounded like a claim, which this identity (it replaced
     * another too recently) cannot make yet. Nothing was sent.
     */
    class HandleNotLive(val handle: String, waitSeconds: Long) : NotYet(
        waitSeconds,
        "@$handle is past its expiry (in its renewal period): renewing or changing it now counts as a new claim, and this identity " +
            "replaced another too recently to make one; that opens in ${waitSeconds / SECONDS_PER_DAY + 1} days. Until its renewal period ends nobody else can take it",
    )

    /** The caretaker vote lapsed; casting again is a new vote, which this identity cannot make yet. Nothing was sent. */
    class CaretakerLapsed(waitSeconds: Long) : NotYet(
        waitSeconds,
        "your caretaker vote has lapsed: casting again counts as a new vote, and this identity replaced another too recently to make one; " +
            "that opens in ${waitSeconds / SECONDS_PER_DAY + 1} days",
    )

    /** MsgMoveHandle moves only a live handle. Nothing was sent. */
    class HandleNotMovable(val handle: String) : IllegalStateException(
        "@$handle is past its expiry (in its renewal period), and only a live handle can be moved: renew it first, then move it",
    )


    fun send(to: ShieldedAddress, denom: String, amount: Long, memo: ByteArray = ByteArray(0), counterparty: String = ""): TxResult = sendImpl(to, denom, amount, memo, counterparty)

    fun quoteSend(to: ShieldedAddress, denom: String, amount: Long, memo: ByteArray = ByteArray(0)): PrivateTxEngine.Quote = quoteSendImpl(to, denom, amount, memo)

    fun unshield(receiver: String, denom: String, amount: Long, feeFromAmount: Boolean = false, memo: String = ""): TxResult = unshieldImpl(receiver, denom, amount, feeFromAmount, memo)

    fun merge(denom: String): TxResult = mergeImpl(denom)

    @Synchronized
    fun mergeable(): Map<String, Int> = mergeableImpl()

    fun shieldOutput(denom: String, amount: Long): NoteOut = shieldOutputImpl(denom, amount)

    /** A generalized, caller-isolated CosmWasm app membership proof request. */
    data class AppMembershipRequest(
        val appScope: ByteArray,
        val signal: ByteArray,
        val maxActivation: Long? = null,
        val maxPredecessor: Long? = null,
    ) {
        fun resolvedMaxActivation(): Long = maxActivation ?: Privacy.NO_BOUND
        fun resolvedMaxPredecessor(): Long = maxPredecessor ?: Privacy.NO_BOUND
    }

    /** Output of [proveAppMembership]: 32-byte identity root, 32-byte scoped nullifier, and 14,656-byte UltraHonk proof. */
    data class AppMembershipProof(
        val root: ByteArray,
        val nullifier: ByteArray,
        val proof: ByteArray,
    )

    fun proveAppMembership(contract: String, request: AppMembershipRequest): AppMembershipProof =
        proveAppMembershipImpl(contract, request)

    fun executeContractPrivate(
        contract: String,
        msgTemplate: String,
        membershipRequests: List<AppMembershipRequest>,
        funds: Map<String, Long> = emptyMap(),
        wasmGasLimit: Long = 1_000_000L,
        counterparty: String = "",
    ): TxResult = executeContractPrivateTemplateImpl(contract, msgTemplate, membershipRequests, funds, wasmGasLimit, counterparty)

    fun executeContractPrivate(
        contract: String,
        msg: ByteArray,
        funds: Map<String, Long> = emptyMap(),
        wasmGasLimit: Long = 1_000_000L,
        counterparty: String = "",
    ): TxResult = executeContractPrivateImpl(contract, msg, funds, wasmGasLimit, counterparty)

    /**
     * The notes a registration pays and the binding its passport proof
     * carries. Hold until [register]. Both notes are chain-minted, so each
     * carries a v2 ciphertext of fresh secrets to our own address; the
     * binding covers those ciphertexts, so they are written here, before the
     * passport is proven, and sent exactly as they are. [gas] is the
     * /gas/register note (its ciphertext is not bound). [referrer], when the
     * registrant names one, is a handle, bound into the affiliate field as
     * H(TAG_AFFILIATE, Bytes(handle)); the chain mints the referrer's half
     * itself, to the address the handle resolves to.
     */
    class RegistrationPrep(
        val anml: NoteOut, val erth: NoteOut, val gas: NoteOut, val referrer: String, val binding: Fr, val idc: Fr,
        /** [idc]'s secret: the proof's id_secret witness, which outputs [idc]. In memory only, like the keys it comes from. */
        val idSecret: Fr,
        /** The identity generation registered ([idc] is its): this wallet's next unused one. */
        val generation: Int = 0,
    )
    /**
     * The identity this registration was prepared for has been registered
     * since (a registration of it landed meanwhile, or the chain refused
     * it as used, personhood 1130). The wallet moved on to its next
     * identity: prepare again. Nothing was sent.
     */
    class IdentityUsed : IllegalStateException(IDENTITY_USED)
    fun registeredBefore(): Boolean = registeredBeforeImpl()

    fun nextGeneration(): Int = nextGenerationImpl()

    @Synchronized
    fun identityRefused(prep: RegistrationPrep): Boolean = identityRefusedImpl(prep)

    fun identityRefusedUnconfirmed(prep: RegistrationPrep): Boolean = identityRefusedUnconfirmedImpl(prep)

    /** The refusal said the identity was used, but neither the chain's code nor this wallet's records confirm it. */
    class IdentityRefusalUnconfirmed : IllegalStateException(IDENTITY_REFUSAL_UNCONFIRMED)
    /** A referrer named by handle, resolved from the directory: the handle and the address it names now. */
    data class Referrer(val handle: String, val address: ShieldedAddress)
    fun prepareRegistration(referrer: Referrer?): RegistrationPrep = prepareRegistrationImpl(referrer)

    fun registerMsg(prep: RegistrationPrep, proof: ByteArray, publicSignals: List<String>, signatureAlgorithm: String, dscDer: ByteArray): MsgRegister = registerMsgImpl(prep, proof, publicSignals, signatureAlgorithm, dscDer)

    fun register(prep: RegistrationPrep, proof: ByteArray, publicSignals: List<String>, signatureAlgorithm: String, dscDer: ByteArray): TxResult = registerImpl(prep, proof, publicSignals, signatureAlgorithm, dscDer)

    fun recordRegistration(result: TxResult) = recordRegistrationImpl(result)

    fun claimAnml(): TxResult = claimAnmlImpl()

    /** What a claim now would take: [days] (0 when nothing is owed yet), as [run] (MsgClaimAnmlDays) or today's MsgClaimAnml. */
    data class ClaimOutlook(val days: Int, val run: Boolean)
    fun claimOutlook(): ClaimOutlook? = claimOutlookImpl()

    @Synchronized
    fun claimAnmlDay(day: Long = today()): TxResult = claimAnmlDayImpl(day)

    fun claimedToday(): Boolean = claimedTodayImpl()

    /**
     * A day the chain named as claimed when this wallet's run reached it
     * (ErrDayClaimed at simulate), kept in memory only: the button and
     * reminder stop offering a claim the chain refuses, and a node's word is
     * never written to the store.
     */
    @Volatile internal var chainClaimedDay = -1L

    fun claimOpensAt(): Long? = claimOpensAtImpl()

    fun caretakerLive(g: Int = generation): Boolean = caretakerLiveImpl(g)

    fun caretakerExpiresAt(g: Int = generation): Long = caretakerExpiresAtImpl(g)

    @Synchronized
    fun setCaretaker(split: Map<Long, Long>): TxResult = setCaretakerImpl(split)

    /**
     * The identity that succeeded this one under the same passport, on this
     * phone: another wallet's keys (derived from its recovery phrase) and its
     * registration as its own store records it. A move proves knowledge of
     * both identity secrets, so a wallet whose phrase is lost can move nothing.
     */
    data class Successor(val keys: PrivacyKeys, val identity: IdentityRecord, val generation: Int = 0) {
        val idc: Fr get() = keys.idc(generation)
    }
    /** A move cannot be made to that identity (nothing was sent). */
    class MoveNotPossible(message: String) : IllegalStateException(message)
    fun successionIndex(idcOld: Fr, idcNew: Fr, near: Long, nearOnly: Boolean = false): Long? = successionIndexImpl(idcOld, idcNew, near, nearOnly)

    @Synchronized
    fun moveCaretaker(to: Successor, recorder: MoveRecorder? = null): TxResult = moveCaretakerImpl(to, recorder)

    @Synchronized
    fun moveCaretakerWithin(from: Int): TxResult = moveCaretakerWithinImpl(from)

    /**
     * Writes a move into the new identity's wallet: before the
     * broadcast, as pending, so neither a lost answer nor a killed app can
     * strand what moved; undone only on a definite refusal. [targetId] is
     * that wallet's store id.
     */
    interface MoveRecorder {
        val targetId: String
        fun record(move: PendingMove)
        fun rollback(move: PendingMove)
        /** Why the target cannot take [move] ([targetRefusal]), or null. */
        fun refusal(move: PendingMove): String? = null
    }
    @Synchronized
    fun resolvePendingMoves(): Boolean = resolvePendingMovesImpl()

    fun outgoingMoves(g: Int = generation): List<PendingMove> = outgoingMovesImpl(g)

    @Synchronized
    fun suggestedMoveAt(deadline: Long = store.state.moveDeadline): Long = suggestedMoveAtImpl(deadline)

    @Synchronized
    fun clearMoveSuggestion() = clearMoveSuggestionImpl()

    fun moveSuggestionDue(): Long = moveSuggestionDueImpl()

    fun moveDeadline(): Long = moveDeadlineImpl()

    @Synchronized
    fun markRecorded(hash: String) = markRecordedImpl(hash)

    @Synchronized
    fun bindHandle(handle: String, address: ShieldedAddress = keys.address, renewOnly: Boolean = false): TxResult = bindHandleImpl(handle, address, renewOnly)

    fun handleExpiresAt(g: Int = generation): Long = handleExpiresAtImpl(g)

    fun releaseHandle(): TxResult = releaseHandleImpl()

    @Synchronized
    fun moveHandle(to: Successor, recorder: MoveRecorder? = null, expected: String? = null): TxResult = moveHandleImpl(to, recorder, expected)

    @Synchronized
    fun moveHandleWithin(from: Int, expected: String? = null): TxResult = moveHandleWithinImpl(from, expected)

    @Synchronized
    fun adoptMoved(handle: String?, split: Map<Long, Long>?, splitExpiresAt: Long) = adoptMovedImpl(handle, split, splitExpiresAt)

    @Synchronized
    fun reconcileHandle(dir: Map<String, HandleEntry>, readAt: Long): List<HandleEntry> = reconcileHandleImpl(dir, readAt)

    fun handleOwner(): String = handleOwnerImpl()

    fun voteProposal(proposalId: Long, yes: Boolean): TxResult = voteProposalImpl(proposalId, yes)

    fun proposeRemoval(optionId: Long): TxResult = proposeRemovalImpl(optionId)

    fun voteRemoval(optionId: Long, yes: Boolean): TxResult = voteRemovalImpl(optionId, yes)

    fun spendableStake(denom: String): List<OwnedStakeNote> = spendableStakeImpl(denom)

    /** A stake whose vintage has retired: it earns and votes nothing, and only a withdrawal takes it out. */
    class StakeRetired(retiredAt: Long) : IllegalStateException(
        "this stake stopped earning when its vintage retired on ${dateText(retiredAt)}; withdraw it instead",
    )
    fun vintageContext(): Vintages.Context? = vintageContextImpl()

    fun localVintages(): Vintages.Context? = localVintagesImpl()

    /**
     * The chain's slash debt now (Query/DebtTree, ORCHARD_DESIGN 8.7): its
     * root and size, the label window and the clear_before a proof may name.
     * The rows ([tree]) are read only when a label is cleared or voted, and
     * then whole (the indexer's stream, else the chain's pages), checked
     * against [root]: nothing asked names a move of this wallet.
     */
    inner class DebtView internal constructor(val root: Fr, val size: Long, val windowSeconds: Long, val clearBefore: Long) {
        val tree: DebtTree by lazy { debtTreeAt(root, size) }

        /** Whether [l]'s window has closed: a proof naming [clearBefore] clears it. */
        fun clearable(l: StakeLabel): Boolean = java.lang.Long.compareUnsigned(l.moveTime, clearBefore) < 0

        /** What [l]'s exposure is worth now: its row's retained, or all of it when the move was never slashed. */
        fun retained(l: StakeLabel): Long = tree.retainedOf(l.moveKey)?.coerceIn(0, l.exposed) ?: l.exposed
    }
    fun debtView(): DebtView = debtViewImpl()

    internal val debtTrees = LinkedHashMap<Fr, DebtTree>()
    /** The label window as last read (0: never): for showing when moved stake may move again. */
    val labelWindowSeconds: Long get() = store.state.labelWindowSeconds
    fun movableAfter(l: StakeLabel, windowSeconds: Long = labelWindowSeconds): Long = movableAfterImpl(l, windowSeconds)

    /** One validator's stake of one vintage ([denom]) as this wallet holds it. */
    data class StakeHolding(
        val validator: String,
        /** derth held (every spendable note). */
        val derth: Long,
        /** derth that may leave now (what undelegating, locking or moving can take). */
        val free: Long,
        /** Moved-in derth whose window is open, and when the first of it may move again (null: none). */
        val locked: Long,
        val lockedUntil: Long?,
        /** Notes held here: more than one can be merged ([restake]). */
        val notes: Int,
        /** Whether two of them can merge now (at most one labelled). */
        val mergeable: Boolean,
        /** The stake denom: derth/<validator>, or derth/<validator>/<YYYYMM>. */
        val denom: String = derthDenom(validator),
        /** Its vintage (YYYYMM; 0 unknown: the base vintage not read yet, or a chain without vintages). */
        val vintage: Int = 0,
        /** When its vintage retires (or retired), unix seconds; 0 unknown. */
        val retiresAt: Long = 0,
        /** Its vintage has retired: it earns nothing and can only be withdrawn. */
        val retired: Boolean = false,
        /**
         * Retired but not booked yet ([retired] too): from its retirement to
         * the next epoch end every msg on it is refused and it cannot be
         * withdrawn yet; it can from [withdrawFrom] (unix seconds; 0 unknown).
         */
        val retiring: Boolean = false,
        val withdrawFrom: Long = 0,
        /** For a retired vintage, its pro-rata uerth value from VintageBooks (null when live, retiring, or unread). */
        val retiredValue: Long? = null,
    ) {
        /** Its check-in is due: within [Vintages.CHECK_IN_LEAD_SECONDS] of its retirement (and not retired/retiring). */
        fun checkInDue(now: Long): Boolean =
            !retired && !retiring && retiresAt > 0 && now < retiresAt && now >= retiresAt - Vintages.CHECK_IN_LEAD_SECONDS
    }
    fun stakeHoldings(d: DebtView? = null): List<StakeHolding> = stakeHoldingsImpl(d)

    /** The chain refused nothing yet, but what the sheet showed no longer holds: show it again. */
    class QuoteChanged(message: String) : IllegalStateException(message)
    internal fun creditFor(value: java.math.BigInteger, book: PrivacyChainReads.ValidatorQuote, bonded: java.math.BigInteger): Long = creditForImpl(value, book, bonded)

    /**
     * A delegation's quote (ORCHARD_DESIGN 12.2), shown on its confirm sheet:
     * [derth] credited to our note at [validator] for [amount] uerth, and the
     * [haircut] a merge clearing a moved-in label takes (0: none). The
     * credit lands in the current vintage ([denom], [vintage]: 0 on a chain
     * without vintages).
     */
    data class DelegateQuote(
        val validator: String,
        val amount: Long,
        val derth: Long,
        val haircut: Long,
        val denom: String = derthDenom(validator),
        val vintage: Int = 0,
    )
    fun quoteDelegate(validator: String, amount: Long): DelegateQuote = quoteDelegateImpl(validator, amount)

    @Synchronized
    fun delegate(q: DelegateQuote): TxResult = delegateImpl(q)

    fun delegate(validator: String, amount: Long): TxResult = delegateImpl(validator, amount)

    @Synchronized
    fun restake(stake: String): TxResult = restakeImpl(stake)

    @Synchronized
    fun stakeMergeable(): Map<String, Int> = stakeMergeableImpl()

    fun mergeStake(denom: String): TxResult = mergeStakeImpl(denom)

    fun leaveHaircut(stake: String, amount: Long): Long = leaveHaircutImpl(stake, amount)

    /**
     * An undelegation's quote, for its confirm sheet: [amount] derth worth
     * [value] uerth at the validator's live rate now (what the chain books
     * it at, floor(amount x B / S); a slash before the payout lowers what
     * arrives), and the [haircut] a cleared label takes (0: none). One rate
     * per validator: every live vintage is worth the same per derth.
     */
    data class UndelegateQuote(val validator: String, val amount: Long, val value: Long, val haircut: Long, val denom: String = derthDenom(validator))
    fun quoteUndelegate(stake: String, amount: Long): UndelegateQuote = quoteUndelegateImpl(stake, amount)

    @Synchronized
    fun undelegate(stake: String, amount: Long, maxHaircut: Long = Long.MAX_VALUE): TxResult = undelegateImpl(stake, amount, maxHaircut)

    /**
     * A move's quote (MsgRedelegate, ORCHARD_DESIGN 8.7), shown on its
     * confirm sheet: [amount] derth of [srcDenom] (at [src]) worth [value]
     * uerth at src's live rate arrives as [dstDerth] derth/[dst] of the
     * current vintage (dst's live rate, less the margin and what may stay
     * behind in src's book), merged into our unlabelled note there ([merges])
     * or a new note; [haircut] is a cleared label's slash cut on the src side
     * (0: none). The credited derth is labelled: it cannot move again until
     * the label window ([windowSeconds]) has passed. [pairEntries] and
     * [pairCounted] are the (src, dst) x/staking record's entries when
     * quoted: what the move's gas headroom is sized by ([redelegateHeadroom]).
     */
    data class MoveQuote(
        val src: String,
        val dst: String,
        val amount: Long,
        val value: Long,
        val dstDerth: Long,
        val haircut: Long,
        val merges: Boolean,
        val windowSeconds: Long,
        val pairEntries: Long = 0,
        val pairCounted: Long = 0,
        val srcDenom: String = derthDenom(src),
        val dstDenom: String = derthDenom(dst),
    )
    fun quoteMove(src: String, dst: String, amount: Long): MoveQuote = quoteMoveImpl(src, dst, amount)

    @Synchronized
    fun redelegate(q: MoveQuote): TxResult = redelegateImpl(q)

    /**
     * One note's check-in (MsgCheckIn): [amount] derth of [note] (at
     * [validator], vintage [fromVintage], retiring at [retiresAt]) moves into
     * the current vintage. A note holding moved-in stake whose window is open
     * keeps that exposure where it is ([keptExposed], free to check in after
     * [keptUntil]); one whose window has closed clears it, losing [haircut]
     * to a slash of the move's source (0: none).
     */
    data class CheckIn(
        val note: OwnedStakeNote,
        val validator: String,
        val fromVintage: Int,
        val amount: Long,
        val retiresAt: Long,
        val keptExposed: Long = 0,
        val keptUntil: Long? = null,
        val haircut: Long = 0,
    )
    fun checkIns(): List<CheckIn> = checkInsImpl()

    @Synchronized
    fun checkIn(c: CheckIn): TxResult = checkInImpl(c)

    fun checkInAll(): List<TxResult> = checkInAllImpl()

    fun checkInDueAt(): Long = checkInDueAtImpl()

    fun checkInRetiresAt(): Long? = checkInRetiresAtImpl()

    /**
     * A withdrawal's quote (a retired vintage's MsgUndelegate, ORCHARD_DESIGN
     * 8.9): [amount] derth of [denom] (up to two notes) pays [value] uerth,
     * its share of what the vintage was worth when the epoch end booked it
     * (less any slash since, which reaches the payout itself), [paysNow] in
     * the next block or else at the held payout's maturity, about [paysAt]
     * (null: unknown). [haircut]: a cleared label's slash cut (0: none).
     * [parts]: how many txs it takes (the chain pays one withdrawal as one
     * note, at most 2^63 - 1 uerth; a larger share leaves in parts).
     */
    data class WithdrawQuote(
        val denom: String,
        val validator: String,
        val vintage: Int,
        val amount: Long,
        val value: Long,
        val paysNow: Boolean,
        val paysAt: Long?,
        val haircut: Long,
        val retiredAt: Long,
        val parts: Int = 1,
    )
    /**
     * A retired vintage's withdrawal opens once the chain has booked its
     * retirement: at the first epoch end after the boundary ([from], unix
     * seconds; null unknown). Until then the vintage is retiring.
     */
    class WithdrawalNotOpen(val from: Long? = null) : IllegalStateException(
        from?.let { "this stake is retiring: it can be withdrawn from ${dateText(it)}" }
            ?: "the chain has not booked this vintage's retirement yet; try again later",
    )
    fun quoteWithdraw(denom: String): WithdrawQuote = quoteWithdrawImpl(denom)

    /** Query/VintageBooks, read whole, kept for [BOOKS_TTL_S] (the rows' state and the withdraw sheet read it). */
    internal var books: Pair<Long, PrivacyChainReads.VintageBooks?>? = null
    @Synchronized
    fun withdraw(q: WithdrawQuote): TxResult = withdrawImpl(q)

    /** Undelegations of this wallet whose payout has not arrived yet, oldest first. */
    val pendingUnbonds: List<PendingUnbond> get() = synchronized(store) { store.state.pendingUnbonds.toList() }
    fun stakeVote(proposalId: Long, stake: String, options: List<WeightedVoteOption>): TxResult = stakeVoteImpl(proposalId, stake, options)

    /** A 1119 naming one of the vote's notes, refused before it reached a block: that note is recorded, the rest may vote. */
    internal class NoteVoted : Exception()
    internal val snapshots = HashMap<Long, PrivacyChainReads.Snapshot>()
    /**
     * Per-wallet caches built from one chain (snapshots, the stake nullifier
     * tree): dropped when the store's genesis changes.
     */
    internal var cacheGenesis: String? = null
    fun snapshot(proposalId: Long): PrivacyChainReads.Snapshot = snapshotImpl(proposalId)

    /** This stake already voted on this proposal (the chain's code 1119): votes are final. */
    class AlreadyVoted : IllegalStateException("this stake already voted on this proposal; vote again to cast any of it that has not")
    /** The note's nullifier is in the proposal's snapshot nullifier tree: it was spent before voting opened. */
    class SpentBeforeSnapshot : IllegalStateException("this stake was spent before the proposal's snapshot and cannot vote on it")
    /** The stake nullifier tree's values in insertion order (leaf 1 on), as far as fetched: a prefix of the chain's. */
    internal val nfValues = ArrayList<Fr>()
    internal val nfTrees = LinkedHashMap<Fr, IndexedTree>()
    /**
     * One stake vote msg: a validator's eligible notes (one msg votes up to
     * [PrivateMsgs.MAX_VOTE_NOTES]; [notes] more take [parts] msgs, each its
     * own weight and fee).
     */
    sealed interface StakeVoteItem {
        /** [notes] of [validator]'s vintage [denom] (one vote's notes are one asset: one vintage). */
        data class Validator(val validator: String, val notes: Int, val denom: String = derthDenom(validator)) : StakeVoteItem {
            val parts: Int get() = (notes + PrivateMsgs.MAX_VOTE_NOTES - 1) / PrivateMsgs.MAX_VOTE_NOTES
        }
    }
    fun stakeVoteItems(proposalId: Long): List<StakeVoteItem> = stakeVoteItemsImpl(proposalId)

    /** What one stake vote weighs: the notes it carries and the ERTH its weight is worth at the snapshot. */
    data class VotePreview(val notes: Int, val uerth: Long)
    fun stakeVotePreview(proposalId: Long, item: StakeVoteItem): VotePreview? = stakeVotePreviewImpl(proposalId, item)

    /** Total eligible stake vote weight across all validators, vintages, and parts for [proposalId]. */
    fun stakeVoteWeight(proposalId: Long): VotePreview = stakeVoteWeightImpl(proposalId)

    fun castStakeVote(proposalId: Long, item: StakeVoteItem, options: List<WeightedVoteOption>): String? = castStakeVoteImpl(proposalId, item, options)

    /**
     * Casts every eligible stake vote on [proposalId] (across all validators,
     * vintages, and multi-note parts) in one sequential run, syncing through
     * each landed tx before proving the next so fee-change notes are ready.
     */
    fun castAllStakeVotes(
        proposalId: Long,
        options: List<WeightedVoteOption>,
        onProgress: ((Int, Int) -> Unit)? = null,
    ): List<TxResult> = castAllStakeVotesImpl(proposalId, options, onProgress)

    /**
     * What a stake tx votes in Groundworks with: the split the user chose
     * (empty: none), the chain's least vote weight (min_position) and the
     * validator list (each validator's epoch rate, what the chain weighs a
     * vote at). Chain reads only, taken before the tx is laid out.
     */
    internal class GroundworksContext(
        val split: Map<Long, Long>,
        val min: Long,
        val list: PrivacyChainReads.ValidatorList?,
        val books: PrivacyChainReads.VintageBooks? = null,
    ) {
        /** The msg's split: the chosen one when an output of [plan] votes. */
        fun split(plan: StakePlan): List<AllocationWeight> = if (plan.vote || plan.creditVote) weights(split) else emptyList()

        companion object {
            val NONE = GroundworksContext(emptyMap(), 0, null, null)
        }
    }
    internal fun groundworksContext(): GroundworksContext = groundworksContextImpl()

    fun groundworksSplitLive(split: Map<Long, Long>): Boolean? = groundworksSplitLiveImpl(split)

    /** The Groundworks split this wallet votes with (empty: none). Every stake tx carries it to the note it makes. */
    val groundworksSplit: Map<Long, Long> get() = store.state.groundworksSplit
    /** One of this wallet's Groundworks votes, as the chain stores it. */
    data class GroundworksVoteView(
        val validator: String,
        val derth: Long,
        /** derth x the validator's epoch rate (0 when a reset made it stale). */
        val weight: Long,
        val split: Map<Long, Long>,
        /** Moved-in derth voting pending, counted from [maturesAt] by the chain itself. */
        val pending: Long = 0,
        val maturesAt: Long = 0,
        /** The voting note's vintage (0 before v1.3.0): the vote counts until it retires (no lease since v1.3.0). */
        val vintage: Int = 0,
    )
    fun groundworksVotes(): List<GroundworksVoteView> = groundworksVotesImpl()

    fun castGroundworks(split: Map<Long, Long>): List<TxResult> = castGroundworksImpl(split)

    fun revote(stake: String, only: OwnedStakeNote? = null): TxResult = revoteImpl(stake, only)

    /** Syncs until the wallet has seen [r]'s block (its notes in the trees), at most a minute. */
    internal fun syncThrough(r: TxResult) {
        // Not catchUp: a sync that fails here fails the vote now, rather than after a minute of retries.
        repeat(30) {
            sync()
            if (store.state.notesHeight >= r.height && store.state.stakeHeight >= r.height) return
            Thread.sleep(2_000)
        }
        throw IllegalStateException("the wallet has not caught up with block ${r.height} yet; try again")
    }
    /**
     * Syncs until both streams have seen [height], at most [tries] syncs
     * [pauseMs] apart; whether they got there. A tx is committed some blocks
     * before the indexer serves its notes, and a single sync in between
     * shows the spent notes gone and the change not yet back: a balance
     * that reads low with nothing about it looking wrong.
     */
    fun catchUp(height: Long, tries: Int = 30, pauseMs: Long = 2_000): Boolean {
        repeat(tries) { i ->
            runCatching { sync() }
            if (store.state.notesHeight >= height && store.state.stakeHeight >= height) return true
            if (i < tries - 1) Thread.sleep(pauseMs)
        }
        return false
    }
    fun noteSwap(denomIn: String, amountIn: Long, denomOut: String, minOut: Long, to: ShieldedAddress? = null, counterparty: String = ""): TxResult = noteSwapImpl(denomIn, amountIn, denomOut, minOut, to, counterparty)

    fun addLiquidityShielded(poolId: Long, token: String, tokenAmount: Long, erthAmount: Long, minShares: String): TxResult = addLiquidityShieldedImpl(poolId, token, tokenAmount, erthAmount, minShares)

    fun removeLiquidityShielded(poolId: Long, token: String, shares: Long): TxResult = removeLiquidityShieldedImpl(poolId, token, shares)

    fun lpShares(): Map<Long, Long> = lpSharesImpl()

    fun withdrawalNote(): NoteOut = withdrawalNoteImpl()

    fun payout(denom: String, to: ShieldedAddress?): NoteOut = payoutImpl(denom, to)

    /** A withdrawal whose note-paid leg is too large to start (nothing was sent). */
    class WithdrawalTooLarge(message: String) : IllegalArgumentException(message)

    companion object {
        /**
         * The most a withdrawal's note-paid leg may be worth when it starts:
         * a quarter of the most a split payout carries, so the pool can move
         * 4x against the provider before maturity, as x/dex allows for its
         * own cap. Exactly x/dex's maxWithdrawalNoteLeg:
         * MaxSplitNotes / 4 = 32 notes of MaxNoteValue (2^63 - 1),
         * paid as several notes, each one this wallet can hold (Amounts).
         */
        val MAX_WITHDRAWAL_NOTE_LEG: java.math.BigInteger =
            java.math.BigInteger.valueOf(Long.MAX_VALUE).multiply(java.math.BigInteger.valueOf(32))

        /**
         * Refuses, before anything is proven or signed, a withdrawal of
         * [shares] of [totalShares] whose note legs ([erthNote], [tokenNote])
         * at the pool's reserves now are above [MAX_WITHDRAWAL_NOTE_LEG]
         * (x/dex checkWithdrawalNoteLegs: floor(shares x reserve / total)).
         */
        fun checkWithdrawalNoteLegs(
            shares: java.math.BigInteger, totalShares: java.math.BigInteger,
            reserveErth: java.math.BigInteger, reserveToken: java.math.BigInteger, tokenDenom: String,
            erthNote: Boolean, tokenNote: Boolean,
        ) {
            if (totalShares.signum() <= 0) return
            for ((on, reserve, denom) in listOf(Triple(erthNote, reserveErth, FEE), Triple(tokenNote, reserveToken, tokenDenom))) {
                if (!on) continue
                val v = shares.multiply(reserve).divide(totalShares)
                if (v > MAX_WITHDRAWAL_NOTE_LEG) {
                    throw WithdrawalTooLarge("this withdrawal's $denom leg ($v) is more than one withdrawal can pay as private notes; withdraw in smaller parts")
                }
            }
        }

        /**
         * Writes [p] (a move to this store's identity) into [store]: what it
         * now holds, and the move as pending until its own wallet settles it
         * by hash. Used by the mover for the other wallet's store.
         */
        fun recordIncoming(store: PrivacyStore, p: PendingMove, now: Long, generation: Int? = null) = synchronized(store) {
            val s = generation?.let { store.state.slot(it) } ?: store.state.current
            if (p.kind == PendingMove.HANDLE) { s.handle = p.handle; s.handleSetAt = now }
            else {
                s.caretakerSplit = p.split; s.caretakerSplitUnknown = p.splitUnknown || p.split.isEmpty()
                s.caretakerExpiresAt = p.expiresAt.coerceIn(0, Handles.satAdd(now, Handles.MAX_AHEAD_SECONDS)); s.caretakerCastAt = now
            }
            if (p.txHash.isNotEmpty() && s.pendingMoves.none { it.txHash == p.txHash && it.incoming }) {
                s.pendingMoves.add(p.copy(incoming = true, target = "", recorded = true, confirmed = false))
            }
            store.save()
        }

        /**
         * Why a target wallet cannot take a move of [kind]:
         * its identity moved one away already (the chain refuses that owner),
         * or it holds one of its own (a handle; a live caretaker split) that
         * the move would overwrite here. Null: it can.
         */
        fun targetRefusal(s: network.erth.wallet.privacy.sync.PrivacyState, kind: String, now: Long): String? = targetRefusal(s.current, kind, now)

        fun targetRefusal(s: IdentitySlot, kind: String, now: Long): String? = when (kind) {
            PendingMove.HANDLE -> when {
                s.handleMovedOut -> "that wallet's identity already moved a handle away; it can never hold one again"
                s.handle.isNotEmpty() -> "that wallet already holds @${s.handle}"
                else -> null
            }
            else -> when {
                s.caretakerMovedOut -> "that wallet's identity already moved a caretaker vote away; it can never hold one again"
                s.caretakerExpiresAt > now && (s.caretakerSplit.isNotEmpty() || s.caretakerSplitUnknown) -> "that wallet already holds a caretaker vote"
                else -> null
            }
        }

        /** Undoes [recordIncoming] for a move that definitely did not happen. */
        fun rollbackIncoming(store: PrivacyStore, p: PendingMove, now: Long, generation: Int? = null) = synchronized(store) {
            val s = generation?.let { store.state.slot(it) } ?: store.state.current
            s.pendingMoves.removeAll { it.txHash == p.txHash && it.incoming }
            undoIncoming(s, p, now)
            store.save()
        }

        internal fun undoIncoming(s: IdentitySlot, p: PendingMove, now: Long) {
            if (p.kind == PendingMove.HANDLE) {
                if (s.handle == p.handle) { s.handle = ""; s.handleSetAt = now }
            } else if (s.caretakerSplit == p.split && s.caretakerSplitUnknown == (p.splitUnknown || p.split.isEmpty())) {
                s.caretakerSplit = emptyMap(); s.caretakerSplitUnknown = false; s.caretakerExpiresAt = 0
            }
        }

        /**
         * The fee the confirm sheet showed, for the private run on this
         * thread (TxController sets it around the run): a fee above it throws
         * PrivateTxEngine.FeeAboveQuote and the sheet asks again.
         * Every tx the app sends comes from a confirm sheet, so it is always
         * set there; unset (tests) only the cap applies.
         */
        val shownFee = ThreadLocal<Long?>()

        /** Runs [block] with [fee] as the shown fee on this thread. */
        fun <T> withShownFee(fee: Long, block: () -> T): T {
            val before = shownFee.get()
            shownFee.set(fee)
            try { return block() } finally { shownFee.set(before) }
        }

        const val FEE = "uerth"
        const val DERTH_PREFIX = "derth/"

        /** Slack past the computed payout time for the epoch transition and the block that pays it. */
        const val PAYOUT_MARGIN_S = 15 * 60L

        /** The most txs one withdrawal is sent in (each pays at most 2^63 - 1 uerth). */
        const val MAX_WITHDRAW_PARTS = 16

        /** How long a read of Query/VintageBooks is kept for the stake rows (a withdrawal reads it afresh). */
        const val BOOKS_TTL_S = 60L

        /**
         * The latest moment an undelegation booked in epoch [e] is paid, given
         * the current epoch [current] (started [currentStart], due to end
         * [currentEnd]). Epoch e ends in the block that starts e+1 and every
         * epoch lasts at least [epochSeconds]: an epoch not ended yet ends
         * (e - current) epochs after the current one does; an ended one by
         * start(current) - (current - 1 - e) x epochSeconds. The SDK entry
         * then matures [unbondingSeconds] later and the chain pays it in a
         * following block. Null on nonsense or overflow (chain-supplied
         * numbers: never a wrapped answer).
         */
        fun unbondDueBy(e: Long, current: Long, currentStart: Long, currentEnd: Long, epochSeconds: Long, unbondingSeconds: Long): Long? {
            if (e < 0 || current < 0 || epochSeconds <= 0 || unbondingSeconds < 0) return null
            return try {
                val end = if (e >= current) {
                    Math.addExact(maxOf(currentEnd, Math.addExact(currentStart, epochSeconds)), Math.multiplyExact(e - current, epochSeconds))
                } else {
                    Math.subtractExact(currentStart, Math.multiplyExact(current - 1 - e, epochSeconds))
                }
                Math.addExact(Math.addExact(end, unbondingSeconds), PAYOUT_MARGIN_S)
            } catch (x: ArithmeticException) {
                null
            }
        }

        /** The event an undelegation emits: its epoch, value and payout_id. */
        const val UNDELEGATE_EVENT = "shieldedstaking_undelegate"
        /** A retired vintage's withdrawal's event (v1.3.0): validator, vintage, derth, value, epoch, payout_id, remaining_*. */
        const val WITHDRAWAL_EVENT = "shieldedstaking_retired_withdrawal"

        /** The notes one stake vote takes first: the largest (the most weight in one msg), then by position. */
        val VOTE_ORDER: Comparator<OwnedStakeNote> = compareByDescending<OwnedStakeNote> { it.amount }.thenBy { it.position }
        const val LP_PREFIX = "dexlp/"

        /** floor(derth x rate) in uerth, the chain's conversion of derth to ERTH (saturating; a negative rate is 0). */
        fun derthValue(derth: Long, rate: BigDecimal): Long {
            val v = BigDecimal.valueOf(derth).multiply(rate).setScale(0, java.math.RoundingMode.DOWN).toBigInteger()
            return when {
                v.signum() <= 0 -> 0L
                v.bitLength() > 63 -> Long.MAX_VALUE
                else -> v.toLong()
            }
        }

        /**
         * A stake vote's public weight for a note of [amount] uderth
         * (PRIVACY_FORMATS §15): the amount rounded down to three significant
         * decimal digits (whole below 1000), so the published weight names a
         * bucket rather than the note's exact amount (a delegation's minted
         * amount is public). Gives up less than 1% of the note's voice.
         */
        fun voteWeight(amount: Long): Long {
            require(amount > 0) { "an empty note has no vote" }
            var unit = 1L
            while (amount / unit >= 1000) unit *= 10
            return amount / unit * unit
        }

        /** x/shieldedstaking ErrVoteNullifierUsed. */
        const val VOTE_NULLIFIER_USED = 1119

        /** x/personhood ClaimWindowDays: the most days one claim takes (circuits/claim's slots). */
        const val CLAIM_WINDOW_DAYS = 7

        /**
         * The first day an identity activated at [activatedAt] may claim: a
         * claim for day d needs activated_at <= (d - 1) * 86400, so a fresh
         * registration first claims on the day after next.
         */
        fun claimEligibleDay(activatedAt: Long): Long =
            Math.addExact(activatedAt / SECONDS_PER_DAY, 2L)

        /**
         * The day a refusal of a claim run names as claimed already
         * (x/personhood ErrDayClaimed, 1131: "day <N>: a day in this claim has
         * already been claimed"), if [e] or a cause is one. Simulate answers
         * with the error's text, not its code.
         */
        fun claimedDayIn(e: Throwable): Long? {
            val chainOf = generateSequence(e) { it.cause }.toList()
            // A CheckTx refusal carries its code: only ErrDayClaimed's names a claimed day.
            chainOf.filterIsInstance<network.erth.wallet.privacy.tx.UnsignedTx.TxRejected>().firstOrNull()?.let { r ->
                if (r.code != DAY_CLAIMED || r.codespace != IDENTITY_USED_CODESPACE) return null
            }
            return chainOf.mapNotNull { it.message }.firstNotNullOfOrNull { CLAIMED_DAY.find(it)?.groupValues?.get(1)?.toLongOrNull() }
        }

        /** x/personhood ErrDayClaimed (codespace IDENTITY_USED_CODESPACE, personhood's). */
        const val DAY_CLAIMED = 1131

        private val CLAIMED_DAY = Regex("day (\\d+): a day in this claim has already been claimed")

        /** The codespace [VOTE_NULLIFIER_USED] is registered in: the code alone could be any module's. */
        const val VOTE_CODESPACE = "shieldedstaking"

        /** Whether [e] is the chain refusing a vote nullifier already used on the proposal. */
        fun alreadyVotedError(e: Throwable): Boolean {
            val chainOf = generateSequence(e) { it.cause }
            if (chainOf.any { it is network.erth.wallet.privacy.tx.UnsignedTx.TxRejected && it.code == VOTE_NULLIFIER_USED && it.codespace == VOTE_CODESPACE }) return true
            // Simulate answers with the error's registered text, not its code.
            return chainOf.mapNotNull { it.message }.any { "this stake note already voted on this proposal" in it }
        }

        /** Whether a 1119 refusal's [log] names [vnf] (the chain: "vote nullifier <HEX>"). */
        fun namesVoteNullifier(log: String, vnf: Fr): Boolean = log.contains(vnf.toHex(), ignoreCase = true)

        /** Which of [vnfs] a 1119 refusal ([e] or a cause) names, if any. */
        fun usedVoteNullifier(e: Throwable, vnfs: List<Fr>): Fr? {
            val texts = generateSequence(e) { it.cause }.mapNotNull { it.message }.toList()
            return vnfs.firstOrNull { v -> texts.any { namesVoteNullifier(it, v) } }
        }

        /** Stake nullifier leaves asked of the indexer a page, and of the LCD (its maximum). */
        const val NF_PAGE = WalletSync.PAGE_SIZE
        const val LCD_NF_PAGE = 1000

        /** Debt rows asked of the indexer a page (a size it serves), and of the LCD (its maximum). */
        const val DEBT_PAGE = 1000
        const val LCD_DEBT_PAGE = 1000

        /**
         * The margin a credit is quoted with beyond the rewards
         * [CREDIT_HORIZON_SECONDS] adds (rounding, a reward the bound misses),
         * in ppm of the derth the value buys.
         */
        const val CREDIT_MARGIN_PPM = 10L

        /**
         * How long a credit's quote must hold: its confirm sheet, the proof
         * and the tx's timeout. Rewards raise the rate every block, and while
         * little is bonded they raise it fast (3.6 ppm a second on launch
         * week), so the quote prices the backing the validator will have by
         * then. A quote the rate outran anyway is refused in the ante at no
         * cost, and retried.
         */
        const val CREDIT_HORIZON_SECONDS = 600L

        /** What of a redelegation's value beyond the source's queue may stay in its book (chain bondedDust, 0.001 ERTH). */
        const val BONDED_DUST = 1_000L

        /**
         * What of a move's value [u] arrives at dst (ORCHARD_DESIGN 8.7,
         * 12.2), from src's [a] list entry: all of u when the value leaves
         * the queue first ([PrivacyChainReads.ValidatorQuote.queueFirst]) and
         * the queue P + W covers it; otherwise u splits between the queue and
         * the bonded stake pro rata, a bonded part of at most 0.001 ERTH stays
         * in src's book and x/staking may truncate a uerth: u - 1001.
         */
        fun arrives(a: PrivacyChainReads.ValidatorQuote, u: java.math.BigInteger): java.math.BigInteger =
            if (a.queueFirst && u <= a.queue) u
            else (u - java.math.BigInteger.valueOf(BONDED_DUST + 1)).max(java.math.BigInteger.ZERO)

        /** x/shieldedstaking MaxEntryHeightsPerPair: at this many counted entries a move first merges two. */
        const val MAX_ENTRY_HEIGHTS_PER_PAIR = 1_024L

        /**
         * Gas a move declares beyond its simulation's headroom: the pair's
         * record gains at most an entry a block until the tx lands (within
         * PrivateTxEngine.TIMEOUT_BLOCKS of the tip), and the 10% headroom
         * covers those entries' 2,500 each, but not the merge (2,500 an entry
         * more and 128 x 20,000, the chain's redelegateGas) the move pays once
         * the pair reaches [MAX_ENTRY_HEIGHTS_PER_PAIR] counted entries. So
         * when it could reach the cap before the tx lands without being there
         * when simulated, that much more; otherwise nothing (at the cap, the
         * simulation priced it).
         */
        fun redelegateHeadroom(entries: Long, counted: Long): Long {
            val ahead = network.erth.wallet.privacy.tx.PrivateTxEngine.TIMEOUT_BLOCKS + 1
            if (counted >= MAX_ENTRY_HEIGHTS_PER_PAIR || counted + ahead < MAX_ENTRY_HEIGHTS_PER_PAIR) return 0
            return (entries.coerceIn(0, MAX_ENTRY_HEIGHTS_PER_PAIR) + ahead) * 2_500L + 128L * 20_000L
        }

        /** A unix time as the wallet shows it in a sentence: "2026-10-25 14:03 UTC". */
        fun dateText(unix: Long): String =
            java.text.SimpleDateFormat("yyyy-MM-dd HH:mm 'UTC'", java.util.Locale.ROOT)
                .apply { timeZone = java.util.TimeZone.getTimeZone("UTC") }
                .format(java.util.Date(unix.coerceIn(0, 253_402_300_799) * 1000))

        internal fun weights(splits: Map<Long, Long>): List<AllocationWeight> =
            splits.entries.sortedBy { it.key }.map { AllocationWeight.newBuilder().setOptionId(it.key).setPercent(it.value).build() }

        /**
         * Whether an output of [unexposed] derth of [denom] votes: a split is
         * chosen and the output weighs at least the minimum at its validator's
         * epoch rate (the chain refuses less).
         */
        internal fun votes(c: GroundworksContext, denom: String, unexposed: Long): Boolean {
            if (c.split.isEmpty() || unexposed <= 0) return false
            val v = runCatching { parseDerth(denom) }.getOrNull() ?: return false
            val book = c.list?.get(v) ?: return false
            val vScale = c.books?.entries?.firstOrNull { it.denom == denom }?.scale?.coerceAtLeast(1L) ?: book.scale
            val factor = if (book.scale >= vScale && book.scale % vScale == 0L) book.scale / vScale else 1L
            return derthValue(unexposed, book.epochRate.multiply(BigDecimal.valueOf(factor))) >= c.min
        }

        /**
         * The ISO alpha-2 of the DSC's issuer (C=): the wallet's guess at the
         * country the chain records for the registration (the verifying
         * CSCA's). "" when unparsable.
         */
        fun dscCountry(dscDer: ByteArray): String = runCatching {
            val cert = java.security.cert.CertificateFactory.getInstance("X.509")
                .generateCertificate(java.io.ByteArrayInputStream(dscDer)) as java.security.cert.X509Certificate
            val dn = cert.issuerX500Principal.getName(javax.security.auth.x500.X500Principal.RFC2253)
            Regex("""(?:^|,)\s*C=([A-Za-z]{2})\s*(?:,|$)""").find(dn)?.groupValues?.get(1)?.uppercase()
        }.getOrNull() ?: ""

        const val SECONDS_PER_DAY = 86_400L

        /** A move within the wallet names its target as this, followed by the generation moved to. */
        const val WITHIN_TARGET = "generation:"

        /** The suggested wait before a move after a switch: drawn uniformly between these (hours to days). */
        const val MOVE_DELAY_MIN_SECONDS = 6 * 3600L
        const val MOVE_DELAY_MAX_SECONDS = 3 * 86_400L

        /**
         * The suggested move comes at least this long before the earliest
         * lease end of what is to move: room for the reminder to be seen and
         * for a move that needs a retry.
         */
        const val MOVE_DEADLINE_MARGIN_SECONDS = 3 * 86_400L

        /**
         * Before a switch, and before the registration's year ends: a handle
         * or caretaker split whose lease ends within this long is worth
         * renewing first (the live identity can), so a move after the switch
         * or renewal has a full lease to land in rather than days.
         */
        const val RENEW_FIRST_WINDOW_SECONDS = 30 * 86_400L

        /** [drawn], no later than [MOVE_DEADLINE_MARGIN_SECONDS] before [deadline] (0: none). */
        fun cappedMoveAt(drawn: Long, deadline: Long): Long =
            if (deadline <= 0) drawn else minOf(drawn, Handles.satSub(deadline, MOVE_DEADLINE_MARGIN_SECONDS))

        /** A register proof's public signals: [current_date, address, nullifier, dsc_key, idc]. */
        const val REGISTER_SIGNALS = 5
        /** The idc's index among them (the chain's params.idc_index). */
        const val IDC_SIGNAL = 4
        /** What a wallet says when its identity was registered before (personhood 1130). */
        const val IDENTITY_USED = "This identity has been registered before, and the chain accepts each identity once. " +
            "The wallet has moved on to your next identity, from the same recovery phrase: start the registration again."

        /** What a wallet says when a refusal named its identity used but nothing confirms it. */
        const val IDENTITY_REFUSAL_UNCONFIRMED = "This identity was refused as already registered, but the refusal " +
            "did not carry the chain's code and this wallet has no record of registering it, so the wallet keeps it. " +
            "If you use your own node over plain http, check it or switch to Earth's node, then try again."

        /** The chain refused another identity, and the wallet has skipped as many unrecorded ones as a restore can find. */
        const val IDENTITY_SKIPS_EXHAUSTED = "The chain refused this identity as already registered, and this wallet has " +
            "already skipped as many identities with no record as it can. Create a new wallet and register there."

        /** The chain's text for personhood 1130 (ErrIdcUsed). */
        const val IDENTITY_USED_TEXT = "identity commitment has been registered before"

        /** ErrIdcUsed's code and codespace: a code means nothing without its codespace. */
        const val IDENTITY_USED_CODE = 1130
        const val IDENTITY_USED_CODESPACE = "personhood"

        /** Whether [e] (or a cause) is CheckTx refusing an identity as used: the chain's code and codespace (1130, personhood). */
        fun identityRefusal(e: Throwable): Boolean = identityRejection(e) != null

        /** The CheckTx refusal in [e] (or a cause) that names an identity as used, or null. */
        fun identityRejection(e: Throwable): network.erth.wallet.privacy.tx.UnsignedTx.TxRejected? =
            generateSequence(e) { it.cause }.take(8).filterIsInstance<network.erth.wallet.privacy.tx.UnsignedTx.TxRejected>()
                .firstOrNull { it.code == IDENTITY_USED_CODE && it.codespace == IDENTITY_USED_CODESPACE }

        /** Whether [e] (or a cause) says in its text alone that an identity is used: a hint for a sync, never a floor. */
        fun identityRefusalText(e: Throwable): Boolean =
            generateSequence(e) { it.cause }.take(8).any { it.message?.contains(IDENTITY_USED_TEXT) == true }

        /**
         * The chain's current_date_max_skew_seconds (48 h): a registration
         * lands only while its proof's current_date is within it of the block
         * time. A switch must also be proven on a later date than the live
         * registration (error 1128), so the wallet always proves on today's
         * UTC date.
         */
        const val REGISTRATION_SKEW_SECONDS = 172_800L

        /**
         * The largest skew governance may set (x/personhood: a year) plus a
         * day: past it the chain refuses any current_date anyway.
         */
        const val MAX_REGISTRATION_SKEW_SECONDS = 366L * SECONDS_PER_DAY

        /**
         * How long after its current_date a sent registration is kept as
         * possibly landing: the chain's current_date_max_skew_seconds as the
         * node reports it, never below the default 48 h (a shorter window
         * only means keeping longer than needed; a node that says nothing, or
         * 0, gets the default) and never above [MAX_REGISTRATION_SKEW_SECONDS].
         */
        fun keepSkew(param: Long?): Long = (param ?: 0L).coerceIn(REGISTRATION_SKEW_SECONDS, MAX_REGISTRATION_SKEW_SECONDS)

        fun notYetText(waitSeconds: Long): String =
            if (waitSeconds > 2 * SECONDS_PER_DAY) "this identity replaced another too recently for this action; it opens in ${waitSeconds / SECONDS_PER_DAY + 1} days"
            else "this registration is too recent for this action; try again in ${waitSeconds / 3600 + 1}h"
        /**
         * MsgRegister's gas for the confirm sheet, and so the most it may pay
         * without asking again: the passport proof (3M), the DSC chain (300k)
         * and six note writes (PrivateTxEngine's register gas, 4.2M), the fee
         * bundle (100k) and its two actions (4.6M), the base (100k), ~50 KB
         * of tx bytes (500k), and the 10% headroom the quote adds: ~10.5M.
         * It was 7M, under the proofs alone, so every registration's quote
         * came in above the sheet and the sheet came back over "Sending"
         * (iOS build 21). At 0.005 uerth/gas the fee (65,000) stays inside
         * the 100,000 gas grant. As iOS.
         */
        const val REGISTER_GAS_ESTIMATE = 13_000_000L
        /** A pending registration whose tx failed in its block. */
        const val TX_FAILED = "the registration tx failed"
        /** How the broadcast's wait words a tx that failed in its block (RestPrivateChain, FakeChain). */
        const val TX_FAILED_PREFIX = "tx failed"

        /** Slack against the chain's clock for bounds the wallet must stay under. */
        const val CLOCK_MARGIN = 600L

        /**
         * How long an anchor must stay valid past the chain's last block for
         * a tx built on it: the chain's CheckTx margin (120 s), the tx's
         * timeout_height (50 blocks) and proving on a phone, with room.
         */
        const val ANCHOR_MARGIN = 1_800L

        /** The day every activation bound keeps from now (the largest identity root window). */
        const val ACTIVATION_MARGIN = 86_400L

        fun derthDenom(valoper: String) = "$DERTH_PREFIX$valoper"
        fun lpDenom(poolId: Long) = "$LP_PREFIX$poolId"

        /** A derth denom's validator, either form (derth/<valoper>, derth/<valoper>/<YYYYMM>). */
        fun parseDerth(denom: String): String = Vintages.parse(denom)?.validator ?: throw IllegalArgumentException("not a derth note")
    }
}
