import BigInt
import EarthCore
import SwiftUI
#if os(iOS)
import UIKit
import WebKit
#endif

/// Full-canvas, zero-clutter in-wallet browser for Earth Network web apps (`zoo.casino`, `erth.network`, etc.).
///
/// Designed to feel native rather than like a cramped embedded browser:
/// - One ultra-slim 44pt header bar (`Back/Close` · `🔒 domain.tld` pill · `Menu`)
/// - Hairline 2pt progress indicator that vanishes completely once loaded
/// - Zero bottom browser toolbar — the web app's own bottom navigation sits flush above the home indicator
/// - Native `window.earth` provider injected at `document_start`, with native bottom-sheet prompts
///   for site connection and Earth Wallet's `TxWindow` confirmation sheets floating directly over the app.
struct InWalletBrowserView: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Environment(TxController.self) private var tx

    let initialURL: URL
    let onClose: () -> Void

    @State private var currentURL: URL
    @State private var pageTitle: String = ""
    @State private var canGoBack: Bool = false
    @State private var isLoading: Bool = true
    @State private var progress: Double = 0.08
    @State private var loadError: String? = nil
    @State private var connectPrompt: WebConnectPrompt? = nil
    @State private var showURLInput: Bool = false
    @State private var draftURLText: String = ""
    @State private var reloadTrigger: Int = 0
    @State private var navigateBackTrigger: Int = 0
    @State private var navigateToURL: URL? = nil

    init(initialURL: URL, onClose: @escaping () -> Void) {
        self.initialURL = initialURL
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
        return WebAppPermissions.shared.grant(for: origin) != nil
    }

    private var displayHost: String {
        (currentURL.host ?? currentURL.absoluteString).replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
    }

    /// Subtle dark chrome for dark-mode apps like `zoo.erth.network` / `zoo.casino`, light chrome matching Earth Wallet otherwise.
    private var prefersDarkChrome: Bool {
        let host = (currentURL.host ?? "").lowercased()
        return host == "zoo.casino"
            || host.hasSuffix(".zoo.casino")
            || host == "zoo.erth.network"
            || host == "zoo-casino.pages.dev"
            || host.hasSuffix(".zoo-casino.pages.dev")
    }

    private var chromeBg: Color {
        prefersDarkChrome ? Color(red: 0.04, green: 0.05, blue: 0.05) : theme.colors.bgPrimary
    }

    private var chromePillBg: Color {
        prefersDarkChrome ? Color.white.opacity(0.08) : theme.colors.bgSecondary
    }

    private var chromeFg: Color {
        prefersDarkChrome ? Color.white.opacity(0.92) : theme.colors.textPrimary
    }

    private var chromeMuted: Color {
        prefersDarkChrome ? Color.white.opacity(0.55) : theme.colors.textSecondary
    }

    private var chromeRule: Color {
        prefersDarkChrome ? Color.white.opacity(0.08) : theme.colors.strokeSecondary
    }

    var body: some View {
        VStack(spacing: 0) {
            slimTopBar

            ZStack {
                chromeBg.ignoresSafeArea(edges: .bottom)

                #if os(iOS)
                EarthWebViewRepresentable(
                    initialURL: initialURL,
                    model: model,
                    tx: tx,
                    reloadTrigger: reloadTrigger,
                    navigateBackTrigger: navigateBackTrigger,
                    navigateToURL: $navigateToURL,
                    onURLChange: { url in currentURL = url },
                    onTitleChange: { title in pageTitle = title },
                    onCanGoBackChange: { back in canGoBack = back },
                    onLoadingChange: { loading in isLoading = loading },
                    onProgressChange: { p in progress = p },
                    onErrorChange: { err in loadError = err },
                    onConnectPrompt: { prompt in connectPrompt = prompt },
                    onVoteCaretaker: {
                        onClose()
                        model.tab = .govern
                        model.governLink = .caretaker
                    }
                )
                .ignoresSafeArea(edges: .bottom)
                #endif

                if let loadError {
                    offlineErrorCard(loadError)
                }
            }
        }
        .background(chromeBg.ignoresSafeArea())
        .preferredColorScheme(prefersDarkChrome ? .dark : .light)
        .sheet(item: $connectPrompt) { prompt in
            WebConnectSheet(prompt: prompt)
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
                .earthThemed()
        }
        .sheet(isPresented: $showURLInput) {
            urlBarSheet
                .presentationDetents([.height(210)])
                .presentationDragIndicator(.visible)
                .earthThemed()
        }
    }

    // MARK: - Ultra-Slim 44pt Safari-Style Header

    private var slimTopBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    if canGoBack {
                        navigateBackTrigger += 1
                    } else {
                        onClose()
                    }
                } label: {
                    Image(systemName: canGoBack ? "chevron.left" : "xmark")
                        .font(.system(size: canGoBack ? 17 : 15, weight: .semibold))
                        .foregroundStyle(chromeFg)
                        .frame(width: 34, height: 34)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(canGoBack ? "Back" : "Close")

                Spacer(minLength: 4)

                // Compact domain pill — tap to change URL
                Button {
                    draftURLText = currentURL.absoluteString
                    showURLInput = true
                } label: {
                    HStack(spacing: 6) {
                        if isConnected {
                            Circle()
                                .fill(Color(red: 0.16, green: 0.78, blue: 0.48))
                                .frame(width: 6, height: 6)
                        } else {
                            Image(systemName: currentURL.scheme?.lowercased() == "https" ? "lock.fill" : "globe")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(chromeMuted)
                        }
                        Text(displayHost)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(chromeFg)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(chromePillBg, in: Capsule())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                Menu {
                    Button {
                        loadError = nil
                        reloadTrigger += 1
                    } label: {
                        Label("Reload", systemImage: "arrow.clockwise")
                    }

                    Button {
                        UIPasteboard.general.string = currentURL.absoluteString
                    } label: {
                        Label("Copy Link", systemImage: "doc.on.doc")
                    }

                    Button {
                        UIApplication.shared.open(currentURL)
                    } label: {
                        Label("Open in Safari", systemImage: "safari")
                    }

                    if let origin = currentOrigin, isConnected {
                        Divider()
                        Button(role: .destructive) {
                            WebAppPermissions.shared.revoke(origin: origin)
                        } label: {
                            Label("Disconnect \(displayHost)", systemImage: "link.badge.plus")
                        }
                    }

                    Divider()

                    Button {
                        onClose()
                    } label: {
                        Label("Exit to Apps", systemImage: "xmark.circle")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(chromeFg)
                        .frame(width: 34, height: 34)
                        .contentShape(.rect)
                }
                .accessibilityLabel("Browser options")
            }
            .padding(.horizontal, 10)
            .frame(height: 44)
            .background(chromeBg)

            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(chromeRule)
                    .frame(height: 0.5)

                if isLoading && progress < 1.0 {
                    GeometryReader { geo in
                        Rectangle()
                            .fill(theme.colors.accentLive)
                            .frame(width: max(18, geo.size.width * progress), height: 2)
                            .animation(.easeOut(duration: 0.2), value: progress)
                    }
                    .frame(height: 2)
                }
            }
        }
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
                .background(chromePillBg, in: Capsule())
            }
            .padding(.top, 4)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(chromeBg)
    }

    private var urlBarSheet: some View {
        VStack(alignment: .leading, spacing: theme.space.x16) {
            Text("Go to Website")
                .font(EarthType.headline)
                .foregroundStyle(theme.colors.textPrimary)

            HStack(spacing: 10) {
                Image(systemName: "globe")
                    .foregroundStyle(theme.colors.textTertiary)
                TextField("zoo.casino", text: $draftURLText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .font(EarthType.body)
                    .onSubmit { openDraftURL() }
                if !draftURLText.isEmpty {
                    Button { draftURLText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(theme.colors.textTertiary)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(theme.colors.bgSecondary, in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(theme.colors.strokePrimary, lineWidth: 0.8)
            )

            EarthButton(title: "Open") {
                openDraftURL()
            }
        }
        .padding(theme.space.gutter)
        .background(theme.colors.bgPrimary)
    }

    private func openDraftURL() {
        if let url = AppsScreen.normalizeURL(draftURLText) {
            loadError = nil
            navigateToURL = url
            showURLInput = false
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

            Text("Read-only viewing access. \(host) can never spend your funds or prove your identity without showing an Earth Wallet confirmation sheet.")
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
    let onConnectPrompt: (WebConnectPrompt) -> Void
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
        webView.allowsBackForwardNavigationGestures = true
        webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1 EarthWallet/1.0"
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator

        bridge.webView = webView
        context.coordinator.bridge = bridge
        context.coordinator.observe(webView)
        webView.load(URLRequest(url: initialURL))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if context.coordinator.lastReloadTrigger != reloadTrigger {
            context.coordinator.lastReloadTrigger = reloadTrigger
            webView.reload()
        }
        if context.coordinator.lastBackTrigger != navigateBackTrigger {
            context.coordinator.lastBackTrigger = navigateBackTrigger
            if webView.canGoBack { webView.goBack() }
        }
        if let target = navigateToURL {
            DispatchQueue.main.async { self.navigateToURL = nil }
            webView.load(URLRequest(url: target))
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: EarthWebProviderScript.handlerName)
        coordinator.invalidateObservers()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let parent: EarthWebViewRepresentable
        var bridge: WebAppBridgeHandler?
        var lastReloadTrigger = 0
        var lastBackTrigger = 0
        private var observations: [NSKeyValueObservation] = []

        init(_ parent: EarthWebViewRepresentable) {
            self.parent = parent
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
            ]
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
            Task { @MainActor in parent.onErrorChange(nil) }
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

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }
    }
}
#endif
