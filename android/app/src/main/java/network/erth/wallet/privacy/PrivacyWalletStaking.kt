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
import network.erth.wallet.privacy.PrivacyWallet.Companion.CREDIT_HORIZON_SECONDS
import network.erth.wallet.privacy.PrivacyWallet.Companion.CREDIT_MARGIN_PPM
import network.erth.wallet.privacy.PrivacyWallet.Companion.DEBT_PAGE
import network.erth.wallet.privacy.PrivacyWallet.Companion.FEE
import network.erth.wallet.privacy.PrivacyWallet.Companion.LCD_DEBT_PAGE
import network.erth.wallet.privacy.PrivacyWallet.Companion.UNDELEGATE_EVENT
import network.erth.wallet.privacy.PrivacyWallet.Companion.WITHDRAWAL_EVENT
import network.erth.wallet.privacy.PrivacyWallet.Companion.arrives
import network.erth.wallet.privacy.PrivacyWallet.Companion.dateText
import network.erth.wallet.privacy.PrivacyWallet.Companion.derthDenom
import network.erth.wallet.privacy.PrivacyWallet.Companion.parseDerth
import network.erth.wallet.privacy.PrivacyWallet.Companion.redelegateHeadroom
import network.erth.wallet.privacy.PrivacyWallet.Companion.unbondDueBy
import network.erth.wallet.privacy.PrivacyWallet.Companion.votes

/**
 * The stake tree's latest root: every stake proof's anchor, the empty
 * tree's root before the first note (the chain records it at its first
 * block, and a first delegation pads its input against it).
 */
internal fun PrivacyWallet.stakeAnchor(): Fr = synchronized(this) { store.stakeTree.root() }

/** Stake notes of [denom] this wallet can spend now. */
internal fun PrivacyWallet.spendableStakeImpl(denom: String): List<OwnedStakeNote> = store.state.stakeNotes.filter { it.spendable && it.denom == denom }

/** Reads the chain's debt view (one page of Query/DebtTree: its root, window and clear_before). */
internal fun PrivacyWallet.debtViewImpl(): DebtView {
    val p = reads.debtTree(0, 1)
    require(p.size in 0 until Merkle.CAPACITY) { "debt tree size ${p.size}" }
    require(p.windowSeconds in 0..PrivacyQueries.MAX_DURATION_S) { "label window ${p.windowSeconds}" }
    if (p.windowSeconds > 0 && store.state.labelWindowSeconds != p.windowSeconds) synchronized(store) {
        store.state.labelWindowSeconds = p.windowSeconds
        store.save()
    }
    return DebtView(p.root, p.size, p.windowSeconds, p.clearBefore)
}

/**
 * The debt tree whose root is [root] ([size] leaves, sentinel included):
 * the indexer's whole stream first, the chain's own pages when it does
 * not rebuild [root] (an indexer behind, or lying).
 */
internal fun PrivacyWallet.debtTreeAt(root: Fr, size: Long): DebtTree {
    checkCaches()
    return synchronized(debtTrees) { debtTreeLocked(root, size) }
}

internal fun PrivacyWallet.debtTreeLocked(root: Fr, size: Long): DebtTree {
    debtTrees[root]?.let { return it }
    val n = maxOf(0L, size - 1)
    require(n < Int.MAX_VALUE) { "debt tree size $size" }
    val sources = listOf<() -> List<Pair<Fr, Long>>>(
        { indexerDebtRows(n.toInt()) },
        { lcdDebtRows(n.toInt()) },
    )
    for (read in sources) {
        val rows = runCatching(read).getOrNull() ?: continue
        val t = runCatching { DebtTree.build(rows) }.getOrNull() ?: continue
        if (t.root() == root) {
            debtTrees[root] = t
            while (debtTrees.size > 2) debtTrees.remove(debtTrees.keys.first())
            return t
        }
    }
    throw IllegalStateException("the slash debt rows served do not rebuild the chain's debt root; sync and try again")
}

