package network.erth.wallet.ui

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshDefaults
import androidx.compose.material3.pulltorefresh.pullToRefresh
import androidx.compose.material3.pulltorefresh.rememberPullToRefreshState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import kotlinx.coroutines.Job
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import network.erth.wallet.R
import network.erth.wallet.notify.Notifications
import network.erth.wallet.privacy.PrivacySession
import network.erth.wallet.ui.apps.WebAppPermissions
import network.erth.wallet.ui.components.rememberAddressScanner
import network.erth.wallet.ui.privacy.PrivacyActionsViewModel
import network.erth.wallet.privacy.tx.PrivateMsgs
import network.erth.wallet.ui.designsystem.component.BlankBgScaffold
import network.erth.wallet.ui.designsystem.theme.colors.EarthColors
import network.erth.wallet.ui.earn.EarnViewModel
import network.erth.wallet.ui.explore.ExploreViewModel
import network.erth.wallet.ui.govern.AllocationViewModel
import network.erth.wallet.ui.navigation.EarthDetailTopBar
import network.erth.wallet.ui.navigation.EarthMainTopBar
import network.erth.wallet.ui.navigation.EarthRoute
import network.erth.wallet.ui.navigation.EarthTabBar
import network.erth.wallet.ui.navigation.LiveSyncStatus
import network.erth.wallet.ui.navigation.TabAction
import network.erth.wallet.ui.navigation.rememberEarthNavController
import network.erth.wallet.ui.registration.RegistrationActivity
import network.erth.wallet.ui.swap.MarketsViewModel
import network.erth.wallet.ui.theme.EarthAccent
import network.erth.wallet.ui.tx.TxConfirmDetails
import network.erth.wallet.ui.tx.TxController
import network.erth.wallet.ui.tx.TxSheets
import network.erth.wallet.ui.wallet.WalletViewModel
import network.erth.wallet.ui.wallet.WalletsViewModel
import network.erth.wallet.wallet.SecureWalletManager
import network.erth.wallet.wallet.SessionManager

/**
 * The app shell.
 *
 * Their chrome — a top bar carrying wallet identity and the way into settings,
 * screens pushed on top with a back arrow — over a tab bar they do not have,
 * because Earth has a second axis they do not: what this wallet holds, and what
 * the protocol does. Zcash is only ever the first, so one home screen is enough
 * for them; folding markets, allocations and the explorer into a settings menu
 * buried half the chain.
 */
