package network.erth.wallet.privacy.chain

import network.erth.wallet.chain.EarthRest
import network.erth.wallet.chain.TxUnconfirmedException
import network.erth.wallet.chain.Fees
import network.erth.wallet.privacy.tx.PrivateChain
import network.erth.wallet.privacy.tx.TxResult
import network.erth.wallet.privacy.tx.UnsignedTx
import network.erth.wallet.privacy.zk.Fr
import okio.ByteString.Companion.decodeBase64
import org.json.JSONObject
import java.io.IOException
import java.math.BigDecimal
import java.text.SimpleDateFormat
import java.util.Locale
import java.util.TimeZone

/**
 * The chain's public, per-nothing state the private msgs are built from:
 * params, ballot inputs, epochs, snapshots, Groundworks votes. Nothing here takes a
 * note, a nullifier or an identity of this wallet.
 */
object PrivacyQueries {

    private fun get(path: String): JSONObject {
        val (code, body) = EarthRest.get(path)
        if (code !in 200..299) throw IOException("$path: $code ${body.take(200)}")
        return JSONObject(body)
    }

    private fun field(b64: String): Fr {
        val raw = b64.decodeBase64()?.toByteArray() ?: ByteArray(0)
        return if (raw.isEmpty()) Fr.ZERO else Fr.fromBytes(raw)
    }

    private fun JSONObject.long(k: String): Long = network.erth.wallet.privacy.Amounts.parseU64(optString(k, "0").ifEmpty { "0" }) ?: 0L

    /** x/shielded params.min_fee (uerth). */
    /** x/assembly's open removal ballots (public; every one, nothing asked about us). */
    data class RemovalBallot(val optionId: Long, val ballotId: Long, val openedAt: Long, val closesAt: Long, val yes: Long, val no: Long)

    fun removalBallots(): List<RemovalBallot> {
        val a = get("/earth/assembly/v1/removal_ballots").optJSONArray("ballots") ?: return emptyList()
        return (0 until a.length()).map { i ->
            val b = a.getJSONObject(i)
            val t = b.optJSONObject("tally") ?: JSONObject()
            RemovalBallot(b.long("option_id"), b.long("ballot_id"), b.long("opened_at"), b.long("closes_at"), t.long("yes"), t.long("no"))
        }
    }

    /**
     * LP share supply of [poolId] (bank supply of dexlp/<id>): the
     * denominator a deposit's shares are priced by. Private shares are held
     * by the shielded pool's module account, so they count here too.
     */
    fun lpShareSupply(poolId: Long): java.math.BigInteger =
        // A missing or unreadable amount is a failed read, not a zero supply:
        // zero prices a deposit with no bound at all.
        get("/cosmos/bank/v1beta1/supply/by_denom?denom=dexlp/$poolId").optJSONObject("amount")?.optString("amount")
            ?.toBigIntegerOrNull()?.takeIf { it.signum() >= 0 } ?: throw IOException("the node did not say pool $poolId's share supply")

    fun shieldedMinFee(): Long = get("/earth/shielded/v1/params").getJSONObject("params").optString("min_fee", "1000").let {
        network.erth.wallet.privacy.Amounts.parseU64(it) ?: throw IOException("x/shielded min_fee $it is not a fee")
    }

    /** x/shielded params.max_actions_per_bundle (default 16), bounded to [2, 64] whatever the node says. */
    fun maxActionsPerBundle(): Int =
        get("/earth/shielded/v1/params").getJSONObject("params").optString("max_actions_per_bundle", "16").toIntOrNull()
            ?.takeIf { it >= 2 }?.coerceAtMost(MAX_ACTIONS_BOUND) ?: 16

    /** The most actions the wallet lays out in one bundle, whatever the node's param says. */
    const val MAX_ACTIONS_BOUND = 64

    data class PersonhoodParams(
        val caretakerVoteSeconds: Long,
        val identityRootWindowSeconds: Long,
        val registrationValiditySeconds: Long,
        val handleLeaseSeconds: Long = network.erth.wallet.privacy.handles.Handles.DEFAULT_LEASE_SECONDS,
        val handleRenewalSeconds: Long = network.erth.wallet.privacy.handles.Handles.DEFAULT_RENEWAL_SECONDS,
        /** current_date_max_skew_seconds (0: the node did not say). */
        val currentDateMaxSkewSeconds: Long = 0,
    )

