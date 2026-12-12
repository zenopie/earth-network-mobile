package network.erth.wallet.privacy

import network.erth.wallet.privacy.zk.Fr
import network.erth.wallet.privacy.zk.Privacy
import java.math.BigDecimal

/** The chain reads the wallet's private msgs are built from. */
interface PrivacyChainReads {
    data class PersonhoodParams(
        val caretakerVoteSeconds: Long,
        val identityRootWindowSeconds: Long,
        val handleLeaseSeconds: Long = network.erth.wallet.privacy.handles.Handles.DEFAULT_LEASE_SECONDS,
        val handleRenewalSeconds: Long = network.erth.wallet.privacy.handles.Handles.DEFAULT_RENEWAL_SECONDS,
        /** current_date_max_skew_seconds: how long a failed registration may still land after its current_date. */
        val currentDateMaxSkewSeconds: Long = PrivacyWallet.REGISTRATION_SKEW_SECONDS,
    )
    data class BallotInputs(
        val scope: Fr,
        val excludedDsc: Fr,
        val excludedCountry: Fr,
        val maxActivation: Long,
        val round: Long,
        val ballotId: Long,
        val maxPredecessor: Long = Privacy.NO_BOUND,
    )
    /**
     * A proposal's stake-vote snapshot: the stake tree's root and size when it
     * entered voting, the block it did (0 when unknown), rate_v (ERTH per
     * derth) per validator then, what a stake vote's derth weighs, and the
     * stake nullifier tree's root and size (sentinel included) at the same
     * moment (null: a snapshot from before votes stopped spending; it takes
     * no stake vote).
     */
    data class Snapshot(
        val root: Fr,
        val treeSize: Long,
        val height: Long = 0,
        val rates: Map<String, BigDecimal> = emptyMap(),
        val nfRoot: Fr? = null,
        val nfSize: Long = 0,
    )
    /** Query/StakeNullifierTree: the values at leaf start+1.. in insertion order, and the tree's current size. */
    data class NfTreePage(val values: List<Fr>, val size: Long)
    /**
     * A Groundworks vote (public): a stake note's derth at [validator] voting
     * [splits], stored under the note's tag H(TAG_GW, nk, rho); its owner is
     * not known. [weight]: derth x the validator's epoch rate (0 when a reset
     * made it stale).
     */
    data class GroundworksVote(
        val id: Long,
        val validator: String,
        val derth: Long,
        val weight: Long = 0,
        val tag: Fr,
        val splits: Map<Long, Long>,
        /** Moved-in derth voting pending: counted from [maturesAt] (when its move's window closes). */
        val pending: Long = 0,
        val maturesAt: Long = 0,
        /** The voting note's vintage (YYYYMM; 0 before v1.3.0): the vote ends when it retires. */
        val vintage: Int = 0,
    )

