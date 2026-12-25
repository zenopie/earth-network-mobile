package network.erth.wallet.ui.apps

import androidx.compose.foundation.background
import androidx.compose.foundation.border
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
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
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
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import network.erth.wallet.ui.designsystem.component.EarthHorizontalDivider
import network.erth.wallet.ui.designsystem.theme.colors.EarthColors
import network.erth.wallet.ui.theme.EarthAccent
import network.erth.wallet.ui.theme.EarthTheme

private data class DirectoryApp(
    val id: String,
    val name: String,
    val subtitle: String,
    val urlString: String,
    val glyph: String,
)

private val ECOSYSTEM_APPS = listOf(
    DirectoryApp(
        id = "erth-portal",
        name = "Earth Network",
        subtitle = "Protocol explorer, stats & docs",
        urlString = "https://erth.network",
        glyph = "◎",
    ),
)

/**
 * The Apps tab inside Earth Wallet — mirrors iOS AppsScreen:
 * compact URL bar, Earth Ecosystem directory, Recent sites, and Connected sites.
 */
@Composable
fun AppsScreen(
    walletId: String,
    onOpenUrl: (String) -> Unit,
    modifier: Modifier = Modifier,
    onRevoked: (origin: String) -> Unit = {},
) {
    val context = LocalContext.current
    val keyboard = LocalSoftwareKeyboardController.current
    val dimens = EarthTheme.dimens

    LaunchedEffect(Unit) { WebAppPermissions.init(context) }

    var urlInput by remember { mutableStateOf("") }
    var focused by remember { mutableStateOf(false) }

    fun submitInput() {
        val normalized = WebAppPermissions.normalizeUrl(urlInput) ?: return
        keyboard?.hide()
        urlInput = ""
        onOpenUrl(normalized)
    }

    Column(
        modifier
            .fillMaxSize()
            .background(EarthColors.Surfaces.bgPrimary)
            .verticalScroll(rememberScrollState())
            .padding(horizontal = dimens.gutter),
    ) {
        Spacer(Modifier.height(12.dp))

        // Compact URL search pill
        val searchShape = RoundedCornerShape(14.dp)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clip(searchShape)
                .background(EarthColors.Surfaces.bgSecondary, searchShape)
                .border(
                    width = 1.dp,
                    color = if (focused) EarthAccent.ink else EarthColors.Surfaces.strokeSecondary,
                    shape = searchShape,
                )
                .padding(horizontal = 14.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Text(
                text = "⌕",
                fontSize = 17.sp,
                fontWeight = FontWeight.Medium,
                color = EarthColors.Text.textTertiary,
            )
            Box(modifier = Modifier.weight(1f)) {
                if (urlInput.isEmpty()) {
                    Text(
                        text = "Enter app URL (e.g. erth.network)",
                        fontSize = 15.sp,
                        color = EarthColors.Text.textTertiary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                BasicTextField(
                    value = urlInput,
                    onValueChange = { urlInput = it },
                    singleLine = true,
                    textStyle = TextStyle(
                        fontSize = 15.sp,
                        color = EarthColors.Text.textPrimary,
                    ),
                    cursorBrush = SolidColor(EarthAccent.ink),
                    keyboardOptions = KeyboardOptions(
                        keyboardType = KeyboardType.Uri,
                        imeAction = ImeAction.Go,
                        autoCorrectEnabled = false,
                    ),
                    keyboardActions = KeyboardActions(onGo = { submitInput() }),
                    modifier = Modifier
                        .fillMaxWidth()
                        .onFocusChanged { focused = it.isFocused },
                )
            }
            if (urlInput.isNotEmpty()) {
                Text(
                    text = "✕",
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = EarthColors.Text.textTertiary,
                    modifier = Modifier
                        .clip(CircleShape)
                        .clickable { urlInput = "" }
                        .padding(4.dp),
                )
            }
        }

        Spacer(Modifier.height(20.dp))

        // Earth Ecosystem Directory
        SectionHeader("EARTH ECOSYSTEM")
        Spacer(Modifier.height(8.dp))
        AppsCard {
            ECOSYSTEM_APPS.forEachIndexed { idx, app ->
                if (idx > 0) EarthHorizontalDivider()
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable { onOpenUrl(app.urlString) }
                        .padding(vertical = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Box(
                        modifier = Modifier
                            .size(38.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .background(EarthAccent.tint),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            text = app.glyph,
                            fontSize = 18.sp,
                            fontWeight = FontWeight.Bold,
                            color = EarthAccent.ink,
                        )
                    }
                    Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(
                            text = app.name,
                            fontSize = 15.5.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = EarthColors.Text.textPrimary,
                        )
                        Text(
                            text = app.subtitle,
                            fontSize = 13.sp,
                            color = EarthColors.Text.textSecondary,
                        )
                    }
                    Text(
                        text = "›",
                        fontSize = 18.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = EarthColors.Text.textTertiary,
                    )
                }
            }
        }

        // Recent Sites
        val recents = WebAppPermissions.recents
        if (recents.isNotEmpty()) {
            Spacer(Modifier.height(20.dp))
            SectionHeader("RECENT")
            Spacer(Modifier.height(8.dp))
            AppsCard {
                recents.take(5).forEachIndexed { idx, site ->
                    if (idx > 0) EarthHorizontalDivider()
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Row(
                            modifier = Modifier
                                .weight(1f)
                                .clickable { onOpenUrl(site.urlString) },
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            Text(
                                text = "◷",
                                fontSize = 14.sp,
                                color = EarthColors.Text.textTertiary,
                            )
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    text = site.title,
                                    fontSize = 15.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = EarthColors.Text.textPrimary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                Text(
                                    text = site.host,
                                    fontSize = 12.5.sp,
                                    color = EarthColors.Text.textTertiary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        }
                        Text(
                            text = "✕",
                            fontSize = 12.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = EarthColors.Text.textTertiary,
                            modifier = Modifier
                                .clip(CircleShape)
                                .clickable { WebAppPermissions.removeRecent(context, site.urlString) }
                                .padding(6.dp),
                        )
                    }
                }
            }
        }

        // Connected Sites (scoped to the active wallet)
        val grants = WebAppPermissions.grantsFor(walletId)
        if (grants.isNotEmpty()) {
            Spacer(Modifier.height(20.dp))
            SectionHeader("CONNECTED SITES")
            Spacer(Modifier.height(8.dp))
            AppsCard {
                grants.forEachIndexed { idx, grant ->
                    if (idx > 0) EarthHorizontalDivider()
                    val autoApprovals = WebAppPermissions.activeAutoApprovals(walletId, grant.origin)
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(vertical = 4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            Box(Modifier.size(7.dp).background(EarthAccent.live, CircleShape))
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    text = grant.host,
                                    fontSize = 15.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = EarthColors.Text.textPrimary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                Text(
                                    text = grant.scope.label,
                                    fontSize = 12.5.sp,
                                    color = EarthColors.Text.textTertiary,
                                )
                            }
                            Text(
                                text = "Disconnect",
                                fontSize = 12.5.sp,
                                fontWeight = FontWeight.Medium,
                                color = EarthColors.Text.textError,
                                modifier = Modifier
                                    .clip(RoundedCornerShape(8.dp))
                                    .clickable {
                                        WebAppPermissions.revoke(context, walletId, grant.origin)
                                        onRevoked(grant.origin)
                                    }
                                    .padding(horizontal = 6.dp, vertical = 4.dp),
                            )
                        }
                        autoApprovals.forEach { entry ->
                            val hoursLeft = kotlin.math.max(
                                1,
                                kotlin.math.ceil((entry.expiresAt - System.currentTimeMillis()) / 3_600_000.0).toInt(),
                            )
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(start = 17.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Text(
                                    text = "⚡ Auto-approve ${entry.shortContract} · ${hoursLeft}h left",
                                    fontSize = 11.5.sp,
                                    color = EarthColors.Text.textSecondary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f),
                                )
                                Text(
                                    text = "Revoke",
                                    fontSize = 11.5.sp,
                                    fontWeight = FontWeight.Medium,
                                    color = EarthColors.Text.textError,
                                    modifier = Modifier
                                        .clip(RoundedCornerShape(6.dp))
                                        .clickable {
                                            WebAppPermissions.revokeContractAutoApprove(
                                                context,
                                                walletId,
                                                grant.origin,
                                                entry.contract,
                                            )
                                        }
                                        .padding(horizontal = 6.dp, vertical = 2.dp),
                                )
                            }
                        }
                    }
                }
            }
        }

        Spacer(Modifier.height(32.dp))
    }
}

@Composable
private fun SectionHeader(title: String) {
    Text(
        text = title,
        fontSize = 11.sp,
        fontWeight = FontWeight.SemiBold,
        letterSpacing = 1.1.sp,
        color = EarthColors.Text.textTertiary,
    )
}

@Composable
private fun AppsCard(content: @Composable () -> Unit) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(20.dp))
            .background(EarthColors.Surfaces.bgSecondary)
            .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        content()
    }
}
