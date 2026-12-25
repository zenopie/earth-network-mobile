package network.erth.wallet.ui.navigation

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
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
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import network.erth.wallet.R
import network.erth.wallet.ui.designsystem.component.EarthIconButton
import network.erth.wallet.ui.designsystem.component.EarthSmallTopAppBar
import network.erth.wallet.ui.designsystem.component.EarthTopAppBarBackNavigation
import network.erth.wallet.ui.designsystem.component.IconButtonState
import network.erth.wallet.ui.designsystem.theme.colors.EarthColors
import network.erth.wallet.ui.designsystem.theme.typography.EarthTypography
import network.erth.wallet.ui.designsystem.util.stringRes
import network.erth.wallet.ui.theme.EarthAccent

enum class LiveSyncStatus {
    Updating,
    Syncing,
    Offline,
    Synced,
}

@Composable
fun EarthMainTopBar(
    walletName: String,
    balancesVisible: Boolean,
    onToggleBalances: () -> Unit,
    onSettings: () -> Unit,
    handle: String? = null,
    onHandle: (() -> Unit)? = null,
    showsBalances: Boolean = true,
    tabAction: TabAction? = null,
    syncedHeight: Long? = null,
    tipHeight: Long? = null,
    liveStatus: LiveSyncStatus = LiveSyncStatus.Synced,
) {
    EarthSmallTopAppBar(
        windowInsets = WindowInsets.systemBars.only(WindowInsetsSides.Top),
        navigationAction = {
            Row(
                modifier = Modifier
                    .defaultMinSize(40.dp, 40.dp)
                    .padding(start = 20.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            text = walletName,
                            style = EarthTypography.header6,
                            fontWeight = FontWeight.Bold,
                            color = EarthColors.Text.textPrimary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        if (!handle.isNullOrEmpty()) {
                            Spacer(Modifier.width(7.dp))
                            Row(
                                modifier = Modifier
                                    .clip(CircleShape)
                                    .background(EarthColors.Surfaces.bgSecondary)
                                    .clickable(enabled = onHandle != null) { onHandle?.invoke() }
                                    .padding(horizontal = 9.dp, vertical = 4.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Text(
                                    text = "@",
                                    fontSize = 13.sp,
                                    fontWeight = FontWeight.Bold,
                                    color = EarthAccent.ink,
                                )
                                Spacer(Modifier.width(1.dp))
                                Text(
                                    text = handle,
                                    fontSize = 13.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = EarthColors.Text.textSecondary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        }
                    }
                    if (showsBalances) {
                        SyncStatus(
                            status = liveStatus,
                            synced = syncedHeight ?: 0L,
                            tip = tipHeight,
                        )
                    }
                }
            }
        },
        hamburgerMenuActions = {
            if (tabAction != null) {
                EarthIconButton(
                    state = IconButtonState(
                        icon = tabAction.icon,
                        contentDescription = stringRes(tabAction.label),
                        onClick = tabAction.onClick,
                    ),
                    modifier = Modifier.size(40.dp),
                )
                Spacer(Modifier.width(4.dp))
            }
            if (showsBalances) {
                EarthIconButton(
                    state = IconButtonState(
                        icon = if (balancesVisible) {
                            R.drawable.ic_app_bar_balances_show
                        } else {
                            R.drawable.ic_app_bar_balances_hide
                        },
                        contentDescription = stringRes(
                            if (balancesVisible) "Hide balances" else "Show balances",
                        ),
                        onClick = onToggleBalances,
                    ),
                    modifier = Modifier.size(40.dp),
                )
                Spacer(Modifier.width(4.dp))
            }
            EarthIconButton(
                state = IconButtonState(
                    icon = R.drawable.ic_app_bar_settings,
                    contentDescription = stringRes("Settings"),
                    onClick = onSettings,
                ),
                modifier = Modifier.size(40.dp),
            )
            Spacer(Modifier.width(16.dp))
        },
    )
}

@Composable
fun EarthDetailTopBar(
    title: String,
    onBack: () -> Unit,
    action: TabAction? = null,
) {
    EarthSmallTopAppBar(
        windowInsets = WindowInsets.systemBars.only(WindowInsetsSides.Top),
        title = title,
        navigationAction = { EarthTopAppBarBackNavigation(onBack = onBack) },
        hamburgerMenuActions = action?.let { a ->
            {
                EarthIconButton(
                    state = IconButtonState(
                        icon = a.icon,
                        contentDescription = stringRes(a.label),
                        onClick = a.onClick,
                    ),
                    modifier = Modifier.size(40.dp),
                )
                Spacer(Modifier.width(12.dp))
            }
        },
    )
}

data class TabAction(
    val icon: Int,
    val label: String,
    val onClick: () -> Unit,
)

@Composable
private fun SyncStatus(status: LiveSyncStatus, synced: Long, tip: Long?) {
    var detailed by remember { mutableStateOf(false) }
    val dotColor = when (status) {
        LiveSyncStatus.Synced, LiveSyncStatus.Updating -> EarthAccent.live
        LiveSyncStatus.Syncing, LiveSyncStatus.Offline -> EarthAccent.warnInk
    }
    val label = when (status) {
        LiveSyncStatus.Updating -> "Updating…"
        LiveSyncStatus.Syncing -> "Syncing…"
        LiveSyncStatus.Offline -> "Offline"
        LiveSyncStatus.Synced -> "Synced"
    }
    val numbers = when {
        status == LiveSyncStatus.Offline -> "Showing last known state"
        tip != null && tip > 0L -> {
            val s = if (synced > 0L) "%,d".format(synced) else "…"
            "Synced to $s of %,d".format(tip)
        }
        synced > 0L -> "Synced to block %,d".format(synced)
        else -> "Synced to block …"
    }
    Row(
        Modifier
            .clickable { detailed = !detailed }
            .padding(vertical = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            Modifier
                .size(7.dp)
                .background(dotColor, CircleShape),
        )
        Spacer(Modifier.width(6.dp))
        Text(
            text = if (detailed) numbers else label,
            style = EarthTypography.textXs,
            color = if (status == LiveSyncStatus.Updating) EarthAccent.ink else EarthColors.Text.textTertiary,
        )
    }
}
