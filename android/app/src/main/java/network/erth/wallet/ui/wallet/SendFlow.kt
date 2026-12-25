package network.erth.wallet.ui.wallet

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import com.google.protobuf.ByteString
import cosmos.base.v1beta1.CoinOuterClass
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import network.erth.earth.proto.shielded.MsgShield
import network.erth.wallet.Constants
import network.erth.wallet.chain.Bank
import network.erth.wallet.chain.EarthTx
import network.erth.wallet.crypto.Bech32
import network.erth.wallet.privacy.PrivacySession
import network.erth.wallet.privacy.chain.PrivacyQueries
import network.erth.wallet.privacy.handles.HandleDirectory
import network.erth.wallet.privacy.handles.Handles
import network.erth.wallet.privacy.keys.ShieldedAddress
import network.erth.wallet.privacy.tx.PrivateMsgs
import network.erth.wallet.ui.components.asAmountInput
import network.erth.wallet.ui.components.formatUerth
import network.erth.wallet.ui.components.fromBaseUnits
import network.erth.wallet.ui.components.toUerthOrNull
import network.erth.wallet.ui.tx.TxConfirmDetails
import network.erth.wallet.ui.tx.TxController
import network.erth.wallet.wallet.SecureWalletManager

/**
 * Send: the form, Private/Public source selection, validation, and confirmation gate.
 * Mirrors iOS `SendSheet.swift`.
 */