/** The first [n] debt rows from the indexer's stream (aligned pages from leaf 0; the sentinel is never a row). */
internal fun PrivacyWallet.indexerDebtRows(n: Int): List<Pair<Fr, Long>> {
    val out = ArrayList<Pair<Fr, Long>>(n)
    var from = 0L
    while (out.size < n) {
        val page = indexer.debtRows(from, DEBT_PAGE)
        if (page.rows.size > DEBT_PAGE) throw WalletSync.Inconsistent("the indexer sent ${page.rows.size} debt rows in a page of $DEBT_PAGE")
        for ((index, key, retained) in page.rows) {
            if (index != out.size + 1L) throw WalletSync.Inconsistent("debt row $index out of order")
            if (out.size >= n) break
            out.add(key to retained)
        }
        if (page.rows.isEmpty()) break
        from += DEBT_PAGE
    }
    check(out.size == n) { "only ${out.size} of the chain's $n debt rows were served" }
    return out
}

/** The first [n] debt rows from the chain's Query/DebtTree pages. */
internal fun PrivacyWallet.lcdDebtRows(n: Int): List<Pair<Fr, Long>> {
    val out = ArrayList<Pair<Fr, Long>>(n)
    while (out.size < n) {
        val page = reads.debtTree(out.size.toLong(), minOf(n - out.size, LCD_DEBT_PAGE))
        if (page.rows.isEmpty()) break
        out.addAll(page.rows.take(minOf(LCD_DEBT_PAGE, n - out.size)))
    }
    check(out.size == n) { "only ${out.size} of the chain's $n debt rows were served" }
    return out
}

/** When [l]'s exposure may leave its note (unix seconds): after move_time + the label window. */
internal fun PrivacyWallet.movableAfterImpl(l: StakeLabel, windowSeconds: Long = labelWindowSeconds): Long = Handles.satAdd(l.moveTime, windowSeconds)

/**
 * What [n] may give up now (ORCHARD_DESIGN 8.7): its amount; for a
 * labelled note with its window open, the amount less the exposure (the
 * exposure stays in place); with the window closed, less the exposure
 * plus what it retains (the proof clears it).
 */
internal fun PrivacyWallet.freeOf(n: OwnedStakeNote, d: DebtView): Long {
    val l = n.label ?: return n.amount
    return if (d.clearable(l)) n.amount - l.exposed + d.retained(l) else n.amount - l.exposed
}

/** Why a move of exposed stake waits: the earliest date one of [notes]' open labels frees its exposure. */
internal fun PrivacyWallet.lockedText(notes: List<OwnedStakeNote>, d: DebtView): String? {
    val until = notes.mapNotNull { it.label }.filter { !d.clearable(it) }.minOfOrNull { movableAfter(it, d.windowSeconds) } ?: return null
    return "moved stake can move again after ${dateText(until)}: until then a slash of the validator it left can still reach it, so it stays where it is (the rest of this stake moves freely)"
}

/**
 * This wallet's stake per validator and vintage. [d] (null) reads the
 * chain's debt view only when a label is held; without it a closed window
 * counts as still open (nothing is shown as movable that is not). The
 * vintages are the device's ([localVintages]: the base vintage last read,
 * read here once when unknown).
 */
