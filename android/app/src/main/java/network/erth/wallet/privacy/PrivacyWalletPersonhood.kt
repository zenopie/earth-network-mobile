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
import network.erth.wallet.privacy.PrivacyWallet.Companion.CLAIM_WINDOW_DAYS
import network.erth.wallet.privacy.PrivacyWallet.Companion.CLOCK_MARGIN
import network.erth.wallet.privacy.PrivacyWallet.Companion.FEE
import network.erth.wallet.privacy.PrivacyWallet.Companion.IDC_SIGNAL
import network.erth.wallet.privacy.PrivacyWallet.Companion.IDENTITY_SKIPS_EXHAUSTED
import network.erth.wallet.privacy.PrivacyWallet.Companion.MOVE_DEADLINE_MARGIN_SECONDS
import network.erth.wallet.privacy.PrivacyWallet.Companion.MOVE_DELAY_MAX_SECONDS
import network.erth.wallet.privacy.PrivacyWallet.Companion.MOVE_DELAY_MIN_SECONDS
import network.erth.wallet.privacy.PrivacyWallet.Companion.REGISTER_SIGNALS
import network.erth.wallet.privacy.PrivacyWallet.Companion.SECONDS_PER_DAY
import network.erth.wallet.privacy.PrivacyWallet.Companion.WITHIN_TARGET
import network.erth.wallet.privacy.PrivacyWallet.Companion.cappedMoveAt
import network.erth.wallet.privacy.PrivacyWallet.Companion.claimEligibleDay
import network.erth.wallet.privacy.PrivacyWallet.Companion.claimedDayIn
import network.erth.wallet.privacy.PrivacyWallet.Companion.dscCountry
import network.erth.wallet.privacy.PrivacyWallet.Companion.identityRefusalText
import network.erth.wallet.privacy.PrivacyWallet.Companion.identityRejection
import network.erth.wallet.privacy.PrivacyWallet.Companion.keepSkew
import network.erth.wallet.privacy.PrivacyWallet.Companion.recordIncoming
import network.erth.wallet.privacy.PrivacyWallet.Companion.rollbackIncoming
import network.erth.wallet.privacy.PrivacyWallet.Companion.targetRefusal
import network.erth.wallet.privacy.PrivacyWallet.Companion.undoIncoming
import network.erth.wallet.privacy.PrivacyWallet.Companion.weights

/**
 * Whether an identity of this wallet has been registered before (a
 * registration landed: its leaf, live or zeroed since, or a record a
 * restore found). The chain refuses an idc again (1130), so the next
 * registration uses the next generation ([nextGeneration]): a re-entry
 * needs no new recovery phrase.
 */
internal fun PrivacyWallet.registeredBeforeImpl(): Boolean = store.state.usedThrough() >= 0

/** The identity generation the next registration (a first one, a re-entry, a fresh identity) proves with. */
internal fun PrivacyWallet.nextGenerationImpl(): Int = synchronized(this) { store.state.nextGeneration() }

/**
 * The chain refused [prep]'s identity as registered before (1130; the
 * wallet's records missed it): the next registration uses a later one.
 * Only on a structured refusal (CheckTx's code and codespace from an
 * https node, or the gas service's refusal kind), never on an error's
 * text. The floor stays below the highest recorded generation plus
 * [WalletSync.GENERATION_LOOKAHEAD], so a restore's record scan (which
 * looks that far past what it has found) always reaches the next
 * registration. Returns whether the wallet moved on.
 */
internal fun PrivacyWallet.identityRefusedImpl(prep: RegistrationPrep): Boolean {
    val s = store.state
    val cap = minOf(PrivacyKeys.MAX_GENERATION, s.usedThroughRecorded() + WalletSync.GENERATION_LOOKAHEAD)
    val floor = minOf(prep.generation + 1, cap)
    if (s.generationFloor < floor) {
        s.generationFloor = floor
        store.save()
    }
    return s.nextGeneration() > prep.generation
}

/**
 * A refusal that says, in text alone, that [prep]'s identity was
 * registered before: a simulate's message, an http node's, the gas
 * service's without its kind. Text proves nothing, so the floor stays;
 * a sync finds the record if one of this wallet's registrations used it.
 * Returns whether the wallet moved on.
 */
internal fun PrivacyWallet.identityRefusedUnconfirmedImpl(prep: RegistrationPrep): Boolean {
    runCatching { sync() }
    return nextGeneration() > prep.generation
}

internal fun PrivacyWallet.prepareRegistrationImpl(referrer: Referrer?): RegistrationPrep {
    // A fresh identity of this wallet's: the chain registers each idc once.
    val gen = nextGeneration()
    val anml = mint("uanml")
    val erth = mint(FEE)
    val gas = mint(FEE).also { expect(PrivateActivityKind.GAS_GRANT, it) }
    referrer?.let {
        require(network.erth.wallet.privacy.handles.Handles.valid(it.handle)) { "${it.handle} is not a handle" }
        require(it.address.ownerPk != keys.ownerPk) { "a registration cannot name its own wallet as its referrer" }
    }
    val aff = if (referrer == null) Fr.ZERO else Privacy.affiliateField(referrer.handle)
    val idc = keys.idc(gen)
    val binding = Privacy.registrationBinding(chainId, idc, anml.pc, anml.ciphertext, erth.pc, erth.ciphertext, aff)
    return RegistrationPrep(anml, erth, gas, referrer?.handle.orEmpty(), binding, idc, keys.idSecret(gen), gen)
}

