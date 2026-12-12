package network.erth.wallet.ui

import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.wrapContentWidth
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Modifier
import cosmos.gov.v1.WeightedVoteOption
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import network.erth.earth.proto.allocation.StreamId
import network.erth.wallet.chain.Allocation
import network.erth.wallet.chain.Assembly
import network.erth.wallet.chain.EarthTx
import network.erth.wallet.chain.Gov
import network.erth.wallet.chain.OptionText
import network.erth.wallet.privacy.Amounts
import network.erth.wallet.privacy.PrivacySession
import network.erth.wallet.privacy.PrivacyWallet
import network.erth.wallet.privacy.tx.PrivateMsgs
import network.erth.wallet.ui.components.LOADING
import network.erth.wallet.ui.components.LoadingDots
import network.erth.wallet.ui.components.formatUerth
import network.erth.wallet.ui.govern.AddCaretakerOptionScreen
import network.erth.wallet.ui.govern.AllocationEditSheet
import network.erth.wallet.ui.govern.AllocationScreen
import network.erth.wallet.ui.govern.GroundworksVoteControls
import network.erth.wallet.ui.govern.ProposalDetailScreen
import network.erth.wallet.ui.govern.ProposalsScreen
import network.erth.wallet.ui.govern.StreamDetailScreen
import network.erth.wallet.ui.navigation.EarthRoute
import network.erth.wallet.ui.tx.TxConfirmDetails
import network.erth.wallet.ui.tx.TxController

/**
 * The stake votes still to confirm on [proposalId] (one sheet each), and the
 * validators the user chose to vote in parts.
 */
internal data class StakeVoting(
    val proposalId: Long,
    val vote: Gov.Vote,
    val items: List<PrivacyWallet.StakeVoteItem>,
    val inParts: Set<String> = emptySet(),
)

/**
 * Votes all of this wallet's live stake in Groundworks with [split]
 * (empty: stops): one restake per validator and vintage, sent one after
 * the other on this one confirmation (PrivacyWallet.castGroundworks).
 */
private fun castGroundworks(env: EarthRouteEnv, split: Map<Long, Long>, action: String) {
    val validators = env.privacyState?.stake?.count { !it.retired && it.derth > 0 } ?: env.derthHeld.count { it.value > 0 }
    val options = env.allocationState?.capital?.options.orEmpty()
    env.tx.requestPrivate(
        details = TxConfirmDetails(
            action = action,
            msgTypeUrl = PrivateMsgs.RESTAKE,
            balanceUerth = 0L,
            amountLabel = if (split.isEmpty()) null else "Split",
            amountValue = split.entries.sortedByDescending { it.value }.joinToString(", ") { (id, pct) ->
                val name = options.firstOrNull { it.id == id }?.name ?: "Option $id"
                "$name $pct%"
            }.ifEmpty { null },
            recipient = if (validators == 1) "At least 1 transaction" else "At least $validators transactions, one per validator",
            recipientLabel = "Sends",
        ),
        shieldedErth = env.loaded.shieldedErthUerth,
        run = { ctx ->
            PrivacySession.wallet(ctx).castGroundworks(split).lastOrNull()?.hash
                ?: throw IllegalStateException("Stake ERTH first: your stake is what votes.")
        },
    )
}

