package network.erth.wallet.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import network.erth.wallet.privacy.PrivacySession
import network.erth.wallet.privacy.PrivacyWallet
import network.erth.wallet.privacy.handles.Handles
import network.erth.wallet.privacy.sync.PendingMove
import network.erth.wallet.privacy.tx.PrivateMsgs
import network.erth.wallet.ui.navigation.EarthRoute
import network.erth.wallet.ui.personhood.PersonhoodScreen
import network.erth.wallet.ui.privacy.HandleScreen
import network.erth.wallet.ui.privacy.MoveToWalletScreen
import network.erth.wallet.ui.privacy.NotesScreen
import network.erth.wallet.ui.privacy.renewSoonText
import network.erth.wallet.ui.tx.TxConfirmDetails
import network.erth.wallet.ui.tx.TxController
import network.erth.wallet.wallet.SecureWalletManager

@Composable
internal fun EarthIdentityRoute(route: EarthRoute, env: EarthRouteEnv) {
    val nav = env.nav
    val tx = env.tx
    val state = env.state
    val loaded = env.loaded
    val inset = env.inset
    val host = env.host
    val personal = env.personal

    when (route) {
        EarthRoute.Personhood -> {
            LaunchedEffect(Unit) { env.privacy.refresh() }
            // After a switch: what the identity this one replaced can bring here (it syncs that wallet).
            var moveOffer by remember { mutableStateOf<PrivacySession.MoveOffer?>(null) }
            var offerTick by remember { mutableStateOf(0) }
            LaunchedEffect(loaded.registered, offerTick, env.refreshVersion) {
                moveOffer = if (!loaded.registered) null else withContext(Dispatchers.IO) { runCatching { PrivacySession.moveOffer(env.context) }.getOrNull() }
            }
            fun bring(kind: String) {
                val offer = moveOffer ?: return
                val handle = kind == PendingMove.HANDLE
                tx.requestPrivate(
                    details = TxConfirmDetails(
                        action = if (handle) "Bring @${offer.handle} to this identity" else "Bring your Caretaker split to this identity",
                        msgTypeUrl = if (handle) PrivateMsgs.MOVE_HANDLE else PrivateMsgs.MOVE_CARETAKER,
                        balanceUerth = 0L,
                        // The identity this one replaced pays: another wallet's, or this one's.
                        rows = listOf("Fee paid by" to if (offer.withinWallet) "This wallet (its private ERTH)" else "${offer.fromName} (its private ERTH)"),
                    ),
                    shieldedErth = offer.feeErth,
                    onSuccess = { offerTick++ },
                    run = run@{ ctx ->
                        if (offer.withinWallet) {
                            // This wallet's earlier identity: one phrase holds both secrets.
                            val w = PrivacySession.wallet(ctx)
                            w.sync()
                            return@run (if (handle) w.moveHandleWithin(offer.fromGeneration, expected = offer.handle) else w.moveCaretakerWithin(offer.fromGeneration)).hash
                        }
                        // Proven with both identities' secrets: this wallet's (the successor)
                        // and the previous one's, which builds and pays for the tx.
                        val to = PrivacySession.selfAsSuccessor(ctx)
                        val from = PrivacySession.walletAt(ctx, offer.fromIndex)
                        from.sync()
                        val rec = PrivacySession.recorderFor(ctx, PrivacySession.storeIdOf(to.keys))
                        (if (handle) from.moveHandle(to, rec, expected = offer.handle) else from.moveCaretaker(to, rec)).hash
                    },
                )
            }
            PersonhoodScreen(
                registered = state?.registered,
                onRegister = env.onRegister,
                onHandle = { nav.push(EarthRoute.Handle) },
                onSwitch = { host.moveTarget = null; host.moveTargetNew = false; nav.push(EarthRoute.SwitchIdentity) },
                registeredBefore = loaded.registeredBefore,
                handle = personal?.handle,
                moveOffer = moveOffer,
                onBringHandle = { bring(PendingMove.HANDLE) },
                onBringVote = { bring(PendingMove.CARETAKER) },
                onCheckMoves = {
                    env.scope.launch {
                        withContext(Dispatchers.IO) {
                            moveOffer?.takeIf { !it.withinWallet }?.let { o ->
                                runCatching {
                                    val from = PrivacySession.walletAt(env.context, o.fromIndex)
                                    from.resolvePendingMoves()
                                    PrivacySession.retryMoveRecords(env.context, from)
                                }
                            }
                            runCatching { PrivacySession.wallet(env.context).resolvePendingMoves() }
                        }
                        offerTick++
                        env.privacy.refreshPersonal()
                    }
                },
                modifier = inset,
            )
        }

        EarthRoute.Handle -> {
            LaunchedEffect(Unit) { env.privacy.refreshPersonal() }
            // Renew-only: the wallet refuses a bind that would change the handle held.
            fun renewHandle(h: String) = tx.requestPrivate(
                details = TxConfirmDetails(
                    action = "Renew @$h for a year",
                    msgTypeUrl = PrivateMsgs.BIND_HANDLE,
                    balanceUerth = 0L,
                    recipient = "@$h · ${Handles.truncate(loaded.shieldedAddress)}",
                    recipientLabel = "Pays",
                ),
                estimatedFee = TxController.feeFor(TxController.BIND_HANDLE_GAS_ESTIMATE),
                shieldedErth = loaded.shieldedErthUerth,
                run = { ctx -> PrivacySession.wallet(ctx).bindHandle(h, renewOnly = true).hash },
            )
            HandleScreen(
                state = personal,
                now = env.now,
                onClaim = { h ->
                    val changing = personal?.handle?.isNotEmpty() == true
                    tx.requestPrivate(
                        details = TxConfirmDetails(
                            action = if (changing) "Change handle to @$h" else "Claim @$h",
                            msgTypeUrl = PrivateMsgs.BIND_HANDLE,
                            balanceUerth = 0L,
                            recipient = "@$h · ${Handles.truncate(loaded.shieldedAddress)}",
                            recipientLabel = "Pays",
                        ),
                        estimatedFee = TxController.feeFor(TxController.BIND_HANDLE_GAS_ESTIMATE),
                        shieldedErth = loaded.shieldedErthUerth,
                        run = { ctx -> PrivacySession.wallet(ctx).bindHandle(h).hash },
                    )
                },
                onRenew = {
                    val h = personal?.handle.orEmpty()
                    if (h.isNotEmpty()) renewHandle(h)
                },
                onRenewAddressed = { h -> if (personal?.handle.isNullOrEmpty()) renewHandle(h) },
                onRelease = {
                    val h = personal?.handle.orEmpty()
                    tx.requestPrivate(
                        details = TxConfirmDetails(
                            action = "Release @$h",
                            msgTypeUrl = PrivateMsgs.BIND_HANDLE,
                            balanceUerth = 0L,
                        ),
                        estimatedFee = TxController.feeFor(TxController.BIND_HANDLE_GAS_ESTIMATE),
                        shieldedErth = loaded.shieldedErthUerth,
                        run = { ctx -> PrivacySession.wallet(ctx).releaseHandle().hash },
                    )
                },
                onShare = { h -> env.shareText("Pay me privately on Earth: @$h · join with https://erth.network/ref/$h") },
                modifier = inset,
            )
        }

        EarthRoute.SwitchIdentity -> {
            LaunchedEffect(Unit) { env.privacy.refreshPersonal(); env.wallets.refresh() }
            // What a chosen target already holds.
            var targetWarning by remember { mutableStateOf<String?>(null) }
            // One step only: what this identity's predecessor still holds that has not moved here.
            var unmoved by remember { mutableStateOf<String?>(null) }
            var claimFirst by remember { mutableStateOf<Int?>(null) }
            var claimReload by remember { mutableStateOf(0) }
            LaunchedEffect(claimReload, state?.anmlClaim) {
                val outlook = withContext(Dispatchers.IO) { runCatching { PrivacySession.wallet(env.context).claimOutlook() }.getOrNull() }
                claimFirst = outlook?.days?.takeIf { it > 0 }
            }
            LaunchedEffect(Unit) {
                val o = withContext(Dispatchers.IO) { runCatching { PrivacySession.moveOffer(env.context) }.getOrNull() }
                unmoved = o?.takeIf { it.anything }?.let {
                    val what = listOfNotNull(
                        it.handle.takeIf { h -> h.isNotEmpty() }?.let { h -> "@$h" },
                        "your caretaker vote".takeIf { _ -> it.voteLive },
                    ).joinToString(" and ").ifEmpty { "a move still in flight" }
                    if (it.withinWallet) "Your previous identity still holds $what."
                    else "${it.fromName} still holds $what."
                }
            }
            val walletList = env.walletsState?.wallets.orEmpty()
            fun check(idx: Int) {
                env.scope.launch {
                    val info = withContext(Dispatchers.IO) { runCatching { PrivacySession.targetInfo(env.context, idx) }.getOrNull() }
                    // What a move after the switch could not bring there, said up front.
                    // Any wallet can be a target: it registers its next unused identity.
                    targetWarning = when {
                        info == null -> null
                        info.handleRefusal != null || info.voteRefusal != null ->
                            listOfNotNull(info.handleRefusal?.let { "Handle can't move there: $it." }, info.voteRefusal?.let { "Vote can't move there: $it." }).joinToString(" ")
                        info.live -> "That wallet is registered · its identity is replaced"
                        info.registered -> "That wallet's registration may land first · then retry"
                        else -> null
                    }
                }
            }
            // What this identity holds whose lease ends soon: renewed first (it still can), its move after the switch has a full lease.
            val renewFirst = personal?.takeIf { it.identityLive }?.let { p ->
                renewSoonText(p.handle, p.handleEntry?.expiresAt ?: 0L, p.caretakerExpiresAt, env.now)
            }
            val current = env.walletsState?.selectedIndex ?: SecureWalletManager.getSelectedWalletIndex()
            LaunchedEffect(Unit) { host.creatingForMove = false; host.moveTarget?.let(::check) }
            MoveToWalletScreen(
                wallets = walletList,
                currentIndex = current,
                target = host.moveTarget,
                targetIsNew = host.moveTargetNew,
                targetWarning = targetWarning.takeIf { host.moveTarget != null },
                unmoved = unmoved,
                renewFirst = renewFirst,
                // Owed ANML stays with this identity: the next cannot claim those days.
                claimFirst = claimFirst,
                onClaimFirst = { env.onClaimAnml(); claimReload++ },
                onRenewFirst = {
                    val p = personal
                    val handleSoon = p != null && p.handle.isNotEmpty() &&
                        renewSoonText(p.handle, p.handleEntry?.expiresAt ?: 0L, 0L, env.now) != null
                    nav.push(if (handleSoon) EarthRoute.Handle else EarthRoute.Stream(true))
                },
                onPick = { idx -> host.moveTarget = idx; host.moveTargetNew = false; targetWarning = null; check(idx) },
                onNewWallet = {
                    host.creatingForMove = true
                    env.wallets.beginCreate()
                    nav.push(EarthRoute.CreateWallet)
                },
                onBack = { host.moveTarget = null; host.moveTargetNew = false; targetWarning = null },
                onScan = { target ->
                    // The target registers the same passport to its next
                    // identity: the chain treats it as a switch (the live
                    // leaf is zeroed).
                    if (target != current) env.onSwitchWallet(target)
                    host.moveTarget = null
                    nav.pop()
                    env.onRegister()
                },
                modifier = inset,
            )
        }

        EarthRoute.Notes -> {
            LaunchedEffect(Unit) { env.privacy.refresh() }
            NotesScreen(
                state = env.privacyState,
                shielded = loaded.shielded,
                syncError = state?.privacySyncError,
                onMerge = { denom ->
                    tx.requestPrivate(
                        details = TxConfirmDetails(
                            action = "Merge notes",
                            msgTypeUrl = PrivateMsgs.SEND,
                            balanceUerth = 0L,
                        ),
                        shieldedErth = loaded.shieldedErthUerth,
                        run = { ctx ->
                            val w = PrivacySession.wallet(ctx)
                            // Stake notes merge by a restake (owner-locked, two per proof).
                            (if (denom.startsWith(PrivacyWallet.DERTH_PREFIX)) w.mergeStake(denom) else w.merge(denom)).hash
                        },
                    )
                },
                modifier = inset,
            )
        }

        else -> Unit
    }
}