    /**
     * A retired vintage not yet fully withdrawn (Query/VintageBooks): what it
     * held and was worth when the epoch end booked it, and what its notes
     * have not yet withdrawn ([remainingSupply] derth worth [remainingValue]
     * uerth); its held payout's unbond record ([recordStatus] 0 pending, 1
     * unbonding, 2 matured; [completionTime] unix seconds, 0 unknown), absent
     * ([hasRecord] false) once nothing is held; [expectedCompletion] the
     * chain's word on when the held value is paid (exact while unbonding, an
     * estimate while pending; 0 matured or unknown).
     */
    data class RetiredVintage(
        val validator: String,
        val vintage: Int,
        val denom: String,
        val supply: java.math.BigInteger,
        val value: java.math.BigInteger,
        val remainingSupply: java.math.BigInteger,
        val remainingValue: java.math.BigInteger,
        val epoch: Long,
        val retiredAt: Long,
        val hasRecord: Boolean = false,
        val recordStatus: Int = 0,
        val completionTime: Long = 0,
        val expectedCompletion: Long = 0,
    ) {
        /** Whether a withdrawal pays in the next block (the held payout's record has matured) rather than at its maturity. */
        val paysNow: Boolean get() = hasRecord && recordStatus == UNBOND_MATURED

        /**
         * What withdrawing [derth] of it pays now (the chain's rule):
         * floor(d x remaining_value / remaining_supply), all of
         * remaining_value for the whole remaining supply.
         */
        fun payout(derth: Long): java.math.BigInteger {
            val d = java.math.BigInteger.valueOf(derth)
            if (remainingSupply.signum() <= 0 || d > remainingSupply) return java.math.BigInteger.ZERO
            return if (d == remainingSupply) remainingValue else d.multiply(remainingValue).divide(remainingSupply)
        }

        /**
         * The most of [free] derth one withdrawal takes: the chain pays a
         * withdrawal as one note (its share at most 2^63 - 1 uerth, 1103
         * otherwise), so a larger share leaves in parts. The largest d with
         * floor(d x V / S) <= 2^63 - 1 is ((2^63) x S - 1) / V.
         */
        fun partDerth(free: Long): Long {
            if (free <= 0 || payout(free) <= MAX_NOTE) return free
            val d = TWO_63.multiply(remainingSupply).subtract(java.math.BigInteger.ONE).divide(remainingValue)
            return d.min(java.math.BigInteger.valueOf(free)).toLong()
        }

        /** This vintage after withdrawing [derth] (its share split off): what the next part is quoted against. */
        fun after(derth: Long): RetiredVintage {
            val w = payout(derth)
            return copy(remainingSupply = remainingSupply - java.math.BigInteger.valueOf(derth), remainingValue = remainingValue - w)
        }

        private companion object {
            val MAX_NOTE: java.math.BigInteger = java.math.BigInteger.valueOf(Long.MAX_VALUE)
            val TWO_63: java.math.BigInteger = java.math.BigInteger.ONE.shiftLeft(63)
        }
    }

    /** x/shieldedstaking Query/VintageInfo: the vintage clock (names no validator). */
    data class VintageInfo(val current: Int, val base: Int, val nextRetirement: Long)

    /**
     * One (validator, vintage) of Query/VintageBooks: [state] [LIVE] (msgs
     * taken), [RETIRING] (past [retiresAt], still in the book and earning,
     * refusing every msg, booked as retired at the next epoch end) or
     * [RETIRED] (withdrawals only: [retired]); [supply] its derth while live
     * or retiring; [expectedCompletion] when a retiring or retired vintage's
     * value is paid (unix seconds; an estimate while retiring; 0 none).
     */
    data class VintageBookEntry(
        val validator: String,
        val vintage: Int,
        val denom: String,
        val state: String,
        val supply: java.math.BigInteger = java.math.BigInteger.ZERO,
        val retiresAt: Long = 0,
        val retired: RetiredVintage? = null,
        val expectedCompletion: Long = 0,
        val scale: Long = 1L,
    ) {
        companion object {
            const val LIVE = "live"
            const val RETIRING = "retiring"
            const val RETIRED = "retired"
        }
    }

    /** Query/VintageBooks read whole: every validator's vintages, and the vintage clock as of the block read. */
    data class VintageBooks(val info: VintageInfo, val entries: List<VintageBookEntry>) {
        fun of(validator: String, vintage: Int): VintageBookEntry? = entries.firstOrNull { it.validator == validator && it.vintage == vintage }
    }

    /**
     * x/personhood Query/LeaseBounds: the lease lengths the
     * chain's predecessor bounds use now (the longest handle lease ever in
     * force; the caretaker lease including a held longer one after a cut),
     * the activation margin, and both bounds at [blockTime]. Every
     * max_predecessor a handle claim or a new caretaker split names comes
     * from here, never from Params, which may be shorter.
     */
    data class LeaseBounds(
        val blockTime: Long,
        val activationMarginSeconds: Long,
        val handleLeaseSeconds: Long,
        val handleClaimBound: Long,
        val caretakerLeaseSeconds: Long,
        val caretakerCastBound: Long,
        val caretakerLeaseHoldUntil: Long = 0,
        /** The earliest day a MsgClaimAnmlDays run may start now; 0 on a chain without the msg (before v1.4.0). */
        val claimEarliestDay: Long = 0,
    )

