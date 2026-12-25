package network.erth.wallet.ui.apps

import android.annotation.SuppressLint
import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.view.MotionEvent
import android.view.ViewGroup
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.zIndex
import androidx.core.view.WindowCompat
import androidx.webkit.ScriptHandler
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import kotlinx.coroutines.delay
import network.erth.wallet.R
import network.erth.wallet.ui.components.EarthDetailRow
import network.erth.wallet.ui.components.formatUerth
import network.erth.wallet.ui.designsystem.theme.colors.EarthColors
import network.erth.wallet.ui.privacy.PersonalState
import network.erth.wallet.ui.theme.EarthAccent
import network.erth.wallet.ui.tx.TxController
import network.erth.wallet.ui.wallet.WalletUiState
import network.erth.wallet.wallet.SessionManager
import kotlin.math.abs

/**
 * Full-canvas in-wallet browser for Earth Network web apps.
 *
 * Mirrors iOS `InWalletBrowserView`:
 * - Kept mounted in `EarthApp` when minimized (`isVisible == false`) so WebView state
 *   survives Wallet tab switches and backgrounding without reloading.
 * - Option B Whisper Hairline auto-hiding 38dp top bar (`‹ Wallet · 🔒 host · ↻ •••`)
 *   that adapts to dark web apps and reveals on top-edge tap or scrolling back up.
 * - Option C Arc Compact Deck bottom sheet (`•••`) for URL editing, Back, Reload, Copy, Close.
 * - Full `window.earth` JS bridge over `androidx.webkit` `WebMessageListener` (main-frame only).
 */
