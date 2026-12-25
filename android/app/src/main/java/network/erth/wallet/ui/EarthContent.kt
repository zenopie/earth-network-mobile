package network.erth.wallet.ui

import android.content.Context
import android.content.Intent
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.CoroutineScope
import network.erth.earth.proto.allocation.StreamId
import network.erth.wallet.chain.Dex
import network.erth.wallet.chain.NodeConfig
import network.erth.wallet.privacy.Amounts
import network.erth.wallet.privacy.PrivacyWallet
import network.erth.wallet.privacy.Vintages
import network.erth.wallet.ui.earn.EarnUiState
import network.erth.wallet.ui.earn.EarnViewModel
import network.erth.wallet.ui.explore.ExploreUiState
import network.erth.wallet.ui.explore.ExploreViewModel
import network.erth.wallet.ui.govern.AllocationUiState
import network.erth.wallet.ui.govern.AllocationViewModel
import network.erth.wallet.ui.navigation.EarthNavController
import network.erth.wallet.ui.navigation.EarthRoute
import network.erth.wallet.ui.privacy.PersonalState
import network.erth.wallet.ui.privacy.PrivacyActionsState
import network.erth.wallet.ui.privacy.PrivacyActionsViewModel
import network.erth.wallet.ui.swap.LiquidityAction
import network.erth.wallet.ui.swap.MarketsUiState
import network.erth.wallet.ui.swap.MarketsViewModel
import network.erth.wallet.ui.tx.TxController
import network.erth.wallet.ui.wallet.ActivityEntry
import network.erth.wallet.ui.wallet.ActivityView
import network.erth.wallet.ui.wallet.WalletUiState
import network.erth.wallet.ui.wallet.WalletsUiState
import network.erth.wallet.ui.wallet.WalletsViewModel

/**
 * Shared modal/navigation state hosted at [EarthContent] scope so state
 * persists cleanly across route transitions (e.g. DeleteWallet, SwitchIdentity).
 */
@Stable
internal class EarthHostState {
    /** Which stake sheet, if any, is open on top of the current screen. */
    var staking by mutableStateOf<StakeIntent?>(null)
    /** The validator a stake card's action names (null: the picker). */
    var stakingFor by mutableStateOf<String?>(null)
    var editing by mutableStateOf<StreamId?>(null)
    /** The wallet being deleted and its phrase, read after a fresh unlock; held only while its delete screen is up. */
    var deleteTarget by mutableStateOf<Pair<Int, String>?>(null)
    /** Moving to another wallet: the chosen wallet (null while choosing), whether this flow created it, and whether a create was started from it. */
    var moveTarget by mutableStateOf<Int?>(null)
    var moveTargetNew by mutableStateOf(false)
    var creatingForMove by mutableStateOf(false)
    var liquidity by mutableStateOf<Pair<LiquidityAction, Dex.Pool>?>(null)
    /** The activity row whose detail sheet is open (by id: the live row is shown). */
    var openActivity by mutableStateOf<String?>(null)
}

/**
 * Parameters and derived helpers shared by the route host files in this package.
 */