@Composable
fun EarthApp(
    version: String,
    onOpenUrl: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val nav = rememberEarthNavController()
    var balancesVisible by remember { mutableStateOf(true) }
    var activeWebAppUrl by remember { mutableStateOf<String?>(null) }
    var activeWebAppCurrentUrl by remember { mutableStateOf<String?>(null) }
    var activeWebAppTitle by remember { mutableStateOf<String?>(null) }
    var webAppVisible by remember { mutableStateOf(false) }
    var webAppSessionId by remember { mutableIntStateOf(0) }
    var scannedSendRecipient by remember { mutableStateOf<String?>(null) }
    var receiveShownAddress by remember { mutableStateOf("") }
    val sendQrScanner = rememberAddressScanner { scannedSendRecipient = it }

    LaunchedEffect(Unit) { WebAppPermissions.init(context) }

    /**
     * Bumped whenever the selected wallet changes.
     *
     * Everything per-wallet keys off this rather than off the tab, because the
     * tab is not what changed. Without it a tab that is not currently on screen
     * keeps the previous wallet's figures and shows them the next time it is
     * opened — and a balance belonging to another address is worse than no
     * balance, since nothing about it looks wrong.
     */
    var walletEpoch by remember { mutableIntStateOf(0) }

    val wallet: WalletViewModel = viewModel()
    val earn: EarnViewModel = viewModel()
    val allocation: AllocationViewModel = viewModel()
    val markets: MarketsViewModel = viewModel()
    val wallets: WalletsViewModel = viewModel()
    val explore: ExploreViewModel = viewModel()
    val privacy: PrivacyActionsViewModel = viewModel()
    val tx: TxController = viewModel()

    val refreshScope = rememberCoroutineScope()
    val refresh = remember {
        AppRefresh(
            context = context.applicationContext,
            scope = refreshScope,
            walletEpoch = { walletEpoch },
            wallet = wallet,
            earn = earn,
            allocation = allocation,
            markets = markets,
            privacy = privacy,
        )
    }

    // Every send re-reads from here, after the wallet has seen its block,
    // whichever screen sent it and wherever the user has gone since.
    LaunchedEffect(tx) {
        tx.settled.collect { hash -> refresh.afterTx(hash) }
    }

    val state by wallet.state.collectAsStateWithLifecycle()
    val activity by wallet.activity.collectAsStateWithLifecycle()
    val unreachable by wallet.unreachable.collectAsStateWithLifecycle()
    val earnState by earn.state.collectAsStateWithLifecycle()
    val allocationState by allocation.state.collectAsStateWithLifecycle()
    val marketsState by markets.state.collectAsStateWithLifecycle()
    val exploreState by explore.state.collectAsStateWithLifecycle()
    val privacyState by privacy.state.collectAsStateWithLifecycle()
    val personal by privacy.personal.collectAsStateWithLifecycle()
    val walletsState by wallets.state.collectAsStateWithLifecycle()
    val draftMnemonic by wallets.draftMnemonic.collectAsStateWithLifecycle()
    val walletsError by wallets.error.collectAsStateWithLifecycle()

    // A wallet switch drops the previous wallet's private session. Nothing
    // here sends anything: every tx the app makes is one the user confirmed
    // on a sheet. Undelegations pay out by themselves (the chain mints the
    // payout); the ANML claim, the caretaker vote and the handle are
    // reminders (Reminders), acted on by the user.
    LaunchedEffect(walletEpoch) {
        PrivacySession.clear()
    }

    // A tapped proposal notification opens Govern.
    val openRequest by Notifications.pendingOpen.collectAsStateWithLifecycle()
    LaunchedEffect(openRequest) {
        if (openRequest == Notifications.OPEN_GOVERN) {
            if (nav.currentTab != EarthRoute.Govern) nav.selectTab(EarthRoute.Govern)
            Notifications.pendingOpen.value = null
        }
    }

    // Asked once, with a wallet in front of the user rather than at first
    // launch, before there is anything to be told about.
    val notifyPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) wallet.refresh()
    }
    LaunchedEffect(state?.address) {
        if (!state?.address.isNullOrBlank() && Notifications.shouldAsk(context)) {
            notifyPermission.launch(android.Manifest.permission.POST_NOTIFICATIONS)
        }
    }

    // Each tab loads when it is first shown rather than all at once on start.
    // Four tabs' worth of queries against one node on launch is a slow launch,
    // and most of them are for screens nobody may open.
    LaunchedEffect(nav.currentTab, walletEpoch) {
        refresh.tab(nav.currentTab)
    }

    /**
     * Re-read everything the screen in front of you shows, and hand back the
     * reads so a caller that wants to wait can.
     *
     * Pull-to-refresh is that caller: its spinner has to stay down until the
     * reads it started have finished, which is what iOS's
     * `.refreshable { await … }` gets for free.
     *
     * The explorer is asked for by route rather than by tab — it is pushed
     * rather than a tab, and keyed off the tab a pull there would refresh the
     * balance behind it and nothing you could see.
     */
    val refreshCurrent: () -> List<Job> = {
        when (nav.current) {
            EarthRoute.Explore -> listOf(explore.refresh())
            EarthRoute.Notes -> listOf(wallet.refresh(), privacy.refresh())
            else -> refresh.tab(nav.currentTab)
        }
    }

    val refreshAll = { refreshCurrent(); Unit }

    val lockSession: () -> Unit = {
        tx.cancel()
        tx.dismissResult()
        webAppVisible = false
        activeWebAppUrl = null
        activeWebAppCurrentUrl = null
        activeWebAppTitle = null
        webAppSessionId++
        receiveShownAddress = ""
        scannedSendRecipient = null
        SessionManager.endSession()
    }

    val revokeWebAppOrigin: (String?) -> Unit = { revokedOrigin ->
        val activeUrl = activeWebAppCurrentUrl ?: activeWebAppUrl
        if (activeUrl != null && (revokedOrigin == null || WebAppPermissions.safeOrigin(activeUrl) == revokedOrigin)) {
            webAppVisible = false
            activeWebAppUrl = null
            activeWebAppCurrentUrl = null
            activeWebAppTitle = null
            webAppSessionId++
        }
    }

    /**
     * Switch to another wallet, or re-key after creating one.
     *
     * Forget first, then reload. Tabs that are not on screen are cleared too
     * and reload when next shown — refetching four tabs' worth of queries for
     * screens that may never be opened is what the per-tab loading exists to
     * avoid.
     *
     * [index] of -1 means the store has already changed selection (createWallet
     * selects what it creates), so only the invalidation is needed.
     *
     * Markets and Explore are deliberately not cleared: pools, blocks and
     * validators belong to the chain, not to whoever is looking at them. The
     * LP withdrawals in markets are this wallet's, so those go.
     *
     * The epoch bump reloads the tab on screen (the tab effect above); the
     * clears cancel reads still in flight for the previous wallet.
     */
    val invalidateWallet = {
        // H-4 & C-2: cancel any pending tx sheet and close any live web app session on wallet switch.
        tx.cancel()
        tx.dismissResult()
        webAppVisible = false
        activeWebAppUrl = null
        activeWebAppCurrentUrl = null
        activeWebAppTitle = null
        webAppSessionId++
        receiveShownAddress = ""
        scannedSendRecipient = null
        wallet.clear()
        earn.clear()
        allocation.clear()
        privacy.clear()
        markets.clearWallet()
        walletEpoch++
    }

    val switchWallet: (Int) -> Unit = { index ->
        if (index < 0) {
            invalidateWallet()
        } else {
            wallets.select(index) { invalidateWallet() }
        }
    }

    // Its own activity, because NFC foreground dispatch is granted per-activity
    // and whatever owns it has to be on top when the passport touches the
    // phone. It finishes back here rather than into a shell of its own.
    val registration = rememberLauncherForActivityResult(
        ActivityResultContracts.StartActivityForResult(),
    ) {
        // Registration changes the balance, the identity and the activity list,
        // so coming back has to re-read rather than resume whatever was on
        // screen when the flow started. Ignoring the result code on purpose: a
        // cancelled scan can still have received a gas grant.
        invalidateWallet()
    }

    val openRegistration = {
        runCatching {
            registration.launch(Intent(context, RegistrationActivity::class.java))
        }
        Unit
    }

    // Private: one claim proof for every unclaimed day up to a week (today's
    // alone on a chain before v1.4.0), the ANML minted to one note, the fee
    // paid from shielded ERTH. Nothing names this wallet.
    // The sheet names what the claim takes as of the tap (the chain's day and
    // this wallet's claims), not a cached count; one tap, one sheet.
    var claimReading by remember { mutableStateOf(false) }
    val claimAnml: () -> Unit = {
        if (!claimReading) {
            claimReading = true
            refreshScope.launch {
                val claim = withContext(Dispatchers.IO) {
                    runCatching { PrivacySession.wallet(context).claimOutlook() }.getOrNull()
                }
                claimReading = false
                if (claim != null && claim.days <= 0) {
                    wallet.refresh()
                    return@launch
                }
                // Unknown (the read failed): the sheet says what the claim does, not a guess.
                val days = claim?.days
                tx.requestPrivate(
                    details = TxConfirmDetails(
                        action = when {
                            days == null -> "Claim every unclaimed day's ANML"
                            days > 1 -> "Claim $days ANML"
                            else -> "Claim ANML"
                        },
                        msgTypeUrl = if (claim?.run == false) PrivateMsgs.CLAIM_ANML else PrivateMsgs.CLAIM_ANML_DAYS,
                        balanceUerth = 0L,
                    ),
                    shieldedErth = state?.shieldedErthUerth ?: 0L,
                    run = { ctx -> PrivacySession.wallet(ctx).claimAnml().hash },
                )
            }
        }
    }

    val currentWalletState = state
    val currentTip = currentWalletState?.tipHeight
    val liveStatus = when {
        tx.submitting -> LiveSyncStatus.Updating
        unreachable -> LiveSyncStatus.Offline
        currentWalletState == null -> LiveSyncStatus.Syncing
        currentTip != null && (currentWalletState.syncedHeight ?: 0L) + 3L < currentTip -> LiveSyncStatus.Syncing
        else -> LiveSyncStatus.Synced
    }

    Box(modifier = modifier.fillMaxSize()) {
    BlankBgScaffold(
        modifier = Modifier.fillMaxSize(),
        topBar = {
            when (val route = nav.current) {
                is EarthRoute.Tab -> EarthMainTopBar(
                    // The Wallet tab is named for whose wallet it is; the other
                    // tabs are named for what they do. "Wallet" over a balance
                    // says nothing the balance does not.
                    walletName = if (route == EarthRoute.Wallet) {
                        state?.name?.takeIf { it.isNotBlank() } ?: "Wallet"
                    } else {
                        route.label
                    },
                    handle = if (route == EarthRoute.Wallet && state?.registered == true) {
                        personal?.handle?.takeIf { it.isNotEmpty() }
                    } else {
                        null
                    },
                    onHandle = { nav.push(EarthRoute.Handle) },
                    balancesVisible = balancesVisible,
                    onToggleBalances = { balancesVisible = !balancesVisible },
                    onSettings = { nav.push(EarthRoute.Settings) },
                    // Wallet only: balancesVisible is read by HomeScreen alone,
                    // so an eye elsewhere would toggle state that masks nothing.
                    showsBalances = route == EarthRoute.Wallet,
                    // No tab carries an action (pools live on Earn, behind a selector).
                    tabAction = null,
                    syncedHeight = state?.syncedHeight.takeIf { route == EarthRoute.Wallet },
                    tipHeight = state?.tipHeight,
                    liveStatus = liveStatus,
                )
                else -> {
                    val detailAction = when (route) {
                        EarthRoute.Send -> TabAction(
                            icon = R.drawable.ic_qr_code,
                            label = "Scan QR code",
                            onClick = sendQrScanner,
                        )
                        EarthRoute.Receive -> TabAction(
                            icon = R.drawable.ic_share,
                            label = "Share address",
                            onClick = {
                                val s = state ?: return@TabAction
                                val text = receiveShownAddress
                                    .takeIf { it == s.shieldedAddress || it == s.address }
                                    ?: s.shieldedAddress.ifEmpty { s.address }
                                if (text.isNotEmpty()) {
                                    val send = Intent(Intent.ACTION_SEND)
                                        .setType("text/plain")
                                        .putExtra(Intent.EXTRA_TEXT, text)
                                    runCatching { context.startActivity(Intent.createChooser(send, null)) }
                                }
                            },
                        )
                        else -> null
                    }
                    EarthDetailTopBar(
                        title = route.title(),
                        onBack = { nav.pop() },
                        action = detailAction,
                    )
                }
            }
        },
        bottomBar = {
            // The bar is for switching tabs, so it goes away on a pushed screen
            // — leaving it there invites a tap that discards whatever is
            // half-entered on the screen above it.
            if (nav.current is EarthRoute.Tab) {
                Column(modifier = Modifier.fillMaxWidth().background(EarthColors.Surfaces.bgPrimary)) {
                    val minimizedUrl = activeWebAppCurrentUrl ?: activeWebAppUrl
                    if (minimizedUrl != null && !webAppVisible) {
                        val host = (runCatching { Uri.parse(minimizedUrl).host }.getOrNull() ?: minimizedUrl)
                            .removePrefix("www.")
                        MinimizedWebAppBar(
                            title = activeWebAppTitle.orEmpty(),
                            host = host,
                            onResume = { webAppVisible = true },
                            onClose = {
                                webAppVisible = false
                                activeWebAppUrl = null
                                activeWebAppCurrentUrl = null
                                activeWebAppTitle = null
                                webAppSessionId++
                            },
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 14.dp)
                                .padding(bottom = 8.dp),
                        )
                    }
                    EarthTabBar(current = nav.currentTab, onSelect = nav::selectTab)
                }
            }
        },
    ) { padding ->
        // Pull down to re-read the chain. iOS carries `.refreshable` on every
        // screen that reads from the chain, and these are the same screens:
        // the tabs (except Apps), activity, explorer, and merge notes.
        val route = nav.current
        val pullable = (route is EarthRoute.Tab && route != EarthRoute.Apps) ||
            route == EarthRoute.Activity ||
            route == EarthRoute.Explore ||
            route == EarthRoute.Notes

        // Only a pull spins this. The app also re-reads on resume and on a tab
        // switch, and an indicator dropping down by itself for those reads
        // looks like the screen reloading on its own.
        val pullScope = rememberCoroutineScope()
        val pullState = rememberPullToRefreshState()
        var pulling by remember { mutableStateOf(false) }

        Box(
            Modifier
                .fillMaxSize()
                .pullToRefresh(
                    isRefreshing = pulling,
                    state = pullState,
                    enabled = pullable,
                    onRefresh = {
                        // The reads belong to the view models and outlive this
                        // scope, so leaving the screen mid-pull abandons the
                        // spinner rather than the read.
                        val reads = refreshCurrent()
                        pullScope.launch {
                            pulling = true
                            try {
                                reads.joinAll()
                            } finally {
                                pulling = false
                            }
                        }
                    },
                ),
        ) {
            EarthContent(
                route = route,
                nav = nav,
                tx = tx,
                state = state,
                activity = activity,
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
                wallets = wallets,
                walletsState = walletsState,
                draftMnemonic = draftMnemonic,
                walletsError = walletsError,
                onSwitchWallet = switchWallet,
                onClaimAnml = claimAnml,
                onRegister = openRegistration,
                version = version,
                balancesVisible = balancesVisible,
                onOpenUrl = onOpenUrl,
                onOpenWebApp = { url ->
                    if (activeWebAppUrl != url) {
                        webAppSessionId++
                        activeWebAppUrl = url
                        activeWebAppCurrentUrl = url
                        activeWebAppTitle = null
                    }
                    webAppVisible = true
                },
                activeWebAppUrl = activeWebAppCurrentUrl ?: activeWebAppUrl,
                activeWebAppTitle = activeWebAppTitle,
                onResumeWebApp = { webAppVisible = true },
                onCloseWebApp = {
                    webAppVisible = false
                    activeWebAppUrl = null
                    activeWebAppCurrentUrl = null
                    activeWebAppTitle = null
                    webAppSessionId++
                },
                onRevokeWebApp = revokeWebAppOrigin,
                onLock = lockSession,
                scannedSendRecipient = scannedSendRecipient,
                onScannedSendConsumed = { scannedSendRecipient = null },
                onReceiveAddressChanged = { receiveShownAddress = it },
                onRefresh = refreshAll,
                refreshVersion = refresh.version,
                unreachable = unreachable,
                padding = padding,
            )

            if (pullable) {
                PullToRefreshDefaults.Indicator(
                    state = pullState,
                    isRefreshing = pulling,
                    containerColor = EarthColors.Surfaces.bgPrimary,
                    color = EarthAccent.ink,
                    modifier = Modifier
                        .align(Alignment.TopCenter)
                        // Below the top bar rather than under it: the box is
                        // full-bleed, the bar is not part of it.
                        .padding(top = padding.calculateTopPadding()),
                )
            }
        }
    }

    // Persistent in-wallet web app browser (kept alive across Wallet tab switches & backgrounding;
    // keyed by webAppSessionId so switching from minimized App A to App B always mounts a fresh WebView).
    activeWebAppUrl?.let { url ->
        key(webAppSessionId) {
            network.erth.wallet.ui.apps.InWalletBrowserOverlay(
                initialUrl = url,
                isVisible = webAppVisible,
                tx = tx,
                walletState = { state },
                personalState = { personal },
                onRefreshWallet = { refresh.loaded() },
                onPageChanged = { newUrl, title ->
                    if (newUrl.isNotBlank()) activeWebAppCurrentUrl = newUrl
                    if (title.isNotBlank()) activeWebAppTitle = title
                },
                onVoteCaretaker = {
                    webAppVisible = false
                    nav.selectTab(EarthRoute.Govern)
                    nav.push(EarthRoute.Stream(true))
                },
                onMinimize = { webAppVisible = false },
                onClose = {
                    webAppVisible = false
                    activeWebAppUrl = null
                    activeWebAppCurrentUrl = null
                    activeWebAppTitle = null
                    webAppSessionId++
                },
            )
        }
    }

    // The sheets for every transaction. Rendered after the browser overlay so
    // window.earth transaction confirmations always appear cleanly on top.
    TxSheets(
        controller = tx,
        balanceUerth = state?.balanceUerth ?: 0L,
        context = context,
    )
    }

    // Re-read whenever the app comes back to the foreground.
    //
    // The launcher above covers returning from registration, but not the rest:
    // funds can arrive while the app is backgrounded, from a faucet, another
    // device, or anything else. Without this the balance is only ever as fresh
    // as the last tab switch, which is how a wallet ends up showing zero next
    // to an address that has just been paid.
    val lifecycleOwner = LocalLifecycleOwner.current
    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) refresh.loaded()
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }
}