@OptIn(ExperimentalMaterial3Api::class)
@SuppressLint("SetJavaScriptEnabled")
@Composable
fun InWalletBrowserOverlay(
    initialUrl: String,
    isVisible: Boolean,
    tx: TxController,
    walletState: () -> WalletUiState?,
    personalState: () -> PersonalState?,
    onRefreshWallet: () -> Unit,
    onPageChanged: (url: String, title: String) -> Unit,
    onVoteCaretaker: () -> Unit,
    onMinimize: () -> Unit,
    onClose: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val currentVisible by rememberUpdatedState(isVisible)

    var currentUrl by remember(initialUrl) { mutableStateOf(initialUrl) }
    var pageTitle by remember(initialUrl) { mutableStateOf("") }
    var canGoBack by remember(initialUrl) { mutableStateOf(false) }
    var isLoading by remember(initialUrl) { mutableStateOf(true) }
    var progress by remember(initialUrl) { mutableFloatStateOf(0.08f) }
    var loadError by remember(initialUrl) { mutableStateOf<String?>(null) }
    var prefersDarkChrome by remember(initialUrl) { mutableStateOf(false) }
    var isBarVisible by remember(initialUrl) { mutableStateOf(true) }
    var autoHideTick by remember { mutableIntStateOf(0) }
    var showMenuSheet by remember { mutableStateOf(false) }
    var draftUrl by remember { mutableStateOf(initialUrl) }
    var connectPrompt by remember { mutableStateOf<WebConnectPrompt?>(null) }
    var webViewRef by remember { mutableStateOf<WebView?>(null) }
    var documentStartScript by remember { mutableStateOf<ScriptHandler?>(null) }

    val bridge = remember(initialUrl) {
        WebAppBridge(
            context = context,
            scope = scope,
            tx = tx,
            walletState = walletState,
            personalState = personalState,
            isUnlocked = { SessionManager.isSessionActive() },
            isVisible = { currentVisible },
            onRefreshWallet = onRefreshWallet,
            onConnectPrompt = { prompt -> connectPrompt = prompt },
            onVoteCaretaker = onVoteCaretaker,
        )
    }

    // Dismiss any pending connect sheet if the browser is minimized or disposed.
    LaunchedEffect(isVisible) {
        if (!isVisible) {
            val p = connectPrompt
            connectPrompt = null
            p?.resolve?.invoke(false)
        }
    }

    DisposableEffect(bridge) {
        onDispose {
            bridge.emitAccountsChanged(null)
            bridge.detach()
        }
    }

    // Auto-hide Whisper Hairline bar cleanly after loading finishes
    LaunchedEffect(isLoading, autoHideTick, showMenuSheet, loadError, isVisible) {
        if (!isVisible || isLoading || showMenuSheet || loadError != null || !isBarVisible) return@LaunchedEffect
        delay(3500L)
        isBarVisible = false
    }

    // Adaptive status bar icon contrast over dark web apps while keeping wallet light
    DisposableEffect(isVisible, prefersDarkChrome) {
        val window = (context as? Activity)?.window
        val controller = window?.let { WindowCompat.getInsetsController(it, it.decorView) }
        if (isVisible) {
            controller?.isAppearanceLightStatusBars = !prefersDarkChrome
        } else {
            controller?.isAppearanceLightStatusBars = true
        }
        onDispose {
            controller?.isAppearanceLightStatusBars = true
        }
    }

    // Hardware Back button inside visible browser
    BackHandler(enabled = isVisible) {
        val wv = webViewRef
        if (wv != null && wv.canGoBack()) {
            wv.goBack()
        } else {
            onMinimize()
        }
    }

    val chromeBg = if (prefersDarkChrome) Color(0xFF090A0C) else EarthColors.Surfaces.bgPrimary
    val chromeFg = if (prefersDarkChrome) Color.White.copy(alpha = 0.92f) else EarthColors.Text.textPrimary
    val chromeMuted = if (prefersDarkChrome) Color.White.copy(alpha = 0.55f) else EarthColors.Text.textSecondary
    val barHairline = if (prefersDarkChrome) Color(0xFFD6B069).copy(alpha = 0.22f) else EarthColors.Surfaces.strokeSecondary
    val walletAccent = if (prefersDarkChrome) Color(0xFF5EC7A1) else EarthAccent.ink

    val walletId = walletState()?.address.orEmpty()
    val origin = WebAppPermissions.safeOrigin(currentUrl)
    val isConnected = origin != null && WebAppPermissions.grant(walletId, origin) != null
    val displayHost = remember(currentUrl) {
        (runCatching { Uri.parse(currentUrl).host }.getOrNull() ?: currentUrl).removePrefix("www.")
    }

    // Keep the WebView composed when minimized (1dp / alpha 0 behind the wallet) so JS state stays live!
    Box(
        modifier = if (isVisible) {
            Modifier
                .fillMaxSize()
                .zIndex(50f)
                .background(chromeBg)
                .windowInsetsPadding(WindowInsets.statusBars)
        } else {
            Modifier
                .size(1.dp)
                .alpha(0f)
                .zIndex(-1f)
        },
    ) {
        Column(modifier = Modifier.fillMaxSize()) {
            // Option B: Whisper Hairline Top Bar
            AnimatedVisibility(
                visible = isVisible && isBarVisible,
                enter = slideInVertically { -it } + fadeIn(),
                exit = slideOutVertically { -it } + fadeOut(),
            ) {
                Column(modifier = Modifier.fillMaxWidth().background(chromeBg)) {
                    Box(
                        modifier = Modifier.fillMaxWidth().height(38.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        // Center: bare lock + domain
                        Row(
                            modifier = Modifier
                                .clip(RoundedCornerShape(8.dp))
                                .clickable {
                                    draftUrl = currentUrl
                                    showMenuSheet = true
                                }
                                .padding(horizontal = 10.dp, vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(5.dp),
                        ) {
                            Text(
                                text = if (currentUrl.startsWith("https://", ignoreCase = true)) "🔒" else "🌐",
                                fontSize = 10.sp,
                                color = if (isConnected) walletAccent else chromeMuted,
                            )
                            Text(
                                text = displayHost,
                                fontSize = 12.5.sp,
                                fontWeight = FontWeight.Medium,
                                color = chromeFg.copy(alpha = 0.86f),
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }

                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            // Left: ‹ Wallet
                            Row(
                                modifier = Modifier
                                    .height(38.dp)
                                    .clickable(onClick = onMinimize)
                                    .padding(horizontal = 14.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                            ) {
                                Text(
                                    text = "‹",
                                    fontSize = 18.sp,
                                    fontWeight = FontWeight.Bold,
                                    color = walletAccent,
                                )
                                Text(
                                    text = "Wallet",
                                    fontSize = 13.5.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = chromeFg,
                                )
                            }

                            Spacer(Modifier.weight(1f))

                            // Right: ↻ Reload & ••• Controls
                            Row(
                                modifier = Modifier.padding(end = 6.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Box(
                                    modifier = Modifier
                                        .size(34.dp, 38.dp)
                                        .clickable {
                                            loadError = null
                                            webViewRef?.reload()
                                            autoHideTick++
                                        },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Text(
                                        text = "↻",
                                        fontSize = 15.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        color = chromeMuted,
                                    )
                                }
                                Box(
                                    modifier = Modifier
                                        .size(36.dp, 38.dp)
                                        .clickable {
                                            draftUrl = currentUrl
                                            showMenuSheet = true
                                        },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Text(
                                        text = "•••",
                                        fontSize = 13.sp,
                                        fontWeight = FontWeight.Bold,
                                        color = chromeFg.copy(alpha = 0.88f),
                                    )
                                }
                            }
                        }
                    }
                    Box(Modifier.fillMaxWidth().height(0.6.dp).background(barHairline))
                }
            }

            // WebView canvas
            Box(modifier = Modifier.weight(1f).fillMaxWidth()) {
                AndroidView(
                    modifier = Modifier.fillMaxSize(),
                    factory = { ctx ->
                        WebView(ctx).apply {
                            layoutParams = ViewGroup.LayoutParams(
                                ViewGroup.LayoutParams.MATCH_PARENT,
                                ViewGroup.LayoutParams.MATCH_PARENT,
                            )
                            settings.javaScriptEnabled = true
                            settings.domStorageEnabled = true
                            settings.databaseEnabled = true
                            // M-2: disable local file & content URI access inside the dApp browser.
                            settings.allowFileAccess = false
                            settings.allowContentAccess = false
                            settings.mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                            settings.mediaPlaybackRequiresUserGesture = false
                            settings.setSupportMultipleWindows(false)

                            // C-1: bind window.earth strictly via WebViewCompat.addWebMessageListener (main frame only).
                            if (WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) {
                                WebViewCompat.addWebMessageListener(
                                    this,
                                    EarthWebProviderScript.JS_INTERFACE,
                                    setOf("*"),
                                    bridge,
                                )
                            }
                            val hasDocStart = WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)
                            if (hasDocStart) {
                                documentStartScript = WebViewCompat.addDocumentStartJavaScript(
                                    this,
                                    EarthWebProviderScript.source,
                                    setOf("*"),
                                )
                            }

                            bridge.webView = this
                            webViewRef = this

                            setOnScrollChangeListener { _, _, scrollY, _, oldScrollY ->
                                if (scrollY <= 4 && oldScrollY > 4) {
                                    isBarVisible = true
                                    autoHideTick++
                                } else if (scrollY - oldScrollY > 40 && scrollY > 80 && isBarVisible && !isLoading) {
                                    isBarVisible = false
                                }
                            }

                            // Non-consuming touch listener mirroring iOS simultaneous pan gesture:
                            // detects downward pull at scrollY <= 4 to reveal whisperTopBar even on
                            // fixed-viewport 100vh non-scrolling web apps, and upward drag to hide it.
                            val density = ctx.resources.displayMetrics.density
                            val revealThreshold = 32f * density
                            val hideThreshold = 28f * density
                            var downX = 0f
                            var downY = 0f
                            var gestureTriggered = false
                            setOnTouchListener { v, ev ->
                                when (ev.actionMasked) {
                                    MotionEvent.ACTION_DOWN -> {
                                        downX = ev.rawX
                                        downY = ev.rawY
                                        gestureTriggered = false
                                    }
                                    MotionEvent.ACTION_MOVE -> {
                                        if (!gestureTriggered) {
                                            val dx = ev.rawX - downX
                                            val dy = ev.rawY - downY
                                            if (abs(dy) > abs(dx) * 1.4f) {
                                                if (dy > revealThreshold && v.scrollY <= 4) {
                                                    gestureTriggered = true
                                                    isBarVisible = true
                                                    autoHideTick++
                                                } else if (dy < -hideThreshold && isBarVisible && !isLoading && loadError == null) {
                                                    gestureTriggered = true
                                                    isBarVisible = false
                                                }
                                            }
                                        }
                                    }
                                    MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                                        gestureTriggered = false
                                    }
                                }
                                false
                            }

                            webChromeClient = object : WebChromeClient() {
                                override fun onProgressChanged(view: WebView?, newProgress: Int) {
                                    progress = (newProgress / 100f).coerceIn(0.05f, 1f)
                                }

                                override fun onReceivedTitle(view: WebView?, title: String?) {
                                    val t = title.orEmpty()
                                    pageTitle = t
                                    onPageChanged(currentUrl, t)
                                }
                            }

                            webViewClient = object : WebViewClient() {
                                override fun shouldOverrideUrlLoading(
                                    view: WebView?,
                                    request: WebResourceRequest?,
                                ): Boolean {
                                    val u = request?.url?.toString() ?: return false
                                    return WebAppPermissions.safeOrigin(u) == null
                                }

                                override fun onPageStarted(view: WebView?, url: String?, favicon: Bitmap?) {
                                    bridge.onMainFrameNavigationStart(url)
                                    isLoading = true
                                    loadError = null
                                    if (!url.isNullOrEmpty()) {
                                        currentUrl = url
                                        canGoBack = view?.canGoBack() == true
                                        onPageChanged(url, pageTitle)
                                    }
                                    if (!hasDocStart) {
                                        view?.evaluateJavascript(EarthWebProviderScript.source, null)
                                    }
                                }

                                override fun onPageCommitVisible(view: WebView?, url: String?) {
                                    bridge.onMainFrameOriginCheck(url)
                                }

                                override fun onPageFinished(view: WebView?, url: String?) {
                                    bridge.onMainFrameOriginCheck(url)
                                    isLoading = false
                                    progress = 1f
                                    canGoBack = view?.canGoBack() == true
                                    if (!url.isNullOrEmpty()) {
                                        currentUrl = url
                                        WebAppPermissions.recordVisit(ctx, url, view?.title)
                                        onPageChanged(url, view?.title.orEmpty())
                                    }
                                    if (!hasDocStart) {
                                        view?.evaluateJavascript(EarthWebProviderScript.source, null)
                                    }
                                    view?.evaluateJavascript(EarthWebProviderScript.themeProbeJs) { raw ->
                                        prefersDarkChrome = raw?.trim() == "true"
                                    }
                                    autoHideTick++
                                }

                                override fun onReceivedError(
                                    view: WebView?,
                                    request: WebResourceRequest?,
                                    error: WebResourceError?,
                                ) {
                                    if (request?.isForMainFrame == true) {
                                        isLoading = false
                                        loadError = error?.description?.toString() ?: "Unable to load page."
                                        isBarVisible = true
                                    }
                                }
                            }

                            loadUrl(initialUrl)
                        }
                    },
                    // H-2: cleanly detach bridge, listeners, and destroy WebView on release.
                    onRelease = { wv ->
                        runCatching { documentStartScript?.remove() }
                        documentStartScript = null
                        if (WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) {
                            runCatching {
                                WebViewCompat.removeWebMessageListener(wv, EarthWebProviderScript.JS_INTERFACE)
                            }
                        }
                        bridge.detach()
                        wv.setOnTouchListener(null)
                        wv.setOnScrollChangeListener(null)
                        wv.webChromeClient = null
                        wv.webViewClient = WebViewClient()
                        wv.stopLoading()
                        wv.loadUrl("about:blank")
                        wv.clearHistory()
                        wv.removeAllViews()
                        wv.destroy()
                        if (webViewRef === wv) webViewRef = null
                    },
                )

                // Hairline 2dp progress bar
                if (isVisible && isLoading && progress < 1f) {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth(progress)
                            .height(2.dp)
                            .background(EarthAccent.live)
                            .align(Alignment.TopStart),
                    )
                }

                // Subtle top-edge tap strip to reveal Whisper Hairline bar anytime
                if (isVisible && !isBarVisible) {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(14.dp)
                            .align(Alignment.TopCenter)
                            .clickable {
                                isBarVisible = true
                                autoHideTick++
                            },
                    )
                }

                // Offline error card
                if (isVisible && loadError != null) {
                    val closeBg = if (prefersDarkChrome) Color(0xFF14181C).copy(alpha = 0.78f) else EarthColors.Surfaces.bgSecondary
                    Column(
                        modifier = Modifier
                            .fillMaxSize()
                            .background(chromeBg)
                            .padding(28.dp),
                        verticalArrangement = Arrangement.Center,
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        Text(
                            text = "Couldn't open $displayHost",
                            fontSize = 18.sp,
                            fontWeight = FontWeight.Bold,
                            color = chromeFg,
                        )
                        Spacer(Modifier.height(8.dp))
                        Text(
                            text = loadError.orEmpty(),
                            fontSize = 13.5.sp,
                            color = chromeMuted,
                            textAlign = TextAlign.Center,
                        )
                        Spacer(Modifier.height(20.dp))
                        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            Box(
                                modifier = Modifier
                                    .clip(CircleShape)
                                    .background(EarthAccent.green)
                                    .clickable {
                                        loadError = null
                                        webViewRef?.reload()
                                    }
                                    .padding(horizontal = 22.dp, vertical = 10.dp),
                            ) {
                                Text("Retry", fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = Color.White)
                            }
                            Box(
                                modifier = Modifier
                                    .clip(CircleShape)
                                    .background(closeBg)
                                    .clickable(onClick = onClose)
                                    .padding(horizontal = 18.dp, vertical = 10.dp),
                            ) {
                                Text("Close", fontSize = 14.sp, fontWeight = FontWeight.Medium, color = chromeFg)
                            }
                        }
                    }
                }
            }
        }
    }

    // Option C: Arc Compact Deck Browser Controls Sheet (mirrors InWalletBrowserView.swift:415-527)
    if (isVisible && showMenuSheet) {
        val sheetBg = if (prefersDarkChrome) Color(0xFF0F1115) else EarthColors.Surfaces.bgPrimary
        val pillBg = if (prefersDarkChrome) Color(0xFF1C2026) else EarthColors.Surfaces.bgSecondary
        val sheetBorder = if (prefersDarkChrome) Color.White.copy(alpha = 0.10f) else EarthColors.Surfaces.strokeSecondary
        val sheetFg = if (prefersDarkChrome) Color.White else EarthColors.Text.textPrimary
        val sheetMuted = if (prefersDarkChrome) Color.White.copy(alpha = 0.55f) else EarthColors.Text.textTertiary
        val sheetRed = if (prefersDarkChrome) Color(0xFFF2666E) else EarthColors.Text.textError
        val sheetRedBg = if (prefersDarkChrome) Color(0xFF381A1F) else EarthColors.Utility.ErrorRed.utilityError50

        ModalBottomSheet(
            onDismissRequest = {
                showMenuSheet = false
                autoHideTick++
            },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = sheetBg,
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .windowInsetsPadding(WindowInsets.navigationBars)
                    .padding(bottom = 8.dp),
            ) {
                // Capsule URL bar with lock/globe icon + Linked pill
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 20.dp)
                        .height(44.dp)
                        .clip(CircleShape)
                        .background(pillBg)
                        .border(0.8.dp, sheetBorder, CircleShape)
                        .padding(horizontal = 15.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(9.dp),
                ) {
                    Text(
                        text = if (currentUrl.startsWith("https://", ignoreCase = true)) "🔒" else "🌐",
                        fontSize = 11.5.sp,
                        color = if (isConnected) walletAccent else sheetMuted,
                    )
                    BasicTextField(
                        value = draftUrl,
                        onValueChange = { draftUrl = it },
                        singleLine = true,
                        textStyle = TextStyle(fontSize = 14.sp, fontWeight = FontWeight.Medium, color = sheetFg),
                        cursorBrush = SolidColor(walletAccent),
                        keyboardOptions = KeyboardOptions(
                            keyboardType = KeyboardType.Uri,
                            imeAction = ImeAction.Go,
                            autoCorrectEnabled = false,
                        ),
                        keyboardActions = KeyboardActions(onGo = {
                            val norm = WebAppPermissions.normalizeUrl(draftUrl)
                            if (norm != null) {
                                showMenuSheet = false
                                loadError = null
                                webViewRef?.loadUrl(norm)
                            }
                        }),
                        modifier = Modifier.weight(1f),
                    )
                    if (isConnected) {
                        Box(
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(if (prefersDarkChrome) Color(0xFF17382B) else EarthAccent.tint)
                                .padding(horizontal = 9.dp, vertical = 4.dp),
                        ) {
                            Text(
                                text = "Linked",
                                fontSize = 11.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = walletAccent,
                            )
                        }
                    }
                }

                Spacer(Modifier.height(22.dp))

                // 4 mathematically centered circular 52dp icon actions
                Row(
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp),
                    horizontalArrangement = Arrangement.SpaceEvenly,
                ) {
                    DeckCircleAction(
                        glyph = "‹",
                        label = "Back",
                        enabled = canGoBack,
                        destructive = false,
                        bg = pillBg,
                        redBg = sheetRedBg,
                        fg = sheetFg,
                        muted = sheetMuted,
                        red = sheetRed,
                        modifier = Modifier.weight(1f),
                    ) {
                        showMenuSheet = false
                        webViewRef?.goBack()
                    }
                    DeckCircleAction(
                        iconRes = R.drawable.ic_public,
                        label = "Browser",
                        enabled = origin != null,
                        destructive = false,
                        bg = pillBg,
                        redBg = sheetRedBg,
                        fg = sheetFg,
                        muted = sheetMuted,
                        red = sheetRed,
                        modifier = Modifier.weight(1f),
                    ) {
                        showMenuSheet = false
                        if (WebAppPermissions.safeOrigin(currentUrl) != null) {
                            runCatching {
                                context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(currentUrl)))
                            }
                        }
                    }
                    DeckCircleAction(
                        iconRes = R.drawable.ic_copy,
                        label = "Copy",
                        enabled = true,
                        destructive = false,
                        bg = pillBg,
                        redBg = sheetRedBg,
                        fg = sheetFg,
                        muted = sheetMuted,
                        red = sheetRed,
                        modifier = Modifier.weight(1f),
                    ) {
                        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                        cm?.setPrimaryClip(ClipData.newPlainText("URL", currentUrl))
                        showMenuSheet = false
                    }
                    if (isConnected && origin != null) {
                        DeckCircleAction(
                            iconRes = R.drawable.ic_link,
                            label = "Unlink",
                            enabled = true,
                            destructive = true,
                            bg = pillBg,
                            redBg = sheetRedBg,
                            fg = sheetFg,
                            muted = sheetMuted,
                            red = sheetRed,
                            modifier = Modifier.weight(1f),
                        ) {
                            WebAppPermissions.revoke(context, walletId, origin)
                            bridge.emitAccountsChanged(null)
                            showMenuSheet = false
                        }
                    } else {
                        DeckCircleAction(
                            glyph = "↻",
                            label = "Reload",
                            enabled = true,
                            destructive = false,
                            bg = pillBg,
                            redBg = sheetRedBg,
                            fg = sheetFg,
                            muted = sheetMuted,
                            red = sheetRed,
                            modifier = Modifier.weight(1f),
                        ) {
                            loadError = null
                            showMenuSheet = false
                            webViewRef?.reload()
                        }
                    }
                }

                Spacer(Modifier.height(16.dp))

                if (origin != null) {
                    val activeAuto = WebAppPermissions.activeAutoApprovals(walletId, origin)
                    if (activeAuto.isNotEmpty()) {
                        val maxHours = activeAuto.maxOf {
                            kotlin.math.max(
                                1,
                                kotlin.math.ceil((it.expiresAt - System.currentTimeMillis()) / 3_600_000.0).toInt(),
                            )
                        }
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 20.dp)
                                .padding(bottom = 12.dp)
                                .clip(RoundedCornerShape(12.dp))
                                .background(pillBg)
                                .padding(horizontal = 14.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Text(
                                text = "⚡ Auto-approve active (${maxHours}h left)",
                                fontSize = 12.5.sp,
                                fontWeight = FontWeight.Medium,
                                color = sheetFg,
                                modifier = Modifier.weight(1f),
                            )
                            Text(
                                text = "Turn Off",
                                fontSize = 12.5.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = sheetRed,
                                modifier = Modifier
                                    .clip(RoundedCornerShape(6.dp))
                                    .clickable {
                                        WebAppPermissions.revokeContractAutoApprove(context, walletId, origin)
                                    }
                                    .padding(horizontal = 6.dp, vertical = 2.dp),
                            )
                        }
                    }
                }

                Box(
                    Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 20.dp)
                        .height(0.7.dp)
                        .background(sheetBorder),
                )

                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(50.dp)
                        .clickable {
                            showMenuSheet = false
                            onClose()
                        },
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        text = "Close App",
                        fontSize = 15.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = sheetRed,
                    )
                }
            }
        }
    }

    // window.earth.connect() approval sheet (mirrors InWalletBrowserView.swift:591-670)
    if (isVisible) {
        connectPrompt?.let { prompt ->
            val promptHost = runCatching { Uri.parse(prompt.origin).host }.getOrNull() ?: prompt.origin
            val wState = walletState()
            val pState = personalState()
            val handle = pState?.handle.orEmpty()
            val identityValue = when {
                handle.isNotEmpty() -> "@$handle"
                wState?.registered == true -> "Verified Human"
                else -> "Unregistered"
            }
            val showBalances = prompt.scope == WebScope.IVK || prompt.scope == WebScope.FVK

            ModalBottomSheet(
                onDismissRequest = {
                    val p = connectPrompt
                    connectPrompt = null
                    p?.resolve?.invoke(false)
                },
                sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
                containerColor = EarthColors.Surfaces.bgPrimary,
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .windowInsetsPadding(WindowInsets.navigationBars)
                        .padding(horizontal = 24.dp, vertical = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(16.dp),
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Box(
                            modifier = Modifier
                                .size(36.dp)
                                .background(EarthAccent.tint, CircleShape),
                            contentAlignment = Alignment.Center,
                        ) {
                            Image(
                                painter = painterResource(R.drawable.ic_shield_check),
                                contentDescription = null,
                                colorFilter = ColorFilter.tint(EarthAccent.ink),
                                modifier = Modifier.size(18.dp),
                            )
                        }
                        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(
                                text = "Connect to $promptHost",
                                fontSize = 19.sp,
                                fontWeight = FontWeight.Bold,
                                color = EarthColors.Text.textPrimary,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Text(
                                text = prompt.siteTitle,
                                fontSize = 13.sp,
                                color = EarthColors.Text.textSecondary,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }

                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(16.dp))
                            .background(EarthColors.Surfaces.bgSecondary)
                            .padding(horizontal = 16.dp, vertical = 8.dp),
                    ) {
                        EarthDetailRow(label = "Permission", value = prompt.scope.label)
                        EarthDetailRow(label = "Identity", value = identityValue)
                        if (showBalances) {
                            EarthDetailRow(
                                label = "Shielded ANML",
                                value = "${formatUerth(wState?.shielded?.get("uanml") ?: 0L)} ANML",
                            )
                            EarthDetailRow(
                                label = "Shielded ERTH",
                                value = "${formatUerth(wState?.shieldedErthUerth ?: 0L)} ERTH",
                            )
                        }
                    }

                    Text(
                        text = "Read-only viewing access. $promptHost cannot spend funds or generate proofs without your confirmation.",
                        fontSize = 13.sp,
                        color = EarthColors.Text.textTertiary,
                    )

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Box(
                            modifier = Modifier
                                .weight(1f)
                                .height(50.dp)
                                .clip(RoundedCornerShape(14.dp))
                                .background(EarthColors.Surfaces.bgSecondary)
                                .clickable {
                                    val p = connectPrompt
                                    connectPrompt = null
                                    p?.resolve?.invoke(false)
                                },
                            contentAlignment = Alignment.Center,
                        ) {
                            Text("Decline", fontSize = 15.5.sp, fontWeight = FontWeight.SemiBold, color = EarthColors.Text.textPrimary)
                        }
                        Box(
                            modifier = Modifier
                                .weight(1f)
                                .height(50.dp)
                                .clip(RoundedCornerShape(14.dp))
                                .background(EarthAccent.green)
                                .clickable {
                                    val p = connectPrompt
                                    connectPrompt = null
                                    p?.resolve?.invoke(true)
                                },
                            contentAlignment = Alignment.Center,
                        ) {
                            Text("Connect", fontSize = 15.5.sp, fontWeight = FontWeight.SemiBold, color = Color.White)
                        }
                    }
                    Spacer(Modifier.height(8.dp))
                }
            }
        }
    }
}

