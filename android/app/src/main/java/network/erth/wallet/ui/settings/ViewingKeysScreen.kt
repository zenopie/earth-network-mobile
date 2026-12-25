package network.erth.wallet.ui.settings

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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import network.erth.wallet.privacy.PrivacySession
import network.erth.wallet.privacy.keys.PaymentDisclosure
import network.erth.wallet.ui.components.Clipboard
import network.erth.wallet.ui.components.EarthDetailRow
import network.erth.wallet.ui.components.SecureScreen
import network.erth.wallet.ui.designsystem.component.EarthHorizontalDivider
import network.erth.wallet.ui.designsystem.theme.colors.EarthColors
import network.erth.wallet.ui.designsystem.theme.typography.EarthTypography
import network.erth.wallet.ui.theme.EarthAccent
import network.erth.wallet.ui.theme.EarthTheme

private data class EncodedViewingKeys(
    val fvk: String,
    val ivk: String,
    val ovk: String,
)

/**
 * Orchard-grade viewing keys (`erthfvk1…`, `erthivk1…`, `erthovk1…`) and
 * zero-trust per-transaction payment disclosure (`erthpay1…`) verification.
 * Mirrors iOS `ViewingKeysScreen.swift`.
 */
@Composable
fun ViewingKeysScreen(modifier: Modifier = Modifier) {
    SecureScreen()
    val context = LocalContext.current
    val dimens = EarthTheme.dimens

    var keys by remember { mutableStateOf<EncodedViewingKeys?>(null) }
    var loaded by remember { mutableStateOf(false) }
    var revealed by remember { mutableStateOf<Set<String>>(emptySet()) }
    var copied by remember { mutableStateOf<String?>(null) }
    var disclosureInput by remember { mutableStateOf("") }
    var decodedDisclosure by remember { mutableStateOf<PaymentDisclosure?>(null) }
    var decodeError by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(Unit) {
        keys = withContext(Dispatchers.IO) {
            runCatching {
                val w = PrivacySession.wallet(context)
                EncodedViewingKeys(
                    fvk = w.fullViewingKey.encode(),
                    ivk = w.incomingViewingKey.encode(),
                    ovk = w.outgoingViewingKey.encode(),
                )
            }.getOrNull()
        }
        loaded = true
    }

    LaunchedEffect(copied) {
        if (copied != null) {
            delay(2_000)
            copied = null
        }
    }

    // Clear revealed viewing keys when backgrounded or leaving the screen.
    @Suppress("DEPRECATION")
    val owner = LocalLifecycleOwner.current
    DisposableEffect(owner) {
        val obs = LifecycleEventObserver { _, e ->
            if (e == Lifecycle.Event.ON_STOP) {
                revealed = emptySet()
            }
        }
        owner.lifecycle.addObserver(obs)
        onDispose {
            owner.lifecycle.removeObserver(obs)
            revealed = emptySet()
            keys = null
        }
    }

    Column(
        modifier
            .fillMaxSize()
            .background(EarthColors.Surfaces.bgPrimary)
            .verticalScroll(rememberScrollState())
            .padding(horizontal = dimens.gutter, vertical = 20.dp),
        verticalArrangement = Arrangement.spacedBy(20.dp),
    ) {
        Text(
            text = "Viewing keys let watch-only wallets, apps, or auditors read shielded history without ever being able to spend your funds.",
            style = EarthTypography.textMd,
            color = EarthColors.Text.textSecondary,
        )

        val k = keys
        if (k != null) {
            ViewingKeyCard(
                id = "fvk",
                title = "Full Viewing Key",
                badge = "erthfvk1…",
                detail = "Sees live balances, incoming notes, spends, and outgoing payments. Cannot spend funds.",
                value = k.fvk,
                shown = "fvk" in revealed,
                copied = copied == "fvk",
                onToggle = { revealed = if ("fvk" in revealed) revealed - "fvk" else revealed + "fvk" },
                onCopy = {
                    Clipboard.copy(context, "Full Viewing Key", k.fvk)
                    copied = "fvk"
                },
            )
            ViewingKeyCard(
                id = "ivk",
                title = "Incoming Viewing Key",
                badge = "erthivk1…",
                detail = "Sees incoming shielded notes only. Cannot detect spends or outgoing payments.",
                value = k.ivk,
                shown = "ivk" in revealed,
                copied = copied == "ivk",
                onToggle = { revealed = if ("ivk" in revealed) revealed - "ivk" else revealed + "ivk" },
                onCopy = {
                    Clipboard.copy(context, "Incoming Viewing Key", k.ivk)
                    copied = "ivk"
                },
            )
            ViewingKeyCard(
                id = "ovk",
                title = "Outgoing Viewing Key",
                badge = "erthovk1…",
                detail = "Recovers payments you sent (recipients, amounts, memos). Cannot see incoming funds.",
                value = k.ovk,
                shown = "ovk" in revealed,
                copied = copied == "ovk",
                onToggle = { revealed = if ("ovk" in revealed) revealed - "ovk" else revealed + "ovk" },
                onCopy = {
                    Clipboard.copy(context, "Outgoing Viewing Key", k.ovk)
                    copied = "ovk"
                },
            )
        } else if (loaded) {
            Text(
                text = "Unlock your wallet to view keys.",
                style = EarthTypography.textMd,
                color = EarthColors.Text.textTertiary,
            )
        }

        EarthHorizontalDivider()

        // Inspect Payment Proof section
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(
                text = "Inspect Payment Proof",
                style = EarthTypography.textMd,
                fontWeight = FontWeight.SemiBold,
                color = EarthColors.Text.textPrimary,
            )
            Text(
                text = "Paste an erthpay1… per-transaction payment disclosure to inspect its transaction hash, action index, and recipient address without revealing any account viewing key.",
                style = EarthTypography.textSm,
                color = EarthColors.Text.textSecondary,
            )

            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(12.dp))
                    .background(EarthColors.Surfaces.bgSecondary)
                    .padding(12.dp),
            ) {
                if (disclosureInput.isEmpty()) {
                    Text(
                        text = "erthpay1…",
                        style = EarthTypography.textSm.copy(
                            fontFamily = FontFamily.Monospace,
                            fontSize = 13.sp,
                        ),
                        color = EarthColors.Text.textDisabled,
                    )
                }
                BasicTextField(
                    value = disclosureInput,
                    onValueChange = { newVal ->
                        disclosureInput = newVal
                        val trimmed = newVal.trim()
                        if (trimmed.isEmpty()) {
                            decodedDisclosure = null
                            decodeError = null
                        } else {
                            runCatching { PaymentDisclosure.decode(trimmed) }.fold(
                                onSuccess = {
                                    decodedDisclosure = it
                                    decodeError = null
                                },
                                onFailure = { e ->
                                    decodedDisclosure = null
                                    decodeError = "Invalid payment proof (${e.message ?: "malformed"})"
                                },
                            )
                        }
                    },
                    textStyle = EarthTypography.textSm.copy(
                        fontFamily = FontFamily.Monospace,
                        fontSize = 13.sp,
                        color = EarthColors.Text.textPrimary,
                    ),
                    cursorBrush = SolidColor(EarthAccent.ink),
                    keyboardOptions = KeyboardOptions(
                        keyboardType = KeyboardType.Ascii,
                        autoCorrectEnabled = false,
                        capitalization = KeyboardCapitalization.None,
                    ),
                    modifier = Modifier.fillMaxWidth(),
                )
            }

            decodeError?.let { err ->
                Text(
                    text = err,
                    style = EarthTypography.textSm,
                    color = EarthColors.Text.textError,
                )
            }

            decodedDisclosure?.let { d ->
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(16.dp))
                        .background(EarthColors.Surfaces.bgSecondary)
                        .padding(horizontal = 16.dp, vertical = 12.dp),
                ) {
                    val txHex = d.txHash.joinToString("") { "%02x".format(it.toInt() and 0xff) }
                    EarthDetailRow(label = "Tx Hash", value = txHex)
                    EarthDetailRow(label = "Action Index", value = "#${d.actionIdx}")
                    EarthDetailRow(label = "Recipient", value = d.recipient.encode())
                }
            }
        }

        Spacer(Modifier.height(12.dp))
    }
}

