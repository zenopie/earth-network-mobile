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
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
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
 * compact token pills, borderless soft-tonal recipient input, and bottom CTA.
 */
@Composable
fun SendScreen(
    recipient: String,
    onRecipientChange: (String) -> Unit,
    onScan: () -> Unit,
    amount: String,
    onAmountChange: (String) -> Unit,
    balanceLabel: String,
    selected: Holding,
    holdings: List<Holding>,
    onSelectToken: (Holding) -> Unit,
    onSend: () -> Unit,
    modifier: Modifier = Modifier,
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
    val ready = recipient.isNotBlank() && amount.isNotBlank() &&
        recipientError == null && amountError == null

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(EarthColors.Surfaces.bgPrimary)
            .dismissKeyboardOnTap()
            .windowInsetsPadding(WindowInsets.systemBars),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = dimens.gutter, vertical = 14.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = "Send",
                style = EarthTypography.header5.copy(fontWeight = FontWeight.Bold),
                color = EarthColors.Text.textPrimary,
                modifier = Modifier.weight(1f),
            )
            Image(
                modifier = Modifier
                    .clip(RoundedCornerShape(999.dp))
                    .clickable(onClick = onScan)
                    .padding(8.dp)
                    .size(22.dp),
                painter = painterResource(R.drawable.ic_qr_code),
                colorFilter = ColorFilter.tint(EarthColors.Text.textPrimary),
                contentDescription = "Scan a QR code",
            )
        }

        Column(
            modifier = Modifier
                .weight(1f)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = dimens.gutter),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Spacer(Modifier.height(18.dp))

            BasicTextField(
                value = amount,
                onValueChange = onAmountChange,
                singleLine = true,
                textStyle = EarthTypography.header2.copy(
                    fontSize = 54.sp,
                    fontWeight = FontWeight.Bold,
                    color = EarthColors.Text.textPrimary,
                    textAlign = TextAlign.Center,
                ),
                cursorBrush = SolidColor(EarthAccent.green),
                keyboardOptions = amountKeys.first,
                keyboardActions = amountKeys.second,
                decorationBox = { inner ->
                    Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                        if (amount.isEmpty()) {
                            Text(
                                text = "0",
                                style = EarthTypography.header2.copy(
                                    fontSize = 54.sp,
                                    fontWeight = FontWeight.Bold,
                                ),
                                color = EarthColors.Text.textDisabled,
                            )
                        }
                        inner()
                    }
                },
            )

            Spacer(Modifier.height(8.dp))
            Text(
                text = balanceLabel,
                style = EarthTypography.textSm.copy(fontWeight = FontWeight.Medium),
                color = if (amountError != null) EarthColors.Text.textError else EarthColors.Text.textTertiary,
            )
            if (amountError != null) {
                Spacer(Modifier.height(4.dp))
                Text(
                    text = amountError,
                    style = EarthTypography.textXs,
                    color = EarthColors.Text.textError,
                )
            }

            if (holdings.isNotEmpty()) {
                Spacer(Modifier.height(18.dp))
                Row(
                    modifier = Modifier.horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    holdings.forEach { h ->
                        val isSelected = h.denom == selected.denom
                        Row(
                            Modifier
                                .height(36.dp)
                                .clip(RoundedCornerShape(999.dp))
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
                                style = EarthTypography.textSm.copy(fontWeight = FontWeight.SemiBold),
                                color = if (isSelected) EarthColors.Surfaces.bgPrimary else EarthColors.Text.textPrimary,
                            )
                        }
                    }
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
                    style = EarthTypography.textSm.copy(fontWeight = FontWeight.SemiBold),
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
