package network.erth.wallet.ui.swap

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import network.erth.wallet.chain.Dex
import network.erth.wallet.chain.math.SwapMath
import network.erth.wallet.ui.components.EarthSheet
import network.erth.wallet.ui.components.LOADING
import network.erth.wallet.ui.components.asAmountInput
import network.erth.wallet.ui.components.brandButtonColors
import network.erth.wallet.ui.components.dismissKeyboardOnTap
import network.erth.wallet.ui.components.doneKeyboard
import network.erth.wallet.ui.components.formatUerth
import network.erth.wallet.ui.components.fromBaseUnits
import network.erth.wallet.ui.components.toBaseUnits
import network.erth.wallet.ui.designsystem.component.EarthButton
import network.erth.wallet.ui.designsystem.theme.colors.EarthColors
import network.erth.wallet.ui.designsystem.theme.typography.EarthTypography
import network.erth.wallet.ui.theme.EarthAccent
import network.erth.wallet.ui.theme.EarthTheme
import network.erth.wallet.ui.wallet.Tokens
import java.math.BigInteger
import kotlin.math.roundToInt

/** What the sheet is being opened to do. */
enum class LiquidityAction { Add, Remove }

/**
 * Add to a pool, or start withdrawing from it, with inline `Add | Withdraw` tabs.
 * Mirrors iOS `PoolActionSheet.swift`.
 */
