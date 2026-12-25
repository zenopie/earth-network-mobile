package network.erth.wallet.ui.swap

import android.view.HapticFeedbackConstants
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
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
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import network.erth.wallet.R
import network.erth.wallet.chain.Dex
import network.erth.wallet.chain.math.SwapMath
import network.erth.wallet.ui.components.asAmountInput
import network.erth.wallet.ui.components.formatUerth
import network.erth.wallet.ui.components.fromBaseUnits
import network.erth.wallet.ui.components.toBaseUnits
import network.erth.wallet.ui.designsystem.theme.colors.EarthColors
import network.erth.wallet.ui.theme.EarthAccent
import network.erth.wallet.ui.theme.EarthTheme
import network.erth.wallet.ui.tx.TxController
import java.math.BigDecimal
import java.math.BigInteger
import java.text.NumberFormat
import java.util.Locale

data class SwapSubmission(
    val denomIn: String,
    val amountIn: BigInteger,
    val denomOut: String,
    val amountOut: BigInteger,
    val minOut: BigInteger,
    val slippageLabel: String,
    val priceImpact: Double,
    val feeErth: BigInteger,
)

/**
 * Swap A — Cash App-inspired full-stage numpad swap against Earth's shielded ERTH/ANML pool.
 *
 * Mirrors iOS SwapScreen:
 * - Single direction toggle pill (`ERTH ⇄ ANML`) + always-visible live exchange rate
 * - Giant centered amount with live converted output and available balance beneath
 * - Quick percentage + slippage cycle pills (`25% · 50% · Max · 1% slip`)
 * - Built-in tactile keypad right above a full-width vibrant Earth green CTA
 */
