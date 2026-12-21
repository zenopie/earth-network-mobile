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
import network.erth.wallet.privacy.zk.Grumpkin
import network.erth.wallet.privacy.zk.Privacy
import network.erth.wallet.privacy.handles.HandleEntry
import network.erth.wallet.privacy.handles.Handles
import java.math.BigDecimal

import network.erth.wallet.privacy.PrivacyWallet.*
import network.erth.wallet.privacy.PrivacyWallet.Companion.ACTIVATION_MARGIN
import network.erth.wallet.privacy.PrivacyWallet.Companion.LCD_NF_PAGE
import network.erth.wallet.privacy.PrivacyWallet.Companion.NF_PAGE
import network.erth.wallet.privacy.PrivacyWallet.Companion.SECONDS_PER_DAY
import network.erth.wallet.privacy.PrivacyWallet.Companion.VOTE_CODESPACE
import network.erth.wallet.privacy.PrivacyWallet.Companion.VOTE_NULLIFIER_USED
import network.erth.wallet.privacy.PrivacyWallet.Companion.VOTE_ORDER
import network.erth.wallet.privacy.PrivacyWallet.Companion.alreadyVotedError
import network.erth.wallet.privacy.PrivacyWallet.Companion.derthValue
import network.erth.wallet.privacy.PrivacyWallet.Companion.namesVoteNullifier
import network.erth.wallet.privacy.PrivacyWallet.Companion.parseDerth
import network.erth.wallet.privacy.PrivacyWallet.Companion.usedVoteNullifier
import network.erth.wallet.privacy.PrivacyWallet.Companion.voteWeight
import network.erth.wallet.privacy.PrivacyWallet.Companion.votes

/** A human vote on an x/gov proposal. The scope is recomputed here rather than taken from the node. */
internal fun PrivacyWallet.voteProposalImpl(proposalId: Long, yes: Boolean): TxResult {
    val b = reads.ballotInputs(proposalId = proposalId)
    check(b.scope == Privacy.proposalScope(proposalId, b.round)) { "the node's ballot scope is not this proposal's" }
    // The chain's statement: max_activation no bound, max_predecessor the ballot's (opened - 86400).
    val m = membership(b.scope, b.excludedDsc, b.excludedCountry, b.maxActivation, b.maxPredecessor)
    val option = if (yes) VoteOption.VOTE_OPTION_YES else VoteOption.VOTE_OPTION_NO
    return run(Act(PrivateActivityKind.VOTE, "proposal $proposalId")) { fee ->
        Assembled(listOf(feeBundle(fee)), membership = m) { bs, _, mem ->
            MsgVoteProposal.newBuilder().setFee(bs[0]).setMembership(mem).setProposalId(proposalId).setOption(option).build()
        }
    }
}

internal fun PrivacyWallet.proposeRemovalImpl(optionId: Long): TxResult {
    // The chain's day: its scope is the including block's UTC day.
    val day = chainNow() / SECONDS_PER_DAY
    // The predecessor bound: the start of today (UTC) less a day, whatever the root window; no activation bound.
    val m = membership(Privacy.proposeRemovalScope(optionId, day), Fr.ZERO, Fr.ZERO, Privacy.NO_BOUND, day * SECONDS_PER_DAY - ACTIVATION_MARGIN)
    return run(Act(PrivateActivityKind.VOTE, "removal of option $optionId")) { fee ->
        Assembled(listOf(feeBundle(fee)), membership = m) { bs, _, mem ->
            MsgProposeRemoval.newBuilder().setFee(bs[0]).setMembership(mem).setOptionId(optionId).build()
        }
    }
}

internal fun PrivacyWallet.voteRemovalImpl(optionId: Long, yes: Boolean): TxResult {
    val b = reads.ballotInputs(optionId = optionId)
    check(b.scope == Privacy.removalScope(b.ballotId)) { "the node's ballot scope is not this ballot's" }
    // The chain's statement: max_activation no bound, max_predecessor the ballot's (opened - 86400).
    val m = membership(b.scope, b.excludedDsc, b.excludedCountry, b.maxActivation, b.maxPredecessor)
    val option = if (yes) VoteOption.VOTE_OPTION_YES else VoteOption.VOTE_OPTION_NO
    return run(Act(PrivateActivityKind.VOTE, "removal of option $optionId")) { fee ->
        Assembled(listOf(feeBundle(fee)), membership = m) { bs, _, mem ->
            MsgVoteRemoval.newBuilder().setFee(bs[0]).setMembership(mem).setOptionId(optionId).setOption(option).build()
        }
    }
}