@Composable
fun LiquiditySheet(
    action: LiquidityAction,
    pool: Dex.Pool,
    /** Spendable balances in base units, ERTH already net of the fee. */
    erthAvailable: Long,
    tokenAvailable: Long,
    shareBalance: Long,
    /** Whether the balances above were read: until then they show as loading. */
    balancesKnown: Boolean = true,
    /** Escrow period before withdrawn shares pay out, in seconds. */
    unbondingSeconds: Long,
    onConfirm: (action: LiquidityAction, erthUerth: BigInteger, tokenUnits: BigInteger, shares: BigInteger) -> Unit,
    onDismiss: () -> Unit,
) {
    val dimens = EarthTheme.dimens
    val token = pool.tokenDenom.removePrefix("u").uppercase()
    val erthReserve = pool.erthReserve.toBigIntegerOrNull() ?: BigInteger.ZERO
    val tokenReserve = pool.tokenReserve.toBigIntegerOrNull() ?: BigInteger.ZERO

    var currentAction by remember(pool.id, action) { mutableStateOf(action) }
    var erthText by remember(pool.id) { mutableStateOf("") }
    var tokenText by remember(pool.id) { mutableStateOf("") }
    var sharesText by remember(pool.id) { mutableStateOf("") }

    val keys = doneKeyboard(keyboardType = KeyboardType.Decimal)

    fun setErth(raw: String) {
        erthText = raw.asAmountInput(erthText)
        val units = erthText.toBaseUnits()
        tokenText = if (units == null || erthReserve.signum() == 0) {
            ""
        } else {
            SwapMath.depositLeg(units, erthReserve, tokenReserve).asDecimalOrBlank()
        }
    }

    fun setToken(raw: String) {
        tokenText = raw.asAmountInput(tokenText)
        val units = tokenText.toBaseUnits()
        erthText = if (units == null || tokenReserve.signum() == 0) {
            ""
        } else {
            SwapMath.depositLeg(units, tokenReserve, erthReserve).asDecimalOrBlank()
        }
    }

    val erthUnits = erthText.toBaseUnits() ?: BigInteger.ZERO
    val tokenUnits = tokenText.toBaseUnits() ?: BigInteger.ZERO
    val overErth = erthUnits > BigInteger.valueOf(erthAvailable)
    val overToken = tokenUnits > BigInteger.valueOf(tokenAvailable)
    val sharesUnits = sharesText.toBaseUnits() ?: BigInteger.ZERO
    val waitDescription = unbondingWaitDescription(unbondingSeconds)

    EarthSheet(onDismiss = onDismiss) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .dismissKeyboardOnTap()
                .verticalScroll(rememberScrollState()),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text(
                text = "ERTH / $token",
                fontSize = 17.sp,
                fontWeight = FontWeight.SemiBold,
                color = EarthColors.Text.textPrimary,
            )

            Spacer(Modifier.height(14.dp))

            Row(
                horizontalArrangement = Arrangement.spacedBy(28.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                PoolActionTab("Add", active = currentAction == LiquidityAction.Add) {
                    currentAction = LiquidityAction.Add
                }
                PoolActionTab("Withdraw", active = currentAction == LiquidityAction.Remove) {
                    currentAction = LiquidityAction.Remove
                }
            }

            Spacer(Modifier.height(22.dp))

            if (currentAction == LiquidityAction.Add) {
                Column(
                    modifier = Modifier.fillMaxWidth(),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    DepositFieldCard(
                        label = "ERTH",
                        icon = Tokens.iconOf("uerth"),
                        available = erthAvailable,
                        balancesKnown = balancesKnown,
                        value = erthText,
                        onValueChange = ::setErth,
                        onMax = { setErth(erthAvailable.fromBaseUnits()) },
                    )
                    DepositFieldCard(
                        label = token,
                        icon = Tokens.iconOf(pool.tokenDenom),
                        available = tokenAvailable,
                        balancesKnown = balancesKnown,
                        value = tokenText,
                        onValueChange = ::setToken,
                        onMax = { setToken(tokenAvailable.fromBaseUnits()) },
                    )

                    if (overErth || overToken) {
                        Text(
                            text = "Exceeds available ${if (overErth) "ERTH" else token}. Both sides deposit at the pool's ratio.",
                            style = EarthTypography.textSm,
                            color = EarthColors.Text.textError,
                            modifier = Modifier.padding(top = 4.dp),
                        )
                    } else {
                        Text(
                            text = "Both sides deposit together at the current pool ratio.",
                            fontSize = 13.sp,
                            color = EarthColors.Text.textTertiary,
                            modifier = Modifier.padding(top = 4.dp, start = 4.dp, end = 4.dp),
                        )
                    }
                }

                Spacer(Modifier.height(20.dp))
                EarthButton(
                    text = "Review deposit",
                    onClick = { onConfirm(LiquidityAction.Add, erthUnits, tokenUnits, BigInteger.ZERO) },
                    enabled = erthUnits.signum() > 0 && tokenUnits.signum() > 0 && !overErth && !overToken,
                    modifier = Modifier.fillMaxWidth(),
                    colors = brandButtonColors(),
                )
            } else {
                Column(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(16.dp),
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(vertical = 8.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        BasicTextField(
                            value = sharesText,
                            onValueChange = { sharesText = it.asAmountInput(sharesText) },
                            singleLine = true,
                            textStyle = EarthTypography.header2.copy(
                                fontSize = 52.sp,
                                fontWeight = FontWeight.Bold,
                                color = EarthColors.Text.textPrimary,
                                textAlign = TextAlign.Center,
                            ),
                            cursorBrush = SolidColor(EarthAccent.green),
                            keyboardOptions = keys.first,
                            keyboardActions = keys.second,
                            decorationBox = { inner ->
                                Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                                    if (sharesText.isEmpty()) {
                                        Text(
                                            text = "0",
                                            style = EarthTypography.header2.copy(
                                                fontSize = 52.sp,
                                                fontWeight = FontWeight.Bold,
                                            ),
                                            color = EarthColors.Text.textDisabled,
                                        )
                                    }
                                    inner()
                                }
                            },
                        )

                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Text(
                                text = "${if (balancesKnown) formatUerth(shareBalance) else LOADING} shares available",
                                fontSize = 14.sp,
                                fontWeight = FontWeight.Medium,
                                color = EarthColors.Text.textTertiary,
                            )
                            Box(
                                modifier = Modifier
                                    .height(24.dp)
                                    .clip(CircleShape)
                                    .background(EarthColors.Surfaces.bgSecondary)
                                    .clickable { sharesText = (shareBalance / 2).fromBaseUnits() }
                                    .padding(horizontal = 10.dp),
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(
                                    text = "50%",
                                    fontSize = 13.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = EarthColors.Text.textPrimary,
                                )
                            }
                            Box(
                                modifier = Modifier
                                    .height(24.dp)
                                    .clip(CircleShape)
                                    .background(EarthAccent.tint)
                                    .clickable { sharesText = shareBalance.fromBaseUnits() }
                                    .padding(horizontal = 10.dp),
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(
                                    text = "Max",
                                    fontSize = 13.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = EarthAccent.ink,
                                )
                            }
                        }
                    }

                    // Neutral bgSecondary unbonding card (matching PoolActionSheet.swift)
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(16.dp))
                            .background(EarthColors.Surfaces.bgSecondary)
                            .padding(16.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Text(
                            text = "${waitDescription.replaceFirstChar { it.uppercase() }} unbonding wait",
                            fontSize = 15.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = EarthColors.Text.textPrimary,
                        )
                        Text(
                            text = "Your shares keep earning until maturity. Payout is priced when the wait ends and arrives automatically.",
                            fontSize = 14.sp,
                            color = EarthColors.Text.textTertiary,
                        )
                    }

                    EarthButton(
                        text = "Review withdrawal",
                        onClick = { onConfirm(LiquidityAction.Remove, BigInteger.ZERO, BigInteger.ZERO, sharesUnits) },
                        enabled = sharesUnits.signum() > 0 && sharesUnits <= BigInteger.valueOf(shareBalance),
                        modifier = Modifier.fillMaxWidth(),
                        colors = brandButtonColors(),
                    )
                }
            }

            Spacer(Modifier.height(dimens.space16))
        }
    }
}