internal fun walletAddress(ctx: Context): String =
    SecureWalletManager.getWalletAddress(ctx).orEmpty()

/**
 * The settings menu.
 *
 * What is left once the tabs took the chain: the things about *this install* —
 * who it says you are, what it remembers, and what it is.
 */
/**
 * Compact floating dark obsidian dock shown above [EarthTabBar] across ALL tabs
 * when a web app is minimized. Mirrors iOS `MinimizedWebAppBar` (`RootView.swift:540-594`).
 */
@Composable
private fun MinimizedWebAppBar(
    title: String,
    host: String,
    onResume: () -> Unit,
    onClose: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Row(
        modifier = modifier
            .shadow(elevation = 10.dp, shape = CircleShape, ambientColor = Color.Black.copy(alpha = 0.22f))
            .clip(CircleShape)
            .background(Color(0xFF111315))
            .padding(horizontal = 14.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Row(
            modifier = Modifier
                .weight(1f)
                .clickable(onClick = onResume),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Box(Modifier.size(7.dp).background(EarthAccent.green, CircleShape))
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = title.ifBlank { host },
                    fontSize = 13.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = Color.White,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    text = "Tap to return · $host",
                    fontSize = 11.sp,
                    color = Color.White.copy(alpha = 0.62f),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            Text(
                text = "⤢",
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                color = EarthAccent.green,
            )
        }

        Box(
            Modifier
                .width(0.8.dp)
                .height(22.dp)
                .background(Color.White.copy(alpha = 0.14f)),
        )

        Box(
            modifier = Modifier
                .size(28.dp)
                .clip(CircleShape)
                .clickable(onClick = onClose),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                text = "✕",
                fontSize = 12.sp,
                fontWeight = FontWeight.Bold,
                color = Color.White.copy(alpha = 0.70f),
            )
        }
    }
}