/**
 * What a note votes (ORCHARD_DESIGN 8.5): its amount, or for a labelled
 * note its amount less the slash cut of its exposure under the CURRENT
 * debt tree (a slash after the snapshot counts).
 */
internal fun PrivacyWallet.voteValue(n: OwnedStakeNote, d: DebtView?): Long {
    val l = n.label ?: return n.amount
    val view = d ?: return n.amount - l.exposed
    return n.amount - l.exposed + view.retained(l)
}

/**
 * Votes this wallet's stake at [validator] on [proposalId] (ORCHARD_DESIGN
 * 18.2, 20.4): one msg, one vote proof for up to [PrivateMsgs.MAX_VOTE_NOTES]
 * of its derth notes (the largest eligible ones), one weight, their value
 * rounded down to three significant digits ([voteWeight]). The proof
 * shows every note under the proposal's snapshot root, its spend
 * nullifier absent from the snapshot's stake nullifier tree (rebuilt here
 * and checked against nf_root), a labelled note's value under the current
 * debt root, and each note's vote nullifier; an unused slot carries a
 * padding nullifier (fresh r, random slot), so every vote looks alike.
 * Nothing is spent: a note spent since the snapshot (a top-up, a move)
 * still votes the value it held then, its opening kept for that; the
 * merged note it became cannot vote on this proposal. The fee bundle is
 * against the pool's current roots. Each note's (proposal, vote
 * nullifier) is remembered from the moment the node accepts the tx, so no
 * note votes twice. A validator with more notes than one vote holds votes
 * the rest in another msg ([stakeVoteItems] says how many).
 *
 * A note the wallet does not know already voted (a restored wallet) is
 * refused by the chain before anything is sent (1119 at simulate, naming
 * its vote nullifier): it is recorded and the vote laid out again without
 * it, within this one confirmed action, until it carries only fresh notes.
 */
internal fun PrivacyWallet.stakeVoteImpl(proposalId: Long, stake: String, options: List<WeightedVoteOption>): TxResult {
    val ctx = vintageContext()
    val denom = stakeDenomOf(stake, ctx)
    // Only live stake votes (the chain refuses a retired vintage's, 1121).
    requireLive(denom, ctx)
    repeat(PrivateMsgs.MAX_VOTE_NOTES) {
        try {
            return stakeVoteOnce(proposalId, denom, ctx, options)
        } catch (e: NoteVoted) {
            // Recorded; lay the vote out again with the notes left.
        }
    }
    return stakeVoteOnce(proposalId, denom, ctx, options)
}