internal fun PrivacyWallet.stakeHoldingsImpl(d: DebtView? = null): List<StakeHolding> {
    val notes = synchronized(this) { store.state.stakeNotes.filter { it.spendable && Vintages.parse(it.denom) != null } }
    val view = d ?: if (notes.any { it.label != null }) runCatching { debtView() }.getOrNull() else null
    val ctx = localVintages() ?: if (notes.isNotEmpty()) runCatching { vintageContext() }.getOrNull()?.let { localVintages() } else null
    // Past its retirement, a vintage is retiring until the epoch end books it: the books (read whole) say which.
    val pastDue = notes.mapNotNull { n -> ctx?.monthOf(n.denom)?.takeIf { ctx.retired(it) }?.let { parseDerth(n.denom) to it } }.toSet()
    val books = if (pastDue.isEmpty()) null else runCatching { vintageBooks(fresh = false) }.getOrNull()
    val retiring = pastDue.filter { (v, m) -> books?.of(v, m)?.state == PrivacyChainReads.VintageBookEntry.RETIRING }.toSet()
    val withdrawFrom = if (retiring.isEmpty()) 0L else runCatching { reads.epochEndsAt() }.getOrNull() ?: 0L
    return notes.groupBy { it.denom }.toSortedMap().map { (denom, ns) ->
        val open = ns.mapNotNull { it.label }.filter { view == null || !view.clearable(it) }
        val m = ctx?.monthOf(denom) ?: 0
        val v = parseDerth(denom)
        val totalDerth = Amounts.satSum(ns) { it.amount }
        val isRetiring = m > 0 && (v to m) in retiring
        val retiredVal = if (m > 0 && ctx!!.retired(m) && !isRetiring) {
            books?.of(v, m)?.retired?.payout(totalDerth)?.min(java.math.BigInteger.valueOf(Long.MAX_VALUE))?.toLong()
        } else null
        StakeHolding(
            validator = v,
            derth = totalDerth,
            free = Amounts.satSum(ns) { n -> view?.let { freeOf(n, it) } ?: (n.amount - (n.label?.exposed ?: 0L)) },
            locked = Amounts.satSum(open) { it.exposed },
            lockedUntil = open.minOfOrNull { movableAfter(it, view?.windowSeconds ?: labelWindowSeconds) },
            notes = ns.size,
            mergeable = ns.size >= 2 && ns.count { it.label == null } >= 1,
            denom = denom,
            vintage = m,
            retiresAt = if (m > 0) Vintages.retiresAt(m) else 0,
            retired = m > 0 && ctx!!.retired(m),
            retiring = isRetiring,
            withdrawFrom = if (isRetiring) withdrawFrom else 0L,
            retiredValue = retiredVal,
        )
    }
}

/**
 * The clear_before and debt root every stake proof names (also when it
 * clears nothing, so a clearing proof looks like any other), and the
 * clear of [l] when its window has closed.
 */
internal fun PrivacyWallet.clearOf(l: StakeLabel?, d: DebtView): StakePlan.Clear {
    if (d.clearBefore == 0L) return StakePlan.Clear.NONE
    if (l == null || !d.clearable(l)) return StakePlan.Clear(d.clearBefore, d.root)
    val w = d.tree.witness(l.moveKey) ?: throw IllegalStateException("no debt witness for a move key")
    val r = w.retained(l.moveKey, l.exposed, d.root) ?: throw IllegalStateException("the debt tree does not read this stake's move")
    return StakePlan.Clear(d.clearBefore, d.root, w, r)
}

/**
 * Lane A of [denom]: [spends] (at most one labelled) merged with [vIn]
 * less [vOut] into one note back to us (the change, or a zero note), the
 * label kept or cleared ([clearOf]).
 */
internal fun PrivacyWallet.laneA(
        denom: String,
        spends: List<OwnedStakeNote>,
        vIn: Long,
        vOut: Long,
        d: DebtView,
        credit: StakePlan.Credit? = null,
        gw: GroundworksContext = GroundworksContext.NONE,
    ): StakePlan = synchronized(this) {
    val l = spends.firstNotNullOfOrNull { it.label }
    val clear = clearOf(l, d)
    var amount = Amounts.exactSum(spends) { it.amount }
    if (clear.clears) amount = amount - l!!.exposed + clear.retained
    amount = Math.subtractExact(Math.addExact(amount, vIn), vOut)
    require(amount >= 0) { "insufficient stake" }
    val out = StakePlan.out(keys, denom, amount, if (clear.clears) null else l)
    // A split chosen: each output votes with it, when it weighs enough
    // (its exposure included: it votes pending and counts once its move's
    // window closes, the chain needing nothing more from us).
    val vote = votes(gw, denom, out.amount)
    val creditVote = credit?.let { votes(gw, it.denom, it.out.amount) } ?: false
    return StakePlan(
        keys.nk, denom, spends, spends.map { store.stakeTree.path(it.position) }, out, vIn, vOut, clear, credit,
        vote = vote, creditVote = creditVote, anchor = stakeAnchor(),
    )
}

/** What a lane A clear gives up: the slash's cut of the cleared exposure (0 when nothing is cleared, or nothing was cut). */
internal fun PrivacyWallet.haircutOf(p: StakePlan): Long {
    if (!p.clear.clears) return 0
    val l = p.spends.firstNotNullOf { it.label }
    return l.exposed - p.clear.retained
}