    /**
     * x/shieldedstaking Query/DebtTree{start, limit}: the
     * slash debt tree's rows from leaf start+1 in insertion order (each with
     * its latest retained), its size (sentinel included, 0 before the first
     * row) and current root, the label window and the clear_before a proof
     * may name now. The whole tree, paged: nothing names a move of ours.
     */
    data class DebtTreePage(val rows: List<Pair<Fr, Long>>, val size: Long, val root: Fr, val windowSeconds: Long, val clearBefore: Long)

    /**
     * One entry of x/shieldedstaking Query/Validators (ORCHARD_DESIGN 12.2):
     * what a delegation, undelegation, redelegation or stake vote at
     * [validator] is quoted from. B = [backing], S = [supply] (rate = B / S,
     * exact integers; [rate] the chain's LegacyDec of it, for display), the
     * queue P = [pendingDelegation], U = [pendingUndelegation], the module's
     * delegation D = [delegation] and unwithdrawn rewards W = [rewards]
     * (B = D + W + P - U), x/staking's [status] ("" for a book whose
     * validator x/staking removed), [jailed], [tombstoned], whether a
     * delegation or a redelegation into it is taken now ([delegatable], else
     * [refusal], the chain's reason), and the module's redelegation record
     * out of it per destination ([redelegations], what MsgRedelegate's gas
     * grows with).
     */
    data class ValidatorQuote(
        val validator: String,
        val backing: java.math.BigInteger,
        val supply: java.math.BigInteger,
        val pendingDelegation: java.math.BigInteger = java.math.BigInteger.ZERO,
        val pendingUndelegation: java.math.BigInteger = java.math.BigInteger.ZERO,
        val delegation: java.math.BigInteger = backing - pendingDelegation + pendingUndelegation,
        val rewards: java.math.BigInteger = java.math.BigInteger.ZERO,
        val rate: BigDecimal = if (supply.signum() == 0) BigDecimal.ONE else BigDecimal(backing).divide(BigDecimal(supply), 18, java.math.RoundingMode.DOWN),
        /** The rate at the last epoch end (book.epoch_rate): what a Groundworks vote weighs at. */
        val epochRate: BigDecimal = rate,
        val status: String = PrivacyChainReads.BOND_STATUS_BONDED,
        val jailed: Boolean = false,
        val tombstoned: Boolean = false,
        val delegatable: Boolean = true,
        val refusal: String = "",
        val moniker: String = "",
        /** x/staking's commission rate, a fraction (0.10 for 10%). */
        val commission: Double = 0.0,
        /** x/staking's bonded tokens (the validator's whole stake, not the module's). */
        val tokens: java.math.BigInteger = java.math.BigInteger.ZERO,
        val redelegations: Map<String, RedelegationLoad> = emptyMap(),
        val scale: Long = 1L,
    ) {
        val removed: Boolean get() = status.isEmpty()
        val bonded: Boolean get() = status == PrivacyChainReads.BOND_STATUS_BONDED

        /**
         * Whether a move out of here leaves the queue first (8.7 step 3): no
         * slash can reach the stake (x/staking unbonded or removed it, or the
         * bonded part D - U is nothing). Otherwise the value leaves the queue
         * and the bonded stake pro rata.
         */
        val queueFirst: Boolean get() = removed || status == PrivacyChainReads.BOND_STATUS_UNBONDED || delegation <= pendingUndelegation

        /** The queue a move draws on: P, and W, which a move withdraws into it first. */
        val queue: java.math.BigInteger get() = pendingDelegation + rewards
    }