internal fun PrivacyWallet.stakeVoteOnce(proposalId: Long, denom: String, ctx: Vintages.Context?, options: List<WeightedVoteOption>): TxResult = synchronized(this) {
    val validator = parseDerth(denom)
    val snap = snapshot(proposalId)
    val tree = store.stakeTree
    // A snapshot past the local tree (stake landed since the last sync) cannot be checked here.
    if (snap.treeSize < 0 || snap.treeSize > tree.size) throw SyncFirst("the proposal's stake snapshot is ahead of this wallet; sync first")
    check(tree.rootAt(snap.treeSize) == snap.root) { "the local stake tree disagrees with the proposal's snapshot root" }
    val nfRoot = snap.nfRoot ?: throw IllegalStateException("this proposal's snapshot has no stake nullifier root; it takes no stake vote")
    val candidates = eligible(proposalId, snap, ctx).filter { it.denom == denom }.sortedWith(VOTE_ORDER)
    if (candidates.isEmpty()) throw AlreadyVoted()
    // Every vote names the current debt root (the chain checks it is current), labelled notes or not.
    val d = debtView()
    val nfs = snapshotNullifiers(snap)
    val chosen = ArrayList<OwnedStakeNote>()
    val slots = ArrayList<VoteSlot>()
    for (note in candidates) {
        if (chosen.size == PrivateMsgs.MAX_VOTE_NOTES) break
        val low = nfs.nonMembership(Privacy.stakeNf(keys.nk, note.rho, note.position))
        if (low == null) {
            // Skipped only when sync, too, saw the spend at
            // or before the snapshot's block. Otherwise the two disagree (a
            // stream or a snapshot that is not the chain's): an error, never
            // a vote silently skipped.
            if (note.spentHeight != null && snap.height > 0 && note.spentHeight <= snap.height) continue
            throw IllegalStateException("the proposal's snapshot nullifier tree holds a note's nullifier, but sync saw no spend before the snapshot; sync again")
        }
        // A labelled note's value is read from the debt tree under the current root.
        val debt = note.label?.let { l -> d.tree.witness(l.moveKey) ?: throw IllegalStateException("no debt witness for a move key") } ?: DebtTree.Witness.NONE
        val slot = VoteSlot(note.amount, note.rho, note.rcm, note.position, tree.pathAt(note.position, snap.treeSize), low, note.label, debt)
        // A note slashed to nothing votes nothing.
        if ((slot.value(d.root) ?: 0L) <= 0L) continue
        chosen.add(note)
        slots.add(slot)
    }
    if (chosen.isEmpty()) throw SpentBeforeSnapshot()
    val weight = voteWeight(Amounts.satSum(slots) { it.value(d.root)!! })
    val ak = keys.ak
    val ask = keys.ask
    val alpha = BundlePlan.randomAlpha(ask)
    val rk = Grumpkin.randomizeAK(ak, alpha)
    val rsk = Grumpkin.randomizeASK(ask, alpha)
    val used = chosen.map { Privacy.voteNf(keys.nk, it.rho, it.position, proposalId) }
    val layout = VoteLayout.random(slots.size)
    val vnfs = layout.vnfs(keys.nk, slots, proposalId)
    val asset = Privacy.assetId(denom)
    val vote = VoteWitnessSpec(vnfs, rk, sign = { sighash ->
        val rnd = ByteArray(32).also { java.security.SecureRandom().nextBytes(it) }
        Grumpkin.signSpendAuth(rsk, sighash, rnd)
    }) { sighash ->
        VoteWitness(ak, alpha, keys.nk, slots, layout, snap.root, nfRoot, d.root, asset, weight, proposalId, sighash, rk)
    }
    // Whether the tx reached a mempool (and so may have landed, fee paid).
    var sent = false
    try {
        val r = run(
            Act(PrivateActivityKind.VOTE, "proposal $proposalId"),
            accepted = { hash, timeout -> sent = true; used.forEach { recordVote(StakeVoteRecord(proposalId, it, hash, timeout, confirmed = false)) } },
            rejected = { hash -> sent = false; used.forEach { forgetVote(proposalId, it, hash) } },
        ) { fee ->
            Assembled(listOf(feeBundle(fee)), vote = vote) { bs, _, _ ->
                MsgStakeVote.newBuilder().setBundle(bs[0]).setProposalId(proposalId).setValidator(validator)
                    .addAllOptions(PrivateMsgs.canonicalOptions(options)).setWeight(weight)
                    .setDebtRoot(ByteString.copyFrom(d.root.toBytes())).setVintage(msgVintage(denom, ctx)).build()
            }
        }
        used.forEach { recordVote(StakeVoteRecord(proposalId, it, r.hash, null, confirmed = true)) }
        return r
    } catch (e: Exception) {
        // One note already voted (a restored wallet, a vote whose block
        // the wallet missed): the chain names it. It is recorded, so the
        // next vote leaves it out; the others never voted.
        if (alreadyVotedError(e)) {
            val named = usedVoteNullifier(e, used) ?: throw AlreadyVoted()
            recordVote(StakeVoteRecord(proposalId, named, null, null, confirmed = true))
            // Refused before any mempool (simulate, CheckTx): nothing was
            // paid and the other notes never voted, so lay it out again.
            // A refusal in a block is settled by resolveVotes.
            if (!sent) throw NoteVoted()
            throw AlreadyVoted()
        }
        throw e
    }
}

internal fun PrivacyWallet.checkCaches() = synchronized(snapshots) {
    val g = store.state.genesis
    if (g != cacheGenesis) {
        snapshots.clear()
        synchronized(nfValues) { nfValues.clear(); nfTrees.clear() }
        synchronized(debtTrees) { debtTrees.clear() }
        cacheGenesis = g
    }
}