    fun personhoodParams(): PersonhoodParams {
        val p = get("/earth/personhood/v1/params").getJSONObject("params")
        // Every duration at most Handles.MAX_AHEAD_SECONDS, so
        // no sum of it with a time can overflow (a node's 2^63 lease is not one).
        val max = network.erth.wallet.privacy.handles.Handles.MAX_AHEAD_SECONDS
        return PersonhoodParams(
            // Zero falls back to the chain's defaults (365 days; 30 days for the renewal period).
            caretakerVoteSeconds = (p.long("caretaker_vote_seconds").takeIf { it > 0 } ?: 365L * 86_400).coerceAtMost(max),
            identityRootWindowSeconds = (p.long("identity_root_window_seconds").takeIf { it > 0 } ?: 3_600).coerceAtMost(max),
            registrationValiditySeconds = p.long("registration_validity_seconds"),
            handleLeaseSeconds = (p.long("handle_lease_seconds").takeIf { it > 0 } ?: network.erth.wallet.privacy.handles.Handles.DEFAULT_LEASE_SECONDS).coerceAtMost(max),
            handleRenewalSeconds = (p.long("handle_renewal_seconds").takeIf { it > 0 } ?: network.erth.wallet.privacy.handles.Handles.DEFAULT_RENEWAL_SECONDS).coerceAtMost(max),
            currentDateMaxSkewSeconds = p.long("current_date_max_skew_seconds").coerceIn(0, max),
        )
    }

    /**
     * x/personhood Query/LeaseBounds: what every predecessor bound is
     * computed from (never Params). int64 fields arrive as JSON strings; a
     * bound may in principle be negative (a chain younger than its lease).
     */
    fun leaseBounds(): network.erth.wallet.privacy.PrivacyChainReads.LeaseBounds {
        val j = get("/earth/personhood/v1/lease_bounds")
        fun i64(k: String): Long = j.optString(k, "0").ifEmpty { "0" }.toLongOrNull() ?: throw IOException("lease_bounds $k is not an int64")
        return network.erth.wallet.privacy.PrivacyChainReads.LeaseBounds(
            blockTime = i64("block_time"),
            activationMarginSeconds = i64("activation_margin_seconds"),
            handleLeaseSeconds = i64("handle_lease_seconds"),
            handleClaimBound = i64("handle_claim_bound"),
            caretakerLeaseSeconds = i64("caretaker_lease_seconds"),
            caretakerCastBound = i64("caretaker_cast_bound"),
            caretakerLeaseHoldUntil = i64("caretaker_lease_hold_until"),
            claimEarliestDay = i64("claim_earliest_day"),
        )
    }

    /** x/assembly BallotInputs: the membership statement of a proposal's current round or an option's removal ballot. */
    data class BallotInputs(
        val scope: Fr,
        val excludedDsc: Fr,
        val excludedCountry: Fr,
        val maxActivation: Long,
        val round: Long,
        val ballotId: Long,
        /** max_predecessor (7): the double-vote bound; max_activation is no bound for ballots. */
        val maxPredecessor: Long,
    )

    fun ballotInputs(proposalId: Long = 0, optionId: Long = 0): BallotInputs {
        val q = if (proposalId != 0L) "proposal_id=$proposalId" else "option_id=$optionId"
        val j = get("/earth/assembly/v1/ballot_inputs?$q")
        return BallotInputs(
            scope = field(j.optString("scope")),
            excludedDsc = field(j.optString("excluded_dsc")),
            excludedCountry = field(j.optString("excluded_country")),
            maxActivation = j.long("max_activation"),
            round = j.long("round"),
            ballotId = j.long("ballot_id"),
            // 0 when absent, which only a fresh registrant meets (never a
            // vote the chain refuses).
            maxPredecessor = j.long("max_predecessor"),
        )
    }

    /**
     * One page of the handle directory (Query/Handles: handles after
     * [start], in order; next "" when exhausted). Only HandleDirectory calls
     * this, from the first page to the last: never a lookup of one handle.
     */
    fun handlesPage(start: String, limit: Int): network.erth.wallet.privacy.handles.HandleDirectory.Page {
        val q = "start=" + java.net.URLEncoder.encode(start, "UTF-8") + "&limit=${limit.coerceIn(1, 1000)}"
        val j = get("/earth/personhood/v1/handles?$q")
        val a = j.optJSONArray("handles")
        val hs = (0 until (a?.length() ?: 0)).map { i ->
            val h = a!!.getJSONObject(i)
            network.erth.wallet.privacy.handles.HandleEntry(
                handle = h.optString("handle"), address = h.optString("address"), status = h.optString("status"),
                expiresAt = h.long("expires_at"), renewalUntil = h.long("renewal_until"),
                owner = network.erth.wallet.privacy.handles.Handles.owner(h.optString("owner")),
            )
        }
        return network.erth.wallet.privacy.handles.HandleDirectory.Page(hs, j.optString("next"))
    }

    /**
     * The app's one directory (cached; see HandleDirectory): the privacy
     * backend's whole-directory stream first, the chain's own pages to fall
     * back on and to check an entry against before money moves on it.
     */
    val handles: network.erth.wallet.privacy.handles.HandleDirectory by lazy {
        val indexer = network.erth.wallet.privacy.sync.HttpPrivacyIndexer(network.erth.wallet.Constants.EARTH_API_URL)
        network.erth.wallet.privacy.handles.HandleDirectory(::handlesPage, { from, limit -> indexer.handles(from, limit) },
            // An http own node: the node's pages alone never resolve a payment.
            requireBackend = { network.erth.wallet.chain.NodeConfig.isCleartext(network.erth.wallet.chain.NodeConfig.current.lcd) })
    }