/**
 * derth bought for [value] uerth at the rate [book] will have after
 * [CREDIT_HORIZON_SECONDS] of rewards, less a margin (ORCHARD_DESIGN
 * 12.2): the chain refuses a credit the value does not buy, in its ante,
 * at no cost. The rewards are the module's part of the validator's
 * pro-rata share of the emission over [bonded] (x/staking's bonded
 * tokens), before commission: at most what accrues.
 */
internal fun PrivacyWallet.creditForImpl(value: java.math.BigInteger, book: PrivacyChainReads.ValidatorQuote, bonded: java.math.BigInteger): Long {
    if (book.supply.signum() == 0) {
        check(book.backing.signum() == 0) { "this validator's book is settling (no derth, some backing); try again after the epoch ends" }
        return value.min(java.math.BigInteger.valueOf(Long.MAX_VALUE)).toLong()
    }
    check(book.backing.signum() > 0) { "this validator's stake is backed by nothing (slashed to zero)" }
    val accrues = if (bonded.signum() > 0) {
        java.math.BigInteger.valueOf(StakingApr.EMISSION_UERTH_PER_SEC * CREDIT_HORIZON_SECONDS).multiply(book.delegation).divide(bonded)
    } else java.math.BigInteger.ZERO
    val buys = value.multiply(book.supply).divide(book.backing + accrues)
    val margin = buys.multiply(java.math.BigInteger.valueOf(CREDIT_MARGIN_PPM)).add(java.math.BigInteger.valueOf(999_999)).divide(java.math.BigInteger.valueOf(1_000_000))
    val q = buys.subtract(margin)
    return if (q.signum() <= 0) 0L else q.min(java.math.BigInteger.valueOf(Long.MAX_VALUE)).toLong()
}

internal fun PrivacyWallet.quoteDelegateImpl(validator: String, amount: Long): DelegateQuote {
    require(amount > 0)
    val min = reads.minDelegation()
    if (min > 0 && amount < min) throw IllegalArgumentException("a private delegation is at least ${min}uerth")
    val list = reads.validators()
    val book = takesStake(list.of(validator))
    val derth = creditFor(java.math.BigInteger.valueOf(amount), book, list.bondedTokens)
    if (derth <= 0) throw IllegalArgumentException("${amount}uerth buys 0 derth at the live rate; stake more")
    val ctx = vintageContext()
    val denom = ctx?.currentDenom(validator) ?: derthDenom(validator)
    val d = debtView()
    val plan = laneA(denom, StakeSelection.merge(spendableStake(denom)) { freeOf(it, d) }, derth, 0, d)
    return DelegateQuote(validator, amount, derth, haircutOf(plan), denom, msgVintage(denom, ctx))
}

/**
 * Stakes [q].amount uerth with its validator (ORCHARD_DESIGN 8.1): the
 * bundle releases it (and the fee) into the module; the stake proof
 * merges the quoted derth into our note of the current vintage there (up
 * to two of them, a labelled one cleared once its window closed), or pads
 * its input when we hold none, so a first delegation looks like a top-up.
 * A rate that outran the quote is refused in the ante: nothing spent,
 * nothing paid. A quote from last month still sends during the first
 * hour of the new one (the chain's grace: the credit lands in last
 * month's vintage, named); later it is shown again.
 */
internal fun PrivacyWallet.delegateImpl(q: DelegateQuote): TxResult {
    val gw = groundworksContext()
    val ctx = vintageContext()
    val denom = creditDenom(q.validator, q.denom, ctx)
        ?: throw QuoteChanged("a new month began since the quote: stake now lands in this month's vintage; review it again")
    val d = debtView()
    val stake = laneA(denom, StakeSelection.merge(spendableStake(denom)) { freeOf(it, d) }, q.derth, 0, d, gw = gw)
    if (haircutOf(stake) > q.haircut) throw QuoteChanged("a slash reached stake you moved to this validator since the quote; review it again")
    return run(Act(PrivateActivityKind.STAKE, q.validator)) { fee ->
        // The fee is the bundle's uerth balance less amount.
        val b = bundle(release = mapOf(FEE to Math.addExact(q.amount, fee)))
        Assembled(listOf(b), stake) { bs, sp, _ ->
            MsgDelegate.newBuilder().setBundle(bs[0]).setValidator(q.validator).setAmount(q.amount).setDerth(q.derth).setStake(sp!!)
                .addAllGroundworksSplit(gw.split(stake)).setVintage(q.vintage).build()
        }
    }
}