@Composable
fun SwapScreen(
    erthUerth: Long?,
    anmlUnits: Long?,
    pools: List<Dex.Pool>?,
    swapFeePercent: String?,
    onSwap: (
        submission: SwapSubmission,
        onSuccess: () -> Unit,
    ) -> Unit,
    modifier: Modifier = Modifier,
    balancesVisible: Boolean = true,
    simulate: (denomIn: String, amountIn: BigInteger, denomOut: String) -> Dex.Simulated? =
        Dex::simulateSwapExactIn,
) {
    val dimens = EarthTheme.dimens
    val view = LocalView.current
    fun tapHaptic() {
        view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
    }

    var erthIn by remember { mutableStateOf(true) }
    var amount by remember { mutableStateOf("") }
    var slippageBps by remember { mutableIntStateOf(DEFAULT_SLIPPAGE_BPS) }

    val fromSymbol = if (erthIn) "ERTH" else "ANML"
    val toSymbol = if (erthIn) "ANML" else "ERTH"
    val fromDenom = if (erthIn) "uerth" else "uanml"
    val toDenom = if (erthIn) "uanml" else "uerth"
    val fromUnits = if (erthIn) erthUerth else anmlUnits
    val fromBalance = if (!balancesVisible) "---" else (fromUnits?.let { formatUerth(it) } ?: "—")

    val feeReserve = TxController.feeFor(TxController.PRIVATE_GAS_ESTIMATE)
    val spendable = when {
        fromUnits == null -> 0L
        erthIn -> (fromUnits - feeReserve).coerceAtLeast(0L)
        else -> fromUnits.coerceAtLeast(0L)
    }
    val noErthForFee = !erthIn && erthUerth != null && erthUerth < feeReserve

    val fee = swapFeePercent?.let { runCatching { BigDecimal(it) }.getOrNull() }
    val anmlPool = remember(pools) { pools?.firstOrNull { it.tokenDenom == "uanml" } }

    val localQuote = remember(amount, erthIn, anmlPool, fee) {
        val input = amount.toBaseUnits() ?: return@remember null
        if (input.signum() <= 0) return@remember null
        val f = fee ?: return@remember null
        val p = anmlPool ?: return@remember null
        val e = p.erthReserve.toBigIntegerOrNull() ?: return@remember null
        val t = p.tokenReserve.toBigIntegerOrNull() ?: return@remember null
        // Use single-hop AMM math directly (matching iOS SwapScreen) so dust
        // inputs return a 0-output SwapQuote rather than null, keeping the
        // "Amount too small for current pool rate." warning reachable.
        if (erthIn) SwapMath.hubForToken(e, t, input, f) else SwapMath.tokenForHub(e, t, input, f)
    }

    var chainQuote by remember { mutableStateOf<Pair<String, Dex.Simulated>?>(null) }
    val quoteKey = "$erthIn:$amount:${pools?.hashCode()}"
    LaunchedEffect(quoteKey) {
        val input = amount.toBaseUnits() ?: return@LaunchedEffect
        if (input.signum() <= 0) return@LaunchedEffect
        delay(QUOTE_DEBOUNCE_MS)
        val sim = withContext(Dispatchers.IO) {
            runCatching { simulate(fromDenom, input, toDenom) }.getOrNull()
        }
        chainQuote = sim?.let { quoteKey to it }
    }
    val quote = chainQuote?.takeIf { it.first == quoteKey }?.second
        .let { SwapMath.withChain(localQuote, it?.amountOut, it?.feeErth) }

    val inputUnits = amount.toBaseUnits()
    val liveRateLine = remember(anmlPool, fee) {
        val p = anmlPool ?: return@remember null
        val erth = p.erthReserve.toBigIntegerOrNull()?.takeIf { it > BigInteger.ZERO } ?: return@remember null
        val token = p.tokenReserve.toBigIntegerOrNull()?.takeIf { it > BigInteger.ZERO } ?: return@remember null
        val wholeErth = (erth + token / BigInteger.TWO) / token
        val rateStr = if (wholeErth > BigInteger.ZERO) {
            NumberFormat.getIntegerInstance(Locale.US).format(wholeErth)
        } else {
            (erth * BigInteger.valueOf(1_000_000L) / token).fromBaseUnits()
        }
        val feeStr = String.format(Locale.US, "%.1f%%", fee?.toDouble() ?: 0.0)
        "1 ANML ≈ $rateStr ERTH · $feeStr fee"
    }

    val warningMessage: String? = when {
        noErthForFee && quote != null ->
            "Network fee is paid in private ERTH — insufficient ERTH balance."
        inputUnits != null && fromUnits != null && inputUnits > BigInteger.valueOf(spendable) ->
            "Exceeds spendable $fromSymbol balance."
        inputUnits != null && inputUnits > BigInteger.ZERO && quote != null && quote.amountOut <= BigInteger.ZERO ->
            "Amount too small for current pool rate."
        quote != null && quote.priceImpact >= 0.05 ->
            String.format(Locale.US, "High price impact (%.1f%%) relative to pool depth.", quote.priceImpact * 100)
        else -> null
    }

    val canSubmit = inputUnits != null &&
        inputUnits > BigInteger.ZERO &&
        quote != null &&
        quote.amountOut > BigInteger.ZERO &&
        !noErthForFee &&
        (fromUnits == null || inputUnits <= BigInteger.valueOf(spendable))

    val slippageLabel = if (slippageBps % 100 == 0) {
        "${slippageBps / 100}%"
    } else {
        String.format(Locale.US, "%.1f%%", slippageBps / 100.0)
    }

    fun appendKey(key: String) {
        if (key == ".") {
            if (amount.contains('.')) return
            amount = if (amount.isEmpty()) "0." else "$amount."
            return
        }
        if (amount == "0") {
            amount = key
            return
        }
        val dotIdx = amount.indexOf('.')
        if (dotIdx >= 0 && amount.length - dotIdx - 1 >= 6) return
        if (amount.length >= 14) return
        amount = (amount + key).asAmountInput(amount)
    }

    fun backspaceKey() {
        if (amount.isNotEmpty()) amount = amount.dropLast(1)
    }

    fun fillFraction(numerator: Long, denominator: Long) {
        val units = spendable * numerator / denominator
        amount = if (units > 0L) units.fromBaseUnits() else ""
    }

    fun cycleSlippage() {
        val idx = SLIPPAGE_CHOICES.indexOf(slippageBps)
        slippageBps = if (idx >= 0) SLIPPAGE_CHOICES[(idx + 1) % SLIPPAGE_CHOICES.size] else DEFAULT_SLIPPAGE_BPS
    }

    val formattedDisplayAmount = remember(amount) {
        if (amount.isEmpty()) return@remember "0"
        val parts = amount.split('.', limit = 2)
        val wholeRaw = parts[0].ifEmpty { "0" }
        val wholeFormatted = wholeRaw.toLongOrNull()?.let { NumberFormat.getIntegerInstance(Locale.US).format(it) } ?: wholeRaw
        if (parts.size > 1) "$wholeFormatted.${parts[1]}" else wholeFormatted
    }

    Column(
        modifier
            .fillMaxSize()
            .background(EarthColors.Surfaces.bgPrimary)
            .padding(horizontal = dimens.gutter),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        // Direction toggle pill + live pool rate
        Spacer(Modifier.height(10.dp))
        Row(
            modifier = Modifier
                .clip(CircleShape)
                .background(EarthColors.Surfaces.bgSecondary)
                .clickable {
                    tapHaptic()
                    erthIn = !erthIn
                    amount = ""
                    chainQuote = null
                }
                .padding(horizontal = 18.dp)
                .height(42.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Image(
                    painter = painterResource(if (erthIn) R.drawable.ic_erth_logo else R.drawable.anml),
                    contentDescription = null,
                    modifier = Modifier.size(21.dp),
                )
                Text(
                    text = fromSymbol,
                    fontSize = 14.5.sp,
                    fontWeight = FontWeight.Bold,
                    color = EarthColors.Text.textPrimary,
                )
            }
            Text(
                text = "⇄",
                fontSize = 14.sp,
                fontWeight = FontWeight.Bold,
                color = EarthAccent.ink,
            )
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Image(
                    painter = painterResource(if (erthIn) R.drawable.anml else R.drawable.ic_erth_logo),
                    contentDescription = null,
                    modifier = Modifier.size(21.dp),
                )
                Text(
                    text = toSymbol,
                    fontSize = 14.5.sp,
                    fontWeight = FontWeight.Bold,
                    color = EarthColors.Text.textPrimary,
                )
            }
        }

        if (liveRateLine != null) {
            Spacer(Modifier.height(8.dp))
            Text(
                text = liveRateLine,
                fontSize = 12.5.sp,
                fontWeight = FontWeight.Medium,
                color = EarthColors.Text.textTertiary,
            )
        }

        Spacer(Modifier.weight(1f))

        // Hero centered amount + converted output + available balance
        Row(
            verticalAlignment = Alignment.Bottom,
            horizontalArrangement = Arrangement.Center,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp),
        ) {
            val fontSize = when {
                formattedDisplayAmount.length > 12 -> 34.sp
                formattedDisplayAmount.length > 9 -> 42.sp
                formattedDisplayAmount.length > 6 -> 48.sp
                else -> 56.sp
            }
            Text(
                text = formattedDisplayAmount,
                fontSize = fontSize,
                fontWeight = FontWeight.Bold,
                color = if (amount.isEmpty()) EarthColors.Text.textDisabled else EarthColors.Text.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Spacer(Modifier.width(6.dp))
            Text(
                text = fromSymbol,
                fontSize = 18.sp,
                fontWeight = FontWeight.SemiBold,
                color = EarthColors.Text.textTertiary,
                modifier = Modifier.padding(bottom = 8.dp),
            )
        }

        Spacer(Modifier.height(8.dp))
        if (quote != null && quote.amountOut > BigInteger.ZERO) {
            Text(
                text = "≈ ${quote.amountOut.fromBaseUnits()} $toSymbol",
                fontSize = 17.sp,
                fontWeight = FontWeight.Bold,
                color = EarthAccent.ink,
            )
        } else {
            Text(
                text = "≈ 0 $toSymbol",
                fontSize = 16.sp,
                fontWeight = FontWeight.SemiBold,
                color = EarthColors.Text.textDisabled,
            )
        }

        Spacer(Modifier.height(6.dp))
        Text(
            text = "Available: $fromBalance $fromSymbol",
            fontSize = 12.5.sp,
            fontWeight = FontWeight.Medium,
            color = EarthColors.Text.textTertiary,
        )

        if (warningMessage != null) {
            Spacer(Modifier.height(6.dp))
            Text(
                text = warningMessage,
                fontSize = 12.sp,
                fontWeight = FontWeight.Medium,
                color = EarthColors.Text.textError,
                textAlign = TextAlign.Center,
                modifier = Modifier.padding(horizontal = 12.dp),
            )
        }

        Spacer(Modifier.weight(1f))

        // Quick fraction + slippage cycle chips
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            SwapQuickChip("25%", enabled = spendable > 0L, modifier = Modifier.weight(1f)) { tapHaptic(); fillFraction(1, 4) }
            SwapQuickChip("50%", enabled = spendable > 0L, modifier = Modifier.weight(1f)) { tapHaptic(); fillFraction(1, 2) }
            SwapQuickChip("Max", enabled = spendable > 0L, modifier = Modifier.weight(1f)) { tapHaptic(); fillFraction(1, 1) }
            SwapQuickChip("$slippageLabel slip", enabled = true, modifier = Modifier.weight(1f)) { tapHaptic(); cycleSlippage() }
        }

        Spacer(Modifier.height(14.dp))

        // Built-in Cash App tactile numpad
        SwapKeypad(
            onDigit = { tapHaptic(); appendKey(it) },
            onBackspace = { tapHaptic(); backspaceKey() },
            onClear = { tapHaptic(); amount = "" },
        )

        Spacer(Modifier.height(14.dp))

        // Full-width vibrant green CTA capsule
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(54.dp)
                .clip(CircleShape)
                .background(if (canSubmit) EarthAccent.green else EarthColors.Surfaces.bgSecondary)
                .clickable(enabled = canSubmit) {
                    val input = inputUnits ?: return@clickable
                    val q = quote ?: return@clickable
                    val minOut = SwapMath.withSlippage(q.amountOut, slippageBps)
                    onSwap(
                        SwapSubmission(
                            denomIn = fromDenom,
                            amountIn = input,
                            denomOut = toDenom,
                            amountOut = q.amountOut,
                            minOut = minOut,
                            slippageLabel = slippageLabel,
                            priceImpact = q.priceImpact,
                            feeErth = q.feeErth,
                        ),
                    ) {
                        amount = ""
                        chainQuote = null
                    }
                },
            contentAlignment = Alignment.Center,
        ) {
            Text(
                text = "Review Swap",
                fontSize = 17.sp,
                fontWeight = FontWeight.SemiBold,
                color = if (canSubmit) Color.White else EarthColors.Text.textDisabled,
            )
        }

        Spacer(Modifier.height(16.dp))
    }
}