@Composable
internal fun EarthGovernRoute(route: EarthRoute, env: EarthRouteEnv) {
    val nav = env.nav
    val tx = env.tx
    val state = env.state
    val loaded = env.loaded
    val inset = env.inset
    val host = env.host
    val allocationState = env.allocationState
    val privacyState = env.privacyState

    when (route) {
        EarthRoute.Govern -> AllocationScreen(
            state = allocationState,
            registered = state?.registered,
            stakedUerth = env.privateStake.takeIf { state != null },
            onOpenStream = { nav.push(EarthRoute.Stream(it == StreamId.STREAM_ID_CARETAKER)) },
            onOpenProposals = { nav.push(EarthRoute.Proposals) },
            modifier = inset,
        )

        EarthRoute.AddCaretakerOption -> AddCaretakerOptionScreen(
            address = loaded.address,
            publicUerth = state?.balanceUerth,
            networkFee = TxController.DEFAULT_FEE_UERTH,
            onReview = { name, recipient, burn ->
                // Signed by the public account, which pays the burn; no registration asked.
                tx.request(
                    details = TxConfirmDetails(
                        action = "Add Caretaker option",
                        msgTypeUrl = Allocation.MSG_ADD_ADDRESS_OPTION_TYPE_URL,
                        balanceUerth = loaded.balanceUerth,
                        rows = listOf(
                            "Description" to OptionText.clean(name, 0),
                            "Pays to" to recipient,
                            "Burned" to "${formatUerth(burn)} ERTH, public",
                        ),
                    ),
                    // Back to the stream, which re-reads its options; only if still here.
                    onSuccess = { if (nav.current == EarthRoute.AddCaretakerOption) nav.pop() },
                    build = { ctx ->
                        listOf(EarthTx.anyOf(Allocation.MSG_ADD_ADDRESS_OPTION_TYPE_URL, Allocation.addCaretakerOption(walletAddress(ctx), name, recipient)))
                    },
                )
            },
            modifier = inset,
        )

        is EarthRoute.Stream -> {
            val id = if (route.human) {
                StreamId.STREAM_ID_CARETAKER
            } else {
                StreamId.STREAM_ID_GROUNDWORKS
            }
            StreamDetailScreen(
                title = if (route.human) "Caretaker Fund" else "Groundworks Fund",
                stream = if (route.human) allocationState?.human else allocationState?.capital,
                eligibility = when {
                    // Unread: the vote waits rather than saying "Register" to someone registered.
                    state == null -> LOADING
                    route.human && !loaded.registered ->
                        "Register to vote"
                    !route.human && env.privateStake <= 0 ->
                        "Stake ERTH to vote"
                    else -> null
                },
                onEdit = { host.editing = id },
                modifier = inset,
                onAddOption = if (route.human) { { nav.push(EarthRoute.AddCaretakerOption) } } else null,
                address = loaded.address,
                onClaim = { o, owed ->
                    tx.request(
                        details = TxConfirmDetails(
                            action = "Claim option payout",
                            msgTypeUrl = Allocation.MSG_CLAIM_ALLOCATION_TYPE_URL,
                            balanceUerth = loaded.balanceUerth,
                            rows = listOf(
                                "Option" to o.name,
                                "Amount" to "About ${formatUerth(owed)} ERTH",
                                "To" to OptionText.short(o.recipient),
                            ),
                        ),
                        build = { ctx -> listOf(EarthTx.anyOf(Allocation.MSG_CLAIM_ALLOCATION_TYPE_URL, Allocation.claim(walletAddress(ctx), id, o.id))) },
                    )
                },
                // Groundworks: every stake tx carries the split onto the note it
                // makes. Vote / Change, its lease, Renew when due, Stop.
                groundworks = if (route.human) null else {
                    {
                        LaunchedEffect(Unit) { env.privacy.refresh() }
                        // Only votes that count on the split chosen now: weight > 0 (not stale
                        // since a stream reset) or moved-in stake voting pending.
                        val countedVotes = privacyState?.groundworksVotes.orEmpty()
                            .filter { (it.weight > 0 || it.pending > 0) && it.split == privacyState?.groundworksSplit }
                        // Unread, the controls would offer "Vote" to a wallet already voting.
                        if (privacyState == null || state == null) {
                            LoadingDots(modifier = Modifier.fillMaxWidth().wrapContentWidth())
                        } else GroundworksVoteControls(
                            split = privacyState.groundworksSplit,
                            options = allocationState?.capital?.options.orEmpty(),
                            voting = if (!env.balancesVisible) null else {
                                Amounts.satSum(countedVotes) { env.derthValue(Amounts.satAdd(it.derth, it.pending), it.validator) } to
                                    Amounts.satSum(env.derthHeld.entries.toList()) { (d, v) -> env.derthValue(v, d) }
                            },
                            pendingUntil = countedVotes.filter { it.pending > 0 }.maxOfOrNull { it.maturesAt },
                            onVote = { host.editing = id },
                            onStop = { castGroundworks(env, emptyMap(), "Stop Groundworks vote") },
                        )
                    }
                },
            )
        }

        EarthRoute.Proposals -> ProposalsScreen(
            proposals = allocationState?.proposals,
            modifier = inset,
            onOpen = { nav.push(EarthRoute.ProposalDetail(it.id)) },
        )

        is EarthRoute.ProposalDetail -> ProposalDetailScreen(
            // Read from the list already loaded rather than fetched again:
            // the tally on it is the live one, and refetching one proposal
            // would put a spinner in front of data that is already here.
            proposal = allocationState?.proposals?.firstOrNull { it.id == route.id },
            modifier = inset,
            // The stake house weighs bonded ERTH and nothing else, so being a
            // verified human buys no say in it — and vice versa below. The two
            // are separate standings and a wallet can hold either, both or
            // neither.
            // The stake house: private stake votes. Every derth note in the
            // tree and unspent when voting opened proves so against that
            // snapshot without being spent (its weight rounded down to three
            // significant figures). Final:
            // a note votes once per proposal, and on every open proposal.
            eligibility = if (env.privateStake <= 0) "No private stake" else null,
            // The stake held now; only what was held when voting opened counts.
            stakeWeight = Amounts.satSum(env.derthHeld.entries.toList()) { (d, v) -> env.derthValue(v, d) }
                .takeIf { it > 0 }?.let { "${formatUerth(it)} ERTH" },
            onVote = { proposal, vote ->
                env.scope.launch {
                    // Every vote this wallet's stake takes: one per validator
                    // (its notes, up to two a vote). Each is its own confirm
                    // sheet and its own tx, sent on its tap.
                    val items = withContext(Dispatchers.IO) {
                        runCatching { PrivacySession.wallet(env.context).stakeVoteItems(proposal.id) }
                    }
                    items.onSuccess {
                        if (it.isEmpty()) {
                            tx.showFailure("Vote with stake", IllegalStateException("No stake left to vote"))
                        } else {
                            host.stakeVoting = StakeVoting(proposal.id, vote, it)
                        }
                    }.onFailure { tx.showFailure("Vote with stake", it) }
                }
            },
            // Absent on a chain without an assembly, which hides the whole
            // second house rather than explaining one that is not there yet.
            assembly = allocationState?.assemblyTallies?.get(route.id),
            assemblyEligibility = when {
                state == null -> LOADING
                !loaded.registered -> "Not registered"
                else -> null
            },
            onAssemblyVote = { proposal, vote ->
                // Private: a membership proof in this ballot's scope; who voted
                // is never known, and a second vote replaces the first.
                tx.requestPrivate(
                    details = TxConfirmDetails(
                        // Says which house, because the stake vote on the same
                        // proposal produces an otherwise identical confirmation
                        // and the two are genuinely different actions.
                        action = "Vote ${vote.label} as a person on #${proposal.id}",
                        msgTypeUrl = Assembly.MSG_VOTE_PROPOSAL_TYPE_URL,
                        balanceUerth = 0L,
                        amountLabel = "Weight",
                        amountValue = "1 person",
                    ),
                    shieldedErth = loaded.shieldedErthUerth,
                    run = { ctx ->
                        PrivacySession.wallet(ctx).voteProposal(proposal.id, vote == Assembly.Vote.Yes).hash
                    },
                )
            },
        )

        else -> Unit
    }
}