/** Stakes [amount] uerth with [validator] at a quote taken now. */
internal fun PrivacyWallet.delegateImpl(validator: String, amount: Long): TxResult = delegate(quoteDelegate(validator, amount))

/**
 * Merges two of our notes of one vintage (MsgRestake, ORCHARD_DESIGN
 * 20.3): needed only for a note made beside a labelled one (a move into a
 * validator where ours was labelled) or by another device. At most one
 * labelled; a closed window clears. One user tap; nothing merges by
 * itself. [stake]: a derth denom, or a validator (its newest live
 * vintage). A retired vintage merges nothing (it is only withdrawn).
 */
internal fun PrivacyWallet.restakeImpl(stake: String): TxResult {
    val gw = groundworksContext()
    val ctx = vintageContext()
    val denom = stakeDenomOf(stake, ctx)
    requireLive(denom, ctx)
    val d = debtView()
    val two = StakeSelection.merge(spendableStake(denom)) { freeOf(it, d) }
    require(two.size == 2) {
        if (spendableStake(denom).size >= 2) "these notes each hold stake moved here recently; they merge once one of their windows closes"
        else "nothing to merge"
    }
    val validator = parseDerth(denom)
    val stakePlan = laneA(denom, two, 0, 0, d, gw = gw)
    return run(Act(PrivateActivityKind.RESTAKE, validator)) { fee ->
        Assembled(listOf(feeBundle(fee)), stakePlan) { bs, sp, _ ->
            MsgRestake.newBuilder().setBundle(bs[0]).setValidator(validator).setStake(sp!!).addAllGroundworksSplit(gw.split(stakePlan))
                .setVintage(msgVintage(denom, ctx)).build()
        }
    }
}

/** derth denoms (one validator's one vintage, live as this device knows it) held in more than one stake note that can merge now. */
internal fun PrivacyWallet.stakeMergeableImpl(): Map<String, Int> {
    val ctx = localVintages()
    return store.state.stakeNotes.filter { it.spendable && liveStake(it, ctx) }
        .groupBy { it.denom }.filter { (_, ns) -> ns.size >= 2 && ns.any { it.label == null } }.mapValues { it.value.size }
}

/** Merges two stake notes of [denom] (derth/<valoper>[/<YYYYMM>]) into one. */
internal fun PrivacyWallet.mergeStakeImpl(denom: String): TxResult = restake(denom)

/**
 * What leaving [amount] of [denom] (an undelegation or a move) spends:
 * the notes whose free value covers it, refused up front when the
 * exposure a window keeps in place is what it would take.
 */
internal fun PrivacyWallet.leave(
        denom: String,
        amount: Long,
        d: DebtView,
        credit: StakePlan.Credit? = null,
        gw: GroundworksContext = GroundworksContext.NONE,
    ): StakePlan {
    val notes = spendableStake(denom)
    val ins = StakeSelection.cover(notes, amount, { freeOf(it, d) }) { lockedText(notes, d) }
    return laneA(denom, ins, 0, amount, d, credit, gw)
}

/** What leaving [amount] of [stake] (a derth denom, or a validator's newest live vintage) costs beyond its fee: a cleared label's slash cut (0: none). Refuses as the tx would. */
internal fun PrivacyWallet.leaveHaircutImpl(stake: String, amount: Long): Long {
    val ctx = vintageContext()
    val denom = stakeDenomOf(stake, ctx)
    requireLive(denom, ctx)
    return haircutOf(leave(denom, amount, debtView()))
}

