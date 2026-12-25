package network.erth.wallet.ui

import android.content.Context
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import com.google.protobuf.ByteString
import cosmos.base.v1beta1.CoinOuterClass
import network.erth.earth.proto.shielded.MsgShield
import network.erth.wallet.Constants
import network.erth.wallet.R
import network.erth.wallet.chain.EarthTx
import network.erth.wallet.chain.NodeConfig
import network.erth.wallet.privacy.Amounts
import network.erth.wallet.privacy.PrivacySession
import network.erth.wallet.privacy.Reminders
import network.erth.wallet.privacy.Vintages
import network.erth.wallet.privacy.tx.PrivateMsgs
import network.erth.wallet.privacy.tx.ShieldMove
import network.erth.wallet.ui.apps.WebAppPermissions
import network.erth.wallet.ui.components.LoadingScreen
import network.erth.wallet.ui.components.formatUerth
import network.erth.wallet.ui.components.fromBaseUnits
import network.erth.wallet.ui.earn.longDay
import network.erth.wallet.ui.explore.ExploreScreen
import network.erth.wallet.ui.home.HomeScreen
import network.erth.wallet.ui.navigation.EarthNavController
import network.erth.wallet.ui.navigation.EarthRoute
import network.erth.wallet.ui.onboarding.CreateWalletScreen
import network.erth.wallet.ui.onboarding.ImportWalletScreen
import network.erth.wallet.ui.privacy.PersonalState
import network.erth.wallet.ui.privacy.date
import network.erth.wallet.ui.settings.AboutScreen
import network.erth.wallet.ui.settings.ConnectionsScreen
import network.erth.wallet.ui.settings.NetworkScreen
import network.erth.wallet.ui.settings.NotificationsScreen
import network.erth.wallet.ui.settings.SecurityScreen
import network.erth.wallet.ui.settings.SettingsItem
import network.erth.wallet.ui.settings.SettingsScreen
import network.erth.wallet.ui.settings.ViewingKeysScreen
import network.erth.wallet.ui.swap.SwapScreen
import network.erth.wallet.ui.tx.TxConfirmDetails
import network.erth.wallet.ui.tx.TxController
import network.erth.wallet.ui.unlock.ConfirmUnlockDialog
import network.erth.wallet.ui.wallet.ActivityDetailSheet
import network.erth.wallet.ui.wallet.ActivityScreen
import network.erth.wallet.ui.wallet.DeleteWalletScreen
import network.erth.wallet.ui.wallet.Holding
import network.erth.wallet.ui.wallet.MoveDirection
import network.erth.wallet.ui.wallet.ReceiveScreen
import network.erth.wallet.ui.wallet.ReceiveUiState
import network.erth.wallet.ui.wallet.SendFlow
import network.erth.wallet.ui.wallet.TransactionDetailScreen
import network.erth.wallet.ui.wallet.WalletUiState
import network.erth.wallet.ui.wallet.WalletsScreen
import network.erth.wallet.wallet.SecureWalletManager
import network.erth.wallet.wallet.UnlockMethod
import java.util.Locale