    data class Epoch(val number: Long, val startTime: Long, val endTime: Long)

    fun epoch(): Epoch = get("/earth/shieldedstaking/v1/epoch").getJSONObject("epoch").let {
        Epoch(it.long("number"), it.long("start_time"), it.long("end_time"))
    }

    data class Snapshot(
        val proposalId: Long,
        val root: Fr,
        val treeSize: Long,
        val height: Long = 0,
        /** rate_v (ERTH per derth) per validator at the snapshot. */
        val rates: Map<String, BigDecimal> = emptyMap(),
        /** The stake nullifier tree's root and size (sentinel included) then; null: a snapshot from before stake votes stopped spending. */
        val nfRoot: Fr? = null,
        val nfSize: Long = 0,
    )

    fun snapshot(proposalId: Long): Snapshot = get("/earth/shieldedstaking/v1/snapshots/$proposalId").getJSONObject("snapshot").let {
        val vs = it.optJSONArray("validators")
        val rates = HashMap<String, BigDecimal>()
        for (i in 0 until (vs?.length() ?: 0)) {
            val v = vs!!.getJSONObject(i)
            v.optString("rate").toBigDecimalOrNull()?.let { r -> rates[v.optString("validator")] = r }
        }
        val nfRoot = it.optString("nf_root").decodeBase64()?.toByteArray()?.takeIf { b -> b.isNotEmpty() }?.let { b -> Fr.fromBytes(b) }
        Snapshot(proposalId, field(it.getString("root")), it.long("tree_size"), it.long("height"), rates, nfRoot, it.long("nf_size"))
    }

    /** Query/StakeNullifierTree: up to [limit] (at most 1000) values from leaf start+1, in insertion order, and the tree's size. */
    data class NfTreePage(val values: List<Fr>, val size: Long)

    fun stakeNullifierTree(start: Long, limit: Int): NfTreePage {
        val j = get("/earth/shieldedstaking/v1/stake_nullifier_tree?start=$start&limit=${limit.coerceIn(1, 1000)}")
        val a = j.optJSONArray("values")
        val values = (0 until (a?.length() ?: 0)).map { i ->
            val raw = a!!.getString(i).decodeBase64()?.toByteArray() ?: throw IOException("stake nullifier ${start + 1 + i} is not base64")
            Fr.fromBytes(raw)
        }
        return NfTreePage(values.take(1000), j.long("size"))
    }

    /** Query/DebtTree: up to [limit] (at most 1000) rows from leaf start+1, the tree's size and root, the label window and clear_before. */
    fun debtTree(start: Long, limit: Int): network.erth.wallet.privacy.PrivacyChainReads.DebtTreePage {
        val j = get("/earth/shieldedstaking/v1/debt_tree?start=$start&limit=${limit.coerceIn(1, 1000)}")
        val a = j.optJSONArray("rows")
        val rows = (0 until (a?.length() ?: 0)).map { i ->
            val r = a!!.getJSONObject(i)
            val key = r.optString("key").decodeBase64()?.toByteArray()?.takeIf { it.size == 32 } ?: throw IOException("debt row ${start + 1 + i}: key is not 32 bytes")
            val retained = network.erth.wallet.privacy.Amounts.parseU64(r.optString("retained", "0").ifEmpty { "0" }) ?: throw IOException("debt row ${start + 1 + i}: retained")
            Fr.fromBytes(key) to retained
        }
        val root = j.optString("root").decodeBase64()?.toByteArray()?.takeIf { it.size == 32 }?.let { Fr.fromBytes(it) }
            ?: throw IOException("debt_tree: no root")
        return network.erth.wallet.privacy.PrivacyChainReads.DebtTreePage(rows.take(1000), j.long("size"), root, j.long("window_seconds"), j.long("clear_before"))
    }

    /** shieldedstaking params.min_delegation (uerth). */
    fun minDelegation(): Long = get("/earth/shieldedstaking/v1/params").getJSONObject("params").long("min_delegation")

    /**
     * The last validator list read ([validators]): what pickers, monikers
     * and stake values show between reads. Null until the first.
     */
    @Volatile
    var cachedValidators: network.erth.wallet.privacy.PrivacyChainReads.ValidatorList? = null
        private set

    /**
     * Query/Validators, every page at one height (ValidatorPages), kept as
     * [cachedValidators]. Read with every sync and every quote; the only
     * read of a validator's book, status or redelegations the app makes.
     */
    fun validators(): network.erth.wallet.privacy.PrivacyChainReads.ValidatorList =
        ValidatorPages.readAll(::validatorsPage).also { cachedValidators = it }