/** MsgRegister without its fee bundle: what /gas/register checks. */
internal fun PrivacyWallet.registerMsgImpl(prep: RegistrationPrep, proof: ByteArray, publicSignals: List<String>, signatureAlgorithm: String, dscDer: ByteArray): MsgRegister =
    MsgRegister.newBuilder()
        .setProof(ByteString.copyFrom(proof))
        .addAllPublicSignals(publicSignals)
        .setSignatureAlgorithm(signatureAlgorithm)
        .setDscDer(ByteString.copyFrom(dscDer))
        .setIdc(ByteString.copyFrom(prep.idc.toBytes()))
        .setPcAnml(ByteString.copyFrom(prep.anml.pc.toBytes()))
        .setCiphertextAnml(ByteString.copyFrom(prep.anml.ciphertext))
        .setPcErth(ByteString.copyFrom(prep.erth.pc.toBytes()))
        .setCiphertextErth(ByteString.copyFrom(prep.erth.ciphertext))
        .setAffiliateHandle(prep.referrer)
        .build()

/**
 * Broadcasts the registration, its fee paid by a fee bundle (the gas
 * grant's note, on a first registration) that also carries the
 * registration record note (PRIVACY_FORMATS.md §6: a value-0 note to
 * ourselves whose memo lets a wallet restored from the mnemonic find the
 * leaf), and records the registration as pending before anything else,
 * then tries to resolve it. [publicSignals] are the passport
 * proof's: [current_date, address, nullifier, dsc_key, idc].
 */
internal fun PrivacyWallet.registerImpl(prep: RegistrationPrep, proof: ByteArray, publicSignals: List<String>, signatureAlgorithm: String, dscDer: ByteArray): TxResult {
    require(publicSignals.size == REGISTER_SIGNALS) { "a passport proof has $REGISTER_SIGNALS public signals, not ${publicSignals.size}" }
    require(PrivateMsgs.decimalField(publicSignals[1]) == prep.binding) { "the passport proof is bound to other notes" }
    // The proof's idc output is the chain's check that the registrant holds
    // the identity's secret; one proven with another's would be refused.
    require(PrivateMsgs.decimalField(publicSignals[IDC_SIGNAL]) == prep.idc) { "the passport proof registers another identity" }
    require(prep.idc == keys.idc(prep.generation)) { "the registration names another wallet's identity" }
    // One of this wallet's that landed since it was prepared: the chain would refuse it (1130).
    if (prep.generation < nextGeneration()) throw IdentityUsed()
    require(PrivateMsgs.isCalendarDate(publicSignals[0])) { "the passport proof's current_date ${publicSignals[0]} is not a calendar date" }
    val base = registerMsg(prep, proof, publicSignals, signatureAlgorithm, dscDer)
    // Before any byte leaves: a registration that fails or is refused is
    // public and may still land while its current_date is in the chain's
    // skew, so this identity counts as possibly registered until then.
    val proofDate = PrivateMsgs.calendarDateUnix(publicSignals[0])!!
    val skew = keepSkew(runCatching { reads.personhoodParams().currentDateMaxSkewSeconds }.getOrNull())
    synchronized(this) {
        store.state.registrationKeepUntil = maxOf(store.state.registrationKeepUntil, Handles.satAdd(proofDate, skew))
        store.save()
    }
    val dscKey = PrivateMsgs.decimalField(publicSignals[3])
    val hint = dscCountry(dscDer)
    // The record's tag names the generation: a restore matches the leaf with its idc.
    val record = NoteOut.to(keys.address, FEE, 0, WalletSync.regMemo(keys.nk, dscKey, hint, now(), prep.generation))
    val pending = { hash: String, _: Long ->
        // By hash, the moment the node accepts it; the leaf comes later.
        store.state.pendingRegistration = PendingRegistration(
            txHash = hash, leafIndex = null, dscKey = dscKey, passportNullifier = publicSignals.getOrElse(2) { "" },
            publicSignals = publicSignals, activatedAt = null, countryHint = hint, generation = prep.generation,
        )
        store.save()
    }
    val refused = { hash: String ->
        if (store.state.pendingRegistration?.txHash == hash) { store.state.pendingRegistration = null; store.save() }
    }
    val result = try {
        run(Act(PrivateActivityKind.REGISTER, receives = listOf(prep.anml, prep.erth)), accepted = pending, rejected = refused) { fee ->
            Assembled(listOf(bundle(listOf(record), mapOf(FEE to fee)))) { bs, _, _ -> base.toBuilder().setFee(bs[0]).build() }
        }
    } catch (e: Exception) {
        // Used before, by the chain's own set (1130, refused in the ante at
        // no cost): the next attempt proves with the next generation. The
        // chain's code, from an https node, moves the floor; text (a
        // simulate's message) only prompts a sync for the record.
        // Judged by the node that answered, not the one in use now.
        val refusal = identityRejection(e)
        if (refusal != null && chainCodesTrusted(refusal.lcd)) {
            throw if (identityRefused(prep)) IdentityUsed() else IllegalStateException(IDENTITY_SKIPS_EXHAUSTED, e)
        } else if (identityRefusalText(e)) {
            throw if (identityRefusedUnconfirmed(prep)) IdentityUsed() else IdentityRefusalUnconfirmed()
        }
        throw e
    }
    recordRegistration(result)
    // A switch: the move suggestion is drawn now, so its reminder comes
    // even if Identity is never opened.
    if (result.attr("register", "switched") == "true") {
        noteOutcome(result.hash) { it.update(result.hash) { t -> t.copy(kind = PrivateActivityKind.SWITCH) } }
        result.attr("register", "leaf_index")?.toLongOrNull()?.let { leaf -> synchronized(this) { drawMoveSuggestion(leaf, result.time, prep.generation) } }
    }
    return result
}

/**
 * Fills the pending registration from its committed tx — the
 * leaf index from its register event, activated_at its block time —
 * and syncs; every later sync retries until the leaf is in the local
 * identity tree and matches.
 */
