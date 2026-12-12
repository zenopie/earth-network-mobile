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
import network.erth.wallet.privacy.PrivacyWallet.Companion.BOOKS_TTL_S
import network.erth.wallet.privacy.PrivacyWallet.Companion.DERTH_PREFIX
import network.erth.wallet.privacy.PrivacyWallet.Companion.MAX_WITHDRAW_PARTS
import network.erth.wallet.privacy.PrivacyWallet.Companion.PAYOUT_MARGIN_S
import network.erth.wallet.privacy.PrivacyWallet.Companion.arrives
import network.erth.wallet.privacy.PrivacyWallet.Companion.derthDenom
import network.erth.wallet.privacy.PrivacyWallet.Companion.parseDerth
import network.erth.wallet.privacy.PrivacyWallet.Companion.unbondDueBy

/**
 * The chain's vintages for a tx: its base vintage (Query/VintageInfo,
 * read once a chain and kept; it names no validator), the current month
 * (the chain's latest block time) and, during a month's first hour, the
 * previous month a credit may still name. Null on a chain without
 * vintages (before v1.3.0): every note is the unsuffixed derth/<valoper>
 * and every msg names vintage 0.
 */
internal fun PrivacyWallet.vintageContextImpl(): Vintages.Context? {
    val known = synchronized(store) { store.state.baseVintage }
    if (known > 0) return Vintages.at(known, chainNow())
    val v = reads.vintageInfo() ?: return null
    synchronized(store) {
        store.state.baseVintage = v.base
        store.save()
    }
    return Vintages.at(v.base, chainNow()).let { if (Vintages.index(it.current) < Vintages.index(v.current)) Vintages.Context(v.base, v.current) else it }
}

/**
 * The vintages as this device knows them, with no read: the base
 * vintage last read and the month of the device's clock. For display and
 * reminders only; null until the base vintage was read.
 */
internal fun PrivacyWallet.localVintagesImpl(): Vintages.Context? = store.state.baseVintage.takeIf { it > 0 }?.let { b -> Vintages.at(b, now()) }

/**
 * The derth denom a stake action names: [stake] itself when it is one
 * (one validator's one vintage), else the validator [stake]'s newest
 * live vintage this wallet holds (its current one when it holds none).
 */
internal fun PrivacyWallet.stakeDenomOf(stake: String, ctx: Vintages.Context?): String {
    if (stake.startsWith(DERTH_PREFIX)) {
        require(Vintages.parse(stake) != null) { "$stake is not a stake denom" }
        return stake
    }
    if (ctx == null) return derthDenom(stake)
    val held = synchronized(this) { store.state.stakeNotes.filter { it.spendable } }.mapNotNull { n ->
        Vintages.parse(n.denom)?.takeIf { it.validator == stake }?.let { n.denom to ctx.monthOf(n.denom)!! }
    }.filter { ctx.live(it.second) }
    return held.maxByOrNull { Vintages.index(it.second) }?.first ?: ctx.currentDenom(stake)
}

/**
 * The credit denom [quoted] for [validator] when a credit may still land
 * there (the current month, or last month during the first hour of this
 * one: the chain's grace); null when it may not (the quote is stale).
 */
internal fun PrivacyWallet.creditDenom(validator: String, quoted: String, ctx: Vintages.Context?): String? {
    if (ctx == null) return quoted.takeIf { it == derthDenom(validator) }
    val m = ctx.monthOf(quoted) ?: return null
    return quoted.takeIf { ctx.credits(m) && it == ctx.denom(validator, m) }
}

/** The vintage a msg on [denom] names: its month (the base's for the unsuffixed form; v1.3.0 wallets always name it), 0 on a chain without vintages. */
internal fun PrivacyWallet.msgVintage(denom: String, ctx: Vintages.Context?): Int {
    if (ctx == null) {
        require(Vintages.parse(denom)?.month == 0) { "a vintaged stake denom on a chain without vintages" }
        return 0
    }
    return ctx.monthOf(denom) ?: throw IllegalArgumentException("$denom is not a stake denom")
}

