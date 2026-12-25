package network.erth.wallet.ui.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.KeyboardType
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.unit.dp
import android.net.Uri
import network.erth.wallet.R
import network.erth.wallet.chain.NodeConfig
import network.erth.wallet.ui.components.EarthDetailRow
import network.erth.wallet.ui.components.HeroColumn
import network.erth.wallet.ui.components.HeroGap
import network.erth.wallet.ui.components.HeroIcon
import network.erth.wallet.ui.components.HeroLine
import network.erth.wallet.ui.components.HeroTitle
import network.erth.wallet.ui.components.brandButtonColors
import network.erth.wallet.ui.theme.EarthAccent
import network.erth.wallet.ui.components.EarthLabel
import network.erth.wallet.ui.designsystem.component.EarthButton
import network.erth.wallet.ui.designsystem.component.EarthButtonDefaults
import network.erth.wallet.ui.designsystem.component.EarthHorizontalDivider
import network.erth.wallet.ui.designsystem.component.EarthTextField
import network.erth.wallet.ui.designsystem.theme.colors.EarthColors
import network.erth.wallet.ui.designsystem.theme.typography.EarthTypography
import network.erth.wallet.ui.theme.EarthTheme

/**
 * Which node the wallet uses: Earth's, or the user's own.
 *
 * A node is saved only after it answers as the live chain, so a typo cannot leave
 * the wallet pointed at nothing (or at another chain) until the next launch.
 */
@Composable
fun NetworkScreen(onChanged: () -> Unit, modifier: Modifier = Modifier) {
    val dimens = EarthTheme.dimens
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val node by NodeConfig.node.collectAsStateWithLifecycle()

    val notice by NodeConfig.notice.collectAsStateWithLifecycle()
    // The saved node, also when a failed recheck set it aside: its fields stay filled to check it again.
    var saved by remember(node) { mutableStateOf(NodeConfig.saved(context)) }
    var lcd by remember { mutableStateOf(saved?.lcd ?: "") }
    var rpc by remember { mutableStateOf(saved?.rpc ?: "") }
    var checking by remember { mutableStateOf(false) }
    var status by remember { mutableStateOf<String?>(null) }
    var error by remember { mutableStateOf<String?>(null) }

    // The node in use, as it answers now: the light probe while its last
    // full check stands, else (or when that fails) the full check.
    LaunchedEffect(node) {
        status = null
        val wasPaused = NodeConfig.isPaused
        status = withContext(Dispatchers.IO) {
            runCatching { NodeConfig.status(context, node) }.fold(
                { "Connected · ${it.chainId} · %,d".format(it.height) },
                { "Not answering: ${it.message ?: "unreachable"}" },
            )
        }
        if (wasPaused && !NodeConfig.isPaused) onChanged()
    }

    val lcdUrl = NodeConfig.normalize(lcd)
    val rpcUrl = NodeConfig.normalize(rpc)
    val lcdError = when {
        lcd.isBlank() -> null
        lcdUrl == null -> "Enter a URL, for example https://node.example.com"
        else -> NodeConfig.problem(lcdUrl)
    }
    val rpcError = when {
        rpc.isBlank() -> null
        rpcUrl == null -> "Enter a URL, for example https://rpc.example.com"
        else -> NodeConfig.problem(rpcUrl)
    }
    val cleartext = (lcdUrl != null && lcdError == null && NodeConfig.isCleartext(lcdUrl)) ||
        (rpcUrl != null && rpcError == null && NodeConfig.isCleartext(rpcUrl))

    Column(
        modifier
            .fillMaxSize()
            .background(EarthColors.Surfaces.bgPrimary)
            .verticalScroll(rememberScrollState())
            .padding(horizontal = dimens.gutter),
    ) {
        HeroColumn {
            HeroIcon(R.drawable.ic_home_explore)
            HeroGap()
            HeroTitle(if (node.isDefault) "Earth's node" else "Your node")
            val up = status?.startsWith("Connected") == true
            HeroLine(
                status ?: "Checking…",
                color = when {
                    status == null -> EarthColors.Text.textTertiary
                    up -> EarthAccent.ink
                    else -> EarthColors.Utility.ErrorRed.utilityError700
                },
            )
        }
        notice?.let {
            Spacer(Modifier.height(dimens.space12))
            Text(text = it, style = EarthTypography.textSm, color = EarthColors.Utility.ErrorRed.utilityError700)
        }
        Spacer(Modifier.height(dimens.space24))
        val nodeHost = runCatching { Uri.parse(node.lcd).host }.getOrNull()?.takeIf { it.isNotEmpty() } ?: node.lcd
        EarthDetailRow(label = "Node", value = nodeHost)
        EarthHorizontalDivider()
        Spacer(Modifier.height(dimens.space24))
        EarthLabel("LCD URL")
        Spacer(Modifier.height(dimens.space8))
        EarthTextField(
            value = lcd,
            onValueChange = { lcd = it.trim(); error = null },
            modifier = Modifier.fillMaxWidth(),
            placeholder = { Text("https://node.example.com") },
            error = lcdError,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
        )
        Spacer(Modifier.height(dimens.space16))
        EarthLabel("RPC URL")
        Spacer(Modifier.height(dimens.space8))
        EarthTextField(
            value = rpc,
            onValueChange = { rpc = it.trim(); error = null },
            modifier = Modifier.fillMaxWidth(),
            placeholder = { Text("https://rpc.example.com") },
            error = rpcError,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
        )

        if (cleartext) {
            Spacer(Modifier.height(dimens.space12))
            Text(
                text = "Plain http: anyone on your network can tamper.",
                style = EarthTypography.textSm,
                color = EarthColors.Utility.ErrorRed.utilityError700,
            )
        }
        error?.let {
            Spacer(Modifier.height(dimens.space12))
            Text(text = it, style = EarthTypography.textSm, color = EarthColors.Utility.ErrorRed.utilityError700)
        }

        Spacer(Modifier.height(dimens.space16))
        EarthButton(
            text = "Use this node",
            enabled = lcdUrl != null && lcdError == null && rpcUrl != null && rpcError == null && !checking,
            isLoading = checking,
            modifier = Modifier.fillMaxWidth().heightIn(min = 56.dp),
            shape = RoundedCornerShape(50),
            colors = brandButtonColors(),
            onClick = {
                val candidate = NodeConfig.Node(lcdUrl ?: return@EarthButton, rpcUrl ?: return@EarthButton)
                checking = true
                error = null
                scope.launch {
                    val r = withContext(Dispatchers.IO) { runCatching { NodeConfig.probe(candidate) } }
                    checking = false
                    r.onSuccess {
                        NodeConfig.save(context, candidate)
                        onChanged()
                    }.onFailure { error = it.message ?: "That node did not answer." }
                }
            },
        )
        if (!node.isDefault || saved != null) {
            Spacer(Modifier.height(dimens.space8))
            EarthButton(
                text = "Use Earth's node",
                modifier = Modifier.fillMaxWidth().heightIn(min = 56.dp),
                shape = RoundedCornerShape(50),
                colors = EarthButtonDefaults.secondaryColors(),
                onClick = {
                    NodeConfig.reset(context)
                    saved = null
                    lcd = ""
                    rpc = ""
                    error = null
                    onChanged()
                },
            )
        }
        Spacer(Modifier.height(dimens.space32))
    }
}