internal fun PrivacyWallet.recordRegistrationImpl(result: TxResult) {
    val index = result.attr("register", "leaf_index")?.toLongOrNull()
        ?: throw IllegalStateException("registration tx ${result.hash} has no leaf_index")
    synchronized(this) {
        val p = store.state.pendingRegistration
        if (p != null && p.txHash == result.hash) {
            store.state.pendingRegistration = p.copy(leafIndex = index, activatedAt = result.time, failure = null)
            store.save()
        }
    }
    runCatching { sync() }
}

/**
 * Every ANML owed: the unclaimed days from the one after the last
 * claimed through today, up to a week, in one MsgClaimAnmlDays with one
 * claim proof. A chain before v1.4.0 (LeaseBounds without
 * claim_earliest_day) takes today's alone, as [claimAnmlDay]. Today is
 * the chain's (LeaseBounds' block time), the day the run must end on.
 *
 * Claims are always a run ending today, so the last claimed day is all
 * the wallet needs. A day this wallet does not know was claimed (a
 * restored wallet, a claim by an older app) is refused before the tx
 * reaches any mempool (1131 at simulate or CheckTx, naming the day); the
 * run is laid out again after it, within this one confirmed action. Only
 * then: a tx the node took has spent its fee, and its outcome is final.
 * The named day is not recorded (the node's word alone); the run that
 * lands records what it claimed.
 */
internal fun PrivacyWallet.claimAnmlImpl(): TxResult {
    val lb = leaseBounds()
    if (lb.claimEarliestDay <= 0L) return claimAnmlDay(today())
    val day = lb.blockTime / SECONDS_PER_DAY
    var after = -1L
    // A run is at most CLAIM_WINDOW_DAYS days, so a pass more than that
    // has always found the run's start or that today is claimed.
    repeat(CLAIM_WINDOW_DAYS + 1) {
        val first = claimRunStart(lb.claimEarliestDay, day, after) ?: throw IllegalStateException("today's ANML is already claimed")
        var submitted = false
        try {
            return claimAnmlDays(first, day) { submitted = it }
        } catch (e: Exception) {
            val named = if (submitted) null else claimedDayIn(e)
            if (named == null || named < first || named > day) throw e
            after = named
            if (named == day) chainClaimedDay = day
        }
    }
    throw IllegalStateException("the chain keeps naming claimed days; sync, then try again")
}

/**
 * The first day of the run a claim through [day] takes, or null when
 * there is none: after the last day claimed (and [after], a day the chain
 * named), no earlier than [earliest], six days before [day] or the first
 * day this identity may claim.
 */
internal fun PrivacyWallet.claimRunStart(earliest: Long, day: Long, after: Long = -1L): Long? {
    val id = identity()
    val eligible = claimEligibleDay(id.activatedAt)
    // Not claimed: not open yet for this identity (its first claim's delay).
    if (eligible > day) throw NotYet(eligible * SECONDS_PER_DAY - now())
    val last = maxOf(synchronized(store) { store.state.claimedDays.maxOrNull() } ?: -1L, chainClaimedDay)
    val first = maxOf(maxOf(earliest, day - (CLAIM_WINDOW_DAYS - 1)), eligible, maxOf(last, after) + 1)
    return first.takeIf { it <= day }
}

internal fun PrivacyWallet.claimAnmlDays(first: Long, day: Long, submitted: (Boolean) -> Unit): TxResult = synchronized(this) {
    require(first >= 2) { "claim day out of range" }
    require(day - first + 1 in 1..CLAIM_WINDOW_DAYS.toLong()) { "a claim takes 1 to $CLAIM_WINDOW_DAYS days" }
    // Chain-minted: a v2 ciphertext, opened against the mint's public amount (one ANML a day).
    val anml = mint("uanml")
    // One bound for the run: strictly before the day before first_day began.
    val maxActivation = (first - 1) * SECONDS_PER_DAY - 1
    val id = identity()
    if (id.activatedAt > maxActivation) throw NotYet(id.activatedAt - maxActivation)
    val tree = store.identityTree
    val path = tree.path(id.leafIndex)
    val root = tree.root()
    val scopes = (first..day).map { Privacy.claimScope(it) }
    val spec = ClaimWitnessSpec { signal ->
        ClaimWitness(
            idSecret = keys.idSecret(generation), dscKey = id.dscKey, country = id.country, activatedAt = id.activatedAt,
            predecessorAt = id.predecessorAt, leafIndex = id.leafIndex, siblings = path, root = root, scopes = scopes,
            signal = signal, maxActivation = maxActivation,
        )
    }
    // accepted runs as the notes are marked, before the broadcast;
    // rejected undoes it when CheckTx refused the tx (no mempool, no fee).
    val r = run(Act(PrivateActivityKind.CLAIM_ANML, receives = listOf(anml)),
        accepted = { _, _ -> submitted(true) }, rejected = { submitted(false) }) { fee ->
        Assembled(listOf(feeBundle(fee)), claim = spec) { bs, _, _ ->
            MsgClaimAnmlDays.newBuilder().setFee(bs[0]).setFirstDay(first).setDay(day)
                .setPc(ByteString.copyFrom(anml.pc.toBytes())).setCiphertext(ByteString.copyFrom(anml.ciphertext)).build()
        }
    }
    synchronized(store) { store.state.claimedDays.addAll(first..day); store.save() }
    return r
}

/**
 * What [claimAnml] would take now, or null without a live registration.
 * Asks the chain (LeaseBounds) only when a claim is open.
 */
