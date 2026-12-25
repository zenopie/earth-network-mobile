package network.erth.wallet.ui.settings

import android.text.format.DateUtils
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import network.erth.wallet.R
import network.erth.wallet.ui.apps.SiteGrant
import network.erth.wallet.ui.apps.WebAppPermissions
import network.erth.wallet.ui.designsystem.component.EarthButton
import network.erth.wallet.ui.designsystem.component.EarthButtonDefaults
import network.erth.wallet.ui.designsystem.component.EarthHorizontalDivider
import network.erth.wallet.ui.designsystem.theme.colors.EarthColors
import network.erth.wallet.ui.designsystem.theme.typography.EarthTypography
import network.erth.wallet.ui.theme.EarthAccent
import network.erth.wallet.ui.theme.EarthTheme

/**
 * Connected apps approved for the active wallet.
 * Mirrors iOS `ConnectionsScreen.swift`.
 */
@Composable
fun ConnectionsScreen(
    walletId: String,
    modifier: Modifier = Modifier,
    onRevoked: (origin: String?) -> Unit = {},
) {
    val context = LocalContext.current
    val dimens = EarthTheme.dimens
    LaunchedEffect(Unit) { WebAppPermissions.init(context) }

    val items = WebAppPermissions.grantsFor(walletId)

    if (items.isEmpty()) {
        Column(
            modifier
                .fillMaxSize()
                .background(EarthColors.Surfaces.bgPrimary)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = dimens.gutter),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Spacer(Modifier.height(48.dp))
            Box(
                modifier = Modifier
                    .size(72.dp)
                    .background(EarthColors.Surfaces.bgTertiary, CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                Image(
                    painter = painterResource(R.drawable.ic_link),
                    contentDescription = null,
                    colorFilter = ColorFilter.tint(EarthColors.Text.textTertiary),
                    modifier = Modifier.size(28.dp),
                )
            }
            Spacer(Modifier.height(16.dp))
            Text(
                text = "No connected apps",
                style = EarthTypography.header6,
                fontWeight = FontWeight.SemiBold,
                color = EarthColors.Text.textPrimary,
            )
            Spacer(Modifier.height(8.dp))
            Text(
                text = "Apps you approve appear here. Approved apps can refresh your shielded balances automatically; transactions always require your approval.",
                style = EarthTypography.textMd,
                color = EarthColors.Text.textTertiary,
                textAlign = TextAlign.Center,
            )
        }
        return
    }

    Column(
        modifier
            .fillMaxSize()
            .background(EarthColors.Surfaces.bgPrimary),
    ) {
        Column(
            modifier = Modifier
                .weight(1f)
                .verticalScroll(rememberScrollState())
                .padding(vertical = 8.dp),
        ) {
            items.forEachIndexed { idx, grant ->
                if (idx > 0) {
                    EarthHorizontalDivider(modifier = Modifier.padding(horizontal = dimens.gutter))
                }
                ConnectionRow(
                    grant = grant,
                    onDisconnect = {
                        WebAppPermissions.revoke(context, walletId, grant.origin)
                        onRevoked(grant.origin)
                    },
                )
            }
        }

        if (items.size > 1) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = dimens.gutter, vertical = 20.dp),
            ) {
                EarthButton(
                    text = "Disconnect all",
                    onClick = {
                        WebAppPermissions.revokeWallet(context, walletId)
                        onRevoked(null)
                    },
                    modifier = Modifier.fillMaxWidth(),
                    colors = EarthButtonDefaults.secondaryColors(borderColor = Color.Unspecified),
                )
            }
        }
    }
}

@Composable
private fun ConnectionRow(
    grant: SiteGrant,
    onDisconnect: () -> Unit,
) {
    val dimens = EarthTheme.dimens
    val displayTitle = grant.title.takeIf { it.isNotBlank() } ?: grant.host
    val relative = if (grant.grantedAt > 0L) {
        DateUtils.getRelativeTimeSpanString(
            grant.grantedAt,
            System.currentTimeMillis(),
            DateUtils.MINUTE_IN_MILLIS,
            DateUtils.FORMAT_ABBREV_RELATIVE,
        ).toString()
    } else {
        "recently"
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = dimens.gutter, vertical = 16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Box(
                modifier = Modifier
                    .size(36.dp)
                    .background(EarthAccent.tint, CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                Image(
                    painter = painterResource(R.drawable.ic_link),
                    contentDescription = null,
                    colorFilter = ColorFilter.tint(EarthAccent.ink),
                    modifier = Modifier.size(18.dp),
                )
            }
            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                Text(
                    text = displayTitle,
                    style = EarthTypography.textMd,
                    fontWeight = FontWeight.SemiBold,
                    color = EarthColors.Text.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    text = "${grant.scope.label} · Connected $relative",
                    style = EarthTypography.textSm,
                    color = EarthColors.Text.textTertiary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }

        Box(
            modifier = Modifier
                .clip(CircleShape)
                .background(EarthAccent.warnTint)
                .clickable(onClick = onDisconnect)
                .padding(horizontal = 12.dp, vertical = 8.dp),
        ) {
            Text(
                text = "Disconnect",
                style = EarthTypography.textSm,
                fontWeight = FontWeight.SemiBold,
                color = EarthColors.Text.textError,
            )
        }
    }
}