internal class EarthRouteEnv(
    val nav: EarthNavController,
    val tx: TxController,
    val state: WalletUiState?,
    val loaded: WalletUiState,
    val activity: List<ActivityEntry>?,
    val activityView: ActivityView,
    val earnState: EarnUiState?,
    val allocationState: AllocationUiState?,
    val marketsState: MarketsUiState?,
    val exploreState: ExploreUiState?,
    val earn: EarnViewModel,
    val allocation: AllocationViewModel,
    val markets: MarketsViewModel,
    val explore: ExploreViewModel,
    val privacy: PrivacyActionsViewModel,
    val privacyState: PrivacyActionsState?,
    val personal: PersonalState?,
    val wallets: WalletsViewModel,
    val walletsState: WalletsUiState?,
    val draftMnemonic: String?,
    val walletsError: String?,
    val onSwitchWallet: (Int) -> Unit,
    val onClaimAnml: () -> Unit,
    val onRegister: () -> Unit,
    val version: String,
    val balancesVisible: Boolean,
    val onOpenUrl: (String) -> Unit,
    val onCloseWebApp: () -> Unit,
    val onRevokeWebApp: (String?) -> Unit,
    val onLock: () -> Unit,
    val scannedSendRecipient: String?,
    val onScannedSendConsumed: () -> Unit,
    val onReceiveAddressChanged: (String) -> Unit,
    val onRefresh: () -> Unit,
    val refreshVersion: Int,
    val unreachable: Boolean,
    val nodeNotice: String?,
    val now: Long,
    val padding: PaddingValues,
    val inset: Modifier,
    val derthHeld: Map<String, Long>,
    val privateStake: Long,
    val shares: Map<Long, Long>?,
    val context: Context,
    val scope: CoroutineScope,
    val host: EarthHostState,
) {
    /**
     * Private stake in ERTH: derth is a claim at rate_v, so face value
     * under-reports it once rewards have compounded. One rate per validator:
     * [key] is a validator or one of its stake denoms (any vintage).
     */
    fun derthValue(derth: Long, key: String): Long =
        earnState?.derthValue(derth, Vintages.parse(key)?.validator ?: key) ?: derth

    fun monikerOf(validator: String): String =
        earnState?.monikerOf(validator) ?: validator

    fun shareText(text: String) {
        val send = Intent(Intent.ACTION_SEND).setType("text/plain")
            .putExtra(Intent.EXTRA_TEXT, text)
        context.startActivity(Intent.createChooser(send, null))
    }
}

/**
 * The screen for a route: each route's view-model state and callbacks wired
 * into its composable. [EarthApp] owns the state; this only routes it.
 */