    private fun validatorsPage(key: String, height: Long?): ValidatorPages.Page? {
        val path = "/earth/shieldedstaking/v1/validators?pagination.limit=${ValidatorPages.PAGE_LIMIT}" +
            if (key.isEmpty()) "" else "&pagination.key=" + java.net.URLEncoder.encode(key, "UTF-8")
        if (height == null) return ValidatorPages.parse(get(path))
        val (code, body, echo) = EarthRest.getAtEcho(path, height)
        // Not served at that height (pruned, or a node behind it): read again.
        if (code !in 200..299 || (echo != null && echo != height)) return null
        return ValidatorPages.parse(JSONObject(body))
    }

    /** shieldedstaking params.epoch_seconds and x/staking params.unbonding_time, in seconds. */
    data class StakingTiming(val epochSeconds: Long, val unbondingSeconds: Long)

    /**
     * Chain-wide timing, the same answer for everyone: with [epoch] it says
     * when every epoch's unbond notes mature, so the wallet never has to ask
     * the node about the (validator, epoch) records it holds.
     */
    fun stakingTiming(): StakingTiming {
        val epochSeconds = get("/earth/shieldedstaking/v1/params").getJSONObject("params").long("epoch_seconds").takeIf { it > 0 } ?: 86_400
        val unbonding = get("/cosmos/staking/v1beta1/params").getJSONObject("params").optString("unbonding_time", "1814400s")
        return StakingTiming(minOf(epochSeconds, MAX_DURATION_S), durationSeconds(unbonding) ?: throw IOException("unbonding_time $unbonding is not a duration"))
    }

    /** The longest chain duration the wallet takes (100 years): longer is refused or clamped, never wrapped. */
    const val MAX_DURATION_S = 100L * 365 * 86_400

    /** A protobuf JSON duration ("1814400s", "0.5s") in whole seconds, null unless finite, non-negative and at most [MAX_DURATION_S]. */
    fun durationSeconds(d: String): Long? {
        val v = d.removeSuffix("s").toBigDecimalOrNull() ?: return null
        if (v.signum() < 0 || v > java.math.BigDecimal.valueOf(MAX_DURATION_S)) return null
        return v.toLong()
    }

    data class GroundworksVote(
        val id: Long,
        val validator: String,
        val derth: Long,
        /** derth x the validator's epoch rate (0 when a reset made it stale). */
        val weight: Long,
        val tag: Fr,
        val splits: Map<Long, Long>,
        /** Moved-in derth voting pending, counted from [maturesAt] (unix seconds). */
        val pending: Long = 0,
        val maturesAt: Long = 0,
        /** The voting note's vintage (YYYYMM; 0 before v1.3.0). */
        val vintage: Int = 0,
    )

    /** x/shieldedstaking params.min_position (uerth): the least weight a Groundworks vote carries. */
    fun minGroundworksVote(): Long =
        get("/earth/shieldedstaking/v1/params").getJSONObject("params").let { if (it.has("min_position")) it.long("min_position") else 1_000_000 }

    /** The Groundworks fund's options a split may name now: every option not removed. */
    fun groundworksOptions(): Set<Long> {
        val out = HashSet<Long>()
        val keys = HashSet<String>()
        var key: String? = null
        do {
            // Capped: a node serving new keys forever is not followed.
            if (keys.size >= 10_000) throw IOException("the node's listing does not end")
            val j = get("/earth/allocation/v1/options/STREAM_ID_GROUNDWORKS" + (key?.let { "?pagination.key=" + java.net.URLEncoder.encode(it, "UTF-8") } ?: ""))
            val a = j.optJSONArray("options")
            for (i in 0 until (a?.length() ?: 0)) a!!.getJSONObject(i).let { if (!it.optBoolean("removed")) out.add(it.long("id")) }
            key = j.optJSONObject("pagination")?.optString("next_key")?.takeIf { it.isNotEmpty() && it != "null" }
            if (key != null && !keys.add(key)) throw IOException("the node's options listing repeats a page")
        } while (key != null)
        return out
    }

    /** Query/VintageInfo: the vintage clock; null when the node has no such query (a chain before v1.3.0: 404 or 501). */
    fun vintageInfo(): network.erth.wallet.privacy.PrivacyChainReads.VintageInfo? {
        val path = "/earth/shieldedstaking/v1/vintage_info"
        val (code, body) = EarthRest.get(path)
        if (code == 404 || code == 501) return null
        if (code !in 200..299) throw IOException("$path: $code ${body.take(200)}")
        val j = JSONObject(body)
        return network.erth.wallet.privacy.PrivacyChainReads.VintageInfo(month(j, "current_vintage"), month(j, "base_vintage"), i64(j, "next_retirement"))
    }