internal fun PrivacyWallet.quoteUndelegateImpl(stake: String, amount: Long): UndelegateQuote {
    require(amount > 0)
    val ctx = vintageContext()
    val denom = stakeDenomOf(stake, ctx)
    val validator = parseDerth(denom)
    val haircut = leaveHaircut(denom, amount)
    val book = reads.validators().of(validator)
    val m = ctx?.monthOf(denom) ?: 0
    val vScale = (if (m > 0) runCatching { vintageBooks(fresh = false)?.of(validator, m)?.scale }.getOrNull() else null)?.coerceAtLeast(1L) ?: 1L
    val factor = if (book.scale >= vScale && book.scale % vScale == 0L) book.scale / vScale else 1L
    val canon = java.math.BigInteger.valueOf(amount).multiply(java.math.BigInteger.valueOf(factor))
    check(book.supply.signum() > 0 && canon <= book.supply) { "more derth than this validator has" }
    val value = canon.multiply(book.backing).divide(book.supply)
    return UndelegateQuote(validator, amount, value.min(java.math.BigInteger.valueOf(Long.MAX_VALUE)).toLong(), haircut, denom)
}

/** [book], refused with the chain's own reason when it takes no delegation or redelegation now (1102). */
internal fun PrivacyWallet.takesStake(book: PrivacyChainReads.ValidatorQuote): PrivacyChainReads.ValidatorQuote {
    if (!book.delegatable) {
        throw IllegalStateException("this validator is not taking stake now" + if (book.refusal.isNotEmpty()) ": ${book.refusal}" else "")
    }
    return book
}

/**
 * Undelegates [amount] derth of [stake] (a derth denom, or a validator's
 * newest live vintage; ORCHARD_DESIGN 8.4): the stake proof spends it
 * (the change, or a zero note when nothing is left, back to us) and the
 * msg names where the chain pays it out, a fresh pool note opening of our
 * own (pc and its v2 amount-blind ciphertext). At maturity the chain
 * mints the ERTH there by itself, as one note or, past 2^63-1, several
 * sharing that ciphertext; sync finds them by trial decryption like any
 * minted note. Nothing to claim, nothing sent later. Moved-in derth whose
 * window is open cannot leave: refused up front. A retired vintage is
 * refused too: it leaves by [withdraw].
 *
 * The undelegation is remembered locally ([PendingUnbond]) from the
 * moment the node takes the tx, with its epoch, value and payout id from
 * the committed event, until a note to its pc arrives: what the wallet
 * shows while it waits. The chain's per-id payout query is never asked
 * (it would tie this wallet's IP to the undelegation).
 */
internal fun PrivacyWallet.undelegateImpl(stake: String, amount: Long, maxHaircut: Long = Long.MAX_VALUE): TxResult {
    val gw = groundworksContext()
    val ctx = vintageContext()
    val denom = stakeDenomOf(stake, ctx)
    requireLive(denom, ctx)
    val validator = parseDerth(denom)
    val stakePlan = leave(denom, amount, debtView(), gw = gw)
    if (haircutOf(stakePlan) > maxHaircut) throw QuoteChanged("a slash reached stake you moved to this validator since the sheet was shown; review it again")
    return sendUndelegate(validator, amount, stakePlan, msgVintage(denom, ctx), gw.split(stakePlan), null)
}

/** MsgUndelegate of [stake] ([amount] derth leaving lane A), its payout opening made and expected, the undelegation remembered. */
internal fun PrivacyWallet.sendUndelegate(validator: String, amount: Long, stake: StakePlan, vintage: Int, split: List<AllocationWeight>, value: Long?, dueBy: Long? = null): TxResult {
    val payout = mint(FEE)
    val pc = payout.pc
    expect(PrivateActivityKind.UNBONDING_PAYOUT, payout)
    val r = run(
        Act(PrivateActivityKind.UNSTAKE, validator),
        accepted = { hash, timeout -> recordUnbond(PendingUnbond(hash, validator, amount, pc, now(), timeout, value = value, dueBy = dueBy)) },
        rejected = { hash -> dropUnbond(hash) },
    ) { fee ->
        Assembled(listOf(feeBundle(fee)), stake) { bs, sp, _ ->
            MsgUndelegate.newBuilder().setBundle(bs[0]).setValidator(validator).setAmount(amount).setStake(sp!!)
                .setPc(ByteString.copyFrom(pc.toBytes())).setCiphertext(ByteString.copyFrom(payout.ciphertext))
                .addAllGroundworksSplit(split).setVintage(vintage).build()
        }
    }
    confirmUnbond(r)
    return r
}