@Composable
fun SendFlow(
    state: WalletUiState,
    tx: TxController,
    onSent: () -> Unit,
    modifier: Modifier = Modifier,
    /** Address scanned by the top-bar QR scanner; consumed on arrival. */
    scannedRecipient: String? = null,
    onScannedConsumed: () -> Unit = {},
) {
    var recipient by remember { mutableStateOf("") }
    var amount by remember { mutableStateOf("") }
    var sourceShielded by remember { mutableStateOf(true) }
    val scope = rememberCoroutineScope()

    LaunchedEffect(scannedRecipient) {
        if (!scannedRecipient.isNullOrBlank()) {
            recipient = scannedRecipient.trim()
            onScannedConsumed()
        }
    }

    // A handle ("@alice" or "alice") is looked up in the whole directory,
    // downloaded in full and cached, never asked about alone.
    val toHandle = Handles.looksLikeHandle(recipient)
    var resolution: HandleDirectory.Resolution? by remember { mutableStateOf(null) }
    var resolving by remember { mutableStateOf(false) }
    LaunchedEffect(recipient) {
        resolution = null
        if (!toHandle || Handles.parse(recipient) == null) return@LaunchedEffect
        delay(400)
        resolving = true
        resolution = withContext(Dispatchers.IO) {
            runCatching { PrivacyQueries.handles.resolveForPayment(recipient) }
                .getOrElse { HandleDirectory.Resolution.NotPayable("Couldn't load the handle directory: ${it.message ?: "network error"}") }
        }
        resolving = false
    }
    val handleTarget = (resolution as? HandleDirectory.Resolution.Payable)

    val toShielded = recipient.startsWith(ShieldedAddress.HRP + "1")
    val fromNotes = toShielded || sourceShielded

    // Spendable token pills matching iOS SendSheet.swift:
    // Private: [ERTH, ANML]
    // Public: non-ANML bank holdings (excluding non-spendable derth/ and dexlp/)
    val holdings = if (fromNotes) {
        listOf(
            Holding(denom = Constants.UERTH_DENOM, symbol = "ERTH", amount = state.shielded[Constants.UERTH_DENOM] ?: 0L),
            Holding(denom = "uanml", symbol = "ANML", amount = state.shielded["uanml"] ?: 0L),
        )
    } else {
        state.holdings
            .filter { h ->
                h.denom != "uanml" &&
                    !h.denom.startsWith("derth/") &&
                    !h.denom.startsWith("dexlp/")
            }
            .ifEmpty {
                listOf(Holding(denom = Constants.UERTH_DENOM, symbol = "ERTH", amount = state.balanceUerth))
            }
    }

    var selectedDenom by remember { mutableStateOf(Constants.UERTH_DENOM) }
    val selected = holdings.firstOrNull { it.denom == selectedDenom } ?: holdings.first()
    LaunchedEffect(fromNotes) {
        if (holdings.none { it.denom == selectedDenom }) {
            selectedDenom = holdings.first().denom
        }
    }

    val availableUnits = if (fromNotes) {
        state.shielded[selected.denom] ?: 0L
    } else {
        state.holdings.firstOrNull { it.denom == selected.denom }?.amount
            ?: if (selected.denom == Constants.UERTH_DENOM) state.balanceUerth else 0L
    }

    val sendingErth = selected.denom == Constants.UERTH_DENOM
    val feeUerth = if (fromNotes) {
        TxController.feeFor(TxController.PRIVATE_GAS_ESTIMATE)
    } else {
        TxController.DEFAULT_FEE_UERTH
    }
    val maxUnits = if (sendingErth) (availableUnits - feeUerth).coerceAtLeast(0L) else availableUnits.coerceAtLeast(0L)
    val amountUerth = amount.toUerthOrNull()

    val recipientError = when {
        recipient.isEmpty() -> null
        toHandle && Handles.parse(recipient) == null -> "A handle is 3-32 of a-z, 0-9 and -."
        toHandle -> (resolution as? HandleDirectory.Resolution.NotPayable)?.reason
            ?: handleTarget?.takeIf { it.address.encode() == state.shieldedAddress }?.let { "@${it.entry.handle} names this wallet's own address." }
        toShielded && !ShieldedAddress.isShielded(recipient) -> "Not a valid shielded address."
        toShielded && recipient == state.shieldedAddress -> "That is this wallet's own shielded address."
        toShielded -> null
        fromNotes && !toShielded && !toHandle && selected.denom == "uanml" ->
            "ANML is private-only. Send to a shielded address (erthz1…) or @handle."
        !recipient.startsWith("earth1") -> "Not a valid earth address."
        recipient.length < 39 -> "Not a valid earth address."
        runCatching { Bech32.decodeWithHrp(recipient) }.getOrNull()?.takeIf { it.hrp == "earth" }?.data?.size != 20 ->
            "Not a valid earth address."
        !fromNotes && recipient == state.address -> "That is this wallet's own address."
        else -> null
    }

    val amountError = when {
        amount.isEmpty() -> null
        amountUerth == null -> "Enter an amount, for example 1.5."
        amountUerth <= 0 -> "Enter more than zero."
        fromNotes && amountUerth > availableUnits -> "That is more than your private ${selected.symbol}."
        fromNotes && state.shieldedErthUerth <= 0 -> "You need private ERTH to pay the fee."
        fromNotes && sendingErth && amountUerth + feeUerth > availableUnits -> "That leaves nothing for the fee."
        fromNotes && !sendingErth && state.shieldedErthUerth < feeUerth -> "You need private ERTH to pay the fee."
        fromNotes -> null
        amountUerth > availableUnits -> "That is more than your public ${selected.symbol}."
        sendingErth && amountUerth + feeUerth > state.balanceUerth -> "That leaves nothing for the fee."
        !sendingErth && state.balanceUerth < feeUerth -> "You need a little ERTH to pay the fee."
        else -> null
    }

    val valid = recipient.isNotEmpty() && amount.isNotEmpty() &&
        recipientError == null && amountError == null && amountUerth != null &&
        (!toHandle || (handleTarget != null && !resolving))

    val recipientHint = when {
        !toHandle -> null
        resolving -> "Looking up handle…"
        handleTarget != null -> "@${handleTarget.entry.handle} → ${Handles.truncate(handleTarget.entry.address)} · " +
            if (fromNotes) "sent privately" else "shielded from your public balance"
        else -> null
    }

    fun clear() {
        recipient = ""
        amount = ""
    }

    fun payHandle(valueUerth: Long) = scope.launch {
        val r = withContext(Dispatchers.IO) { runCatching { PrivacyQueries.handles.resolveForPayment(recipient) } }
        val target = r.getOrNull()
        if (target !is HandleDirectory.Resolution.Payable) {
            resolution = target ?: HandleDirectory.Resolution.NotPayable("Couldn't load the handle directory: ${r.exceptionOrNull()?.message ?: "network error"}")
            return@launch
        }
        resolution = target
        val to = target.address
        val label = target.entry.address
        val labelTitle = "To @${target.entry.handle}"
        if (fromNotes) {
            tx.requestPrivate(
                details = TxConfirmDetails(
                    action = "Pay @${target.entry.handle} privately",
                    msgTypeUrl = PrivateMsgs.SEND,
                    balanceUerth = 0L,
                    amountLabel = "Amount",
                    amountValue = "${formatUerth(valueUerth)} ${selected.symbol}",
                    recipient = label,
                    recipientLabel = labelTitle,
                ),
                shieldedErth = state.shieldedErthUerth,
                onSuccess = { clear(); onSent() },
                run = { ctx -> PrivacySession.wallet(ctx).send(to, selected.denom, valueUerth, counterparty = "@${target.entry.handle}").hash },
            )
        } else {
            tx.request(
                details = TxConfirmDetails(
                    action = "Pay @${target.entry.handle} from your public balance",
                    msgTypeUrl = PrivateMsgs.SHIELD,
                    balanceUerth = state.balanceUerth,
                    amountLabel = "Amount",
                    amountValue = "${formatUerth(valueUerth)} ${selected.symbol}",
                    recipient = label,
                    recipientLabel = labelTitle,
                ),
                onSuccess = { clear(); onSent() },
                build = { ctx ->
                    val out = PrivacySession.wallet(ctx).payout(selected.denom, to)
                    val msg = MsgShield.newBuilder()
                        .setSender(SecureWalletManager.getWalletAddress(ctx).orEmpty())
                        .setAmount(CoinOuterClass.Coin.newBuilder().setDenom(selected.denom).setAmount(valueUerth.toString()))
                        .setPc(ByteString.copyFrom(out.pc.toBytes()))
                        .setCiphertext(ByteString.copyFrom(out.ciphertext))
                        .build()
                    listOf(EarthTx.anyOf(PrivateMsgs.SHIELD, msg))
                },
            )
        }
    }

    SendScreen(
        recipient = recipient,
        onRecipientChange = { recipient = it.trim() },
        amount = amount,
        onAmountChange = { amount = it.asAmountInput(amount) },
        balanceLabel = "${formatUerth(availableUnits)} ${selected.symbol} available",
        onMax = { amount = if (maxUnits > 0L) maxUnits.fromBaseUnits() else "" },
        selected = selected,
        holdings = holdings,
        onSelectToken = { selectedDenom = it.denom; amount = "" },
        toShielded = toShielded,
        sourceIsShielded = sourceShielded,
        onToggleSource = { sourceShielded = !sourceShielded; amount = "" },
        recipientError = recipientError,
        amountError = amountError,
        recipientHint = recipientHint,
        canSubmit = valid,
        modifier = modifier,
        onSend = {
            if (!valid) return@SendScreen
            val valueUerth = amountUerth ?: return@SendScreen
            if (toHandle) {
                payHandle(valueUerth)
                return@SendScreen
            }
            val to = recipient
            if (fromNotes) {
                if (toShielded) {
                    val shieldedAddr = ShieldedAddress.decode(to)
                    tx.requestPrivate(
                        details = TxConfirmDetails(
                            action = "Send ${selected.symbol} privately",
                            msgTypeUrl = PrivateMsgs.SEND,
                            balanceUerth = 0L,
                            amountLabel = "Amount",
                            amountValue = "${formatUerth(valueUerth)} ${selected.symbol}",
                            recipient = to,
                        ),
                        shieldedErth = state.shieldedErthUerth,
                        onSuccess = { clear(); onSent() },
                        run = { ctx -> PrivacySession.wallet(ctx).send(shieldedAddr, selected.denom, valueUerth, counterparty = Handles.truncate(to)).hash },
                    )
                } else {
                    // Private source to transparent earth1… address = Unshield.
                    tx.requestPrivate(
                        details = TxConfirmDetails(
                            action = "Unshield ${selected.symbol}",
                            msgTypeUrl = PrivateMsgs.SEND,
                            balanceUerth = 0L,
                            amountLabel = "Amount",
                            amountValue = "${formatUerth(valueUerth)} ${selected.symbol}",
                            recipient = to,
                        ),
                        shieldedErth = state.shieldedErthUerth,
                        onSuccess = { clear(); onSent() },
                        run = { ctx -> PrivacySession.wallet(ctx).unshield(to, selected.denom, valueUerth).hash },
                    )
                }
                return@SendScreen
            }
            tx.request(
                details = TxConfirmDetails(
                    action = "Send ${selected.symbol}",
                    msgTypeUrl = "/cosmos.bank.v1beta1.MsgSend",
                    balanceUerth = state.balanceUerth,
                    amountLabel = "Amount",
                    amountValue = "${formatUerth(valueUerth)} ${selected.symbol}",
                    recipient = to,
                ),
                onSuccess = { clear(); onSent() },
                build = { ctx ->
                    val from = SecureWalletManager.getWalletAddress(ctx).orEmpty()
                    listOf(
                        Bank.msgSend(
                            from,
                            to,
                            selected.denom,
                            valueUerth.toString(),
                        ),
                    )
                },
            )
        },
    )
}