    /**
     * Query/VintageBooks, every page (by next_key, at most
     * [MAX_VINTAGE_PAGES]): every validator's vintages, read whole so that
     * no query names a validator. Null when the node has no such query (a
     * chain before v1.3.0: 404 or 501). The clock is the first page's.
     */
    fun vintageBooks(): network.erth.wallet.privacy.PrivacyChainReads.VintageBooks? {
        val base = "/earth/shieldedstaking/v1/vintage_books"
        repeat(4) {
            val entries = ArrayList<network.erth.wallet.privacy.PrivacyChainReads.VintageBookEntry>()
            val seen = HashSet<Pair<String, Int>>()
            var info: network.erth.wallet.privacy.PrivacyChainReads.VintageInfo? = null
            val keys = HashSet<String>()
            var key: String? = null
            var restart = false
            do {
                val (code, body) = EarthRest.get(base + (key?.let { "?pagination.key=" + java.net.URLEncoder.encode(it, "UTF-8") } ?: ""))
                if (info == null && (code == 404 || code == 501)) return null
                if (code !in 200..299) throw IOException("$base: $code ${body.take(200)}")
                val j = JSONObject(body)
                val pageInfo = network.erth.wallet.privacy.PrivacyChainReads.VintageInfo(
                    month(j, "current_vintage"), month(j, "base_vintage"), i64(j, "next_retirement"),
                )
                if (info == null) {
                    info = pageInfo
                } else if (info != pageInfo) {
                    restart = true
                    break
                }
                // Each (validator, vintage) once (the first served): a page repeated by a proxy adds nothing.
                j.optJSONArray("entries")?.let { a -> for (i in 0 until a.length()) bookEntry(a.getJSONObject(i)).let { if (seen.add(it.validator to it.vintage)) entries.add(it) } }
                key = j.optJSONObject("pagination")?.optString("next_key")?.takeIf { it.isNotEmpty() && it != "null" }
                if (key != null && (!keys.add(key) || keys.size >= MAX_VINTAGE_PAGES)) throw IOException("the node's vintage books do not end")
            } while (key != null)
            if (!restart) return network.erth.wallet.privacy.PrivacyChainReads.VintageBooks(info!!, entries)
        }
        throw IOException("the node's vintage clock kept changing")
    }

    /** At most this many pages of the vintage books (100 entries each). */
    const val MAX_VINTAGE_PAGES = 1_000

    private fun month(o: JSONObject, k: String): Int = o.long(k).takeIf { it <= Int.MAX_VALUE && network.erth.wallet.privacy.Vintages.valid(it.toInt()) }?.toInt()
        ?: throw IOException("vintages: $k ${o.optString(k)} is not a month")

    internal fun bookEntry(o: JSONObject): network.erth.wallet.privacy.PrivacyChainReads.VintageBookEntry {
        val state = o.optString("state")
        if (state !in setOf(
                network.erth.wallet.privacy.PrivacyChainReads.VintageBookEntry.LIVE,
                network.erth.wallet.privacy.PrivacyChainReads.VintageBookEntry.RETIRING,
                network.erth.wallet.privacy.PrivacyChainReads.VintageBookEntry.RETIRED,
            )
        ) throw IOException("vintage state $state")
        val expected = i64(o, "expected_completion").coerceAtLeast(0)
        val retired = if (state == network.erth.wallet.privacy.PrivacyChainReads.VintageBookEntry.RETIRED) {
            retiredVintage(o.optJSONObject("retired") ?: throw IOException("a retired vintage without its state"), o.optJSONObject("record"), o.optString("denom"), expected)
        } else null
        return network.erth.wallet.privacy.PrivacyChainReads.VintageBookEntry(
            validator = o.optString("validator"), vintage = month(o, "vintage"), denom = o.optString("denom"), state = state,
            supply = if (o.isNull("supply")) java.math.BigInteger.ZERO else bigInt(o.optString("supply")), retiresAt = i64(o, "retires_at"), retired = retired, expectedCompletion = expected,
            scale = i64(o, "scale").coerceAtLeast(1L),
        )
    }

    private fun i64(o: JSONObject, k: String): Long = o.optString(k, "0").ifEmpty { "0" }.toLongOrNull() ?: throw IOException("$k is not an int64")

    private fun bigInt(s: String): java.math.BigInteger =
        s.ifEmpty { "0" }.toBigIntegerOrNull()?.takeIf { it.signum() >= 0 } ?: throw IOException("$s is not an amount")

