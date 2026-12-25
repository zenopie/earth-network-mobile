package network.erth.wallet.ui.settings

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import network.erth.wallet.ui.designsystem.component.EarthButton
import network.erth.wallet.ui.designsystem.component.EarthButtonDefaults
import network.erth.wallet.ui.designsystem.component.EarthHorizontalDivider
import network.erth.wallet.ui.designsystem.component.EarthVersion
import network.erth.wallet.ui.designsystem.component.listitem.EarthListItem
import network.erth.wallet.ui.designsystem.util.imageRes
import network.erth.wallet.ui.designsystem.util.stringRes
import network.erth.wallet.ui.theme.EarthTheme

/** One row in a settings list: what it is, and what happens when it is tapped. */
data class SettingsItem(
    val title: String,
    val icon: Int,
    val subtitle: String? = null,
    val onClick: () -> Unit,
)

/**
 * Settings.
 *
 * A plain scrolling list of rows separated by dividers with 4dp of horizontal
 * inset, then the full-width secondary Lock button and version pinned to the
 * bottom, mirroring iOS `SettingsSheet.swift`.
 */
@Composable
fun SettingsScreen(
    items: List<SettingsItem>,
    version: String,
    onLock: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val dimens = EarthTheme.dimens
    Column(modifier.fillMaxSize()) {
        Column(
            Modifier
                .weight(1f)
                .verticalScroll(rememberScrollState()),
        ) {
            items.forEachIndexed { index, item ->
                EarthListItem(
                    modifier = Modifier.padding(horizontal = 4.dp),
                    title = item.title,
                    subtitle = item.subtitle,
                    icon = imageRes(item.icon),
                    onClick = item.onClick,
                )
                if (index != items.lastIndex) {
                    EarthHorizontalDivider(modifier = Modifier.padding(horizontal = 4.dp))
                }
            }
            Spacer(Modifier.height(16.dp))
        }

        EarthButton(
            text = "Lock",
            onClick = onLock,
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = dimens.gutter),
            colors = EarthButtonDefaults.secondaryColors(borderColor = Color.Unspecified),
        )

        Spacer(Modifier.height(24.dp))
        EarthVersion(
            modifier = Modifier.fillMaxWidth(),
            version = stringRes(version),
        )
        Spacer(Modifier.height(24.dp))
    }
}