/**
 * [proposalId]'s snapshot, from the chain's own Query/Snapshot: its stake root and size, nullifier root and size, block and
 * validator rates are taken from the LCD, never from the indexer (a
 * forged nf_root would make a note look spent before the snapshot). The
 * proposal id is public, so asking names nothing of this wallet. The
 * note root is then checked against the wallet's verified stake tree and
 * the nullifier root against the tree the nullifiers rebuild.
 */
internal fun PrivacyWallet.snapshotImpl(proposalId: Long): PrivacyChainReads.Snapshot {
    checkCaches()
    synchronized(snapshots) { snapshots[proposalId] }?.let { return it }
    val snap = reads.snapshot(proposalId)
    synchronized(snapshots) { snapshots[proposalId] = snap }
    return snap
}

/** A vote the node refused outright (in no mempool): the note may vote again. */
internal fun PrivacyWallet.forgetVote(proposalId: Long, vnf: Fr, hash: String) = synchronized(store) {
    if (store.state.stakeVotes.removeAll { it.proposalId == proposalId && it.vnf == vnf && !it.confirmed && it.txHash == hash }) store.save()
}

internal fun PrivacyWallet.voted(proposalId: Long, vnf: Fr): Boolean = synchronized(store) {
    store.state.stakeVotes.any { it.proposalId == proposalId && it.vnf == vnf }
}

internal fun PrivacyWallet.recordVote(v: StakeVoteRecord) = synchronized(store) {
    val s = store.state.stakeVotes
    s.removeAll { it.proposalId == v.proposalId && it.vnf == v.vnf }
    s.add(v)
    store.save()
}

/**
 * Settles the votes still pending: committed (or refused as already
 * voted) they are final; failed in their block, or unknown once the
 * chain is past their timeout_height, they are forgotten and the note
 * may vote again.
 */
internal fun PrivacyWallet.resolveVotes() {
    val pending = synchronized(store) { store.state.stakeVotes.filter { !it.confirmed } }
    if (pending.isEmpty()) return
    val tip by lazy { runCatching { chain.tipHeight() }.getOrNull() }
    for (v in pending) {
        val r = v.txHash?.let { h -> runCatching { chain.tx(h) }.getOrNull() }
        r?.let { outcome(it) }
        val next = when {
            r != null && r.code == 0 -> v.copy(confirmed = true)
            // The whole msg was refused for the one note the chain names: only that one is final.
            r != null && r.code == VOTE_NULLIFIER_USED && r.codespace == VOTE_CODESPACE ->
                if (namesVoteNullifier(r.log, v.vnf)) v.copy(confirmed = true) else null
            r != null -> null
            v.txHash == null || (v.until != null && tip != null && tip!! > v.until) -> null
            // A timeout no sane tip gives is settled by the tx's status alone.
            v.until != null && !PrivateTxEngine.timeoutSane(v.until, store.state.verifiedHeight) &&
                runCatching { roots.txStatus(v.txHash) }.getOrNull() == network.erth.wallet.privacy.sync.TxStatus.MISSING -> null
            else -> continue
        }
        synchronized(store) {
            store.state.stakeVotes.removeAll { it.proposalId == v.proposalId && it.vnf == v.vnf }
            if (next != null) store.state.stakeVotes.add(next)
            store.save()
        }
    }
}

/**
 * The stake nullifier tree at [snap] (ORCHARD_DESIGN 3.4):
 * its first nf_size - 1 values in insertion order, from the indexer's
 * stream by leaf index (full ranges only: nothing names a note of ours),
 * the chain's Query/StakeNullifierTree for whatever the indexer lacks,
 * inserted in order; its root must be the snapshot's nf_root. A mismatch
 * drops what was fetched and rebuilds from the chain alone once.
 */
