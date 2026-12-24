package network.erth.wallet.ui

import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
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
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import network.erth.earth.proto.shielded.MsgShield
import network.erth.wallet.Constants
import network.erth.wallet.R
import network.erth.wallet.chain.EarthTx
import network.erth.wallet.chain.NodeConfig
import network.erth.wallet.privacy.PrivacySession
import network.erth.wallet.privacy.Reminders
import network.erth.wallet.privacy.Vintages
import network.erth.wallet.privacy.tx.PrivateMsgs
import network.erth.wallet.privacy.tx.ShieldMove
import network.erth.wallet.ui.components.LoadingScreen
import network.erth.wallet.ui.components.formatUerth
import network.erth.wallet.ui.explore.ExploreScreen
import network.erth.wallet.ui.home.HomeScreen
import network.erth.wallet.ui.navigation.EarthNavController
import network.erth.wallet.ui.navigation.EarthRoute
import network.erth.wallet.ui.onboarding.CreateWalletScreen
import network.erth.wallet.ui.onboarding.ImportWalletScreen
import network.erth.wallet.ui.privacy.PersonalState
import network.erth.wallet.ui.privacy.date
import network.erth.wallet.ui.settings.AboutScreen
import network.erth.wallet.ui.settings.NetworkScreen
import network.erth.wallet.ui.settings.NotificationsScreen
import network.erth.wallet.ui.settings.SecurityScreen
import network.erth.wallet.ui.settings.SettingsItem
import network.erth.wallet.ui.settings.SettingsScreen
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