@Composable
internal fun EarthGovernSheets(env: EarthRouteEnv) {
    val tx = env.tx
    val loaded = env.loaded
    val host = env.host
    val allocationState = env.allocationState

    // Staking is private: ERTH is spent from shielded notes into the pool's
    // delegation to a validator and comes back as derth/<validator> notes
    // (worth more ERTH each epoch as rewards compound). Unstaking names a
    // note of ours the chain pays the ERTH to once the unbonding period ends:
    // nothing more to send. Only a validator's own self-bond is a transparent
    // delegation now.
    // One stake vote sheet at a time: the next item's sheet is raised only
    // once the last one's tx went through, and only shown: nothing is sent
    // until its own Confirm is tapped. Cancelling a sheet ends the run.
    LaunchedEffect(host.stakeVoting) {
        val v = host.stakeVoting ?: return@LaunchedEffect
        host.stakeVoting = null
        v.items.filterIsInstance<PrivacyWallet.StakeVoteItem.Validator>().firstOrNull { it.parts > 1 && it.denom !in v.inParts }?.let {
            host.partsChoice = v to it
            return@LaunchedEffect
        }
        val item = v.items.firstOrNull() ?: return@LaunchedEffect
        val rest = v.copy(items = v.items.drop(1))
        val preview = withContext(Dispatchers.IO) {
            runCatching { PrivacySession.wallet(env.context).stakeVotePreview(v.proposalId, item) }.getOrNull()
        }
        val where = when (item) {
            is PrivacyWallet.StakeVoteItem.Validator -> "at ${env.monikerOf(item.validator)}"
        }
        val left = rest.items.size
        tx.requestPrivate(
            details = TxConfirmDetails(
                action = "Vote ${v.vote.label} with stake $where on #${v.proposalId} (final)",
                msgTypeUrl = PrivateMsgs.STAKE_VOTE,
                balanceUerth = 0L,
                amountLabel = "Weight",
                amountValue = preview?.let { p ->
                    "${formatUerth(p.uerth)} ERTH" + if (p.notes > 0) " (${p.notes} note${if (p.notes == 1) "" else "s"})" else ""
                } ?: "Private stake from before voting opened",
                recipient = if (left > 0) "$left more vote${if (left == 1) "" else "s"} after this one, each confirmed on its own" else null,
                recipientLabel = "Then",
            ),
            shieldedErth = loaded.shieldedErthUerth,
            onSuccess = {
                if (rest.items.isNotEmpty()) host.stakeVoting = rest
            },
            run = { ctx ->
                val w = PrivacySession.wallet(ctx)
                // The last vote's fee change lands as a note: sync before the next.
                w.sync()
                val opts = listOf(WeightedVoteOption.newBuilder().setOption(v.vote.proto).setWeight("1").build())
                w.castStakeVote(v.proposalId, item, opts) ?: throw IllegalStateException("Nothing of this stake is left to vote on this proposal.")
            },
        )
    }

    host.partsChoice?.let { (v, item) ->
        val name = env.monikerOf(item.validator)
        AlertDialog(
            onDismissRequest = { host.partsChoice = null },
            title = { Text("${item.notes} stake notes at $name") },
            text = {
                Text(
                    // Parts can be linked to each other; a merge helps only later proposals.
                    "Parts: ${item.parts} votes, a fee each.\nMerge: fewer votes on later proposals.",
                )
            },
            confirmButton = {
                Row {
                    TextButton(onClick = {
                        host.partsChoice = null
                        host.stakeVoting = v.copy(
                            items = v.items.flatMap { if (it == item) List(item.parts) { item } else listOf(it) },
                            inParts = v.inParts + item.denom,
                        )
                    }) { Text("Vote in parts") }
                    TextButton(onClick = {
                        host.partsChoice = null
                        tx.requestPrivate(
                            details = TxConfirmDetails(
                                action = "Merge two stake notes",
                                msgTypeUrl = PrivateMsgs.RESTAKE,
                                balanceUerth = 0L,
                                recipient = name,
                                recipientLabel = "Validator",
                            ),
                            shieldedErth = loaded.shieldedErthUerth,
                            run = { ctx -> PrivacySession.wallet(ctx).mergeStake(item.denom).hash },
                        )
                    }) { Text("Merge notes") }
                }
            },
            dismissButton = {
                TextButton(onClick = { host.partsChoice = null }) { Text("Cancel") }
            },
        )
    }

    host.editing?.let { stream ->
        val streamState = when (stream) {
            StreamId.STREAM_ID_CARETAKER -> allocationState?.human
            else -> allocationState?.capital
        }
        if (streamState != null) {
            AllocationEditSheet(
                title = if (stream == StreamId.STREAM_ID_CARETAKER) {
                    "Caretaker Fund"
                } else {
                    "Groundworks Fund"
                },
                stream = streamState,
                onDismiss = { host.editing = null },
                onConfirm = { weights ->
                    host.editing = null
                    if (stream == StreamId.STREAM_ID_GROUNDWORKS) {
                        castGroundworks(env, weights.filterValues { it > 0 }, "Vote in Groundworks")
                    } else run {
                        // Private: a membership proof in the caretaker scope.
                        // The split is public, who cast it is not, and it
                        // lapses after R (a year) unless its owner casts again:
                        // nothing refreshes it on its own; a reminder comes first.
                        tx.requestPrivate(
                            details = TxConfirmDetails(
                                action = "Set caretaker split",
                                msgTypeUrl = PrivateMsgs.SET_CARETAKER,
                                balanceUerth = 0L,
                            ),
                            shieldedErth = loaded.shieldedErthUerth,
                            run = { ctx -> PrivacySession.wallet(ctx).setCaretaker(weights.filterValues { it > 0 }).hash },
                        )
                    }
                },
            )
        }
    }
}