internal fun PrivacyWallet.snapshotNullifiers(snap: PrivacyChainReads.Snapshot): IndexedTree = synchronized(nfValues) {
    val nfRoot = snap.nfRoot ?: throw IllegalStateException("this proposal's snapshot has no stake nullifier root; it takes no stake vote")
    nfTrees[nfRoot]?.let { return it }
    require(snap.nfSize in 0..network.erth.wallet.privacy.zk.Merkle.CAPACITY && snap.nfSize - 1 < Int.MAX_VALUE) { "nf_size ${snap.nfSize}" }
    // nf_size is the LCD's (snapshot()), so the fetch
    // below is bounded by the chain's own count, never an indexer's.
    val n = maxOf(0L, snap.nfSize - 1).toInt()
    for (chainOnly in listOf(false, true)) {
        val values = runCatching { fetchNullifiers(n, chainOnly) }.getOrElse { if (chainOnly) throw it else { nfValues.clear(); null } } ?: continue
        val t = runCatching { IndexedTree.build(values) }.getOrNull()
        if (t != null && t.root() == nfRoot) {
            nfTrees[nfRoot] = t
            while (nfTrees.size > 2) nfTrees.remove(nfTrees.keys.first())
            return t
        }
        nfValues.clear()
    }
    throw IllegalStateException("the stake nullifiers served do not rebuild the proposal's snapshot nullifier root")
}

/** The first [n] stake nullifiers in insertion order (holding nfValues' lock). */
internal fun PrivacyWallet.fetchNullifiers(n: Int, chainOnly: Boolean): List<Fr> {
    if (!chainOnly) runCatching {
        while (nfValues.size < n) {
            // The backend's paging rule: aligned pages of NF_PAGE leaf
            // indexes from 0 (leaf 0, the sentinel, is never a row); the
            // leaves already held are dropped, each checked against ours.
            val next = nfValues.size + 1L
            val page = indexer.stakeNullifierLeaves(WalletSync.aligned(next, NF_PAGE), NF_PAGE)
            if (page.leaves.size > NF_PAGE) throw WalletSync.Inconsistent("the indexer sent ${page.leaves.size} stake nullifiers in a page of $NF_PAGE")
            var added = 0
            for ((index, v) in page.leaves) {
                if (index in 1 until next) {
                    if (nfValues[(index - 1).toInt()] != v) throw WalletSync.Inconsistent("stake nullifier leaf $index differs from the one held")
                    continue
                }
                // Contiguous from where we are, or the page is not the tree's order.
                if (index != nfValues.size + 1L) throw WalletSync.Inconsistent("stake nullifier leaf $index out of order")
                if (nfValues.size >= n) break
                nfValues.add(v); added++
            }
            if (added == 0) break
        }
    }
    while (nfValues.size < n) {
        val page = reads.stakeNullifierTree(nfValues.size.toLong(), minOf(n - nfValues.size, LCD_NF_PAGE))
        if (page.values.isEmpty()) break
        nfValues.addAll(page.values.take(LCD_NF_PAGE))
    }
    check(nfValues.size >= n) { "only ${nfValues.size} of the snapshot's $n stake nullifiers were served" }
    return nfValues.subList(0, n).toList()
}

/**
 * Derth notes that may vote on [proposalId]: in the stake tree at the
 * snapshot, not spent before it as far as sync knows (the cast checks the
 * snapshot's nullifier tree itself), not already voted on it, and of a
 * live vintage now ([ctx]: a retired vintage votes nothing). A note spent
 * after the snapshot still votes; its outputs cannot.
 */
internal fun PrivacyWallet.eligible(proposalId: Long, snap: PrivacyChainReads.Snapshot, ctx: Vintages.Context?): List<OwnedStakeNote> {
    if (snap.nfRoot == null) return emptyList()
    resolveVotes()
    return store.state.stakeNotes.filter {
        liveStake(it, ctx) && it.amount > 0 && it.position < snap.treeSize &&
            // Spent in the snapshot's own block is spent before it (the
            // snapshot is the trees at that block's end).
            (it.spentHeight == null || snap.height == 0L || it.spentHeight > snap.height) &&
            !voted(proposalId, Privacy.voteNf(keys.nk, it.rho, it.position, proposalId))
    }
}

/**
 * Every stake vote [proposalId] takes from this wallet: one per validator
 * with eligible derth notes. Each is its own tx, confirmed and sent by
 * the user one at a time ([castStakeVote]); nothing is cast for them in
 * the background.
 */
internal fun PrivacyWallet.stakeVoteItemsImpl(proposalId: Long): List<StakeVoteItem> {
    val snap = snapshot(proposalId)
    return eligible(proposalId, snap, vintageContext()).groupBy { it.denom }.toSortedMap()
        .map { (denom, ns) -> StakeVoteItem.Validator(parseDerth(denom), ns.size, denom) }
}