@Composable
private fun DeckCircleAction(
    label: String,
    enabled: Boolean,
    destructive: Boolean,
    bg: Color,
    redBg: Color,
    fg: Color,
    muted: Color,
    red: Color,
    modifier: Modifier = Modifier,
    glyph: String? = null,
    iconRes: Int? = null,
    onClick: () -> Unit,
) {
    val contentTint = when {
        destructive -> red
        !enabled -> muted.copy(alpha = 0.45f)
        else -> fg
    }
    Column(
        modifier = modifier
            .clip(RoundedCornerShape(12.dp))
            .clickable(enabled = enabled, onClick = onClick)
            .padding(vertical = 4.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Box(
            modifier = Modifier
                .size(52.dp)
                .clip(CircleShape)
                .background(if (destructive) redBg else bg),
            contentAlignment = Alignment.Center,
        ) {
            if (iconRes != null) {
                Image(
                    painter = painterResource(iconRes),
                    contentDescription = label,
                    colorFilter = ColorFilter.tint(contentTint),
                    modifier = Modifier.size(20.dp),
                )
            } else if (glyph != null) {
                Text(
                    text = glyph,
                    fontSize = 20.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = contentTint,
                )
            }
        }
        Text(
            text = label,
            fontSize = 11.5.sp,
            fontWeight = FontWeight.Medium,
            color = when {
                destructive -> red
                !enabled -> muted.copy(alpha = 0.45f)
                else -> fg.copy(alpha = 0.88f)
            },
            maxLines = 1,
        )
    }
}
