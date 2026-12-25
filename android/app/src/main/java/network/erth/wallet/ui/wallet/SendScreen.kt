package network.erth.wallet.ui.wallet

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import network.erth.wallet.R
import network.erth.wallet.ui.components.brandButtonColors
import network.erth.wallet.ui.components.dismissKeyboardOnTap
import network.erth.wallet.ui.components.doneKeyboard
import network.erth.wallet.ui.designsystem.component.EarthButton
import network.erth.wallet.ui.designsystem.theme.colors.EarthColors
import network.erth.wallet.ui.designsystem.theme.typography.EarthTypography
import network.erth.wallet.ui.theme.EarthAccent
import network.erth.wallet.ui.theme.EarthTheme

/**
 * Cash App-inspired borderless Send screen: giant centered amount hero,
 * available + Max pill, compact token pills + Private/Public source toggle,
 * borderless soft-tonal recipient input with clear button, and bottom CTA.
 * Mirrors iOS `SendSheet.swift`.
 */
@Composable
fun SendScreen(
    recipient: String,
    onRecipientChange: (String) -> Unit,
    amount: String,
    onAmountChange: (String) -> Unit,
    balanceLabel: String,
    onMax: () -> Unit,
    selected: Holding,
    holdings: List<Holding>,
    onSelectToken: (Holding) -> Unit,
    toShielded: Boolean,
    sourceIsShielded: Boolean,
    onToggleSource: () -> Unit,
    onSend: () -> Unit,
    modifier: Modifier = Modifier,
    canSubmit: Boolean? = null,
    recipientError: String? = null,
    amountError: String? = null,
    sending: Boolean = false,
    recipientHint: String? = null,
) {
    val dimens = EarthTheme.dimens
    val addressKeys = doneKeyboard(
        keyboardType = KeyboardType.Ascii,
        autoCorrect = false,
        capitalization = KeyboardCapitalization.None,
    )
    val amountKeys = doneKeyboard(keyboardType = KeyboardType.Decimal)
    val ready = canSubmit ?: (recipient.isNotBlank() && amount.isNotBlank() &&
        recipientError == null && amountError == null)

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(EarthColors.Surfaces.bgPrimary)
            .dismissKeyboardOnTap(),
    ) {
        Column(
            modifier = Modifier
                .weight(1f)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = dimens.gutter),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Spacer(Modifier.height(12.dp))

            BasicTextField(
                value = amount,
                onValueChange = onAmountChange,
                singleLine = true,
                textStyle = EarthTypography.header2.copy(
                    fontSize = 56.sp,
                    fontWeight = FontWeight.Bold,
                    color = EarthColors.Text.textPrimary,
                    textAlign = TextAlign.Center,
                ),
                cursorBrush = SolidColor(EarthAccent.green),
                keyboardOptions = amountKeys.first,
                keyboardActions = amountKeys.second,
                decorationBox = { inner ->
                    Box(Modifier.fillMaxWidth().padding(vertical = 8.dp), contentAlignment = Alignment.Center) {
                        if (amount.isEmpty()) {
                            Text(
                                text = "0",
                                style = EarthTypography.header2.copy(
                                    fontSize = 56.sp,
                                    fontWeight = FontWeight.Bold,
                                ),
                                color = EarthColors.Text.textDisabled,
                            )
                        }
                        inner()
                    }
                },
            )

            Spacer(Modifier.height(6.dp))
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    text = balanceLabel,
                    fontSize = 14.sp,
                    fontWeight = FontWeight.Medium,
                    color = if (amountError != null) EarthColors.Text.textError else EarthColors.Text.textTertiary,
                )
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
            if (amountError != null) {
                Spacer(Modifier.height(4.dp))
                Text(
                    text = amountError,
                    style = EarthTypography.textXs,
                    color = EarthColors.Text.textError,
                )
            }

            Spacer(Modifier.height(20.dp))
            Row(
                modifier = Modifier.horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                holdings.forEach { h ->
                    val isSelected = h.denom == selected.denom
                    Row(
                        Modifier
                            .height(36.dp)
                            .clip(CircleShape)
                            .background(
                                if (isSelected) EarthColors.Text.textPrimary else EarthColors.Surfaces.bgSecondary,
                            )
                            .clickable { onSelectToken(h) }
                            .padding(horizontal = 14.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Image(
                            modifier = Modifier.size(18.dp),
                            painter = painterResource(h.icon),
                            contentDescription = null,
                        )
                        Spacer(Modifier.width(6.dp))
                        Text(
                            text = h.symbol,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = if (isSelected) EarthColors.Surfaces.bgPrimary else EarthColors.Text.textPrimary,
                        )
                    }
                }

                if (!toShielded) {
                    Spacer(Modifier.width(4.dp))
                    Row(
                        modifier = Modifier
                            .height(36.dp)
                            .clip(CircleShape)
                            .background(if (sourceIsShielded) EarthAccent.tint else EarthColors.Surfaces.bgSecondary)
                            .clickable(onClick = onToggleSource)
                            .padding(horizontal = 14.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                    ) {
                        Image(
                            painter = painterResource(if (sourceIsShielded) R.drawable.ic_lock else R.drawable.ic_public),
                            contentDescription = null,
                            colorFilter = ColorFilter.tint(
                                if (sourceIsShielded) EarthAccent.ink else EarthColors.Text.textSecondary,
                            ),
                            modifier = Modifier.size(13.dp),
                        )
                        Text(
                            text = if (sourceIsShielded) "Private" else "Public",
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = if (sourceIsShielded) EarthAccent.ink else EarthColors.Text.textSecondary,
                        )
                    }
                }
            }

            if (toShielded) {
                Spacer(Modifier.height(10.dp))
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    Image(
                        painter = painterResource(R.drawable.ic_lock),
                        contentDescription = null,
                        colorFilter = ColorFilter.tint(EarthAccent.ink),
                        modifier = Modifier.size(12.dp),
                    )
                    Text(
                        text = "Private transfer — nothing public",
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Medium,
                        color = EarthAccent.ink,
                    )
                }
            }

            Spacer(Modifier.height(28.dp))

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(16.dp))
                    .background(EarthColors.Surfaces.bgSecondary)
                    .padding(horizontal = 16.dp, vertical = 15.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = "To",
                    fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = EarthColors.Text.textTertiary,
                )
                Spacer(Modifier.width(12.dp))
                BasicTextField(
                    value = recipient,
                    onValueChange = onRecipientChange,
                    modifier = Modifier.weight(1f),
                    textStyle = EarthTypography.textMd.copy(color = EarthColors.Text.textPrimary),
                    cursorBrush = SolidColor(EarthAccent.green),
                    keyboardOptions = addressKeys.first,
                    keyboardActions = addressKeys.second,
                    decorationBox = { inner ->
                        if (recipient.isEmpty()) {
                            Text(
                                text = "@handle, erthz1… or earth1…",
                                style = EarthTypography.textMd,
                                color = EarthColors.Text.textDisabled,
                            )
                        }
                        inner()
                    },
                )
                if (recipient.isNotEmpty()) {
                    Spacer(Modifier.width(8.dp))
                    Box(
                        modifier = Modifier
                            .size(22.dp)
                            .clip(CircleShape)
                            .background(EarthColors.Surfaces.bgTertiary)
                            .clickable { onRecipientChange("") },
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            text = "✕",
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Bold,
                            color = EarthColors.Text.textTertiary,
                        )
                    }
                }
            }

            if (recipientError != null) {
                Spacer(Modifier.height(8.dp))
                Text(
                    text = recipientError,
                    style = EarthTypography.textXs,
                    color = EarthColors.Text.textError,
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 4.dp),
                )
            } else if (recipientHint != null) {
                Spacer(Modifier.height(8.dp))
                Text(
                    text = recipientHint,
                    style = EarthTypography.textXs,
                    color = EarthAccent.ink,
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 4.dp),
                )
            }

            Spacer(Modifier.height(24.dp))
        }

        Box(
            modifier = Modifier
                .fillMaxWidth()
                .background(EarthColors.Surfaces.bgPrimary)
                .padding(horizontal = dimens.gutter, vertical = 16.dp),
        ) {
            EarthButton(
                text = "Review",
                onClick = onSend,
                enabled = ready,
                isLoading = sending,
                colors = brandButtonColors(),
            )
        }
    }
}