    private fun retiredVintage(v: JSONObject, r: JSONObject?, denom: String, expected: Long): network.erth.wallet.privacy.PrivacyChainReads.RetiredVintage {
        val m = month(v, "vintage")
        val status = when (r?.optString("status")) {
            null -> 0
            "UNBOND_STATUS_MATURED", "2" -> network.erth.wallet.privacy.PrivacyChainReads.UNBOND_MATURED
            "UNBOND_STATUS_UNBONDING", "1" -> 1
            else -> 0
        }
        return network.erth.wallet.privacy.PrivacyChainReads.RetiredVintage(
            validator = v.optString("validator"), vintage = m, denom = denom,
            supply = bigInt(v.optString("supply")), value = bigInt(v.optString("value")),
            remainingSupply = bigInt(v.optString("remaining_supply")), remainingValue = bigInt(v.optString("remaining_value")),
            epoch = v.long("epoch"), retiredAt = i64(v, "retired_at"),
            hasRecord = r != null, recordStatus = status,
            // Unix nanoseconds.
            completionTime = r?.let { i64(it, "completion_time") / 1_000_000_000 }?.coerceAtLeast(0) ?: 0,
            expectedCompletion = expected,
        )
    }

    /** Every Groundworks vote (public); the wallet finds its own by its notes' tags. */
    fun groundworksVotes(): List<GroundworksVote> {
        // Each id once (the first served): a page repeated by a proxy or a
        // node must not count a vote twice.
        val out = ArrayList<GroundworksVote>()
        val seen = HashSet<Long>()
        val keys = HashSet<String>()
        var key: String? = null
        do {
            // Capped: a node serving new keys forever is not followed.
            if (keys.size >= 10_000) throw IOException("the node's listing does not end")
            val j = get("/earth/shieldedstaking/v1/groundworks_votes" + (key?.let { "?pagination.key=" + java.net.URLEncoder.encode(it, "UTF-8") } ?: ""))
            val a = j.optJSONArray("votes")
            if (a != null) for (i in 0 until a.length()) {
                val v = a.getJSONObject(i)
                if (!seen.add(v.long("id"))) continue
                val splits = v.optJSONArray("splits")
                out.add(
                    GroundworksVote(
                        id = v.long("id"), validator = v.optString("validator"), derth = v.long("derth"), weight = v.long("weight"),
                        tag = field(v.optString("tag")),
                        pending = v.long("pending"),
                        maturesAt = v.long("matures_at").coerceAtLeast(0),
                        vintage = v.long("vintage").takeIf { it in 0..Int.MAX_VALUE }?.toInt() ?: 0,
                        splits = (0 until (splits?.length() ?: 0)).associate { s ->
                            splits!!.getJSONObject(s).let { it.long("option_id") to it.long("percent") }
                        },
                    ),
                )
            }
            key = j.optJSONObject("pagination")?.optString("next_key")?.takeIf { it.isNotEmpty() && it != "null" }
            if (key != null && !keys.add(key)) throw IOException("the node's groundworks votes listing repeats a page")
        } while (key != null)
        return out
    }
}

/** [PrivateChain] over the LCD. */
object RestPrivateChain : PrivateChain {
    override fun simulate(tx: ByteArray): Long = UnsignedTx.simulate(tx)

    override fun broadcast(tx: ByteArray, accepted: (hash: String) -> Unit): TxResult {
        val hash = UnsignedTx.submit(tx)
        accepted(hash)
        // CheckTx took it, so nothing that fails from here says it was not
        // sent. A dropped connection while waiting is answered by asking for
        // the hash again; still unanswered, the outcome is unknown
        // (TxUnconfirmedException): the spent notes stay marked until
        // WalletSync.releaseStalePending settles the hash, so no retry can
        // spend them twice.
        repeat(COMMIT_POLLS) { i ->
            val r = try { this.tx(hash) } catch (e: Exception) { null }
            if (r != null) {
                if (r.code != 0) throw IOException("tx failed (code ${r.code}): ${r.log}")
                return r
            }
            if (i < COMMIT_POLLS - 1) Thread.sleep(COMMIT_POLL_MS)
        }
        throw TxUnconfirmedException(hash)
    }

    private const val COMMIT_POLLS = 20
    private const val COMMIT_POLL_MS = 800L

    override fun tx(hash: String): TxResult? {
        val (code, _) = EarthRest.get("/cosmos/tx/v1beta1/txs/$hash")
        if (code == 404 || code == 400) return null
        return fetch(hash)
    }

    override fun gasPrice(): BigDecimal {
        Fees.prime()
        return Fees.price()
    }

    override fun minFee(): Long = PrivacyQueries.shieldedMinFee()

    override fun maxActionsPerBundle(): Int = PrivacyQueries.maxActionsPerBundle()

    override fun tipHeight(): Long = LcdChainRoots.latestHeight() ?: throw IOException("the node did not say its latest height")

    /** RFC 3339 block time to unix seconds (java.time needs API 26; minSdk is 24). */
    internal fun parseTime(ts: String): Long = runCatching {
        val f = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss", Locale.US).apply { timeZone = TimeZone.getTimeZone("UTC") }
        f.parse(ts.take(19))!!.time / 1000
    }.getOrDefault(0L)