@Composable
private fun PoolActionTab(title: String, active: Boolean, onClick: () -> Unit) {
    Column(
        modifier = Modifier
            .clip(RoundedCornerShape(8.dp))
            .clickable(onClick = onClick)
            .padding(vertical = 2.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(
            text = title,
            fontSize = 16.sp,
            fontWeight = if (active) FontWeight.Bold else FontWeight.SemiBold,
            color = if (active) EarthColors.Text.textPrimary else EarthColors.Text.textDisabled,
        )
        Spacer(Modifier.height(6.dp))
        Box(
            modifier = Modifier
                .width(24.dp)
                .height(2.5.dp)
                .clip(CircleShape)
                .background(if (active) EarthColors.Text.textPrimary else Color.Transparent),
        )
    }
}

@Composable
private fun DepositFieldCard(
    label: String,
    icon: Int,
    available: Long,
    balancesKnown: Boolean,
    value: String,
    onValueChange: (String) -> Unit,
    onMax: () -> Unit,
) {
    val keys = doneKeyboard(keyboardType = KeyboardType.Decimal)
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(20.dp))
            .background(EarthColors.Surfaces.bgSecondary)
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Image(
                painter = painterResource(icon),
                contentDescription = null,
                modifier = Modifier.size(22.dp),
            )
            Text(
                text = label,
                fontSize = 16.sp,
                fontWeight = FontWeight.SemiBold,
                color = EarthColors.Text.textPrimary,
            )
            Spacer(Modifier.weight(1f))
            Box(
                modifier = Modifier
                    .height(24.dp)
                    .clip(CircleShape)
                    .background(EarthAccent.tint)
                    .clickable(onClick = onMax)
                    .padding(horizontal = 10.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = "Max",
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = EarthAccent.ink,
                )
            }
        }

        BasicTextField(
            value = value,
            onValueChange = onValueChange,
            singleLine = true,
            textStyle = EarthTypography.header2.copy(
                fontSize = 34.sp,
                fontWeight = FontWeight.Bold,
                color = EarthColors.Text.textPrimary,
            ),
            cursorBrush = SolidColor(EarthAccent.green),
            keyboardOptions = keys.first,
            keyboardActions = keys.second,
            decorationBox = { inner ->
                Box(Modifier.fillMaxWidth()) {
                    if (value.isEmpty()) {
                        Text(
                            text = "0",
                            style = EarthTypography.header2.copy(
                                fontSize = 34.sp,
                                fontWeight = FontWeight.Bold,
                            ),
                            color = EarthColors.Text.textDisabled,
                        )
                    }
                    inner()
                }
            },
        )

        Text(
            text = "${if (balancesKnown) formatUerth(available) else LOADING} available",
            fontSize = 13.sp,
            fontWeight = FontWeight.Medium,
            color = EarthColors.Text.textTertiary,
        )
    }
}

/** Human-readable unbonding duration matching iOS `PoolActionSheet.waitDescription`. */
internal fun unbondingWaitDescription(seconds: Long): String {
    if (seconds <= 0L) return "short"
    val days = seconds / 86_400.0
    if (days < 1.0) return "${maxOf(1, (seconds / 3_600.0).toInt())}-hour"
    return "${days.roundToInt()}-day"
}

/** Base units to a decimal, or blank at zero — a derived "0" reads as an error. */
private fun BigInteger.asDecimalOrBlank(): String =
    if (signum() <= 0) "" else fromBaseUnits()
