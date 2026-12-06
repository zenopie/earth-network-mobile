package network.erth.wallet.ui.navigation

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import network.erth.wallet.R
import network.erth.wallet.ui.designsystem.component.EarthIconButton
import network.erth.wallet.ui.designsystem.component.EarthSmallTopAppBar
import network.erth.wallet.ui.designsystem.component.EarthTopAppBarBackNavigation
import network.erth.wallet.ui.designsystem.component.IconButtonState
import network.erth.wallet.ui.designsystem.theme.colors.EarthColors
import network.erth.wallet.ui.designsystem.theme.typography.EarthTypography
import network.erth.wallet.ui.designsystem.util.stringRes
import network.erth.wallet.ui.theme.EarthAccent

@Composable
fun EarthMainTopBar(
    walletName: String,
    balancesVisible: Boolean,
    onToggleBalances: () -> Unit,
    onSettings: () -> Unit,
    showsBalances: Boolean = true,
    tabAction: TabAction? = null,
    syncedHeight: Long? = null,
    tipHeight: Long? = null,
) {
    EarthSmallTopAppBar(
        windowInsets = WindowInsets.systemBars.only(WindowInsetsSides.Top),
        navigationAction = {
            Row(
                modifier = Modifier
                    .defaultMinSize(40.dp, 40.dp)
                    .padding(start = 16.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (showsBalances) {
                    Box(
                        modifier = Modifier
                            .size(34.dp)
                            .background(EarthAccent.surface, CircleShape)
                            .border(1.dp, EarthColors.Surfaces.strokePrimary, CircleShape),
                        contentAlignment = Alignment.Center,
                    ) {
                        Image(
                            modifier = Modifier.size(22.dp),
                            painter = painterResource(R.drawable.logo),
                            contentDescription = null,
                        )
                    }
                    Spacer(Modifier.width(10.dp))
                }
                Column {
                    Text(
                        text = walletName,
                        style = EarthTypography.textLg,
                        fontWeight = FontWeight.SemiBold,
                        color = EarthColors.Text.textPrimary,
                    )
                    if (syncedHeight != null && syncedHeight > 0) SyncStatus(syncedHeight, tipHeight)
                }
            }
        },
        hamburgerMenuActions = {
            if (tabAction != null) {
                TopBarPillButton(
                    icon = tabAction.icon,
                    label = tabAction.label,
                    onClick = tabAction.onClick,
                )
                Spacer(Modifier.width(6.dp))
            }
            if (showsBalances) {
                TopBarPillButton(
                    icon = if (balancesVisible) {
                        R.drawable.ic_app_bar_balances_show
                    } else {
                        R.drawable.ic_app_bar_balances_hide
                    },
                    label = if (balancesVisible) "Hide balances" else "Show balances",
                    onClick = onToggleBalances,
                )
                Spacer(Modifier.width(6.dp))
            }
            TopBarPillButton(
                icon = R.drawable.ic_app_bar_settings,
                label = "Settings",
                onClick = onSettings,
            )
            Spacer(Modifier.width(16.dp))
        },
    )
}

@Composable
private fun TopBarPillButton(icon: Int, label: String, onClick: () -> Unit) {
    Box(
        modifier = Modifier
            .size(38.dp)
            .clip(CircleShape)
            .background(EarthAccent.surface)
            .border(1.dp, EarthColors.Surfaces.strokePrimary, CircleShape),
        contentAlignment = Alignment.Center,
    ) {
        EarthIconButton(
            state = IconButtonState(
                icon = icon,
                contentDescription = stringRes(label),
                onClick = onClick,
            ),
            modifier = Modifier.size(38.dp),
        )
    }
}

@Composable
fun EarthDetailTopBar(title: String, onBack: () -> Unit) {
    EarthSmallTopAppBar(
        windowInsets = WindowInsets.systemBars.only(WindowInsetsSides.Top),
        title = title,
        navigationAction = { EarthTopAppBarBackNavigation(onBack = onBack) },
    )
}

data class TabAction(
    val icon: Int,
    val label: String,
    val onClick: () -> Unit,
)

@Composable
private fun SyncStatus(synced: Long, tip: Long?) {
    var detailed by remember { mutableStateOf(false) }
    val caughtUp = tip == null || tip <= synced + 3
    Row(
        Modifier
            .clip(RoundedCornerShape(999.dp))
            .clickable { detailed = !detailed }
            .padding(vertical = 1.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            Modifier
                .size(7.dp)
                .background(
                    if (caughtUp) EarthAccent.live else EarthAccent.warnInk,
                    CircleShape,
                ),
        )
        Spacer(Modifier.width(5.dp))
        Text(
            text = when {
                !detailed -> if (caughtUp) "Synced · Shielded" else "Syncing…"
                tip != null -> "Synced %,d / %,d".format(synced, tip)
                else -> "Synced #%,d".format(synced)
            },
            style = EarthTypography.textXs,
            color = EarthColors.Text.textTertiary,
        )
    }
}
