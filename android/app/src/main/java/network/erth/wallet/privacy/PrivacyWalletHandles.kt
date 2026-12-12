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

import network.erth.wallet.privacy.PrivacyWallet.*
import network.erth.wallet.privacy.PrivacyWallet.Companion.FEE
import network.erth.wallet.privacy.PrivacyWallet.Companion.recordIncoming

/**
 * Claims [handle] for [address] (default: this wallet's shielded
 * address), renews the one held (the same handle: lease now +
 * handle_lease_seconds, address updated), or changes to another (the old
 * one is freed at once). A claim by an identity holding none bounds its
 * predecessor by the longest lease; a renewal or change does not.
 * Nothing renews on its own: the app reminds the owner before expiry.
 */
internal fun PrivacyWallet.bindHandleImpl(handle: String, address: ShieldedAddress = keys.address, renewOnly: Boolean = false): TxResult {
    require(Handles.valid(handle)) { "\"$handle\" is not a handle: 3-32 of a-z, 0-9 and -, no dash at either end" }
    // A renewal binds only the handle held (or, holding none, one this
    // identity may hold): a bind of another would be a change, freeing the held one.
    if (renewOnly) check(store.state.handle.isEmpty() || store.state.handle == handle) {
        "this identity holds @${store.state.handle}; renewing @$handle would change to it and free @${store.state.handle}"
    }
    val holds = store.state.handle.isNotEmpty()
    check(holds || !store.state.handleMovedOut) { "this identity moved its handle to another; it cannot claim one again" }
    checkNoMove(PendingMove.HANDLE)
    // Only a live handle renews or changes unbounded; one in its
    // renewal period is bounded like a claim, by the longest lease ever in force.
    val lb = leaseBounds()
    // The lease this bind gets (Params), validated before anything is sent.
    val leaseNow = leaseParam(reads.personhoodParams().handleLeaseSeconds, "handle lease")
    val held = if (!holds) null else handleExpiresAt().takeIf { it > 0 }?.let { it > lb.blockTime }
    val (maxPred, wait) = leaseStatement(predecessorBound(lb, lb.handleLeaseSeconds), held) { HandleNotLive(store.state.handle, it) }
    val addr = address.encode()
    val m = membership(Privacy.handleScope(), Fr.ZERO, Fr.ZERO, Privacy.NO_BOUND, maxPred)
    val record = stateRecord(keys, generation) { nk, g -> WalletSync.handleMemo(nk, WalletSync.RECORD_HOLDS, handle, g) }
    val r = boundAttempt(wait) {
        run(Act(PrivateActivityKind.HANDLE, "@$handle")) { fee ->
            Assembled(listOf(bundle(listOf(record), mapOf(FEE to fee))), membership = m) { bs, _, mem ->
                MsgBindHandle.newBuilder().setFee(bs[0]).setMembership(mem).setHandle(handle).setAddress(addr).setMaxPredecessor(maxPred).build()
            }
        }
    }
    // The chain's expires_at (handle_bound), within the lease range; else the block time + the lease.
    val exp = r.attr("handle_bound", "expires_at")?.toLongOrNull()?.takeIf { it > 0 && it <= Handles.satAdd(now(), Handles.MAX_AHEAD_SECONDS) }
    synchronized(this) {
        val s = store.state
        s.handle = handle; s.handleSetAt = now()
        s.handleExpiresFor = handle
        s.handleExpiresAt = exp ?: Handles.satAdd(r.time.takeIf { it > 0 } ?: now(), leaseNow)
        store.save()
    }
    return r
}

/**
 * When this identity's handle stops being live, as the chain last said
 * (its bind, or its directory); 0 when the wallet does not know.
 */
internal fun PrivacyWallet.handleExpiresAtImpl(g: Int = generation): Long = handleExpiresAt(store.state.peekSlot(g))

internal fun PrivacyWallet.handleExpiresAt(s: IdentitySlot): Long = if (s.handle.isNotEmpty() && s.handleExpiresFor == s.handle) s.handleExpiresAt else 0

/** Releases this identity's handle at once (anyone may claim it). */
internal fun PrivacyWallet.releaseHandleImpl(): TxResult {
    // The chain refuses a release by a holder of none only after taking the fee.
    check(store.state.handle.isNotEmpty()) { "this identity holds no handle to release" }
    checkNoMove(PendingMove.HANDLE)
    val m = membership(Privacy.handleScope(), Fr.ZERO, Fr.ZERO, Privacy.NO_BOUND, Privacy.NO_BOUND)
    val record = stateRecord(keys, generation) { nk, g -> WalletSync.handleMemo(nk, WalletSync.RECORD_NONE, generation = g) }
    val r = run(Act(PrivateActivityKind.HANDLE, "released @${store.state.handle}")) { fee ->
        Assembled(listOf(bundle(listOf(record), mapOf(FEE to fee))), membership = m) { bs, _, mem ->
            MsgBindHandle.newBuilder().setFee(bs[0]).setMembership(mem).setMaxPredecessor(Privacy.NO_BOUND).build()
        }
    }
    synchronized(this) { store.state.handle = ""; store.state.handleSetAt = now(); store.save() }
    return r
}

/**
 * Hands this identity's handle (lease unchanged) to [to], the identity
 * that succeeded it under the same passport (see [moveCaretaker]). This
 * identity may never claim one again (ErrHandleMovedOut, 1125). Holds
 * the wallet's lock throughout, like [moveCaretaker].
 */