@Composable
internal fun EarthWalletRoute(route: EarthRoute, env: EarthRouteEnv) {
    val nav = env.nav
    val tx = env.tx
    val state = env.state
    val loaded = env.loaded
    val inset = env.inset
    val host = env.host

    fun move(direction: MoveDirection, amount: Long) {
        if (direction == MoveDirection.Shield) {
            tx.request(
                details = TxConfirmDetails(
                    action = "Shield ERTH",
                    msgTypeUrl = PrivateMsgs.SHIELD,
                    balanceUerth = loaded.balanceUerth,
                    amountLabel = "Amount",
                    amountValue = "${formatUerth(amount)} ERTH",
                    recipient = "your private balance",
                    recipientLabel = "To",
                ),
                build = { ctx ->
                    val out = PrivacySession.wallet(ctx).shieldOutput(Constants.UERTH_DENOM, amount)
                    val msg = MsgShield.newBuilder()
                        .setSender(walletAddress(ctx))
                        .setAmount(CoinOuterClass.Coin.newBuilder().setDenom(Constants.UERTH_DENOM).setAmount(amount.toString()))
                        .setPc(ByteString.copyFrom(out.pc.toBytes()))
                        .setCiphertext(ByteString.copyFrom(out.ciphertext))
                        .build()
                    listOf(EarthTx.anyOf(PrivateMsgs.SHIELD, msg))
                },
            )
        } else {
            val feeFromAmount = ShieldMove.feeFromAmount(amount, loaded.unshieldableErthUerth, TxController.feeFor(TxController.PRIVATE_GAS_ESTIMATE))
            tx.requestPrivate(
                details = TxConfirmDetails(
                    action = "Unshield ERTH",
                    msgTypeUrl = PrivateMsgs.SEND,
                    balanceUerth = 0L,
                    amountLabel = "Amount",
                    amountValue = "${formatUerth(amount)} ERTH" + if (feeFromAmount) " less the fee" else "",
                    recipient = "your public balance",
                    recipientLabel = "To",
                ),
                shieldedErth = loaded.shieldedErthUerth,
                run = { ctx -> PrivacySession.wallet(ctx).unshield(walletAddress(ctx), Constants.UERTH_DENOM, amount, feeFromAmount).hash },
            )
        }
    }

    when (route) {
        EarthRoute.Wallet -> {
            // Group live private stake by validator showing env.monikerOf(op),
            // and distinguish "Retiring stake" / "Retired stake" rows with withdraw dates
            // (matching iOS WalletScreen.swift:521-531).
            val stakeHoldings = env.privacyState?.stake
            val stakePositionRows: List<Holding> = if (stakeHoldings != null) {
                val liveByValidator = stakeHoldings
                    .filter { !it.retired && !it.retiring && it.derth > 0L }
                    .groupBy { it.validator }
                    .map { (op, entries) ->
                        val derth = Amounts.satSum(entries) { it.derth }
                        Holding(
                            denom = "live/$op",
                            symbol = "Staked (private)",
                            amount = env.derthValue(derth, op),
                            detail = "${formatUerth(derth)} derth · ${env.monikerOf(op)}",
                        )
                    }
                val retiredRows = stakeHoldings
                    .filter { (it.retired || it.retiring) && it.derth > 0L }
                    .map { r ->
                        Holding(
                            denom = r.denom,
                            symbol = if (r.retiring) "Retiring stake" else "Retired stake",
                            amount = r.retiredValue ?: env.derthValue(r.derth, r.validator),
                            detail = if (r.retiring) {
                                if (r.withdrawFrom > 0L) "Withdraw from ${longDay(r.withdrawFrom)}" else "Withdraw soon"
                            } else {
                                "Not earning · withdraw on Earn"
                            },
                        )
                    }
                liveByValidator + retiredRows
            } else {
                state?.shielded.orEmpty()
                    .filterKeys { it.startsWith("derth/") }
                    .entries
                    .groupBy { (denom, _) -> Vintages.parse(denom)?.validator ?: denom.removePrefix("derth/") }
                    .map { (op, entries) ->
                        val derth = Amounts.satSum(entries) { it.value }
                        Holding(
                            denom = "live/$op",
                            symbol = "Staked (private)",
                            amount = env.derthValue(derth, op),
                            detail = "${formatUerth(derth)} derth · ${env.monikerOf(op)}",
                        )
                    }
            }

            val unstakingRows = state?.unstaking.orEmpty().map { u ->
                Holding(
                    denom = "unstaking/${u.txHash}",
                    symbol = "Unstaking (private)",
                    amount = u.value ?: env.derthValue(u.derth, u.validator),
                    detail = u.dueBy?.let { "Arrives by about ${date(it)}" } ?: "Arrives once the unbonding period ends",
                )
            }

            HomeScreen(
                erthBalance = state?.let { formatUerth(it.balanceUerth + it.shieldedErthUerth) },
                anmlBalance = state?.let { it.anmlBalance ?: "0" },
                coins = state?.let { s -> ShieldMove.coins(s.holdings.associate { it.denom to it.amount }, s.shielded) },
                unshieldableUerth = state?.unshieldableErthUerth ?: 0L,
                shieldFee = TxController.DEFAULT_FEE_UERTH,
                unshieldFee = TxController.feeFor(TxController.PRIVATE_GAS_ESTIMATE),
                onMove = ::move,
                balancesVisible = env.balancesVisible,
                activity = env.activity,
                activityView = env.activityView,
                onActivity = { host.openActivity = it.id },
                onReceive = { nav.push(EarthRoute.Receive) },
                onSend = { nav.push(EarthRoute.Send) },
                onSwap = {
                    if (env.marketsState == null) env.markets.refresh()
                    nav.push(EarthRoute.Swap)
                },
                onClaimAnml = env.onClaimAnml,
                onRegister = env.onRegister,
                anmlClaimableAt = state?.anmlClaimableAt,
                anmlClaimableDays = state?.anmlClaim?.days,
                registered = state?.registered,
                stakedUerth = state?.stakedUerth ?: 0L,
                rewardsUerth = state?.rewardsUerth ?: 0L,
                unbondingUerth = env.earnState?.unbonding?.sumOf { it.amountUerth } ?: 0L,
                privateNotice = state?.privacySyncError,
                reminders = listOfNotNull(
                    env.nodeNotice?.let { it to { nav.push(EarthRoute.Network) } },
                    if (env.unreachable && state == null) "Can't reach the network. Pull down to try again." to { nav.push(EarthRoute.Network) } else null,
                ) + env.personal?.reminders.orEmpty().mapNotNull { r ->
                    Reminders.text(r, env.now) to when (r) {
                        Reminders.Reminder.AnmlReady -> return@mapNotNull null
                        is Reminders.Reminder.CaretakerExpiring -> { { nav.push(EarthRoute.Stream(true)) } }
                        is Reminders.Reminder.CheckInDue -> { { nav.selectTab(EarthRoute.Earn) } }
                        is Reminders.Reminder.HandleExpiring, is Reminders.Reminder.HandlePaysElsewhere -> { { nav.push(EarthRoute.Handle) } }
                        is Reminders.Reminder.MoveSuggested -> { { nav.push(EarthRoute.Personhood) } }
                        is Reminders.Reminder.RenewBeforeLapse -> if (r.handle.isNotEmpty()) { { nav.push(EarthRoute.Handle) } } else { { nav.push(EarthRoute.Stream(true)) } }
                    }
                },
                holdings = stakePositionRows + unstakingRows,
                onSeeAllActivity = { nav.push(EarthRoute.Activity) },
                modifier = inset,
                contentPadding = env.padding,
            )
        }

        EarthRoute.Swap -> SwapScreen(
            erthUerth = state?.shieldedErthUerth,
            anmlUnits = state?.let { it.shielded["uanml"] ?: 0L },
            pools = env.marketsState?.pools,
            swapFeePercent = env.marketsState?.swapFeePercent,
            balancesVisible = env.balancesVisible,
            onSwap = { sub, onSuccess ->
                val inSym = sub.denomIn.removePrefix("u").uppercase()
                val outSym = sub.denomOut.removePrefix("u").uppercase()
                val estFee = TxController.feeFor(TxController.PRIVATE_GAS_ESTIMATE)
                tx.requestPrivate(
                    details = TxConfirmDetails(
                        action = "Swap",
                        msgTypeUrl = PrivateMsgs.NOTE_SWAP,
                        balanceUerth = 0L,
                        amountLabel = "You pay",
                        amountValue = "${sub.amountIn.fromBaseUnits()} $inSym",
                        rows = listOf(
                            "You receive" to "${sub.amountOut.fromBaseUnits()} $outSym",
                            "Minimum (${sub.slippageLabel} slip)" to "${sub.minOut.fromBaseUnits()} $outSym",
                            "Price impact" to String.format(Locale.US, "%.2f%%", sub.priceImpact * 100.0),
                            "Pool fee" to "${sub.feeErth.fromBaseUnits()} ERTH",
                            "Network fee (estimate)" to "${formatUerth(estFee)} ERTH, shielded",
                        ),
                    ),
                    shieldedErth = loaded.shieldedErthUerth,
                    onSuccess = onSuccess,
                    run = { ctx ->
                        PrivacySession.wallet(ctx).noteSwap(
                            sub.denomIn,
                            sub.amountIn.longValueExact(),
                            sub.denomOut,
                            sub.minOut.longValueExact(),
                        ).hash
                    },
                )
            },
            modifier = inset,
        )

        EarthRoute.Explore -> {
            LaunchedEffect(Unit) { env.explore.refresh() }
            ExploreScreen(
                state = env.exploreState,
                onTx = { nav.push(EarthRoute.TransactionDetail(it)) },
                modifier = inset,
            )
        }

        EarthRoute.Receive -> if (state == null) LoadingScreen(inset) else ReceiveScreen(
            state = ReceiveUiState(address = loaded.address, shieldedAddress = loaded.shieldedAddress),
            onShownAddressChanged = env.onReceiveAddressChanged,
            modifier = inset,
        )

        EarthRoute.Send -> if (state == null) LoadingScreen(inset) else SendFlow(
            state = loaded,
            tx = tx,
            onSent = {},
            scannedRecipient = env.scannedSendRecipient,
            onScannedConsumed = env.onScannedSendConsumed,
            modifier = inset,
        )

        EarthRoute.Activity -> ActivityScreen(rows = env.activity, view = env.activityView, onOpen = { host.openActivity = it.id }, modifier = inset)

        EarthRoute.Settings -> {
            LaunchedEffect(Unit) { WebAppPermissions.init(env.context) }
            SettingsScreen(
                items = settingsItems(env.context, nav, state, env.personal),
                version = env.version,
                onLock = env.onLock,
                modifier = inset,
            )
        }

        EarthRoute.ViewingKeys -> ViewingKeysScreen(modifier = inset)

        EarthRoute.Connections -> ConnectionsScreen(
            walletId = loaded.address,
            modifier = inset,
        )

        EarthRoute.Security -> SecurityScreen(modifier = inset)

        EarthRoute.Notifications -> NotificationsScreen(modifier = inset)

        EarthRoute.Network -> NetworkScreen(onChanged = env.onRefresh, modifier = inset)

        EarthRoute.About -> AboutScreen(
            version = env.version,
            onPrivacyPolicy = { env.onOpenUrl("https://erth.network/privacy-policy") },
            onSource = { env.onOpenUrl("https://github.com/zenopie/earth-network-mobile") },
            modifier = inset,
        )

        EarthRoute.Wallets -> {
            LaunchedEffect(Unit) { env.wallets.refresh() }
            var confirmingDelete by remember { mutableStateOf(false) }
            var confirmingPhrase by remember { mutableStateOf(false) }
            var revealedPhrase by remember { mutableStateOf<String?>(null) }

            // Clear revealed phrase on background or dispose (mirrors WalletsScreen.swift).
            @Suppress("DEPRECATION")
            val owner = LocalLifecycleOwner.current
            DisposableEffect(owner) {
                val obs = LifecycleEventObserver { _, e ->
                    if (e == Lifecycle.Event.ON_STOP) revealedPhrase = null
                }
                owner.lifecycle.addObserver(obs)
                onDispose {
                    owner.lifecycle.removeObserver(obs)
                    revealedPhrase = null
                }
            }

            WalletsScreen(
                state = env.walletsState,
                onSelect = { index ->
                    revealedPhrase = null
                    env.onSwitchWallet(index)
                    nav.pop()
                },
                onCreate = {
                    revealedPhrase = null
                    env.wallets.beginCreate()
                    nav.push(EarthRoute.CreateWallet)
                },
                onImport = {
                    revealedPhrase = null
                    env.wallets.clearError()
                    nav.push(EarthRoute.ImportWallet)
                },
                onDelete = {
                    revealedPhrase = null
                    confirmingDelete = true
                },
                onRename = { name -> env.walletsState?.selectedIndex?.let { env.wallets.rename(it, name) { env.onRefresh() } } },
                revealedPhrase = revealedPhrase,
                onShowPhrase = { confirmingPhrase = true },
                onHidePhrase = { revealedPhrase = null },
                modifier = inset,
            )
            if (confirmingPhrase) {
                ConfirmUnlockDialog(
                    onConfirmed = {
                        confirmingPhrase = false
                        val idx = env.walletsState?.selectedIndex ?: SecureWalletManager.getSelectedWalletIndex()
                        revealedPhrase = runCatching { SecureWalletManager.executeWithMnemonicAt(env.context, idx) { it } }.getOrNull()
                    },
                    onDismiss = { confirmingPhrase = false },
                )
            }
            if (confirmingDelete) {
                ConfirmUnlockDialog(
                    onConfirmed = {
                        confirmingDelete = false
                        val idx = env.walletsState?.selectedIndex ?: SecureWalletManager.getSelectedWalletIndex()
                        val phrase = runCatching { SecureWalletManager.executeWithMnemonicAt(env.context, idx) { it } }.getOrNull()
                        if (phrase != null) {
                            host.deleteTarget = idx to phrase
                            nav.push(EarthRoute.DeleteWallet)
                        }
                    },
                    onDismiss = { confirmingDelete = false },
                )
            }
        }

        EarthRoute.DeleteWallet -> {
            val target = host.deleteTarget
            var deleting by remember { mutableStateOf(false) }
            @Suppress("DEPRECATION")
            val owner = LocalLifecycleOwner.current
            DisposableEffect(owner) {
                val obs = LifecycleEventObserver { _, e ->
                    if (e == Lifecycle.Event.ON_STOP && !deleting) { host.deleteTarget = null; nav.pop() }
                }
                owner.lifecycle.addObserver(obs)
                onDispose { owner.lifecycle.removeObserver(obs); if (!deleting) host.deleteTarget = null }
            }
            if (target == null) {
                LaunchedEffect(Unit) { nav.pop() }
            } else {
                val list = env.walletsState?.wallets.orEmpty()
                DeleteWalletScreen(
                    name = list.getOrNull(target.first)?.name ?: "wallet",
                    phrase = target.second,
                    last = list.size <= 1,
                    deleting = deleting,
                    error = env.walletsError,
                    onDelete = {
                        deleting = true
                        env.wallets.clearError()
                        env.wallets.delete(target.first, onFailed = { deleting = false }) { erased ->
                            host.deleteTarget = null
                            deleting = false
                            // R2-M3: always clear in-memory ViewModel & browser state even on last-wallet erase.
                            env.onSwitchWallet(-1)
                            if (!erased) {
                                nav.popToRoot()
                            }
                        }
                    },
                    modifier = inset,
                )
            }
        }

        EarthRoute.CreateWallet -> {
            DisposableEffect(Unit) { onDispose { env.wallets.clearDraft() } }
            CreateWalletScreen(
                mnemonic = env.draftMnemonic,
                onConfirm = { name ->
                    env.wallets.confirmCreate(name) {
                        env.onSwitchWallet(-1)
                        if (host.creatingForMove) {
                            host.creatingForMove = false
                            host.moveTarget = SecureWalletManager.getSelectedWalletIndex()
                            host.moveTargetNew = true
                            nav.pop()
                            return@confirmCreate
                        }
                        nav.pop()
                        nav.pop()
                    }
                },
                modifier = inset,
            )
        }

        EarthRoute.ImportWallet -> ImportWalletScreen(
            error = env.walletsError,
            onImport = { name, phrase ->
                env.wallets.import(name, phrase) {
                    env.onSwitchWallet(-1)
                    nav.pop()
                    nav.pop()
                }
            },
            modifier = inset,
        )

        is EarthRoute.TransactionDetail -> TransactionDetailScreen(
            txHash = route.txHash,
            onOpenExplorer = { env.onOpenUrl("https://explorer.erth.network/tx/${route.txHash}") },
            modifier = inset,
        )

        else -> Unit
    }
}