/** Refuses a tx other than a withdrawal on a retired vintage's [denom], before anything is proven. */
internal fun PrivacyWallet.requireLive(denom: String, ctx: Vintages.Context?) {
    val m = ctx?.monthOf(denom) ?: return
    if (ctx.retired(m)) throw StakeRetired(Vintages.retiresAt(m))
    if (!ctx.live(m)) throw IllegalStateException("this stake's vintage ($m) has not begun")
}

/** Whether [n] is stake of a live vintage (true on a chain without vintages, or while the base vintage is unknown). */
internal fun PrivacyWallet.liveStake(n: OwnedStakeNote, ctx: Vintages.Context?): Boolean {
    val m = ctx?.monthOf(n.denom) ?: return Vintages.parse(n.denom) != null
    return ctx.live(m)
}

/**
 * Every check-in this wallet's stake takes now: each spendable note of a
 * live vintage before the current month, one tx each (nothing is checked
 * in by itself). A note whose whole amount is moved-in stake still in its
 * window has nothing to check in yet and is left out. Oldest first.
 */
internal fun PrivacyWallet.checkInsImpl(): List<CheckIn> {
    val ctx = vintageContext() ?: return emptyList()
    val notes = synchronized(this) { store.state.stakeNotes.filter { it.spendable } }.filter { n ->
        val m = ctx.monthOf(n.denom) ?: return@filter false
        ctx.live(m) && Vintages.index(m) < Vintages.index(ctx.current)
    }
    if (notes.isEmpty()) return emptyList()
    val d = debtView()
    return notes.mapNotNull { checkInOf(it, ctx, d) }.sortedWith(compareBy<CheckIn> { Vintages.index(it.fromVintage) }.thenBy { it.note.position })
}

internal fun PrivacyWallet.checkInOf(n: OwnedStakeNote, ctx: Vintages.Context, d: DebtView): CheckIn? {
    val m = ctx.monthOf(n.denom) ?: return null
    val amount = freeOf(n, d)
    if (amount <= 0) return null
    val l = n.label
    val kept = if (l != null && !d.clearable(l)) l else null
    val cut = if (l != null && d.clearable(l)) l.exposed - d.retained(l) else 0L
    return CheckIn(n, parseDerth(n.denom), m, amount, Vintages.retiresAt(m), kept?.exposed ?: 0L, kept?.let { movableAfter(it, d.windowSeconds) }, cut)
}

/**
 * Checks in [c] (ORCHARD_DESIGN 8.9): lane A spends the note in its
 * vintage (v_out = the amount; a kept label's exposure comes back as its
 * change, still labelled, else a zero note), the credit lane merges the
 * amount into our unlabelled note of the current vintage, or pads
 * (cr_v_in = amount, cr_move_time 0: unlabelled). Nothing moves in
 * x/staking and its value does not change. The Groundworks split rides
 * along: both outputs vote with it, so the vote goes on in the new
 * vintage. The amount, validator and vintage are public.
 */
internal fun PrivacyWallet.checkInImpl(c: CheckIn): TxResult {
    val gw = groundworksContext()
    val ctx = vintageContext() ?: throw IllegalStateException("this chain has no stake vintages yet")
    val note = synchronized(this) { store.state.stakeNotes.firstOrNull { it.position == c.note.position && it.spendable } }
        ?: throw IllegalStateException("this stake note is already spent or in a transaction")
    val from = ctx.monthOf(note.denom) ?: throw IllegalArgumentException("not a stake note")
    if (ctx.retired(from)) throw StakeRetired(Vintages.retiresAt(from))
    if (Vintages.index(from) >= Vintages.index(ctx.current)) throw IllegalStateException("this stake is already in this month's vintage")
    val d = debtView()
    val cur = checkInOf(note, ctx, d) ?: throw IllegalStateException(lockedText(listOf(note), d) ?: "nothing of this note can be checked in now")
    if (cur.amount != c.amount || cur.haircut > c.haircut) throw QuoteChanged("this stake changed since the sheet was shown; review it again")
    val validator = parseDerth(note.denom)
    val dst = ctx.currentDenom(validator)
    val vBooks = runCatching { vintageBooks(fresh = true) }.getOrNull()
    val bookScale = runCatching { reads.validators().of(validator).scale }.getOrNull()?.coerceAtLeast(1L) ?: 1L
    val fromScale = vBooks?.of(validator, from)?.scale?.coerceAtLeast(1L) ?: 1L
    val toScale = vBooks?.of(validator, ctx.current)?.scale?.coerceAtLeast(1L) ?: bookScale
    val ratio = if (toScale >= fromScale && toScale % fromScale == 0L) toScale / fromScale else 1L
    val creditAmt = Math.multiplyExact(cur.amount, ratio)
    val target = creditTarget(dst)
    val credit = StakePlan.credit(keys, dst, target, target?.let { store.stakeTree.path(it.position) }, creditAmt, 0)
    val stake = laneA(note.denom, listOf(note), 0, cur.amount, d, credit, gw)
    return run(Act(PrivateActivityKind.CHECK_IN, validator)) { fee ->
        Assembled(listOf(feeBundle(fee)), stake) { bs, sp, _ ->
            // The credit's month named: a proof built before a month ends is still taken in the next one's first hour.
            MsgCheckIn.newBuilder().setBundle(bs[0]).setValidator(validator).setFromVintage(from).setAmount(cur.amount).setStake(sp!!)
                .addAllGroundworksSplit(gw.split(stake)).setCreditVintage(ctx.current).build()
        }
    }
}

