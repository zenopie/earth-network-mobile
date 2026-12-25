import BigInt
import EarthCore
import SwiftUI
#if os(iOS)
import UIKit
import WebKit
#endif

/// Full-canvas, zero-clutter in-wallet browser for Earth Network web apps.
///
/// Option B — Whisper Hairline Bar:
/// - Zero floating pill over the web page; the web app owns 100% of the canvas
/// - Slim 38pt editorial top bar above the page (`‹ Wallet · 🔒 host · ↻ •••`)
/// - Auto-hides cleanly into full-canvas mode as you scroll or use the app
/// - Pull down from the top (or tap the top edge) anytime to reveal the bar smoothly
struct InWalletBrowserView: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Environment(TxController.self) private var tx

    let initialURL: URL
    let onMinimize: () -> Void
    let onClose: () -> Void

    @State private var currentURL: URL
    @State private var pageTitle: String = ""
    @State private var canGoBack: Bool = false
    @State private var isLoading: Bool = true
    @State private var progress: Double = 0.08
    @State private var loadError: String? = nil
    @State private var connectPrompt: WebConnectPrompt? = nil
    @State private var showBrowserSheet: Bool = false
    @State private var draftURLText: String = ""
    @State private var reloadTrigger: Int = 0
    @State private var navigateBackTrigger: Int = 0
    @State private var navigateToURL: URL? = nil
    @State private var pagePrefersDarkChrome: Bool = false
    @State private var isBarVisible: Bool = true
    @State private var autoHideTask: Task<Void, Never>? = nil

    init(initialURL: URL, onMinimize: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.initialURL = initialURL
        self.onMinimize = onMinimize
        self.onClose = onClose
        _currentURL = State(initialValue: initialURL)
    }

    private var currentOrigin: String? {
        #if os(iOS)
        WebAppBridgeHandler.safeOrigin(of: currentURL)
        #else
        nil
        #endif
    }

    private var isConnected: Bool {
        guard let origin = currentOrigin else { return false }
        return WebAppPermissions.shared.grant(walletID: model.address, origin: origin) != nil
    }

    private var displayHost: String {
        (currentURL.host ?? currentURL.absoluteString)
            .replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
    }

    /// Automatically adapts capsule & status-bar chrome to dark pages via `<meta name="theme-color">`.
    private var prefersDarkChrome: Bool {
        pagePrefersDarkChrome
    }

    private var chromeBg: Color {
        prefersDarkChrome ? Color(red: 0.035, green: 0.04, blue: 0.047) : theme.colors.bgPrimary
    }

    private var capsuleBg: Color {
        prefersDarkChrome ? Color(red: 0.08, green: 0.095, blue: 0.11).opacity(0.78) : Color.white.opacity(0.84)
    }

    private var capsuleBorder: Color {
        prefersDarkChrome ? Color.white.opacity(0.16) : Color.black.opacity(0.10)
    }

    private var capsuleFg: Color {
        prefersDarkChrome ? Color.white.opacity(0.92) : theme.colors.textPrimary
    }

    private var chromeFg: Color {
        prefersDarkChrome ? Color.white.opacity(0.92) : theme.colors.textPrimary
    }

    private var chromeMuted: Color {
        prefersDarkChrome ? Color.white.opacity(0.55) : theme.colors.textSecondary
    }

    private var barHairline: Color {
        prefersDarkChrome ? Color(red: 0.84, green: 0.69, blue: 0.41).opacity(0.22) : theme.colors.strokeSecondary
    }

    private var walletAccent: Color {
        prefersDarkChrome ? Color(red: 0.37, green: 0.78, blue: 0.63) : theme.colors.accentInk
    }

    var body: some View {
        VStack(spacing: 0) {
            if isBarVisible {
                whisperTopBar
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            ZStack(alignment: .top) {
                chromeBg.ignoresSafeArea()

                #if os(iOS)
                EarthWebViewRepresentable(
                    initialURL: initialURL,
                    model: model,
                    tx: tx,
                    reloadTrigger: reloadTrigger,
                    navigateBackTrigger: navigateBackTrigger,
                    navigateToURL: $navigateToURL,
                    onURLChange: { url in
                        currentURL = url
                        model.updateWebAppPage(url: url, title: pageTitle)
                    },
                    onTitleChange: { title in
                        pageTitle = title
                        model.updateWebAppPage(url: currentURL, title: title)
                    },
                    onCanGoBackChange: { back in canGoBack = back },
                    onLoadingChange: { loading in
                        isLoading = loading
                        if !loading {
                            scheduleBarAutoHide()
                        }
                    },
                    onProgressChange: { p in progress = p },
                    onErrorChange: { err in
                        loadError = err
                        if err != nil { showBar(autoHide: false) }
                    },
                    onThemeDarkChange: { isDark in
                        pagePrefersDarkChrome = isDark
                        model.webAppPrefersDarkChrome = isDark
                    },
                    onBarVisibilityRequest: { visible in
                        if visible {
                            showBar(autoHide: true)
                        } else {
                            hideBar()
                        }
                    },
                    onConnectPrompt: { prompt in connectPrompt = prompt },
                    onVoteCaretaker: {
                        onMinimize()
                        model.tab = .govern
                        model.governLink = .caretaker
                    }
                )
                .ignoresSafeArea(edges: .bottom)
                #endif

                if let loadError {
                    offlineErrorCard(loadError)
                }

                // Hairline 2pt progress bar at top edge — vanishes once loaded.
                if isLoading && progress < 1.0 {
                    GeometryReader { geo in
                        Rectangle()
                            .fill(theme.colors.accentLive)
                            .frame(width: max(20, geo.size.width * progress), height: 2)
                            .animation(.easeOut(duration: 0.2), value: progress)
                    }
                    .frame(height: 2)
                    .allowsHitTesting(false)
                }

                // Subtle top-edge tap strip when hidden so tapping the very top edge also reveals the bar.
                if !isBarVisible {
                    Color.clear
                        .frame(height: 12)
                        .contentShape(.rect)
                        .onTapGesture {
                            showBar(autoHide: true)
                        }
                }
            }
        }
        .background(chromeBg.ignoresSafeArea())
        .preferredColorScheme(model.isWebAppPresented ? (prefersDarkChrome ? .dark : .light) : nil)
        #if targetEnvironment(simulator)
        .task {
            if UserDefaults.standard.bool(forKey: "demoBrowserMenu") {
                try? await Task.sleep(for: .seconds(2.2))
                draftURLText = currentURL.absoluteString
                showBrowserSheet = true
            }
        }
        #endif
        .onDisappear { autoHideTask?.cancel() }
        .onChange(of: model.isWebAppPresented) { _, presented in
            if !presented, let prompt = connectPrompt {
                connectPrompt = nil
                prompt.resolve(false)
            }
        }
        .onChange(of: model.phase) { _, phase in
            if phase != .ready, let prompt = connectPrompt {
                connectPrompt = nil
                prompt.resolve(false)
            }
        }
        .sheet(item: $connectPrompt) { prompt in
            WebConnectSheet(prompt: prompt)
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
                .earthThemed()
        }
        .sheet(isPresented: $showBrowserSheet, onDismiss: { scheduleBarAutoHide() }) {
            browserControlSheet
                .presentationDetents([.height(256)])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(26)
                .presentationBackground(sheetBg)
                .preferredColorScheme(prefersDarkChrome ? .dark : .light)
        }
    }

    // MARK: - Option B: Whisper Hairline Top Bar

    private var whisperTopBar: some View {
        VStack(spacing: 0) {
            ZStack {
                // Center: bare lock + domain (zero box!) — tap to edit URL or open controls
                Button {
                    draftURLText = currentURL.absoluteString
                    showBrowserSheet = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: currentURL.scheme?.lowercased() == "https" ? "lock.fill" : "globe")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(isConnected ? walletAccent : chromeMuted)
                        Text(displayHost)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(chromeFg.opacity(0.86))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 88)

                HStack(spacing: 0) {
                    // Left: ‹ Wallet (minimizes browser, keeps web app live)
                    Button {
                        onMinimize()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(walletAccent)
                            Text("Wallet")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(chromeFg)
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 38)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Return to Wallet")

                    Spacer()

                    // Right: ↻ Reload & ••• Controls
                    HStack(spacing: 2) {
                        Button {
                            loadError = nil
                            reloadTrigger += 1
                            scheduleBarAutoHide()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(chromeMuted)
                                .frame(width: 34, height: 38)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Reload")

                        Button {
                            draftURLText = currentURL.absoluteString
                            showBrowserSheet = true
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 14.5, weight: .bold))
                                .foregroundStyle(chromeFg.opacity(0.88))
                                .frame(width: 36, height: 38)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Browser menu")
                    }
                    .padding(.trailing, 8)
                }
            }
            .frame(height: 38)
            .background(chromeBg)

            Rectangle()
                .fill(barHairline)
                .frame(height: 0.6)
        }
    }

    private func showBar(autoHide: Bool) {
        autoHideTask?.cancel()
        if !isBarVisible {
            #if os(iOS)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            #endif
            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                isBarVisible = true
            }
        }
        if autoHide {
            scheduleBarAutoHide()
        }
    }

    private func hideBar() {
        autoHideTask?.cancel()
        guard isBarVisible, !showBrowserSheet, loadError == nil else { return }
        withAnimation(.easeInOut(duration: 0.22)) {
            isBarVisible = false
        }
    }

    private func scheduleBarAutoHide() {
        autoHideTask?.cancel()
        autoHideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled else { return }
            hideBar()
        }
    }

    // MARK: - Option C: Arc Compact Deck (on tapping ••• or URL)

    private var sheetBg: Color {
        prefersDarkChrome ? Color(red: 0.06, green: 0.068, blue: 0.082) : theme.colors.bgPrimary
    }

    private var sheetPillBg: Color {
        prefersDarkChrome ? Color(red: 0.11, green: 0.125, blue: 0.15) : theme.colors.bgSecondary
    }

    private var sheetBorder: Color {
        prefersDarkChrome ? Color.white.opacity(0.10) : theme.colors.strokeSecondary
    }

    private var sheetFg: Color {
        prefersDarkChrome ? .white : theme.colors.textPrimary
    }

    private var sheetMuted: Color {
        prefersDarkChrome ? Color.white.opacity(0.55) : theme.colors.textTertiary
    }

    private var sheetRed: Color {
        prefersDarkChrome ? Color(red: 0.95, green: 0.40, blue: 0.43) : theme.colors.textError
    }

    private var sheetRedBg: Color {
        prefersDarkChrome ? Color(red: 0.22, green: 0.10, blue: 0.12) : Palette.Error.e50
    }

    private var browserControlSheet: some View {
        VStack(spacing: 0) {
            // Pill URL bar
            HStack(spacing: 9) {
                Image(systemName: currentURL.scheme?.lowercased() == "https" ? "lock.fill" : "globe")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(isConnected ? walletAccent : sheetMuted)

                TextField("erth.network", text: $draftURLText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(sheetFg)
                    .onSubmit { openDraftURL() }

                if isConnected {
                    Text("Linked")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(walletAccent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            prefersDarkChrome
                                ? Color(red: 0.09, green: 0.22, blue: 0.17)
                                : theme.colors.accentTint,
                            in: Capsule()
                        )
                }
            }
            .padding(.horizontal, 15)
            .frame(height: 44)
            .background(sheetPillBg, in: Capsule())
            .overlay(Capsule().stroke(sheetBorder, lineWidth: 0.8))
            .padding(.horizontal, 20)
            .padding(.top, 22)

            Spacer().frame(height: 22)

            // 4 mathematically centered circular icon actions
            HStack(spacing: 0) {
                deckCircleAction(
                    icon: "chevron.left",
                    label: "Back",
                    disabled: !canGoBack
                ) {
                    showBrowserSheet = false
                    navigateBackTrigger += 1
                }

                deckCircleAction(icon: "safari", label: "Safari") {
                    showBrowserSheet = false
                    UIApplication.shared.open(currentURL)
                }

                deckCircleAction(icon: "doc.on.doc", label: "Copy") {
                    UIPasteboard.general.string = currentURL.absoluteString
                    showBrowserSheet = false
                }

                if let origin = currentOrigin, isConnected {
                    deckCircleAction(icon: "link.badge.plus", label: "Unlink", destructive: true) {
                        WebAppPermissions.shared.revoke(walletID: model.address, origin: origin)
                        showBrowserSheet = false
                    }
                } else {
                    deckCircleAction(icon: "arrow.clockwise", label: "Reload") {
                        loadError = nil
                        showBrowserSheet = false
                        reloadTrigger += 1
                    }
                }
            }
            .padding(.horizontal, 12)

            Spacer().frame(height: 16)

            if let origin = currentOrigin {
                let activeAuto = WebAppPermissions.shared.activeAutoApprovals(for: model.address, origin: origin)
                if !activeAuto.isEmpty {
                    let maxHours = activeAuto.map { max(1, Int(ceil($0.expiresAt.timeIntervalSinceNow / 3600))) }.max() ?? 1
                    HStack(spacing: 8) {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(theme.colors.accentInk)
                        Text("Auto-approve active (\(maxHours)h left)")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(sheetFg)
                        Spacer()
                        Button("Turn Off") {
                            WebAppPermissions.shared.revokeContractAutoApprove(walletID: model.address, origin: origin)
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(sheetRed)
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(sheetPillBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, 20)
                    .padding(.bottom, 12)
                }
            }

            Rectangle()
                .fill(sheetBorder)
                .frame(height: 0.7)
                .padding(.horizontal, 20)

            Button {
                showBrowserSheet = false
                onClose()
            } label: {
                Text("Close App")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(sheetRed)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(sheetBg.ignoresSafeArea())
    }

    private func deckCircleAction(
        icon: String,
        label: String,
        disabled: Bool = false,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(
                        destructive
                            ? sheetRed
                            : (disabled ? sheetMuted.opacity(0.45) : sheetFg)
                    )
                    .frame(width: 52, height: 52)
                    .background(destructive ? sheetRedBg : sheetPillBg, in: Circle())

                Text(label)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(
                        destructive
                            ? sheetRed
                            : (disabled ? sheetMuted.opacity(0.45) : sheetFg.opacity(0.88))
                    )
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(EarthPressStyle())
        .disabled(disabled)
    }

    private func offlineErrorCard(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(chromeMuted)
            Text("Couldn't open \(displayHost)")
                .font(EarthType.headline)
                .foregroundStyle(chromeFg)
            Text(message)
                .font(EarthType.bodySmall)
                .foregroundStyle(chromeMuted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
            HStack(spacing: 12) {
                Button("Retry") {
                    loadError = nil
                    reloadTrigger += 1
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 22)
                .padding(.vertical, 10)
                .background(theme.colors.brandButtonBg, in: Capsule())

                Button("Close") {
                    onClose()
                }
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(chromeFg)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(capsuleBg, in: Capsule())
            }
            .padding(.top, 4)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(chromeBg)
    }

    private func openDraftURL() {
        if let url = AppsScreen.normalizeURL(draftURLText) {
            loadError = nil
            navigateToURL = url
            showBrowserSheet = false
        }
    }
}

// MARK: - Native Connect Permission Sheet

private struct WebConnectSheet: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let prompt: WebConnectPrompt
    @State private var decided = false

    private var host: String {
        URL(string: prompt.origin)?.host ?? prompt.origin
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space.x16) {
            HStack(spacing: 10) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(theme.colors.accentInk)
                    .frame(width: 36, height: 36)
                    .background(theme.colors.accentTint, in: Circle())

                VStack(alignment: .leading, spacing: 2) {
                    Text("Connect to \(host)")
                        .font(EarthType.headline)
                        .foregroundStyle(theme.colors.textPrimary)
                    Text(prompt.siteTitle)
                        .font(EarthType.bodySmall)
                        .foregroundStyle(theme.colors.textSecondary)
                        .lineLimit(1)
                }
                Spacer()
            }

            EarthCard {
                EarthDetailRow(label: "Permission", value: prompt.scope.label)
                EarthDetailRow(
                    label: "Identity",
                    value: model.handle.isEmpty ? (model.isRegistered ? "Verified Human" : "Unregistered") : "@\(model.handle)"
                )
                EarthDetailRow(
                    label: "Shielded ANML",
                    value: "\(Token.anml.format(BigInt(model.shielded["uanml"] ?? 0))) ANML"
                )
                EarthDetailRow(
                    label: "Shielded ERTH",
                    value: "\(Token.erth.format(BigInt(model.shieldedErth))) ERTH"
                )
            }

            Text("Read-only viewing access. \(host) cannot spend funds or generate proofs without your confirmation.")
                .font(EarthType.bodySmall)
                .foregroundStyle(theme.colors.textTertiary)

            HStack(spacing: theme.space.x12) {
                Button {
                    finish(false)
                } label: {
                    Text("Decline")
                        .font(EarthType.label)
                        .foregroundStyle(theme.colors.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(theme.colors.bgSecondary, in: RoundedRectangle(cornerRadius: theme.space.radiusMd))
                }
                .buttonStyle(.plain)

                EarthButton(title: "Connect") {
                    finish(true)
                }
            }
        }
        .padding(theme.space.gutter)
        .background(theme.colors.bgPrimary)
        .onDisappear {
            if !decided {
                decided = true
                prompt.resolve(false)
            }
        }
    }

    private func finish(_ ok: Bool) {
        guard !decided else { return }
        decided = true
        prompt.resolve(ok)
        dismiss()
    }
}

// MARK: - WKWebView UIViewRepresentable

#if os(iOS)
private struct EarthWebViewRepresentable: UIViewRepresentable {
    let initialURL: URL
    let model: AppModel
    let tx: TxController
    let reloadTrigger: Int
    let navigateBackTrigger: Int
    @Binding var navigateToURL: URL?
    let onURLChange: (URL) -> Void
    let onTitleChange: (String) -> Void
    let onCanGoBackChange: (Bool) -> Void
    let onLoadingChange: (Bool) -> Void
    let onProgressChange: (Double) -> Void
    let onErrorChange: (String?) -> Void
    let onThemeDarkChange: (Bool) -> Void
    let onBarVisibilityRequest: (Bool) -> Void
    let onConnectPrompt: (WebConnectPrompt?) -> Void
    let onVoteCaretaker: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let ucc = WKUserContentController()
        let script = WKUserScript(
            source: EarthWebProviderScript.source,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        ucc.addUserScript(script)

        let bridge = WebAppBridgeHandler(
            model: model,
            tx: tx,
            onConnectPrompt: onConnectPrompt,
            onVoteCaretaker: onVoteCaretaker
        )
        ucc.add(bridge, name: EarthWebProviderScript.handlerName)
        config.userContentController = ucc

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.alwaysBounceVertical = true
        webView.scrollView.delegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1 EarthWallet/1.0"
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator

        // Simultaneous pan recognizer so pull-down reveals the bar cleanly even on non-scrolling web apps.
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.delegate = context.coordinator
        pan.cancelsTouchesInView = false
        webView.scrollView.addGestureRecognizer(pan)

        bridge.webView = webView
        context.coordinator.bridge = bridge
        context.coordinator.observe(webView)
        webView.load(URLRequest(url: initialURL, cachePolicy: .reloadRevalidatingCacheData))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if context.coordinator.lastReloadTrigger != reloadTrigger {
            context.coordinator.lastReloadTrigger = reloadTrigger
            webView.reloadFromOrigin()
        }
        if context.coordinator.lastBackTrigger != navigateBackTrigger {
            context.coordinator.lastBackTrigger = navigateBackTrigger
            if webView.canGoBack { webView.goBack() }
        }
        if let target = navigateToURL {
            DispatchQueue.main.async { self.navigateToURL = nil }
            webView.load(URLRequest(url: target, cachePolicy: .reloadRevalidatingCacheData))
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.bridge?.emitAccountsChanged(nil)
        coordinator.bridge?.cancelPendingConnect()
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: EarthWebProviderScript.handlerName)
        coordinator.invalidateObservers()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        let parent: EarthWebViewRepresentable
        var bridge: WebAppBridgeHandler?
        var lastReloadTrigger = 0
        var lastBackTrigger = 0
        private var observations: [NSKeyValueObservation] = []
        private var lastDragOffsetY: CGFloat = 0
        private var panTriggeredThisGesture = false

        init(_ parent: EarthWebViewRepresentable) {
            self.parent = parent
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            switch gesture.state {
            case .began:
                panTriggeredThisGesture = false
            case .changed:
                guard !panTriggeredThisGesture else { return }
                let t = gesture.translation(in: view)
                guard abs(t.y) > abs(t.x) * 1.4 else { return }
                let atTop = (view as? UIScrollView)?.contentOffset.y ?? 0 <= 4
                if t.y > 32 && atTop {
                    panTriggeredThisGesture = true
                    Task { @MainActor in self.parent.onBarVisibilityRequest(true) }
                } else if t.y < -28 {
                    panTriggeredThisGesture = true
                    Task { @MainActor in self.parent.onBarVisibilityRequest(false) }
                }
            default:
                panTriggeredThisGesture = false
            }
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            lastDragOffsetY = scrollView.contentOffset.y
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            let y = scrollView.contentOffset.y
            if y < -24 {
                Task { @MainActor in self.parent.onBarVisibilityRequest(true) }
            } else if scrollView.isDragging, y > 24, y - lastDragOffsetY > 18 {
                lastDragOffsetY = y
                Task { @MainActor in self.parent.onBarVisibilityRequest(false) }
            }
        }

        func observe(_ webView: WKWebView) {
            observations = [
                webView.observe(\.url, options: .new) { [weak self] wv, _ in
                    guard let url = wv.url else { return }
                    Task { @MainActor in self?.parent.onURLChange(url) }
                },
                webView.observe(\.title, options: .new) { [weak self] wv, _ in
                    let title = wv.title ?? ""
                    Task { @MainActor in self?.parent.onTitleChange(title) }
                },
                webView.observe(\.canGoBack, options: .new) { [weak self] wv, _ in
                    let back = wv.canGoBack
                    Task { @MainActor in self?.parent.onCanGoBackChange(back) }
                },
                webView.observe(\.isLoading, options: .new) { [weak self] wv, _ in
                    let loading = wv.isLoading
                    Task { @MainActor in self?.parent.onLoadingChange(loading) }
                },
                webView.observe(\.estimatedProgress, options: .new) { [weak self] wv, _ in
                    let p = wv.estimatedProgress
                    Task { @MainActor in self?.parent.onProgressChange(p) }
                },
                webView.observe(\.themeColor, options: [.initial, .new]) { [weak self] wv, _ in
                    let isDark = Self.isDarkColor(wv.themeColor)
                    Task { @MainActor in self?.parent.onThemeDarkChange(isDark) }
                },
            ]
        }

        private static func isDarkColor(_ color: UIColor?) -> Bool {
            guard let color else { return false }
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            guard color.getRed(&r, green: &g, blue: &b, alpha: &a), a > 0.5 else { return false }
            let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
            return luminance < 0.28
        }

        func invalidateObservers() {
            observations.forEach { $0.invalidate() }
            observations.removeAll()
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url,
                  let scheme = url.scheme?.lowercased() else {
                decisionHandler(.cancel)
                return
            }
            if scheme == "https" || scheme == "about" {
                decisionHandler(.allow)
                return
            }
            #if DEBUG
            if scheme == "http", let host = url.host?.lowercased(), host == "localhost" || host == "127.0.0.1" {
                decisionHandler(.allow)
                return
            }
            #endif
            decisionHandler(.cancel)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            // R2-M1: bump navigationEpoch synchronously on the main actor (WKNavigationDelegate runs on main).
            MainActor.assumeIsolated {
                bridge?.bumpNavigationEpoch()
                parent.onErrorChange(nil)
            }
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            MainActor.assumeIsolated {
                bridge?.bumpNavigationEpoch()
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let url = webView.url
            let title = webView.title
            Task { @MainActor in
                parent.onErrorChange(nil)
                if let url {
                    WebAppPermissions.shared.recordVisit(url: url, title: title)
                }
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
            Task { @MainActor in parent.onErrorChange(error.localizedDescription) }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            // iOS jetsams backgrounded WKWebView renderers, which leaves a blank screen
            // until reloaded. Recover automatically.
            webView.reload()
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }
    }
}
#endif