internal fun PrivacyWallet.claimOutlookImpl(): ClaimOutlook? {
    val opens = claimOpensAt() ?: return null
    if (opens != 0L) return ClaimOutlook(0, false)
    val lb = leaseBounds()
    if (lb.claimEarliestDay <= 0L) return ClaimOutlook(1, false)
    val day = lb.blockTime / SECONDS_PER_DAY
    val first = try {
        claimRunStart(lb.claimEarliestDay, day)
    } catch (e: NotYet) {
        null
    } ?: return ClaimOutlook(0, true)
    return ClaimOutlook((day - first + 1).toInt(), true)
}

/** Today's ANML, as MsgClaimAnml: only on a chain before v1.4.0, which retired it. Opens once the identity was activated before yesterday began. */
internal fun PrivacyWallet.claimAnmlDayImpl(day: Long = today()): TxResult {
    require(day >= 1) { "no claim day before day 1" }
    // Chain-minted: a v2 ciphertext, opened against the mint's public amount.
    val anml = mint("uanml")
    // Claims bound the activation only (start of yesterday); the predecessor is no bound.
    val m = membership(Privacy.claimScope(day), Fr.ZERO, Fr.ZERO, (day - 1) * SECONDS_PER_DAY, Privacy.NO_BOUND)
    val r = run(Act(PrivateActivityKind.CLAIM_ANML, receives = listOf(anml))) { fee ->
        Assembled(listOf(feeBundle(fee)), membership = m) { bs, _, mem ->
            MsgClaimAnml.newBuilder().setFee(bs[0]).setMembership(mem).setDay(day)
                .setPc(ByteString.copyFrom(anml.pc.toBytes())).setCiphertext(ByteString.copyFrom(anml.ciphertext)).build()
        }
    }
    synchronized(store) { store.state.claimedDays.add(day); store.save() }
    return r
}

internal fun PrivacyWallet.claimedTodayImpl(): Boolean = today() in synchronized(store) { store.state.claimedDays.toSet() } || chainClaimedDay == today()

/**
 * When ANML can next be claimed: 0 for now, null without a live
 * registration. A claim for day d needs activated_at <= (d - 1) * 86400,
 * so a fresh registration first claims on the day after next.
 */
internal fun PrivacyWallet.claimOpensAtImpl(): Long? {
    if (identityStatus() != WalletSync.IdentityStatus.LIVE) return null
    val id = store.state.identity ?: return null
    // Checked throughout: an activated_at no block can
    // have (sync bounds them; an old store may hold one) has no answer.
    if (id.activatedAt < 0) return null
    return try {
        val firstDay = claimEligibleDay(id.activatedAt)
        val day = maxOf(today() + if (claimedToday()) 1 else 0, firstDay)
        if (day == today()) 0L else Math.multiplyExact(day, SECONDS_PER_DAY)
    } catch (e: ArithmeticException) {
        null
    }
}

/**
 * The chain's lease bounds now (Query/LeaseBounds), checked before use:
 * lease lengths in range, a sane margin, and bounds that are what the
 * lengths give at its block time. Every max_predecessor below comes from
 * these lease lengths, never from Params.
 */
internal fun PrivacyWallet.leaseBounds(): PrivacyChainReads.LeaseBounds {
    val lb = reads.leaseBounds()
    if (lb.blockTime <= 0) throw java.io.IOException("the node's lease bounds have no block time")
    leaseParam(lb.handleLeaseSeconds, "handle lease")
    leaseParam(lb.caretakerLeaseSeconds, "caretaker lease")
    if (lb.activationMarginSeconds !in 0..Handles.MAX_AHEAD_SECONDS) throw java.io.IOException("the node's activation margin ${lb.activationMarginSeconds} is out of range")
    val handle = lb.blockTime - lb.handleLeaseSeconds - lb.activationMarginSeconds
    val caretaker = lb.blockTime - lb.caretakerLeaseSeconds - lb.activationMarginSeconds
    if (lb.handleClaimBound != handle || lb.caretakerCastBound != caretaker) throw java.io.IOException("the node's lease bounds do not add up")
    return lb
}

/**
 * The max_predecessor a new caretaker split or handle claim names: the
 * chain needs it strictly below block time - [lease] - the activation
 * margin, so an identity that replaced another waits until anything its
 * predecessor could hold there has lapsed. [lease] is the length
 * LeaseBounds reports (the longest handle lease ever in force; a held
 * longer caretaker lease after a cut). Rounded down to the hour so it
 * says nothing about when the tx was made, less a margin for clock skew.
 * Every wallet names the same bound (a fresh registrant's predecessor_at
 * 0 meets it), so the proof does not tell a fresh identity from an old one.
 */
internal fun PrivacyWallet.predecessorBound(lb: PrivacyChainReads.LeaseBounds, lease: Long): Long {
    val bound = Handles.satSub(Handles.satSub(lb.blockTime, lease), Handles.satAdd(lb.activationMarginSeconds, CLOCK_MARGIN))
    return maxOf(0L, bound / 3600 * 3600)
}

/**
 * The max_predecessor for a msg bounded unless the prover holds something
 * live in its scope, and the wait it implies: the lease bound when this
 * identity meets it (the chain takes it either way); else no bound when
 * the wallet believes it holds a live one ([held] true) or cannot tell
 * (null), and the chain checks that in its ante, before any fee: a
 * renewal or refresh of a live one goes through, anything else is
 * refused at no cost ([boundAttempt] says why, with the wait). Held but
 * known lapsed ([held] false; a handle in its renewal
 * period, a split past its expiry) needs the bound like a claim, so
 * [lapsed] is thrown before anything is sent.
 */