/** What [item]'s next vote on [proposalId] carries, for its confirm sheet (null: nothing left). */
internal fun PrivacyWallet.stakeVotePreviewImpl(proposalId: Long, item: StakeVoteItem): VotePreview? {
    val snap = snapshot(proposalId)
    return when (item) {
        is StakeVoteItem.Validator -> {
            val part = eligible(proposalId, snap, vintageContext()).filter { it.denom == item.denom }
                .sortedWith(VOTE_ORDER).take(PrivateMsgs.MAX_VOTE_NOTES)
            val d = if (part.any { it.label != null }) runCatching { debtView() }.getOrNull() else null
            val v = Amounts.satSum(part) { voteValue(it, d) }
            if (part.isEmpty() || v <= 0) null
            else rateFor(snap, item.validator)?.let { VotePreview(part.size, derthValue(voteWeight(v), it)) }
        }
    }
}

/** Total eligible stake vote weight across all validators, vintages, and parts for [proposalId]. */
internal fun PrivacyWallet.stakeVoteWeightImpl(proposalId: Long): VotePreview {
    val snap = snapshot(proposalId)
    val notes = eligible(proposalId, snap, vintageContext())
    val d = if (notes.any { it.label != null }) runCatching { debtView() }.getOrNull() else null
    var total = 0L
    for ((denom, ns) in notes.groupBy { it.denom }) {
        val rate = rateFor(snap, parseDerth(denom)) ?: continue
        for (part in ns.sortedWith(VOTE_ORDER).chunked(PrivateMsgs.MAX_VOTE_NOTES)) {
            val v = Amounts.satSum(part) { voteValue(it, d) }
            if (v <= 0) continue
            total = Amounts.satAdd(total, derthValue(voteWeight(v), rate))
        }
    }
    return VotePreview(notes.size, total)
}

/**
 * ERTH per derth of [validator] for a vote preview: the snapshot's, which
 * a snapshot with a seq does not carry, else the live book's (backing /
 * supply, Query/Validators read whole). Null when neither is known: the
 * sheet then shows no ERTH figure rather than the derth count as one.
 */
internal fun PrivacyWallet.rateFor(snap: PrivacyChainReads.Snapshot, validator: String): BigDecimal? = snap.rates[validator]
    ?: runCatching { reads.validators().of(validator) }.getOrNull()?.takeIf { it.supply.signum() > 0 }
        ?.let { BigDecimal(it.backing).divide(BigDecimal(it.supply), 18, java.math.RoundingMode.DOWN) }

/**
 * Casts [item] as the last sync left things: a validator's next vote (up
 * to two notes). Null when there is nothing left of it to cast (its notes
 * already voted on this proposal, or were spent before its snapshot).
 */
internal fun PrivacyWallet.castStakeVoteImpl(proposalId: Long, item: StakeVoteItem, options: List<WeightedVoteOption>): String? =
    castStakeVoteResult(proposalId, item, options)?.hash

private fun PrivacyWallet.castStakeVoteResult(proposalId: Long, item: StakeVoteItem, options: List<WeightedVoteOption>): TxResult? = when (item) {
    is StakeVoteItem.Validator -> try {
        stakeVote(proposalId, item.denom, options)
    } catch (e: AlreadyVoted) {
        if (eligible(proposalId, snapshot(proposalId), vintageContext()).none { it.denom == item.denom }) null else throw e
    } catch (e: SpentBeforeSnapshot) { null }
}

/**
 * Casts every eligible stake vote on [proposalId] (across all validators,
 * vintages, and multi-note parts) in one sequential run, syncing through
 * each landed tx before proving the next so fee-change notes are ready.
 */
internal fun PrivacyWallet.castAllStakeVotesImpl(
    proposalId: Long,
    options: List<WeightedVoteOption>,
    onProgress: ((Int, Int) -> Unit)? = null,
): List<TxResult> {
    val items = stakeVoteItems(proposalId)
    val expanded = items.flatMap { item ->
        val count = when (item) {
            is StakeVoteItem.Validator -> item.parts.coerceAtLeast(1)
        }
        List(count) { item }
    }
    if (expanded.isEmpty()) throw IllegalStateException("Nothing of this stake is left to vote on this proposal.")
    val out = mutableListOf<TxResult>()
    for ((i, item) in expanded.withIndex()) {
        onProgress?.invoke(i + 1, expanded.size)
        out.lastOrNull()?.let { syncThrough(it) }
        castStakeVoteResult(proposalId, item, options)?.let { out += it }
    }
    if (out.isEmpty()) throw IllegalStateException("Nothing of this stake is left to vote on this proposal.")
    return out
}