/**
 * Checks in everything [checkIns] lists, one tx per note in turn (the
 * wallet syncs between them, so each pays its fee from what the last one
 * left, and a credit merges into the note the last one made). On the
 * user's one confirmation; stops at the first that fails.
 */
internal fun PrivacyWallet.checkInAllImpl(): List<TxResult> {
    val out = ArrayList<TxResult>()
    for (c in checkIns()) {
        out.add(checkIn(c))
        syncThrough(out.last())
    }
    return out
}

/**
 * When the check-in reminder is due from: the retirement of the oldest
 * live vintage this wallet holds stake in, less
 * [Vintages.CHECK_IN_LEAD_SECONDS]; 0 when it holds none (or the vintages
 * are unknown). Local: the base vintage last read and the device's month.
 */
internal fun PrivacyWallet.checkInDueAtImpl(): Long = checkInRetiresAt()?.let { it - Vintages.CHECK_IN_LEAD_SECONDS } ?: 0L

/** The retirement of the oldest live vintage holding our stake (null: none, or unknown). */
internal fun PrivacyWallet.checkInRetiresAtImpl(): Long? {
    val ctx = localVintages() ?: return null
    return synchronized(this) { store.state.stakeNotes.filter { it.spendable } }
        .mapNotNull { ctx.monthOf(it.denom) }.filter { ctx.live(it) }
        .minByOrNull { Vintages.index(it) }?.let { Vintages.retiresAt(it) }
}

/**
 * What withdrawing our stake of retired [denom] pays. The retired
 * vintage's state is read from Query/VintageBooks, whole (nothing asked
 * names the validator).
 */
internal fun PrivacyWallet.quoteWithdrawImpl(denom: String): WithdrawQuote {
    val ctx = vintageContext() ?: throw IllegalStateException("this chain has no stake vintages yet")
    val m = ctx.monthOf(denom) ?: throw IllegalArgumentException("$denom is not a stake denom")
    if (!ctx.retired(m)) throw IllegalStateException("this stake still earns: check it in or unstake it")
    val validator = parseDerth(denom)
    val d = debtView()
    val plan = withdrawal(denom, d)
    val rv = retiredState(validator, m)
    if (rv.remainingSupply < java.math.BigInteger.valueOf(plan.vOut)) throw IllegalStateException("more derth than this vintage has left to withdraw")
    // Part by part, each against the vintage as the last leaves it.
    var left = plan.vOut
    var st = rv
    var parts = 0
    var w = java.math.BigInteger.ZERO
    while (left > 0 && parts < MAX_WITHDRAW_PARTS) {
        val part = st.partDerth(left)
        if (part <= 0) break
        w += st.payout(part)
        st = st.after(part)
        left -= part
        parts++
    }
    if (left > 0) throw IllegalStateException("this stake is worth more than $MAX_WITHDRAW_PARTS withdrawals carry; withdraw part of it")
    val at = when {
        rv.paysNow -> null
        rv.expectedCompletion > 0 -> Handles.satAdd(rv.expectedCompletion, PAYOUT_MARGIN_S)
        rv.recordStatus == 1 && rv.completionTime > 0 -> rv.completionTime
        else -> runCatching { reads.unbondDueBy(rv.epoch) }.getOrNull()
    }
    return WithdrawQuote(
        denom, validator, m, plan.vOut, w.min(java.math.BigInteger.valueOf(Long.MAX_VALUE)).toLong(), rv.paysNow, at, haircutOf(plan),
        Vintages.retiresAt(m), parts,
    )
}

