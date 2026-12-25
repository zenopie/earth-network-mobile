package network.erth.wallet.ui.wallet

import androidx.compose.foundation.Image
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import network.erth.wallet.R
import network.erth.wallet.ui.designsystem.component.EarthQr
import network.erth.wallet.ui.designsystem.component.QrState
import network.erth.wallet.ui.designsystem.theme.colors.EarthColors
import network.erth.wallet.ui.designsystem.theme.typography.EarthTypography
import network.erth.wallet.ui.designsystem.util.stringRes
import network.erth.wallet.ui.theme.EarthAccent
import network.erth.wallet.ui.theme.EarthTheme

data class ReceiveUiState(
    val address: String,
    val label: String = "Earth address",
    val shieldedAddress: String = "",
)

/**
 * Cash App-inspired borderless Receive screen: inline Private/Public tabs,
 * centered floating QR with ERTH logo, tappable address pill, and pinned
 * bottom full-capsule Copy CTA. Mirrors iOS `ReceiveSheet.swift`.
 */
@Composable
fun ReceiveScreen(
    state: ReceiveUiState,
    modifier: Modifier = Modifier,
    scrollable: Boolean = true,
    onShownAddressChanged: (String) -> Unit = {},
) {
    val dimens = EarthTheme.dimens
    val context = LocalContext.current
    val hasShielded = state.shieldedAddress.isNotEmpty()
    var shielded by remember(hasShielded) { mutableStateOf(hasShielded) }
    var copied by remember { mutableStateOf(false) }

    val shown = if (shielded && hasShielded) state.shieldedAddress else state.address

    LaunchedEffect(shown) {
        onShownAddressChanged(shown)
    }

    Column(
        modifier
            .fillMaxSize()
            .background(EarthColors.Surfaces.bgPrimary),
    ) {
        Column(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .then(if (scrollable) Modifier.verticalScroll(rememberScrollState()) else Modifier)
                .padding(horizontal = dimens.gutter),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            if (hasShielded) {
                Spacer(Modifier.height(12.dp))
                Row(
                    horizontalArrangement = Arrangement.spacedBy(28.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    ReceiveModeTab("Private", active = shielded) {
                        shielded = true; copied = false
                    }
                    ReceiveModeTab("Public", active = !shielded) {
                        shielded = false; copied = false
                    }
                }
            }

            Spacer(Modifier.height(24.dp))

            if (shown.isNotEmpty()) {
                EarthQr(
                    state = QrState(
                        qrData = shown,
                        contentDescription = stringRes("Your Earth address as a QR code"),
                        centerImage = R.drawable.ic_erth_logo,
                    ),
                )
                Spacer(Modifier.height(24.dp))
            }

            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(16.dp))
                    .background(EarthColors.Surfaces.bgSecondary)
                    .clickable {
                        network.erth.wallet.ui.components.Clipboard.copy(
                            context,
                            if (shielded) "Private address" else "Public address",
                            shown,
                        )
                        copied = true
                    }
                    .padding(horizontal = 18.dp, vertical = 14.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = shown,
                    style = EarthTypography.textXs.copy(
                        fontFamily = FontFamily.Monospace,
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Medium,
                    ),
                    color = EarthColors.Text.textPrimary,
                    textAlign = TextAlign.Center,
                )
            }

            Spacer(Modifier.height(16.dp))
            Text(
                text = if (shielded && hasShielded) {
                    "Private notes — sender and amount stay off the public record."
                } else {
                    "Public account — use for exchanges and liquidity."
                },
                color = EarthColors.Text.textTertiary,
                fontSize = 14.sp,
                textAlign = TextAlign.Center,
                modifier = Modifier.padding(horizontal = 12.dp),
            )
            Spacer(Modifier.height(24.dp))
        }

        Box(
            modifier = Modifier
                .fillMaxWidth()
                .background(EarthColors.Surfaces.bgPrimary)
                .padding(horizontal = dimens.gutter)
                .padding(top = 12.dp, bottom = 16.dp),
        ) {
            val fg = if (copied) Color.White else EarthColors.Surfaces.bgPrimary
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(54.dp)
                    .clip(RoundedCornerShape(999.dp))
                    .background(if (copied) EarthAccent.green else EarthColors.Text.textPrimary)
                    .clickable {
                        network.erth.wallet.ui.components.Clipboard.copy(
                            context,
                            if (shielded) "Private address" else "Public address",
                            shown,
                        )
                        copied = true
                    },
                horizontalArrangement = Arrangement.Center,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Image(
                    painter = painterResource(if (copied) R.drawable.ic_check else R.drawable.ic_copy),
                    contentDescription = null,
                    colorFilter = ColorFilter.tint(fg),
                    modifier = Modifier.size(16.dp),
                )
                Spacer(Modifier.width(8.dp))
                Text(
                    text = if (copied) "Copied" else "Copy address",
                    fontSize = 16.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = fg,
                )
            }
        }
    }
}

@Composable
private fun ReceiveModeTab(title: String, active: Boolean, onClick: () -> Unit) {
    Column(
        modifier = Modifier
            .clip(RoundedCornerShape(8.dp))
            .clickable(onClick = onClick)
            .padding(vertical = 2.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(
            text = title,
            style = EarthTypography.textMd.copy(fontWeight = if (active) FontWeight.Bold else FontWeight.SemiBold),
            color = if (active) EarthColors.Text.textPrimary else EarthColors.Text.textDisabled,
        )
        Spacer(Modifier.height(6.dp))
        Box(
            modifier = Modifier
                .width(24.dp)
                .height(2.5.dp)
                .clip(RoundedCornerShape(999.dp))
                .background(if (active) EarthColors.Text.textPrimary else Color.Transparent),
        )
    }
}
