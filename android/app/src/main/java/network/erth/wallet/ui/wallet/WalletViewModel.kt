package network.erth.wallet.ui.wallet

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import network.erth.wallet.Constants
import network.erth.wallet.chain.Bank
import network.erth.wallet.chain.Explorer
import network.erth.wallet.chain.SentTxLog
import network.erth.wallet.notify.Notifications
import network.erth.wallet.privacy.PrivacySession
import network.erth.wallet.privacy.chain.LcdChainRoots
import network.erth.wallet.privacy.sync.WalletSync
import network.erth.wallet.privacy.tx.ShieldMove
import network.erth.wallet.chain.Staking
import network.erth.wallet.ui.components.formatUerth
import network.erth.wallet.wallet.SecureWalletManager
import network.erth.wallet.wallet.SessionManager

/**
 * Wallet state, loaded from the chain.
 *
 * Every read is wrapped: a wallet that cannot reach its node stays usable, not
 * fall over. A read that fails keeps the figure it last had; one never read
 * stays unknown (null state, shown as loading) rather than a zero, which
 * looks like an answer.
 */
class WalletViewModel(app: Application) : AndroidViewModel(app) {

    private val _state = MutableStateFlow<WalletUiState?>(null)
    val state: StateFlow<WalletUiState?> = _state.asStateFlow()

    /**
     * Transaction history, loaded separately from the balances.
     *
     * A separate flow because it is a separate failure: the history comes from
     * the transaction index, which a pruned or freshly-synced node may not
     * have, and a wallet that refuses to show a balance because it could not
     * list transactions is answering the wrong question.
     */
    /** The last balances read, and whose: what a failed read shows instead of zeroes. */
    @Volatile private var lastBalances: Pair<String, Map<String, String>>? = null

    /**
     * The balances have never been read and the last try failed: the screens
     * stay on "…", and this says why rather than leaving them loading forever.
     */
    private val _unreachable = MutableStateFlow(false)
    val unreachable: StateFlow<Boolean> = _unreachable.asStateFlow()

    private val _activity = MutableStateFlow<List<ActivityEntry>?>(null)
    val activity: StateFlow<List<ActivityEntry>?> = _activity.asStateFlow()

    /**
     * Re-read from the chain, and hand back the read so a caller can wait on
     * it.
     *
     * The [Job] is what pull-to-refresh needs: its spinner has to stay down
     * until the read it started has finished, and the read itself belongs to
     * [viewModelScope] so that leaving the screen mid-read does not cancel it.
     */
    fun refresh(): Job = loader.request()