internal fun PrivacyWallet.leaseStatement(bound: Long, held: Boolean?, lapsed: (wait: Long) -> NotYet): Pair<Long, Long?> {
    val id = identity()
    return when {
        id.predecessorAt <= bound -> bound to null
        held == false -> throw lapsed(id.predecessorAt - bound)
        else -> Privacy.NO_BOUND to (id.predecessorAt - bound)
    }
}

/** Runs [block]; a chain refusal of its unmet predecessor bound becomes [NotHeld] when [wait] is set. */
internal fun PrivacyWallet.boundAttempt(wait: Long?, block: () -> TxResult): TxResult {
    if (wait == null) return block()
    try {
        return block()
    } catch (e: Exception) {
        if (generateSequence<Throwable>(e) { it.cause }.any { it.message.orEmpty().contains("max_predecessor") }) throw NotHeld(wait)
        throw e
    }
}

/**
 * Whether the split this wallet holds is live at chain time [t]: true, or
 * false when the chain's own expiry has passed (a lapsed split the sweep
 * has not reached is not held: refreshing it is a new split, bounded),
 * null when it holds none or knows only an estimate.
 */
internal fun PrivacyWallet.caretakerHeldLive(t: Long): Boolean? {
    if (!holdsSplit()) return null
    val exp = caretakerExpiresAt()
    return when {
        exp > t -> true
        store.state.caretakerExpiresAt > 0 -> false
        else -> null
    }
}

/** Whether this wallet's identity (generation [g]) holds a caretaker split the chain still counts (as far as it knows). */
internal fun PrivacyWallet.caretakerLiveImpl(g: Int = generation): Boolean = caretakerLive(store.state.peekSlot(g))

internal fun PrivacyWallet.caretakerLive(t: IdentitySlot): Boolean = holdsSplit(t) && caretakerExpiresAt(t) > now()

internal fun PrivacyWallet.holdsSplit(t: IdentitySlot = store.state.current): Boolean = t.caretakerSplit.isNotEmpty() || t.caretakerSplitUnknown

/** When the split of identity generation [g] lapses: the chain's expires_at, or its cast time + R. 0 for none. */
internal fun PrivacyWallet.caretakerExpiresAtImpl(g: Int = generation): Long = caretakerExpiresAt(store.state.peekSlot(g))

internal fun PrivacyWallet.caretakerExpiresAt(t: IdentitySlot): Long {
    if (!holdsSplit(t)) return 0
    if (t.caretakerExpiresAt > 0) return t.caretakerExpiresAt
    return runCatching { Math.addExact(t.caretakerCastAt, reads.personhoodParams().caretakerVoteSeconds) }.getOrDefault(0)
}

/**
 * A value-0 state record note (PRIVACY_FORMATS.md §6) to [to]'s own
 * address, tagged with its nk for identity [generation].
 */
internal fun PrivacyWallet.stateRecord(to: PrivacyKeys, generation: Int, memo: (nk: Fr, generation: Int) -> ByteArray): NoteOut =
    NoteOut.to(to.address, FEE, 0, memo(to.nk, generation))

internal fun PrivacyWallet.leaseParam(v: Long, name: String): Long {
    require(v in 1..Handles.MAX_AHEAD_SECONDS) { "the node's $name ($v s) is out of range" }
    return v
}

/**
 * Casts, refreshes or (empty) clears the caretaker split, option id ->
 * percent. Nothing refreshes it on its own: it lapses at expires_at
 * unless its owner casts again (the app reminds them).
 */
internal fun PrivacyWallet.setCaretakerImpl(split: Map<Long, Long>): TxResult {
    check(!store.state.caretakerMovedOut || split.isEmpty()) { "this identity moved its caretaker vote to another; it cannot cast one again" }
    check(store.state.pendingMoves.none { !it.incoming && it.kind == PendingMove.CARETAKER && !it.confirmed }) {
        "this identity's caretaker vote is being moved; wait for the move to be confirmed"
    }
    // Validated before anything is sent: nothing after the broadcast can throw on it.
    // r0: the lease a cast gets now (Params), for the record's expiry estimate. The
    // bound: LeaseBounds' caretaker lease, which a held longer one keeps after a cut.
    val r0 = leaseParam(reads.personhoodParams().caretakerVoteSeconds, "caretaker lease")
    val (maxPred, wait) = if (split.isEmpty()) Privacy.NO_BOUND to null else {
        val lb = leaseBounds()
        leaseStatement(predecessorBound(lb, lb.caretakerLeaseSeconds), caretakerHeldLive(lb.blockTime)) { CaretakerLapsed(it) }
    }
    val m = membership(Privacy.caretakerScope(), Fr.ZERO, Fr.ZERO, Privacy.NO_BOUND, maxPred)
    val weights = weights(split)
    // The state record: what a wallet restored from the mnemonic finds. Its
    // expiry is the wallet's estimate; the chain's own (from the result) replaces it here.
    val record = stateRecord(keys, generation) { nk, g ->
        if (split.isEmpty()) WalletSync.caretakerMemo(nk, WalletSync.RECORD_NONE, generation = g)
        else WalletSync.caretakerMemo(nk, WalletSync.RECORD_HOLDS, Handles.satAdd(now(), r0), split, g)
    }
    val r = boundAttempt(wait) {
        run(Act(PrivateActivityKind.CARETAKER)) { fee ->
            Assembled(listOf(bundle(listOf(record), mapOf(FEE to fee))), membership = m) { bs, _, mem ->
                MsgSetCaretaker.newBuilder().setFee(bs[0]).setMembership(mem).addAllPercentages(weights).setMaxPredecessor(maxPred).build()
            }
        }
    }
    // The node's expires_at only within the lease range; else the block time + R, saturating.
    val exp = r.attr("set_caretaker", "expires_at")?.toLongOrNull()?.takeIf { it > 0 && it <= Handles.satAdd(now(), Handles.MAX_AHEAD_SECONDS) }
    synchronized(this) {
        store.state.caretakerCastAt = now(); store.state.caretakerSplit = split; store.state.caretakerSplitUnknown = false
        store.state.caretakerExpiresAt = if (split.isEmpty()) 0 else exp ?: Handles.satAdd(r.time.takeIf { it > 0 } ?: now(), r0)
        store.save()
    }
    return r
}