@Composable
private fun ViewingKeyCard(
    id: String,
    title: String,
    badge: String,
    detail: String,
    value: String,
    shown: Boolean,
    copied: Boolean,
    onToggle: () -> Unit,
    onCopy: () -> Unit,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .background(EarthColors.Surfaces.bgSecondary)
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = title,
                style = EarthTypography.textMd,
                fontWeight = FontWeight.SemiBold,
                color = EarthColors.Text.textPrimary,
                modifier = Modifier.weight(1f),
            )
            Text(
                text = badge,
                style = EarthTypography.textSm.copy(fontFamily = FontFamily.Monospace),
                color = EarthAccent.ink,
            )
        }
        Text(
            text = detail,
            style = EarthTypography.textSm,
            color = EarthColors.Text.textSecondary,
        )
        if (shown) {
            SelectionContainer {
                Text(
                    text = value,
                    style = EarthTypography.textXs.copy(
                        fontFamily = FontFamily.Monospace,
                        fontSize = 12.sp,
                    ),
                    color = EarthColors.Text.textPrimary,
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(12.dp))
                        .background(EarthColors.Surfaces.bgPrimary)
                        .padding(12.dp),
                )
            }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Box(
                modifier = Modifier
                    .clip(CircleShape)
                    .background(EarthColors.Surfaces.bgPrimary)
                    .clickable(onClick = onToggle)
                    .padding(horizontal = 12.dp, vertical = 8.dp),
            ) {
                Text(
                    text = if (shown) "Hide" else "Reveal",
                    style = EarthTypography.textSm,
                    fontWeight = FontWeight.SemiBold,
                    color = EarthColors.Text.textPrimary,
                )
            }
            Box(
                modifier = Modifier
                    .clip(CircleShape)
                    .background(EarthAccent.tint)
                    .clickable(onClick = onCopy)
                    .padding(horizontal = 12.dp, vertical = 8.dp),
            ) {
                Text(
                    text = if (copied) "Copied" else "Copy",
                    style = EarthTypography.textSm,
                    fontWeight = FontWeight.SemiBold,
                    color = EarthAccent.ink,
                )
            }
        }
    }
}