    /** A committed tx's height, block time and events. */
    fun fetch(hash: String): TxResult {
        val (code, body) = EarthRest.get("/cosmos/tx/v1beta1/txs/$hash")
        if (code !in 200..299) throw IOException("tx $hash: $code")
        val tr = JSONObject(body).getJSONObject("tx_response")
        val events = ArrayList<Pair<String, Map<String, String>>>()
        tr.optJSONArray("events")?.let { a ->
            for (i in 0 until a.length()) {
                val e = a.getJSONObject(i)
                val attrs = e.optJSONArray("attributes")
                events.add(e.getString("type") to (0 until (attrs?.length() ?: 0)).associate { k ->
                    attrs!!.getJSONObject(k).let { it.optString("key") to it.optString("value") }
                })
            }
        }
        return TxResult(
            hash = hash,
            height = tr.optString("height", "0").toLong(),
            time = parseTime(tr.optString("timestamp")),
            events = events,
            code = tr.optInt("code", 0),
            log = tr.optString("raw_log"),
            codespace = tr.optString("codespace"),
        )
    }
}

/**
 * The chain's own view of the three trees (LCD), against which every root
 * the indexer served is checked before the wallet builds anything on it
 * (WalletSync.verifyRoots; PRIVACY_FORMATS §18 says what this trusts). The
 * identity and stake trees are read at the height the indexer's root is
 * from (`x-cosmos-block-height`), pinned only when the node echoes exactly
 * that height; otherwise (a pruned height, another height echoed) the
 * latest state is read and marked unpinned, which can verify equal trees
 * but never condemn different ones.
 */
object LcdChainRoots : network.erth.wallet.privacy.sync.ChainRoots {
    private fun json(code: Int, body: String, path: String): JSONObject {
        if (code !in 200..299) throw IOException("$path: $code ${body.take(200)}")
        return JSONObject(body)
    }

    private fun b64Field(s: String?): Fr? {
        val raw = s?.decodeBase64()?.toByteArray() ?: return null
        return if (raw.isEmpty()) null else Fr.fromBytes(raw)
    }

    private fun at(path: String, height: Long?): JSONObject {
        if (height != null && height > 0) {
            val (code, body, echo) = EarthRest.getAtEcho(path, height)
            if (code in 200..299) return JSONObject(body).also { if (echo != height) it.put("_latest", true) }
        }
        val (code, body) = EarthRest.get(path)
        return json(code, body, path).put("_latest", true)
    }

    private fun size(j: JSONObject): Long =
        network.erth.wallet.privacy.Amounts.parseU64(j.optString("size", "0").ifEmpty { "0" }) ?: throw IOException("tree size ${j.optString("size").take(40)}")

    private fun spent(path: String): Boolean? = runCatching {
        val (code, body) = EarthRest.get(path)
        if (code !in 200..299) null else JSONObject(body).optBoolean("spent")
    }.getOrNull()

    override fun nullifierSpent(nf: Fr): Boolean? = spent("/earth/shielded/v1/nullifiers/${nf.toHex()}")

    override fun stakeNullifierSpent(nf: Fr): Boolean? = spent("/earth/shieldedstaking/v1/stake_nullifiers/${nf.toHex()}")

    override fun blockTime(height: Long): Long? = runCatching {
        val (code, body) = EarthRest.get("/cosmos/base/tendermint/v1beta1/blocks/$height")
        if (code !in 200..299) return@runCatching null
        val header = JSONObject(body).optJSONObject("block")?.optJSONObject("header") ?: return@runCatching null
        if (header.optString("height") != height.toString()) return@runCatching null
        RestPrivateChain.parseTime(header.optString("time")).takeIf { it > 0 }
    }.getOrNull()

    /** node_info's network and block 1's hash (the indexer's genesis key: its first 16 hex digits). */
    override fun chainIdentity(): network.erth.wallet.privacy.sync.ChainIdentity? = runCatching {
        val (code, body) = EarthRest.get("/cosmos/base/tendermint/v1beta1/node_info")
        if (code !in 200..299) return@runCatching null
        val net = JSONObject(body).optJSONObject("default_node_info")?.optString("network")?.takeIf { it.isNotEmpty() }
            ?: return@runCatching null
        val (bc, bb) = EarthRest.get("/cosmos/base/tendermint/v1beta1/blocks/1")
        val genesis = if (bc !in 200..299) null else JSONObject(bb).optJSONObject("block_id")?.optString("hash")
            ?.decodeBase64()?.toByteArray()?.takeIf { it.size == 32 }
            ?.joinToString("") { "%02x".format(it.toInt() and 0xff) }?.take(16)
        network.erth.wallet.privacy.sync.ChainIdentity(net, genesis)
    }.getOrNull()

    override fun latestHeight(): Long? = latestBlock()?.height