/**
 * Where the succession leaf H(TAG_SUCC, [idcOld], [idcNew]) sits in the
 * local identity tree, or null. The chain appends it right after the new
 * identity's leaf ([near]), in the same tx; the rest of the tree is
 * searched only if it is not there (and not at all with [nearOnly]). Local: nothing asked names it.
 */
// Under the wallet's lock, which a sync holds while it appends to the tree.
internal fun PrivacyWallet.successionIndexImpl(idcOld: Fr, idcNew: Fr, near: Long, nearOnly: Boolean = false): Long? = synchronized(this) {
    val want = Privacy.successionLeaf(idcOld, idcNew)
    val tree = store.identityTree
    if (near in 0 until tree.size && tree.leaf(near) == want) return near
    if (nearOnly) return null
    var i = tree.size - 1
    while (i >= 0) { if (tree.leaf(i) == want) return i; i-- }
    null
}

/**
 * The move proof's statement in [scope] from this identity to [to]: the
 * succession leaf (this identity, [to]) and [to]'s live leaf, both under
 * the local tree's root (verified at the last sync, so one the chain
 * recorded; a move goes out within the root window of it).
 */
internal fun PrivacyWallet.moveStatement(scope: Fr, from: Int, to: Successor): MoveWitnessSpec {
    val id = to.identity
    val newIdc = to.idc
    val oldIdc = keys.idc(from)
    require(newIdc != oldIdc) { "a move goes to another identity" }
    val leaf = Privacy.identityLeaf(newIdc, id.dscKey, id.country, id.activatedAt, id.predecessorAt)
    val tree = store.identityTree
    if (id.leafIndex >= tree.size) throw SyncFirst("this wallet has not synced the new identity's registration yet: sync, then try again")
    when (tree.leaf(id.leafIndex)) {
        leaf -> {}
        Fr.ZERO -> throw MoveNotPossible("the new identity is no longer the passport's live one (it switched again or lapsed): a move goes only to the live successor")
        else -> throw MoveNotPossible("the new wallet's registration record does not match the identity tree; sync it, then try again")
    }
    val si = successionIndex(oldIdc, newIdc, id.leafIndex + 1)
        ?: throw MoveNotPossible("that identity did not directly succeed this one under this passport: a move goes only to the identity the passport registered next")
    val root = tree.root()
    val sp = tree.path(si)
    val lp = tree.path(id.leafIndex)
    val oldSecret = keys.idSecret(from)
    val newSecret = to.keys.idSecret(to.generation)
    return MoveWitnessSpec { signal ->
        MoveWitness(
            oldSecret = oldSecret, newSecret = newSecret, successionIndex = si, successionSiblings = sp,
            dscKey = id.dscKey, country = id.country, activatedAt = id.activatedAt, predecessorAt = id.predecessorAt,
            leafIndex = id.leafIndex, siblings = lp, root = root, scope = scope, signal = signal,
        )
    }
}

/**
 * Hands the live caretaker split (and its expiry) to [to], the identity
 * that succeeded this one under the same passport, once its registration
 * has landed and while it is still the passport's live one: how a switch
 * keeps its vote. This wallet pays the fee. This identity may never cast
 * one again (ErrCaretakerMovedOut, 1126). The whole move holds the
 * wallet's lock, as iOS's does: no sync appends to the identity tree
 * while its statement is read from it.
 */
internal fun PrivacyWallet.moveCaretakerImpl(to: Successor, recorder: MoveRecorder? = null): TxResult = moveCaretakerFrom(generation, to, recorder)

/**
 * Moves the caretaker split of this wallet's earlier identity [from]
 * (a lapse, then a re-entry; or a fresh identity) to the one it acts as
 * now: one phrase holds both secrets. Paid from this wallet's ERTH.
 */
internal fun PrivacyWallet.moveCaretakerWithinImpl(from: Int): TxResult = moveCaretakerFrom(from, selfSuccessor(from), withinRecorder())

internal fun PrivacyWallet.moveCaretakerFrom(from: Int, to: Successor, recorder: MoveRecorder?): TxResult {
    val t = store.state.slot(from)
    check(caretakerLive(t)) { "this identity holds no live caretaker vote to move" }
    checkNoMove(PendingMove.CARETAKER, t)
    val move = PendingMove(PendingMove.CARETAKER, "", 0, incoming = false, split = t.caretakerSplit,
        splitUnknown = t.caretakerSplitUnknown, expiresAt = caretakerExpiresAt(t), target = recorder?.targetId.orEmpty())
    // State records: moved out for this identity, held (split, expiry) for the new one.
    val outs = listOf(
        stateRecord(keys, from) { nk, g -> WalletSync.caretakerMemo(nk, WalletSync.RECORD_MOVED_OUT, generation = g) },
        stateRecord(to.keys, to.generation) { nk, g -> WalletSync.caretakerMemo(nk, WalletSync.RECORD_HOLDS, move.expiresAt, if (move.splitUnknown) emptyMap() else move.split, g) },
    )
    val mv = moveStatement(Privacy.caretakerScope(), from, to)
    val r = moveRun(move, recorder, t) { fee ->
        Assembled(listOf(bundle(outs, mapOf(FEE to fee))), move = mv) { bs, _, _ ->
            MsgMoveCaretaker.newBuilder().setFee(bs[0]).build()
        }
    }
    synchronized(this) { confirmMove(r.hash) }
    return r
}