/**
 * A read that fails refuses the tx rather than send it without the vote
 * (its inputs' tags would cancel the vote held now). A split naming an
 * option the fund has since removed is refused by the chain: stake moves
 * go on without it (the Govern tab asks for a new split).
 */
internal fun PrivacyWallet.groundworksContextImpl(): GroundworksContext {
    val (local, chosen) = synchronized(this) { store.state.groundworksSplit to store.state.groundworksChosen }
    var split = local
    if (split.isEmpty() && !chosen) {
        val all = runCatching { reads.groundworksVotes() }.getOrNull()
            ?: throw IllegalStateException("could not read the Groundworks votes (to keep any of yours); try again")
        split = adopt(all)
    }
    if (split.isEmpty()) return GroundworksContext.NONE
    val live = runCatching { reads.groundworksOptions() }.getOrNull()
    if (live != null && !live.containsAll(split.keys)) return GroundworksContext.NONE
    val min = runCatching { reads.minGroundworksVote() }.getOrNull()
    val list = runCatching { reads.validators() }.getOrNull()
    if (min == null || list == null) throw IllegalStateException("could not read what a Groundworks vote needs (to keep yours); try again")
    val books = runCatching { vintageBooks(fresh = false) }.getOrNull()
    return GroundworksContext(split, min, list, books)
}

/** Whether [split] names only options the Groundworks fund still has (null: unknown). */
internal fun PrivacyWallet.groundworksSplitLiveImpl(split: Map<Long, Long>): Boolean? =
    runCatching { reads.groundworksOptions() }.getOrNull()?.containsAll(split.keys)

/**
 * This wallet's live Groundworks votes: the chain's whole list (never a
 * query about one tag), matched against our notes' tags.
 */
internal fun PrivacyWallet.groundworksVotesImpl(): List<GroundworksVoteView> {
    val all = reads.groundworksVotes()
    adopt(all)
    val mine = myTags()
    return all.filter { it.tag in mine }.map { GroundworksVoteView(it.validator, it.derth, it.weight, it.splits, it.pending, it.maturesAt, it.vintage) }
}

internal fun PrivacyWallet.myTags(): Set<Fr> = synchronized(this) {
    store.state.stakeNotes.filter { it.spendable }.map { Privacy.stakeGw(keys.nk, it.rho) }.toSet()
}

/**
 * The split to vote with: ours, or, when none is chosen here and the
 * chain holds a vote of ours (cast before a restore or on another
 * device), that vote's (the latest cast), remembered so the next stake
 * tx keeps voting rather than cancelling it. A wallet that stopped
 * voting ([PrivacyState.groundworksChosen]) never adopts one again.
 */
internal fun PrivacyWallet.adopt(all: List<PrivacyChainReads.GroundworksVote>): Map<Long, Long> {
    val mine = myTags()
    return synchronized(this) {
        val s = store.state
        if (s.groundworksChosen || s.groundworksSplit.isNotEmpty()) return@synchronized s.groundworksSplit
        val v = all.filter { it.tag in mine && it.splits.isNotEmpty() }.maxByOrNull { it.id } ?: return@synchronized emptyMap()
        s.groundworksSplit = v.splits
        runCatching { store.save() }
        v.splits
    }
}

/**
 * Votes every validator's stake of ours with [split] (or, empty, stops
 * voting): a restake per validator and live vintage, its notes merged
 * into one that votes (or does not; more restakes while more notes can
 * merge), and from then on every stake tx carries the split. Each restake
 * is its own tx, sent in turn: the wallet syncs between them, so each pays
 * its fee from what the last one left. A vote has no lease (v1.3.0): it
 * counts until its vintage retires, and a check-in carries it on. A
 * retired vintage votes nothing and is left alone.
 */