    override fun latestBlock(): network.erth.wallet.privacy.sync.ChainTip? = runCatching {
        val (code, body) = EarthRest.get("/cosmos/base/tendermint/v1beta1/blocks/latest")
        if (code !in 200..299) return@runCatching null
        val header = JSONObject(body).optJSONObject("block")?.optJSONObject("header") ?: return@runCatching null
        val height = header.optString("height").toLongOrNull()?.takeIf { it >= 0 } ?: return@runCatching null
        network.erth.wallet.privacy.sync.ChainTip(height, RestPrivateChain.parseTime(header.optString("time")).takeIf { it > 0 })
    }.getOrNull()

    /** x/shielded Query/Tree at [height] (pinned when the node echoes it). */
    override fun noteTree(height: Long?): network.erth.wallet.privacy.sync.TreeState? = runCatching {
        val j = at("/earth/shielded/v1/tree", height)
        val size = network.erth.wallet.privacy.Amounts.parseU64(j.optString("tree_size").ifEmpty { return@runCatching null }) ?: return@runCatching null
        network.erth.wallet.privacy.sync.TreeState(size, null, !j.has("_latest"))
    }.getOrNull()

    /**
     * x/shielded Query/Assets, every page, at most Denoms.MAX entries. The
     * caller learns an entry only if its id is the denom's own.
     */
    override fun assets(): List<Pair<String, Fr>>? = runCatching {
        val out = ArrayList<Pair<String, Fr>>()
        var key = ""
        while (out.size < network.erth.wallet.privacy.note.Denoms.MAX) {
            val q = "pagination.limit=500" + if (key.isEmpty()) "" else "&pagination.key=" + java.net.URLEncoder.encode(key, "UTF-8")
            val path = "/earth/shielded/v1/assets?$q"
            val (code, body) = EarthRest.get(path)
            val j = json(code, body, path)
            val a = j.optJSONArray("assets") ?: break
            for (i in 0 until a.length()) {
                if (out.size >= network.erth.wallet.privacy.note.Denoms.MAX) break
                val e = a.optJSONObject(i) ?: continue
                val id = runCatching { b64Field(e.optString("asset_id")) }.getOrNull() ?: continue
                out.add(e.optString("denom") to id)
            }
            val next = j.optJSONObject("pagination")?.optString("next_key").orEmpty()
            if (next.isEmpty() || next == "null" || next == key || a.length() == 0) break
            key = next
        }
        out
    }.getOrNull()

    /**
     * Every validator with a book or an x/staking record, from the
     * validator list read now (whole, as every sync reads it): asked only for
     * a stake note no held denom names, which a cached list from before its
     * validator existed would leave unnamed. At most Denoms.MAX; null when
     * the list cannot be read.
     */
    override fun validatorOperators(): List<String>? = runCatching {
        PrivacyQueries.validators().validators.map { it.validator }
            .take(network.erth.wallet.privacy.note.Denoms.MAX)
    }.getOrNull()

    /** A tx this wallet broadcast, by hash: 404 missing, a non-zero code failed. */
    override fun txStatus(hash: String): network.erth.wallet.privacy.sync.TxStatus? = runCatching {
        val (code, body) = EarthRest.get("/cosmos/tx/v1beta1/txs/$hash")
        when {
            code == 404 -> network.erth.wallet.privacy.sync.TxStatus.MISSING
            code !in 200..299 -> null
            else -> JSONObject(body).optJSONObject("tx_response")?.let {
                if (it.optInt("code", 0) == 0) network.erth.wallet.privacy.sync.TxStatus.COMMITTED else network.erth.wallet.privacy.sync.TxStatus.FAILED
            }
        }
    }.getOrNull()

    override fun noteRoot(root: Fr): network.erth.wallet.privacy.sync.NoteRootRecord? {
        val path = "/earth/shielded/v1/roots/${root.toHex()}"
        val (code, body) = EarthRest.get(path)
        val j = json(code, body, path)
        val rec = j.optJSONObject("record") ?: return null
        if (b64Field(rec.optString("root")) != root) return null
        val size = network.erth.wallet.privacy.Amounts.parseU64(rec.optString("tree_size", "0")) ?: throw IOException("$path: tree_size")
        val height = rec.optString("height").toLongOrNull()
        val expiresAt = if (j.has("expires_at")) j.optString("expires_at").toLongOrNull() else null
        return network.erth.wallet.privacy.sync.NoteRootRecord(j.optBoolean("valid"), size, height, expiresAt)
    }

    override fun identityTree(height: Long?): network.erth.wallet.privacy.sync.TreeState {
        val j = at("/earth/personhood/v1/identity_tree", height)
        return network.erth.wallet.privacy.sync.TreeState(
            size(j), b64Field(j.optString("latest_root")), !j.has("_latest"),
        )
    }

    override fun stakeTree(height: Long?): network.erth.wallet.privacy.sync.TreeState {
        val j = at("/earth/shieldedstaking/v1/stake_tree", height)
        return network.erth.wallet.privacy.sync.TreeState(
            size(j), b64Field(j.optString("root")), !j.has("_latest"),
        )
    }
}