    companion object {
        const val BOND_STATUS_BONDED = "BOND_STATUS_BONDED"
        const val BOND_STATUS_UNBONDED = "BOND_STATUS_UNBONDED"
        /** UnbondStatus UNBOND_STATUS_MATURED. */
        const val UNBOND_MATURED = 2
    }

    /** RedelegationLoad: the pair's x/staking record, its [entries] and [countedEntries] (those of positive height). */
    data class RedelegationLoad(val entries: Long, val countedEntries: Long)

    /** Query/Validators, every page, read at one [height]. */
    data class ValidatorList(val height: Long, val validators: List<ValidatorQuote>) {
        private val byOperator = validators.associateBy { it.validator }

        operator fun get(valoper: String): ValidatorQuote? = byOperator[valoper]

        /** [valoper]'s entry; a validator the list does not carry has no book and no x/staking record. */
        fun of(valoper: String): ValidatorQuote = byOperator[valoper] ?: throw IllegalStateException("the chain lists no validator $valoper")

        /** x/staking's bonded tokens, every bonded validator's: what the staking emission is shared over. */
        val bondedTokens: java.math.BigInteger get() = validators.filter { it.bonded }.fold(java.math.BigInteger.ZERO) { acc, v -> acc + v.tokens }
    }

    fun personhoodParams(): PersonhoodParams
    fun leaseBounds(): LeaseBounds
    fun ballotInputs(proposalId: Long = 0, optionId: Long = 0): BallotInputs
    fun epochNumber(): Long
    fun snapshot(proposalId: Long): Snapshot
    /** Every Groundworks vote (chain-wide: a wallet finds its own by its notes' tags). */
    fun groundworksVotes(): List<GroundworksVote>
    /** x/shieldedstaking params.min_position: the least weight (uerth) a Groundworks vote carries. */
    fun minGroundworksVote(): Long = 1_000_000
    /** The Groundworks fund's options a split may name now (not removed); null: unknown. */
    fun groundworksOptions(): Set<Long>? = null
    /** x/shieldedstaking Query/StakeNullifierTree{start, limit} (at most 1000 a page). */
    fun stakeNullifierTree(start: Long, limit: Int): NfTreePage
    /** x/shieldedstaking Query/DebtTree{start, limit} (at most 1000 a page). */
    fun debtTree(start: Long, limit: Int): DebtTreePage
    /**
     * x/shieldedstaking Query/Validators, every page at one height: what
     * every staking quote reads. Never a query about one validator (asked
     * shortly before a public msg, it would tie the asking IP to that intent).
     */
    fun validators(): ValidatorList
    /** x/shieldedstaking params.min_delegation (uerth, and the least derth one may credit). */
    fun minDelegation(): Long

    /**
     * About when an undelegation booked in [epoch] is paid, from chain-wide
     * timing alone (the current epoch, epoch length, x/staking's unbonding
     * time): never a query about this wallet's undelegation. Null: unknown.
     */
    fun unbondDueBy(epoch: Long): Long? = null

    /**
     * x/shieldedstaking Query/VintageInfo (v1.3.0): null when the chain has
     * no vintages (before the upgrade: every stake note is the unsuffixed
     * derth/<valoper>, every msg names vintage 0). A read that fails throws.
     */
    fun vintageInfo(): VintageInfo? = null

    /**
     * x/shieldedstaking Query/VintageBooks, every page: every validator's
     * live, retiring and retired vintages. Read whole, so that nothing asked
     * names a validator this wallet holds (Query/Vintages, for explorers,
     * does). Null on a chain without vintages; a read that fails throws.
     */
    fun vintageBooks(): VintageBooks? = null

    /** When the current epoch ends (Query/Epoch end_time, unix seconds): when a retiring vintage is booked. Null: unknown. */
    fun epochEndsAt(): Long? = null
}