/** The note of [denom] a credit merges into: our largest unlabelled one (none: the lane pads, making a second note beside a labelled one). */
internal fun PrivacyWallet.creditTarget(denom: String): OwnedStakeNote? =
    spendableStake(denom).filter { it.label == null }.maxWithOrNull(compareBy<OwnedStakeNote> { it.amount }.thenBy { -it.position })

/** [src]: a derth denom, or a validator's newest live vintage there. */
internal fun PrivacyWallet.quoteMoveImpl(src: String, dst: String, amount: Long): MoveQuote {
    require(amount > 0)
    val ctx = vintageContext()
    val srcDenom = stakeDenomOf(src, ctx)
    requireLive(srcDenom, ctx)
    val srcValidator = parseDerth(srcDenom)
    require(srcValidator != dst) { "move stake to another validator" }
    val dstDenom = ctx?.currentDenom(dst) ?: derthDenom(dst)
    val d = debtView()
    val plan = leave(srcDenom, amount, d)
    val min = reads.minDelegation()
    val list = reads.validators()
    val a = list.of(srcValidator)
    val b = takesStake(list.of(dst))
    val srcMonth = ctx?.monthOf(srcDenom) ?: 0
    val srcVScale = (if (srcMonth > 0) runCatching { vintageBooks(fresh = false)?.of(srcValidator, srcMonth)?.scale }.getOrNull() else null)?.coerceAtLeast(1L) ?: 1L
    val srcFactor = if (a.scale >= srcVScale && a.scale % srcVScale == 0L) a.scale / srcVScale else 1L
    val canonSrc = java.math.BigInteger.valueOf(amount).multiply(java.math.BigInteger.valueOf(srcFactor))
    check(a.supply.signum() > 0 && canonSrc <= a.supply) { "more derth than this validator has" }
    val u = canonSrc.multiply(a.backing).divide(a.supply)
    if (u.signum() <= 0) throw IllegalArgumentException("this stake is worth 0 uerth")
    if (min > 0 && u < java.math.BigInteger.valueOf(min)) throw IllegalArgumentException("this stake is worth ${u}uerth, less than the ${min}uerth a move must carry")
    val credit = creditFor(arrives(a, u), b, list.bondedTokens)
    if (credit <= 0) throw IllegalArgumentException("this move would credit 0 derth; move more")
    val load = a.redelegations[dst]
    return MoveQuote(
        srcValidator, dst, amount, u.min(java.math.BigInteger.valueOf(Long.MAX_VALUE)).toLong(), credit, haircutOf(plan), creditTarget(dstDenom) != null,
        d.windowSeconds, load?.entries ?: 0, load?.countedEntries ?: 0, srcDenom, dstDenom,
    )
}

/**
 * Moves [q].amount derth of [q].srcDenom to [q].dst with no unbonding gap
 * (MsgRedelegate). Lane A
 * spends our src notes of that vintage (free value only: moved-in stake
 * whose window is open stays put, refused up front) with the change back;
 * the credit lane merges the quoted derth into our unlabelled note of
 * dst's current vintage (or pads), labelled with this move: move key =
 * the lane's nullifier, move_time = the chain's latest block time (the
 * chain takes it within 600 s before its block), exposed = the credit. A
 * refusal (the rates outran the quote, move_time too old) costs nothing:
 * the ante runs before any spend.
 */