@Composable
private fun SwapQuickChip(
    label: String,
    enabled: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    Box(
        modifier = modifier
            .height(34.dp)
            .clip(CircleShape)
            .background(EarthColors.Surfaces.bgSecondary)
            .clickable(enabled = enabled, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = label,
            fontSize = 12.5.sp,
            fontWeight = FontWeight.SemiBold,
            color = if (enabled) EarthColors.Text.textPrimary else EarthColors.Text.textDisabled,
            maxLines = 1,
        )
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun SwapKeypad(
    onDigit: (String) -> Unit,
    onBackspace: () -> Unit,
    onClear: () -> Unit,
) {
    val rows = listOf(
        listOf("1", "2", "3"),
        listOf("4", "5", "6"),
        listOf("7", "8", "9"),
        listOf(".", "0", "⌫"),
    )
    Column(
        modifier = Modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        rows.forEach { row ->
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                row.forEach { key ->
                    Box(
                        modifier = Modifier
                            .weight(1f)
                            .height(54.dp)
                            .clip(CircleShape)
                            .then(
                                if (key == "⌫") {
                                    Modifier.combinedClickable(
                                        onClick = onBackspace,
                                        onLongClick = onClear,
                                    )
                                } else {
                                    Modifier.clickable { onDigit(key) }
                                }
                            ),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            text = key,
                            fontSize = if (key == "⌫") 22.sp else 26.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = EarthColors.Text.textPrimary,
                        )
                    }
                }
            }
        }
    }
}

private const val DEFAULT_SLIPPAGE_BPS = 100
private val SLIPPAGE_CHOICES = listOf(50, 100, 300)
private const val QUOTE_DEBOUNCE_MS = 350L