/** Lane A of a withdrawal: up to two notes of [denom], [take] of their free value leaving (all of it when null), the rest back as one note (a zero note when nothing is left; a still-labelled exposure stays). */
internal fun PrivacyWallet.withdrawal(denom: String, d: DebtView, take: ((free: Long) -> Long)? = null): StakePlan {
    val ins = StakeSelection.merge(spendableStake(denom)) { freeOf(it, d) }
    val free = Amounts.exactSum(ins) { freeOf(it, d) }
    if (ins.isEmpty() || free <= 0) throw IllegalStateException(lockedText(spendableStake(denom), d) ?: "nothing of this stake can be withdrawn now")
    return laneA(denom, ins, 0, take?.invoke(free) ?: free, d)
}

/**
 * [validator]'s retired vintage [m], from Query/VintageBooks read whole:
 * refused with [WithdrawalNotOpen] while it is retiring (booked at the
 * next epoch end) or not listed retired.
 */
internal fun PrivacyWallet.retiredState(validator: String, m: Int): PrivacyChainReads.RetiredVintage {
    val e = vintageBooks()?.of(validator, m)
    return when (e?.state) {
        PrivacyChainReads.VintageBookEntry.RETIRED -> e.retired ?: throw WithdrawalNotOpen()
        PrivacyChainReads.VintageBookEntry.RETIRING -> throw WithdrawalNotOpen(runCatching { reads.epochEndsAt() }.getOrNull())
        else -> throw WithdrawalNotOpen()
    }
}

internal fun PrivacyWallet.vintageBooks(fresh: Boolean = true): PrivacyChainReads.VintageBooks? = synchronized(this) {
    books?.takeIf { !fresh && now() - it.first in 0 until BOOKS_TTL_S }?.let { return it.second }
    val b = reads.vintageBooks()
    books = now() to b
    b
}

/**
 * Withdraws [q] (a retired vintage's MsgUndelegate): the stake proof
 * spends the notes (a zero note back, unless a label still open keeps its
 * exposure), no Groundworks split and no vote (the chain refuses either),
 * and the chain pays our share of the vintage's held value to a fresh
 * note of ours: in the next block once the held payout has matured,
 * else at its maturity. Remembered as any undelegation until it arrives.
 * A share past one note's most leaves in parts, a tx each (synced
 * between, each re-quoted against the vintage as the last left it), on
 * the one confirmation; it stops at the first that fails. Returns the
 * last.
 */
internal fun PrivacyWallet.withdrawImpl(q: WithdrawQuote): TxResult {
    val ctx = vintageContext() ?: throw IllegalStateException("this chain has no stake vintages yet")
    if (!ctx.retired(q.vintage)) throw IllegalStateException("this stake still earns: check it in or unstake it")
    var last: TxResult? = null
    repeat(MAX_WITHDRAW_PARTS) {
        val d = debtView()
        val free = Amounts.exactSum(StakeSelection.merge(spendableStake(q.denom)) { freeOf(it, d) }) { freeOf(it, d) }
        if (last == null && free != q.amount) throw QuoteChanged("this stake changed since the sheet was shown; review it again")
        if (free <= 0) return last ?: throw IllegalStateException("nothing of this stake can be withdrawn now")
        val rv = retiredState(q.validator, q.vintage)
        val part = rv.partDerth(free)
        val plan = withdrawal(q.denom, d) { part }
        if (last == null && haircutOf(plan) > q.haircut) throw QuoteChanged("this stake changed since the sheet was shown; review it again")
        val r = sendUndelegate(q.validator, part, plan, q.vintage, emptyList(), rv.payout(part).min(java.math.BigInteger.valueOf(Long.MAX_VALUE)).toLong(), q.paysAt)
        last = r
        if (r.code != 0 || part >= free) return r
        syncThrough(r)
    }
    return last!!
}