internal fun PrivacyWallet.checkNoMove(kind: String, t: IdentitySlot = store.state.current) =
    check(t.pendingMoves.none { !it.incoming && it.kind == kind && !it.confirmed }) { "a move of this identity's $kind is waiting for the chain" }

/** This wallet's identity as the successor of its earlier identity [from]: verified, live, and a later generation. */
internal fun PrivacyWallet.selfSuccessor(from: Int): Successor {
    val g = generation
    require(from in 0 until g) { "a move within this wallet goes from an earlier identity to the one it acts as" }
    val id = store.state.identity?.takeIf { it.verified } ?: throw IllegalStateException("this wallet's registration has not been verified yet; sync, then try again")
    return Successor(keys, id, g)
}

/**
 * Writes a move within this wallet into the identity it acts as (its
 * slot in the same store), like another wallet's [MoveRecorder].
 */
internal fun PrivacyWallet.withinRecorder(): MoveRecorder {
    val g = generation
    return object : MoveRecorder {
        override val targetId = "$WITHIN_TARGET$g"
        override fun record(move: PendingMove) = recordIncoming(store, move, now(), g)
        override fun rollback(move: PendingMove) = rollbackIncoming(store, move, now(), g)
        override fun refusal(move: PendingMove): String? = synchronized(store) { targetRefusal(store.state.peekSlot(g), move.kind, now()) }
    }
}

/**
 * Runs a move: recorded here (outgoing) and in the target (incoming)
 * before the broadcast; a refusal undoes both; a confirmed tx is applied
 * by the caller ([confirmMove]); anything else (a wait that timed out, a
 * tx that may yet land or fail) stays pending for [resolvePendingMoves].
 */
internal fun PrivacyWallet.moveRun(move: PendingMove, recorder: MoveRecorder?, t: IdentitySlot, assemble: (fee: Long) -> Assembled): TxResult {
    recorder?.let { rc ->
        // The target a confirmed move went to, or one a move
        // still in flight names; a refused, failed or expired move frees it.
        val fixed = switchTargetNow(t)
        check(fixed.isEmpty() || fixed == rc.targetId) { "this identity's moves already went to another wallet's identity" }
        rc.refusal(move)?.let { throw IllegalStateException(it) }
    }
    return run(
        Act(PrivateActivityKind.MOVE, if (move.kind == PendingMove.HANDLE) "@${move.handle}" else "caretaker vote"),
        accepted = { hash, timeout ->
            val p = move.copy(txHash = hash, timeoutHeight = timeout)
            val ok = recorder?.let { rc -> runCatching { rc.record(p.copy(incoming = true, target = "", recorded = true)) }.isSuccess } ?: true
            t.pendingMoves.add(p.copy(recorded = ok))
            store.save()
        },
        rejected = { hash ->
            t.pendingMoves.removeAll { it.txHash == hash && !it.incoming }
            clearSwitchTargetIfUnmoved(t)
            store.save()
            recorder?.let { rc -> runCatching { rc.rollback(move.copy(txHash = hash, incoming = true)) } }
        },
        assemble = assemble,
    )
}

/**
 * The wallet this identity's moves must go to: the one a
 * confirmed move went to, else the one a move still in flight names
 * (empty: any).
 */
internal fun PrivacyWallet.switchTargetNow(s: IdentitySlot): String =
    s.switchTarget.ifEmpty { s.pendingMoves.firstOrNull { !it.incoming && !it.confirmed && it.target.isNotEmpty() }?.target.orEmpty() }

/**
 * Frees the switch target when nothing moved: no handle or
 * split moved out and no move of this identity confirmed or in flight.
 * Returns whether it changed.
 */
internal fun PrivacyWallet.clearSwitchTargetIfUnmoved(s: IdentitySlot): Boolean {
    if (s.switchTarget.isEmpty() || s.handleMovedOut || s.caretakerMovedOut || s.pendingMoves.any { !it.incoming }) return false
    s.switchTarget = ""
    return true
}

/**
 * The move [hash] is in a block and succeeded: the identity that moved
 * no longer holds what it moved (every slot: a move within this wallet
 * is in two of them, outgoing and incoming).
 */
internal fun PrivacyWallet.confirmMove(hash: String) {
    for (s in store.state.slots.values) {
        val i = s.pendingMoves.indexOfFirst { it.txHash == hash && !it.confirmed }
        if (i < 0) continue
        val p = s.pendingMoves[i]
        if (!p.incoming) {
            if (p.kind == PendingMove.HANDLE) { s.handle = ""; s.handleMovedOut = true; s.handleSetAt = now() }
            else { s.caretakerSplit = emptyMap(); s.caretakerSplitUnknown = false; s.caretakerExpiresAt = 0; s.caretakerMovedOut = true }
            // The target is fixed only by a confirmed move.
            if (s.switchTarget.isEmpty() && p.target.isNotEmpty()) s.switchTarget = p.target
        }
        if (p.incoming || p.recorded) s.pendingMoves.removeAt(i) else s.pendingMoves[i] = p.copy(confirmed = true)
    }
    store.save()
}

/** The move [p] of slot [s] is definitely not in the chain (refused, failed in its block, or gone past its timeout_height). */
internal fun PrivacyWallet.dropMove(p: PendingMove, s: IdentitySlot) {
    s.pendingMoves.removeAll { it.txHash == p.txHash && it.incoming == p.incoming }
    if (p.incoming) undoIncoming(s, p, now()) else clearSwitchTargetIfUnmoved(s)
    store.save()
}