internal fun PrivacyWallet.moveHandleImpl(to: Successor, recorder: MoveRecorder? = null, expected: String? = null): TxResult =
    moveHandleFrom(generation, to, recorder, expected)

/** Moves the handle of this wallet's earlier identity [from] to the one it acts as now (see [moveCaretakerWithin]). */
internal fun PrivacyWallet.moveHandleWithinImpl(from: Int, expected: String? = null): TxResult = moveHandleFrom(from, selfSuccessor(from), withinRecorder(), expected)

internal fun PrivacyWallet.moveHandleFrom(from: Int, to: Successor, recorder: MoveRecorder?, expected: String?): TxResult {
    val t = store.state.slot(from)
    val handle = t.handle
    check(handle.isNotEmpty()) { "this identity holds no handle to move" }
    // The handle the confirm sheet named: refused if this identity's is no longer that one.
    if (expected != null) check(handle == expected) { "this identity's handle is no longer @$expected; nothing was sent" }
    checkNoMove(PendingMove.HANDLE, t)
    // MsgMoveHandle refuses a handle that is not live (its renewal period).
    handleExpiresAt(t).takeIf { it > 0 }?.let { if (it <= chainNow()) throw HandleNotMovable(handle) }
    val move = PendingMove(PendingMove.HANDLE, "", 0, incoming = false, handle = handle, target = recorder?.targetId.orEmpty())
    // State records: moved out for this identity, held for the new one.
    val outs = listOf(
        stateRecord(keys, from) { nk, g -> WalletSync.handleMemo(nk, WalletSync.RECORD_MOVED_OUT, generation = g) },
        stateRecord(to.keys, to.generation) { nk, g -> WalletSync.handleMemo(nk, WalletSync.RECORD_HOLDS, handle, g) },
    )
    val mv = moveStatement(Privacy.handleScope(), from, to)
    val r = moveRun(move, recorder, t) { fee ->
        Assembled(listOf(bundle(outs, mapOf(FEE to fee))), move = mv) { bs, _, _ ->
            MsgMoveHandle.newBuilder().setFee(bs[0]).setHandle(handle).build()
        }
    }
    synchronized(this) { confirmMove(r.hash) }
    return r
}

/**
 * Records what a switch moved to this wallet's identity (the other
 * wallet's moves named its nullifiers): the handle, and the split with
 * its expiry. Its renewal or refresh then takes no predecessor bound.
 */
internal fun PrivacyWallet.adoptMovedImpl(handle: String?, split: Map<Long, Long>?, splitExpiresAt: Long) {
    if (handle != null) recordIncoming(store, PendingMove(PendingMove.HANDLE, "", 0, incoming = true, handle = handle), now())
    if (split != null && split.isNotEmpty()) {
        recordIncoming(store, PendingMove(PendingMove.CARETAKER, "", 0, incoming = true, split = split, expiresAt = splitExpiresAt), now())
    }
}

/**
 * Squares the store's handle with the
 * chain's directory [dir], read at [readAt] (wallet clock): a handle the
 * chain swept (absent or free), or one whose entry names another owner,
 * is dropped; with none held, the one entry whose owner is this
 * identity's handle-scope nullifier is taken as held (a restore lost
 * it). An entry merely naming this wallet's address is never adopted:
 * anyone may bind a handle to any address. Nothing changes while a move
 * is in flight or when the directory predates the store's last change.
 * Returns, while no handle is held, the non-free entries naming this
 * wallet's address whose owner is not someone else (unverified: a
 * directory without owners), for the cards and reminders.
 */
internal fun PrivacyWallet.reconcileHandleImpl(dir: Map<String, HandleEntry>, readAt: Long): List<HandleEntry> {
    val s = store.state
    val t = now()
    val own = keys.address.encode()
    val mine = handleOwner()
    val addressed = dir.values.filter { it.address == own && it.statusAt(t) != HandleEntry.FREE && (it.owner.isEmpty() || it.owner == mine) }
    val owned = dir.values.filter { it.owner == mine && it.statusAt(t) != HandleEntry.FREE }
    val moving = s.pendingMoves.any { it.kind == PendingMove.HANDLE && !it.confirmed }
    if (!moving && readAt > s.handleSetAt) {
        if (s.handle.isNotEmpty()) {
            val e = dir[s.handle]
            if (e == null || e.statusAt(t) == HandleEntry.FREE || (e.owner.isNotEmpty() && e.owner != mine)) { s.handle = ""; s.handleSetAt = t; store.save() }
        }
        if (s.handle.isEmpty() && !s.handleMovedOut && owned.size == 1) {
            s.handle = owned[0].handle; s.handleSetAt = t; store.save()
        }
        // The chain's expiry of the handle held: whether it is live.
        dir[s.handle]?.takeIf { s.handle.isNotEmpty() && it.statusAt(t) != HandleEntry.FREE }?.let { e ->
            if (s.handleExpiresFor != s.handle || s.handleExpiresAt != e.expiresAt) { s.handleExpiresFor = s.handle; s.handleExpiresAt = e.expiresAt; store.save() }
        }
    }
    // While a handle is held, no other entry is offered (a bind of it would change, freeing the held one).
    return if (s.handle.isNotEmpty()) emptyList() else addressed
}

/** This identity's handle-scope nullifier as a directory entry's owner (64 lowercase hex). */
internal fun PrivacyWallet.handleOwnerImpl(): String = Privacy.scopeNullifier(keys.idSecret(generation), Privacy.handleScope()).toHex().lowercase(java.util.Locale.ROOT)