@Composable
internal fun EarthActivitySheet(env: EarthRouteEnv) {
    env.host.openActivity?.let { id ->
        env.activity?.firstOrNull { it.id == id }?.let { entry ->
            ActivityDetailSheet(entry, env.activityView, onOpenUrl = env.onOpenUrl, onDismiss = { env.host.openActivity = null })
        } ?: run { env.host.openActivity = null }
    }
}

/**
 * Exact 10-row Settings list matching iOS `SettingsSheet.swift`.
 */
private fun settingsItems(
    context: Context,
    nav: EarthNavController,
    state: WalletUiState?,
    personal: PersonalState?,
): List<SettingsItem> {
    val activeWalletId = state?.address.orEmpty()
    val connectedCount = WebAppPermissions.grantsFor(activeWalletId).size
    val connectionsSubtitle = when (connectedCount) {
        0 -> "No connected apps"
        1 -> "1 app connected"
        else -> "$connectedCount apps connected"
    }
    val unlockSubtitle = when (UnlockMethod.current(context)) {
        UnlockMethod.PIN -> "PIN"
        UnlockMethod.BIOMETRIC -> "Biometrics"
        UnlockMethod.BOTH -> "Biometrics and PIN"
    }
    return listOf(
        SettingsItem(
            title = "Identity",
            subtitle = state?.let {
                when {
                    !it.registered -> "Not registered"
                    personal?.handle.isNullOrEmpty() -> "Verified human"
                    else -> "Verified human · @${personal?.handle}"
                }
            },
            icon = R.drawable.ic_shield_check,
            onClick = { nav.push(EarthRoute.Personhood) },
        ),
        SettingsItem(
            title = "Merge notes",
            subtitle = "Combine small private notes",
            icon = R.drawable.ic_shield_check,
            onClick = { nav.push(EarthRoute.Notes) },
        ),
        SettingsItem(
            title = "Wallets",
            subtitle = state?.name?.takeIf { it.isNotBlank() },
            icon = R.drawable.ic_wallet,
            onClick = { nav.push(EarthRoute.Wallets) },
        ),
        SettingsItem(
            title = "Viewing Keys",
            subtitle = "Read-only keys & payment proofs",
            icon = R.drawable.ic_app_bar_balances_show,
            onClick = { nav.push(EarthRoute.ViewingKeys) },
        ),
        SettingsItem(
            title = "Connections",
            subtitle = connectionsSubtitle,
            icon = R.drawable.ic_link,
            onClick = { nav.push(EarthRoute.Connections) },
        ),
        SettingsItem(
            title = "Unlocking",
            subtitle = unlockSubtitle,
            icon = R.drawable.ic_lock,
            onClick = { nav.push(EarthRoute.Security) },
        ),
        SettingsItem(
            title = "Notifications",
            subtitle = "ANML ready, new proposals",
            icon = R.drawable.ic_notifications,
            onClick = { nav.push(EarthRoute.Notifications) },
        ),
        SettingsItem(
            title = "Network",
            subtitle = if (NodeConfig.current.isDefault) "Earth's node" else "Your node",
            icon = R.drawable.ic_home_explore,
            onClick = { nav.push(EarthRoute.Network) },
        ),
        SettingsItem(
            title = "Explorer",
            subtitle = "Blocks, validators and registrations",
            icon = R.drawable.ic_explore,
            onClick = { nav.push(EarthRoute.Explore) },
        ),
        SettingsItem(
            title = "About",
            icon = R.drawable.ic_info,
            onClick = { nav.push(EarthRoute.About) },
        ),
    )
}