@Composable
internal fun EarthWalletRoute(route: EarthRoute, env: EarthRouteEnv) {
    val nav = env.nav
    val tx = env.tx
    val state = env.state
    val loaded = env.loaded
    val inset = env.inset
    val host = env.host

    // ERTH between the public account and this wallet's own notes. Shield is
    // MsgShield, signed by the account (the coins are its), its note to our
    // own shielded address; unshield a private transfer to our own account,
    // its fee from the same notes.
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
            // At Max the fee comes out of the amount: the bundle
            // releases exactly what the notes hold.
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
        EarthRoute.Wallet -> HomeScreen(
            // Transparent and shielded ERTH together: both are the owner's.
            // Fees for private actions come from the shielded part only.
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
            // What is due, never done unasked: each reminder opens where it is done.
            // A node that failed its recheck (or awaits it) leads: Earth's node is in use meanwhile.
            reminders = listOfNotNull(
                env.nodeNotice?.let { it to { nav.push(EarthRoute.Network) } },
                // Never read and the node did not answer: "…" alone would look like loading forever.
                if (env.unreachable && state == null) "Can't reach the network. Pull down to try again." to { nav.push(EarthRoute.Network) } else null,
            ) + env.personal?.reminders.orEmpty().mapNotNull { r ->
                Reminders.text(r, env.now) to when (r) {
                    // The Claim button already says so.
                    Reminders.Reminder.AnmlReady -> return@mapNotNull null
                    is Reminders.Reminder.CaretakerExpiring -> { { nav.push(EarthRoute.Stream(true)) } }
                    is Reminders.Reminder.CheckInDue -> { { nav.selectTab(EarthRoute.Earn) } }
                    is Reminders.Reminder.HandleExpiring, is Reminders.Reminder.HandlePaysElsewhere -> { { nav.push(EarthRoute.Handle) } }
                    is Reminders.Reminder.MoveSuggested -> { { nav.push(EarthRoute.Personhood) } }
                    // The handle first when it is one of them; the caretaker vote is renewed where it is cast.
                    is Reminders.Reminder.RenewBeforeLapse -> if (r.handle.isNotEmpty()) { { nav.push(EarthRoute.Handle) } } else { { nav.push(EarthRoute.Stream(true)) } }
                }
            },
            // Private stake (derth) is notes, not bank balances, so it joins
            // the portfolio here: its ERTH value, the derth amount beneath.
            // An undelegation waiting for its payout shows from this wallet's
            // own record until the chain mints the payout to it.
            holdings = state?.shielded.orEmpty()
                .filterKeys { it.startsWith("derth/") }
                .map { (denom, amount) ->
                    val op = Vintages.parse(denom)?.validator ?: denom.removePrefix("derth/")
                    Holding(
                        denom = denom,
                        symbol = "Staked (private)",
                        amount = env.derthValue(amount, op),
                        detail = "${formatUerth(amount)} derth · $op",
                    )
                } + state?.unstaking.orEmpty().map { u ->
                    Holding(
                        denom = "unstaking/${u.txHash}",
                        symbol = "Unstaking (private)",
                        amount = u.value ?: env.derthValue(u.derth, u.validator),
                        detail = u.dueBy?.let { "Arrives by about ${date(it)}" } ?: "Arrives once the unbonding period ends",
                    )
                },
            onSeeAllActivity = { nav.push(EarthRoute.Activity) },
            modifier = inset,
            contentPadding = env.padding,
        )

        EarthRoute.Swap -> SwapScreen(
            // ANML exists only as notes and the dex refuses it on every
            // transparent leg, so the swap is a note swap from shielded
            // balances both ways.
            erthUerth = state?.shieldedErthUerth,
            anmlUnits = state?.let { it.shielded["uanml"] ?: 0L },
            pools = env.marketsState?.pools,
            swapFeePercent = env.marketsState?.swapFeePercent,
            onSwap = { denomIn, amountIn, denomOut, minOut, onSuccess ->
                tx.requestPrivate(
                    details = TxConfirmDetails(
                        action = "Swap",
                        msgTypeUrl = PrivateMsgs.NOTE_SWAP,
                        balanceUerth = 0L,
                        amountLabel = "You pay",
                        amountValue = "${formatUerth(amountIn.toLong())} " +
                            denomIn.removePrefix("u").uppercase(),
                        minReceived = "${formatUerth(minOut.toLong())} " +
                            denomOut.removePrefix("u").uppercase(),
                    ),
                    shieldedErth = loaded.shieldedErthUerth,
                    onSuccess = onSuccess,
                    run = { ctx ->
                        // An amount past a note's range is refused, never truncated.
                        PrivacySession.wallet(ctx).noteSwap(denomIn, amountIn.longValueExact(), denomOut, minOut.longValueExact()).hash
                    },
                )
            },
            modifier = inset,
        )

        EarthRoute.Explore -> {
            // Pushed rather than a tab now, so it loads on entry instead of on
            // tab selection.
            LaunchedEffect(Unit) { env.explore.refresh() }
            ExploreScreen(
                state = env.exploreState,
                onTx = { nav.push(EarthRoute.TransactionDetail(it)) },
                modifier = inset,
            )
        }

        // Both wait for the wallet's read: an empty QR, or "that leaves
        // nothing for the fee" against a balance not read yet, is wrong.
        EarthRoute.Receive -> if (state == null) LoadingScreen(inset) else ReceiveScreen(
            state = ReceiveUiState(address = loaded.address, shieldedAddress = loaded.shieldedAddress),
            modifier = inset,
        )

        EarthRoute.Send -> if (state == null) LoadingScreen(inset) else SendFlow(
            state = loaded,
            tx = tx,
            // The send is re-read by AppRefresh once the wallet sees its block.
            onSent = {},
            modifier = inset,
        )

        EarthRoute.Activity -> ActivityScreen(rows = env.activity, view = env.activityView, onOpen = { host.openActivity = it.id }, modifier = inset)

        EarthRoute.Settings -> {
            var forgetting by remember { mutableStateOf(false) }
            SettingsScreen(
                items = settingsItems(nav, state, env.personal) { forgetting = true },
                version = env.version,
                modifier = inset,
            )
            if (forgetting) {
                AlertDialog(
                    onDismissRequest = { forgetting = false },
                    title = { Text("Forget private data?") },
                    text = {
                        Text(
                            "Deletes this wallet's shielded notes, registration record and sync data from this phone. " +
                                "Nothing on chain changes: the next sync finds everything again from the recovery phrase.",
                        )
                    },
                    confirmButton = {
                        TextButton(onClick = {
                            forgetting = false
                            env.onCloseWebApp()
                            val addr = runCatching { walletAddress(env.context) }.getOrNull().orEmpty()
                                .ifEmpty { loaded.address }
                            network.erth.wallet.ui.apps.WebAppPermissions.revokeWallet(env.context, addr)
                            network.erth.wallet.ui.apps.WebAppPermissions.clearWebViewData()
                            env.scope.launch {
                                withContext(Dispatchers.IO) { runCatching { PrivacySession.forgetPrivateData(env.context) } }
                                env.onRefresh()
                            }
                        }) { Text("Forget") }
                    },
                    dismissButton = {
                        TextButton(onClick = { forgetting = false }) { Text("Cancel") }
                    },
                )
            }
        }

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
            WalletsScreen(
                state = env.walletsState,
                // Switching wallets changes whose balance every other screen
                // is showing, so the whole app reloads rather than the list
                // alone. Anything less leaves a stale balance behind a stale
                // address.
                onSelect = { index ->
                    env.onSwitchWallet(index)
                    nav.pop()
                },
                onCreate = {
                    env.wallets.beginCreate()
                    nav.push(EarthRoute.CreateWallet)
                },
                onImport = {
                    env.wallets.clearError()
                    nav.push(EarthRoute.ImportWallet)
                },
                onDelete = { confirmingDelete = true },
                // The top bar's name comes from the wallet read.
                onRename = { name -> env.walletsState?.selectedIndex?.let { env.wallets.rename(it, name) { env.onRefresh() } } },
                modifier = inset,
            )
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
            // The phrase goes when the screen does, and when the app is backgrounded.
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
                        // createWallet selects the new wallet, so this is a switch
                        // and has to invalidate like one.
                        env.onSwitchWallet(-1)
                        // Started from a move: on to its passport step, for the new wallet.
                        if (host.creatingForMove) {
                            host.creatingForMove = false
                            host.moveTarget = SecureWalletManager.getSelectedWalletIndex()
                            host.moveTargetNew = true
                            nav.pop()
                            return@confirmCreate
                        }
                        // Back past the phrase, not onto it: the draft is gone
                        // once stored, and returning to a screen that would show
                        // it empty is worse than not returning.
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

private fun settingsItems(nav: EarthNavController, state: WalletUiState?, personal: PersonalState?, onForgetPrivate: () -> Unit): List<SettingsItem> =
    listOf(
        SettingsItem(
            title = "Identity",
            // Null, not "Not registered", while the wallet is still loading.
            // Falling back to the empty state made this assert a fact about
            // whichever wallet had just been switched to, before anything had
            // been read about it.
            // The handle with it: it is managed from Identity, and only a
            // verified human holds one.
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
            title = "Forget private data",
            subtitle = "Delete this wallet's shielded data from this phone",
            icon = R.drawable.ic_lock,
            onClick = onForgetPrivate,
        ),
        SettingsItem(
            title = "Wallets",
            subtitle = state?.name?.takeIf { it.isNotBlank() },
            icon = R.drawable.ic_wallet,
            onClick = { nav.push(EarthRoute.Wallets) },
        ),
        SettingsItem(
            title = "Explorer",
            subtitle = "Blocks, validators and registrations",
            icon = R.drawable.ic_home_explore,
            onClick = { nav.push(EarthRoute.Explore) },
        ),
        SettingsItem(
            title = "Unlocking",
            subtitle = "PIN and biometrics",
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
            title = "About",
            icon = R.drawable.ic_info,
            onClick = { nav.push(EarthRoute.About) },
        ),
    )