internal fun PrivacyWallet.redelegateImpl(q: MoveQuote): TxResult {
    val gw = groundworksContext()
    val ctx = vintageContext()
    requireLive(q.srcDenom, ctx)
    val dstDenom = creditDenom(q.dst, q.dstDenom, ctx)
        ?: throw QuoteChanged("a new month began since the quote: the move now lands in this month's vintage; review it again")
    // The credit lane's month, named (0 on a chain without vintages): a proof built for it is taken into the next month's first hour.
    val creditVintage = ctx?.monthOf(dstDenom) ?: 0
    val d = debtView()
    val moveTime = roots.latestBlock()?.time?.takeIf { it > 0 } ?: throw IllegalStateException("the node did not say its latest block time; try again")
    val target = creditTarget(dstDenom)
    val credit = StakePlan.credit(keys, dstDenom, target, target?.let { store.stakeTree.path(it.position) }, q.dstDerth, moveTime)
    val stake = leave(q.srcDenom, q.amount, d, credit = credit, gw = gw)
    if (haircutOf(stake) > q.haircut) throw QuoteChanged("a slash reached stake you moved to this validator since the quote; review it again")
    val vintage = msgVintage(q.srcDenom, ctx)
    return run(Act(PrivateActivityKind.REDELEGATE, "${q.src} → ${q.dst}")) { fee ->
        Assembled(listOf(feeBundle(fee)), stake, extraGas = redelegateHeadroom(q.pairEntries, q.pairCounted)) { bs, sp, _ ->
            MsgRedelegate.newBuilder().setBundle(bs[0]).setSrcValidator(q.src).setDstValidator(q.dst).setAmount(q.amount)
                .setStake(sp!!).setDstDerth(q.dstDerth).setMoveTime(moveTime).addAllGroundworksSplit(gw.split(stake)).setVintage(vintage)
                .setCreditVintage(creditVintage).build()
        }
    }
}

internal fun PrivacyWallet.recordUnbond(u: PendingUnbond) = synchronized(store) {
    store.state.pendingUnbonds.removeAll { it.txHash == u.txHash }
    store.state.pendingUnbonds.add(u)
    store.save()
}

internal fun PrivacyWallet.dropUnbond(hash: String) = synchronized(store) {
    if (store.state.pendingUnbonds.removeAll { it.txHash == hash }) store.save()
}

/** The committed undelegation's epoch, value and payout id, from its event. */
internal fun PrivacyWallet.confirmUnbond(r: TxResult) = synchronized(store) {
    val s = store.state
    val i = s.pendingUnbonds.indexOfFirst { it.txHash.equals(r.hash, ignoreCase = true) }
    if (i < 0) return@synchronized
    if (r.code != 0) { s.pendingUnbonds.removeAt(i); store.save(); return@synchronized }
    // A retired vintage's withdrawal books under its own event, with the same attributes.
    val event = if (r.attr(UNDELEGATE_EVENT, "epoch") == null && r.attr(WITHDRAWAL_EVENT, "epoch") != null) WITHDRAWAL_EVENT else UNDELEGATE_EVENT
    fun attr(k: String) = r.attr(event, k)?.let { Amounts.parseU64(it) }?.takeIf { it >= 0 }
    val epoch = attr("epoch")
    s.pendingUnbonds[i] = s.pendingUnbonds[i].copy(
        confirmed = true, epoch = epoch, value = attr("value") ?: s.pendingUnbonds[i].value, payoutId = attr("payout_id"),
        // A withdrawal keeps the chain's expected completion it was quoted with.
        dueBy = s.pendingUnbonds[i].dueBy ?: epoch?.let { e -> runCatching { reads.unbondDueBy(e) }.getOrNull() },
    )
    store.save()
}

/**
 * Settles the undelegations remembered locally (after a sync): one whose
 * pc a note of ours now carries has been paid; one still unconfirmed is
 * looked up by its own hash, dropped when it failed in its block or is
 * missing past its timeout_height, confirmed when committed.
 */
internal fun PrivacyWallet.resolveUnbonds() {
    val list = synchronized(store) { store.state.pendingUnbonds.toList() }
    if (list.isEmpty()) return
    val paid = synchronized(store) { store.state.notes.mapTo(HashSet()) { it.note.pc(keys.ownerPk) } }
    val tip by lazy { runCatching { chain.tipHeight() }.getOrNull() }
    for (u in list) {
        if (u.pc in paid) { dropUnbond(u.txHash); continue }
        if (u.confirmed) continue
        val r = runCatching { chain.tx(u.txHash) }.getOrNull()
        r?.let { outcome(it) }
        when {
            r != null -> confirmUnbond(r)
            u.until != null && tip != null && tip!! > u.until -> dropUnbond(u.txHash)
        }
    }
}