/**
 * Settles every move in flight by its tx: committed, it is
 * applied; failed in its block, or unknown to the chain past its
 * timeout_height, it is undone (and its state records void). A move the
 * chain cannot say anything about yet stays. Returns whether any is
 * still unconfirmed.
 */
internal fun PrivacyWallet.resolvePendingMovesImpl(): Boolean {
    val st = store.state
    for (s in st.slots.values.toList()) {
        // A switch target fixed by a move that never landed is freed.
        if (clearSwitchTargetIfUnmoved(s)) store.save()
        for (p in s.pendingMoves.toList()) {
            if (p.confirmed || s.pendingMoves.none { it == p }) continue
            val r = runCatching { chain.tx(p.txHash) }.getOrNull()
            r?.let { outcome(it) }
            when {
                r != null && r.code == 0 -> confirmMove(p.txHash)
                r != null -> { st.voidRecordHeights.add(r.height); dropMove(p, s) }
                // A timeout no sane tip gives is settled by the tx's status alone.
                !PrivateTxEngine.timeoutSane(p.timeoutHeight, st.verifiedHeight) -> {
                    val ts = runCatching { roots.txStatus(p.txHash) }.getOrNull()
                    if (ts == network.erth.wallet.privacy.sync.TxStatus.MISSING) dropMove(p, s)
                }
                else -> {
                    val tip = runCatching { chain.tipHeight() }.getOrNull() ?: continue
                    if (tip > p.timeoutHeight) dropMove(p, s)
                }
            }
        }
    }
    return st.slots.values.any { s -> s.pendingMoves.any { !it.confirmed } }
}

/**
 * Moves away from identity generation [g] (default: the one this wallet
 * acts as) that the chain has not confirmed yet, and confirmed ones not
 * yet recorded in their target.
 */
internal fun PrivacyWallet.outgoingMovesImpl(g: Int = generation): List<PendingMove> = store.state.peekSlot(g).pendingMoves.filter { !it.incoming }

/**
 * When the wallet suggests bringing the predecessor's handle and
 * caretaker split to this identity: a delay drawn once per registration,
 * uniformly from [MOVE_DELAY_MIN_SECONDS] to [MOVE_DELAY_MAX_SECONDS],
 * after the registration's block time. A move that lands right after a
 * switch links the handle, its owner_pk and the split to the passport's
 * public registration by timing (ORCHARD_DESIGN 6.6). But the move has
 * a deadline: [deadline], the earliest lease end of what the
 * predecessor holds (0: none known). Past it the old identity can
 * neither move nor renew it, and this one cannot claim a handle or cast
 * a vote for up to a year, so the suggestion is never later than
 * [MOVE_DEADLINE_MARGIN_SECONDS] before it (now, when there is not that
 * long left). The deadline is kept for the reminder. Only a suggestion:
 * the user chooses, and nothing is sent unasked. 0 without a verified
 * registration.
 */
internal fun PrivacyWallet.suggestedMoveAtImpl(deadline: Long = store.state.moveDeadline): Long {
    val id = store.state.identity?.takeIf { it.verified } ?: return 0
    val s = store.state
    val drawn = if (s.moveSuggestedLeaf == id.leafIndex && s.moveSuggestedAt > 0) s.moveSuggestedAt else drawMoveSuggestion(id.leafIndex, id.activatedAt)
    if (s.moveDeadline != deadline) { s.moveDeadline = maxOf(0L, deadline); store.save() }
    return cappedMoveAt(drawn, deadline)
}

internal fun PrivacyWallet.drawMoveSuggestion(leaf: Long, activatedAt: Long, g: Int = generation): Long {
    val span = (MOVE_DELAY_MAX_SECONDS - MOVE_DELAY_MIN_SECONDS).toInt()
    val at = Handles.satAdd(activatedAt, MOVE_DELAY_MIN_SECONDS + java.security.SecureRandom().nextInt(span + 1))
    // The registered generation's: the wallet may not act as it yet (its leaf not matched).
    val t = store.state.slot(g)
    t.moveSuggestedAt = at
    t.moveSuggestedLeaf = leaf
    store.save()
    return at
}

/**
 * Nothing is left for a move to bring here (the predecessor holds
 * nothing, or everything moved): the suggestion and its reminder end.
 */
internal fun PrivacyWallet.clearMoveSuggestionImpl() {
    val s = store.state
    if (s.moveSuggestedAt <= 0 && s.moveDeadline == 0L) return
    if (s.moveSuggestedAt > 0) s.moveSuggestedAt = -1
    s.moveDeadline = 0
    store.save()
}

/** The suggested move time (capped at the deadline) once it has come, for the reminder (0: none due). */
internal fun PrivacyWallet.moveSuggestionDueImpl(): Long {
    val s = store.state
    val at = s.moveSuggestedAt.takeIf { it > 0 } ?: return 0
    return cappedMoveAt(at, s.moveDeadline).coerceAtLeast(1).takeIf { it <= now() } ?: 0
}

/** The move's deadline as last read (Identity, the switch screen, or the reminder's refresh; 0: none known). */
internal fun PrivacyWallet.moveDeadlineImpl(): Long = store.state.moveDeadline

/** Marks a confirmed move recorded in its target (a retried [MoveRecorder.record] succeeded). */
internal fun PrivacyWallet.markRecordedImpl(hash: String) {
    val s = store.state.slots.values.firstOrNull { t -> t.pendingMoves.any { it.txHash == hash && !it.incoming } } ?: return
    val i = s.pendingMoves.indexOfFirst { it.txHash == hash && !it.incoming }
    val p = s.pendingMoves[i]
    if (p.confirmed) s.pendingMoves.removeAt(i) else s.pendingMoves[i] = p.copy(recorded = true)
    store.save()
}