@Composable
@Suppress("LongParameterList")
internal fun EarthContent(
    route: EarthRoute,
    nav: EarthNavController,
    tx: TxController,
    state: WalletUiState?,
    activity: List<ActivityEntry>?,
    earnState: EarnUiState?,
    allocationState: AllocationUiState?,
    marketsState: MarketsUiState?,
    exploreState: ExploreUiState?,
    earn: EarnViewModel,
    allocation: AllocationViewModel,
    markets: MarketsViewModel,
    explore: ExploreViewModel,
    privacy: PrivacyActionsViewModel,
    privacyState: PrivacyActionsState?,
    wallets: WalletsViewModel,
    walletsState: WalletsUiState?,
    draftMnemonic: String?,
    walletsError: String?,
    onSwitchWallet: (Int) -> Unit,
    onClaimAnml: () -> Unit,
    onRegister: () -> Unit,
    version: String,
    balancesVisible: Boolean,
    onOpenUrl: (String) -> Unit,
    onOpenWebApp: (String) -> Unit,
    activeWebAppUrl: String?,
    activeWebAppTitle: String?,
    onResumeWebApp: () -> Unit,
    onCloseWebApp: () -> Unit,
    onRevokeWebApp: (String?) -> Unit,
    onLock: () -> Unit,
    scannedSendRecipient: String?,
    onScannedSendConsumed: () -> Unit,
    onReceiveAddressChanged: (String) -> Unit,
    onRefresh: () -> Unit,
    /** AppRefresh.version: bumped after each post-tx re-read, for reads kept here. */
    refreshVersion: Int,
    /** The wallet's balances were never read and the last try failed (WalletViewModel.unreachable). */
    unreachable: Boolean,
    padding: PaddingValues,
) {
    val loaded = state ?: WalletUiState.EMPTY

    // The wallet tab draws its activity list to the bottom edge, so it takes
    // the padding as content padding rather than as a margin — a list that
    // stops above the bar looks clipped, one that scrolls under it does not.
    val inset = Modifier.padding(
        top = padding.calculateTopPadding(),
        bottom = if (route is EarthRoute.Wallet) 0.dp else padding.calculateBottomPadding(),
    )

    val host = remember { EarthHostState() }
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    // This identity's handle, caretaker vote and what is due (reminders only).
    val personal by privacy.personal.collectAsStateWithLifecycle()
    val nodeNotice by NodeConfig.notice.collectAsStateWithLifecycle()
    val now = System.currentTimeMillis() / 1000

    // Private stake: derth notes per validator and vintage.
    val derthHeld = loaded.shielded.filterKeys { it.startsWith("derth/") }
    val privateStake = Amounts.satSum(derthHeld.values)
    val activityView = ActivityView(visible = balancesVisible, name = { earnState?.monikerOf(it) ?: it }, now = now)

    // LP shares: public ones are ordinary coins (dexlp/<pool>) in the
    // balances call; private ones (a shielded deposit's) are share notes of
    // the same denom in the pool. Both count as this wallet's.
    val shares = remember(state?.holdings, state?.shielded) {
        if (state == null) return@remember null
        val public = loaded.holdings.filter { it.denom.startsWith("dexlp/") }.map { it.denom to it.amount }
        val private = loaded.shielded.filterKeys { it.startsWith("dexlp/") }.toList()
        (public + private).groupBy({ it.first.removePrefix("dexlp/").toLongOrNull() ?: 0L }, { it.second }).mapValues { Amounts.satSum(it.value) }
    }

    val env = EarthRouteEnv(
        nav = nav,
        tx = tx,
        state = state,
        loaded = loaded,
        activity = activity,
        activityView = activityView,
        earnState = earnState,
        allocationState = allocationState,
        marketsState = marketsState,
        exploreState = exploreState,
        earn = earn,
        allocation = allocation,
        markets = markets,
        explore = explore,
        privacy = privacy,
        privacyState = privacyState,
        personal = personal,
        wallets = wallets,
        walletsState = walletsState,
        draftMnemonic = draftMnemonic,
        walletsError = walletsError,
        onSwitchWallet = onSwitchWallet,
        onClaimAnml = onClaimAnml,
        onRegister = onRegister,
        version = version,
        balancesVisible = balancesVisible,
        onOpenUrl = onOpenUrl,
        onCloseWebApp = onCloseWebApp,
        onRevokeWebApp = onRevokeWebApp,
        onLock = onLock,
        scannedSendRecipient = scannedSendRecipient,
        onScannedSendConsumed = onScannedSendConsumed,
        onReceiveAddressChanged = onReceiveAddressChanged,
        onRefresh = onRefresh,
        refreshVersion = refreshVersion,
        unreachable = unreachable,
        nodeNotice = nodeNotice,
        now = now,
        padding = padding,
        inset = inset,
        derthHeld = derthHeld,
        privateStake = privateStake,
        shares = shares,
        context = context,
        scope = scope,
        host = host,
    )

    when (route) {
        EarthRoute.Wallet,
        EarthRoute.Swap,
        EarthRoute.Explore,
        EarthRoute.Receive,
        EarthRoute.Send,
        EarthRoute.Activity,
        EarthRoute.Settings,
        EarthRoute.ViewingKeys,
        EarthRoute.Connections,
        EarthRoute.Security,
        EarthRoute.Notifications,
        EarthRoute.Network,
        EarthRoute.About,
        EarthRoute.Wallets,
        EarthRoute.DeleteWallet,
        EarthRoute.CreateWallet,
        EarthRoute.ImportWallet,
        is EarthRoute.TransactionDetail,
        -> EarthWalletRoute(route, env)

        EarthRoute.Earn -> EarthEarnRoute(env)

        EarthRoute.Govern,
        EarthRoute.AddCaretakerOption,
        is EarthRoute.Stream,
        EarthRoute.Proposals,
        is EarthRoute.ProposalDetail,
        -> EarthGovernRoute(route, env)

        EarthRoute.Personhood,
        EarthRoute.Handle,
        EarthRoute.SwitchIdentity,
        EarthRoute.Notes,
        -> EarthIdentityRoute(route, env)

        EarthRoute.Apps -> network.erth.wallet.ui.apps.AppsScreen(
            walletId = loaded.address,
            onOpenUrl = onOpenWebApp,
            onRevoked = onRevokeWebApp,
            modifier = inset,
        )
    }

    EarthActivitySheet(env)
    EarthGovernSheets(env)
    EarthEarnSheets(env)
}