    private val loader = network.erth.wallet.ui.Loader(viewModelScope) {
        val ctx = getApplication<Application>()
        // Public, and nothing about this wallet: the open proposals. Its
        // own job, so a pull's spinner does not wait on it.
        viewModelScope.launch(Dispatchers.IO) { runCatching { Notifications.checkProposals(ctx) } }
        val address = withContext(Dispatchers.IO) {
            runCatching { SecureWalletManager.getWalletAddress(ctx) }.getOrNull()
        }
        // No unlocked session (a cold start): locked is a normal
        // state, not a failure.
        if (address.isNullOrBlank()) {
            _state.value = WalletUiState.EMPTY
            return@Loader
        }

        val prev = _state.value?.takeIf { it.address == address }
        // Instant cold-start hydration from cached public balances (private
        // state already hydrates immediately from encrypted PrivacyStore).
        if (prev == null) {
            val cached = withContext(Dispatchers.IO) {
                network.erth.wallet.ui.session.ChainCache.loadPublicBalances(ctx, address)
            }
            if (cached != null) {
                val cachedErth = cached[Constants.UERTH_DENOM]?.toLongOrNull() ?: 0L
                val cachedAnml = cached["uanml"]?.toLongOrNull() ?: 0L
                _state.value = WalletUiState.EMPTY.copy(
                    name = runCatching { SecureWalletManager.getCurrentWalletName() }.getOrDefault(""),
                    address = address,
                    balanceUerth = cachedErth,
                    anmlBalance = cachedAnml.takeIf { it > 0 }?.let(::formatUerth),
                    holdings = Tokens.holdings(cached),
                )
            }
        }

        val loaded = withContext(Dispatchers.IO) {
            coroutineScope {
                val balancesJob = async {
                    runCatching { Bank.balances(address) }.getOrNull()
                        ?.also {
                            lastBalances = address to it
                            network.erth.wallet.ui.session.ChainCache.savePublicBalances(ctx, address, it)
                        }
                        ?: lastBalances?.takeIf { it.first == address }?.second
                }
                val stakedJob = async {
                    runCatching {
                        Staking.delegations(address).sumOf { it.amount.toLongOrNull() ?: 0L }
                    }.getOrNull() ?: prev?.stakedUerth ?: 0L
                }
                val rewardsJob = async {
                    runCatching {
                        Staking.totalRewards(address).toLongOrNull() ?: 0L
                    }.getOrNull() ?: prev?.rewardsUerth ?: 0L
                }
                val tipJob = async { runCatching { LcdChainRoots.latestHeight() }.getOrNull() }
                val privacyJob = async {
                    val privacy = runCatching { PrivacySession.wallet(ctx) }.getOrNull()
                    val syncFailure = privacy?.let { w -> runCatching { w.syncIfStale() }.exceptionOrNull() }
                    Triple(privacy, syncFailure, privacy?.balances().orEmpty())
                }

                val balances = balancesJob.await() ?: return@coroutineScope null
                val holdings = Tokens.holdings(balances)
                val (privacy, syncFailure, rawShielded) = privacyJob.await()
                val syncError = privacy?.let { w ->
                    syncFailure?.message
                        ?: w.store.state.rootsError?.takeIf { !w.store.state.rootsVerified }
                        ?: w.pendingRegistration?.failure
                }
                if (privacy != null && syncFailure == null) {
                    runCatching { Notifications.syncAnml(ctx, runCatching { privacy.claimOpensAt() }.getOrNull()) }
                }

                val erthDelta = network.erth.wallet.ui.session.OptimisticLedger.publicDelta(Constants.UERTH_DENOM)
                val shieldedErthDelta = network.erth.wallet.ui.session.OptimisticLedger.shieldedDelta(Constants.UERTH_DENOM)
                val shieldedAnmlDelta = network.erth.wallet.ui.session.OptimisticLedger.shieldedDelta("uanml")
                val erth = ((balances[Constants.UERTH_DENOM]?.toLongOrNull() ?: 0L) + erthDelta).coerceAtLeast(0L)
                val anml = balances["uanml"]?.toLongOrNull() ?: 0L
                val shielded = rawShielded.toMutableMap().apply {
                    if (shieldedErthDelta != 0L) put("uerth", ((this["uerth"] ?: 0L) + shieldedErthDelta).coerceAtLeast(0L))
                    if (shieldedAnmlDelta != 0L) put("uanml", ((this["uanml"] ?: 0L) + shieldedAnmlDelta).coerceAtLeast(0L))
                }

                WalletUiState(
                    name = runCatching {
                        SecureWalletManager.getCurrentWalletName()
                    }.getOrDefault(""),
                    address = address,
                    balanceUerth = erth,
                    anmlBalance = (anml + (shielded["uanml"] ?: 0L)).takeIf { it > 0 }?.let(::formatUerth),
                    stakedUerth = stakedJob.await(),
                    rewardsUerth = rewardsJob.await(),
                    holdings = holdings,
                    registered = privacy?.let { runCatching { it.identityStatus() }.getOrNull() } == WalletSync.IdentityStatus.LIVE,
                    registeredBefore = privacy?.let { it.registeredBefore() && runCatching { it.identityStatus() }.getOrNull() != WalletSync.IdentityStatus.LIVE } == true,
                    anmlClaimableAt = privacy?.let { runCatching { it.claimOpensAt() }.getOrNull() },
                    anmlClaim = privacy?.let { runCatching { it.claimOutlook() }.getOrNull() },
                    shieldedErthUerth = shielded["uerth"] ?: 0L,
                    shielded = shielded,
                    unstaking = privacy?.pendingUnbonds.orEmpty(),
                    shieldedAddress = privacy?.address?.encode().orEmpty(),
                    privacySyncError = syncError,
                    unshieldableErthUerth = privacy?.let {
                        ShieldMove.maxUnshield(it.notes, runCatching { it.maxActions() }.getOrDefault(DEFAULT_MAX_ACTIONS))
                    } ?: 0L,
                    syncedHeight = privacy?.store?.state?.notesHeight?.takeIf { it > 0 },
                    tipHeight = tipJob.await(),
                )
            }
        }
        _unreachable.value = loaded == null
        if (loaded == null) return@Loader
        _state.value = loaded

        _activity.value = withContext(Dispatchers.IO) {
            val ctx = getApplication<Application>()
            val public = runCatching {
                Explorer.txsByHash(SentTxLog.hashes(ctx, address)).map { ActivityEntry.of(it, address) }
            }.getOrDefault(emptyList())
            // Private txs are never looked up (that would tell the node
            // which are ours): their rows come from the sealed store and
            // the notes the sync above found.
            val private = runCatching {
                PrivacySession.wallet(ctx).activity().map { ActivityEntry.of(it) }
            }.getOrDefault(emptyList())
            mergeActivity(public, private)
        }
    }

    /**
     * Drop everything this holds about the current wallet.
     *
     * Called when the selected wallet changes. Without it the old wallet's
     * figures stay on screen until the new query returns — and a balance that
     * belongs to a different address is a worse answer than no balance at all,
     * because nothing about it looks wrong.
     */
    init {
        viewModelScope.launch {
            SessionManager.active.collect { active ->
                if (!active) clear()
            }
        }
    }

    fun clear() {
        loader.cancel()
        lastBalances = null
        _unreachable.value = false
        _state.value = null
        _activity.value = null
    }

}

/** x/shielded's default max_actions_per_bundle, while the param cannot be read. */
private const val DEFAULT_MAX_ACTIONS = 16