internal fun PrivacyWallet.castGroundworksImpl(split: Map<Long, Long>): List<TxResult> {
    // A split naming a removed option is refused by the chain: never saved or sent.
    if (split.isNotEmpty()) {
        val live = try {
            reads.groundworksOptions()
        } catch (e: Exception) {
            throw IllegalStateException("could not read the Groundworks options; try again")
        }
        if (live != null && !live.containsAll(split.keys)) {
            throw IllegalStateException("an option in this split has been removed from the fund; choose another split")
        }
    }
    val ctx = vintageContext()
    var denoms = synchronized(this) {
        store.state.stakeNotes.filter { it.spendable && liveStake(it, ctx) }.map { it.denom }.toSortedSet().toList()
    }
    // A validator whose stake is too small to vote is skipped (a restake
    // there would only cost a fee), unless a note there holds a vote to
    // cancel. Refused before the split is saved when nothing could vote.
    if (split.isNotEmpty()) {
        val min = runCatching { reads.minGroundworksVote() }.getOrNull()
        val list = runCatching { reads.validators() }.getOrNull()
        if (min == null || list == null) throw IllegalStateException("could not read what a Groundworks vote needs; try again")
        val books = runCatching { vintageBooks(fresh = false) }.getOrNull()
        val gw = GroundworksContext(split, min, list, books)
        val all = reads.groundworksVotes()
        val mine = myTags()
        val voting = all.map { it.tag }.filter { it in mine }.toSet()
        val held = synchronized(this) { store.state.stakeNotes.filter { it.spendable && Privacy.stakeGw(keys.nk, it.rho) in voting }.map { it.denom }.toSet() }
        val can = synchronized(this) { denoms.filter { d -> votes(gw, d, Amounts.satSum(spendableStake(d)) { it.amount }) } }
        if (can.isEmpty() && denoms.isNotEmpty()) throw IllegalStateException("the stake at each validator is below the least a Groundworks vote may weigh")
        denoms = denoms.filter { it in can || it in held }
    }
    synchronized(this) {
        store.state.groundworksSplit = split.toMap()
        store.state.groundworksChosen = true
        store.save()
    }
    val out = ArrayList<TxResult>()
    for (denom in denoms) {
        // A restake merges two notes: again while more can merge, so all of it votes.
        for (i in 0 until 8) {
            out.add(revote(denom))
            syncThrough(out.last())
            if (mergeableStake(denom) < 2) break
        }
        // Notes no merge reaches (two labelled notes never pair) still
        // holding another split: each respent alone, so none keeps it.
        val all = reads.groundworksVotes()
        val stale = synchronized(this) {
            spendableStake(denom).filter { n ->
                val tag = Privacy.stakeGw(keys.nk, n.rho)
                all.any { it.tag == tag && it.splits != split }
            }
        }
        for (n in stale) {
            out.add(revote(denom, only = n))
            syncThrough(out.last())
        }
    }
    return out
}

/** How many of our notes of [denom] the next restake would spend. */
internal fun PrivacyWallet.mergeableStake(denom: String): Int = runCatching {
    val d = debtView()
    StakeSelection.merge(spendableStake(denom)) { freeOf(it, d) }.size
}.getOrDefault(0)

/**
 * Respends our notes of [stake] (a derth denom, or a validator's newest
 * live vintage) onto one (merging up to two), voting with the chosen
 * split when it weighs enough: a vote cast, changed or (no split)
 * cancelled. [only]: respend just that note.
 */
internal fun PrivacyWallet.revoteImpl(stake: String, only: OwnedStakeNote? = null): TxResult {
    val gw = groundworksContext()
    val ctx = vintageContext()
    val denom = stakeDenomOf(stake, ctx)
    requireLive(denom, ctx)
    val validator = parseDerth(denom)
    val d = debtView()
    val ins = only?.let { n -> spendableStake(denom).filter { it.position == n.position } }
        ?: StakeSelection.merge(spendableStake(denom)) { freeOf(it, d) }
    require(ins.isNotEmpty()) { "no stake at this validator" }
    val plan = laneA(denom, ins, 0, 0, d, gw = gw)
    return run(Act(PrivateActivityKind.RESTAKE, validator)) { fee ->
        Assembled(listOf(feeBundle(fee)), plan) { bs, sp, _ ->
            MsgRestake.newBuilder().setBundle(bs[0]).setValidator(validator).setStake(sp!!).addAllGroundworksSplit(gw.split(plan))
                .setVintage(msgVintage(denom, ctx)).build()
        }
    }
}