private fun EarthRoute.title(): String = when (this) {
    is EarthRoute.Tab -> label
    EarthRoute.Swap -> "Swap"
    EarthRoute.Send -> "Send"
    EarthRoute.Receive -> "Receive"
    EarthRoute.Activity -> "Activity"
    EarthRoute.Settings -> "Settings"
    EarthRoute.ViewingKeys -> "Viewing Keys"
    EarthRoute.Connections -> "Connections"
    EarthRoute.Security -> "Unlocking"
    EarthRoute.Notifications -> "Notifications"
    EarthRoute.Network -> "Network"
    EarthRoute.About -> "About"
    is EarthRoute.Stream -> if (human) "Caretaker Fund" else "Groundworks Fund"
    EarthRoute.Proposals -> "Proposals"
    is EarthRoute.ProposalDetail -> "Proposal #$id"
    EarthRoute.Explore -> "Explorer"
    EarthRoute.Personhood -> "Identity"
    EarthRoute.Notes -> "Merge notes"
    EarthRoute.Handle -> "Handle"
    EarthRoute.SwitchIdentity -> "Move to another wallet"
    EarthRoute.Wallets -> "Wallets"
    EarthRoute.CreateWallet -> "New wallet"
    EarthRoute.ImportWallet -> "Import wallet"
    EarthRoute.DeleteWallet -> "Delete wallet"
    EarthRoute.AddCaretakerOption -> "Caretaker Fund"
    is EarthRoute.TransactionDetail -> "Transaction"
}
