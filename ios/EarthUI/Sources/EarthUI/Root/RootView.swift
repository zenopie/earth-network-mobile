import EarthCore
import SwiftUI

/// The app shell.
///
/// Four tabs, because Earth has an axis a plain wallet does not: what this
/// wallet holds, and what the protocol does. Folding markets, allocations and
/// staking into a settings menu — which is what one home screen forces — would
/// bury half the chain.
public struct RootView: View {
    @State private var model = AppModel()
    @State private var tx = TxController()
    @Environment(\.scenePhase) private var scenePhase

    public init() {}

    public var body: some View {
        ZStack {
            if model.hasEnteredReady {
                TabsView()
                    .opacity(model.phase == .ready ? 1 : 0)
                    .allowsHitTesting(model.phase == .ready)
                    .accessibilityHidden(model.phase != .ready)
            }

            switch model.phase {
            case .launching:
                ProgressView().task { model.start() }
            case let .unavailable(reason):
                UnavailableScreen(reason: reason) { model.retryLaunch() }
            case .setup:
                SetupFlow()
            case .locked:
                UnlockScreen()
            case .ready:
                EmptyView()
            }
        }
        // One confirmation and one result for the whole app, so no screen can
        // broadcast without them, drawn in a window of their own above every
        // sheet (see TxOverlay). Not sheets: a screen that raises a
        // transaction is usually itself a sheet, and presenting one on an
        // ancestor while a descendant is dismissing does not reliably present
        // anything.
        .background(TxWindow(model: model, tx: tx))
        // Here rather than in the App, which EarthUI cannot see: the root
        // view's scene phase is the window's, and the model is here.
        .onChange(of: scenePhase) { _, phase in model.scenePhaseChanged(to: phase) }
        // H-4: cancel stale confirmation sheets on lock or wallet switch.
        .onChange(of: model.phase) { _, phase in
            if phase != .ready {
                tx.cancel()
                tx.dismissOutcome()
            }
        }
        .onChange(of: model.walletSwitchCount) { _, _ in
            tx.cancel()
            tx.dismissOutcome()
        }
        #if targetEnvironment(simulator)
        // `-demoConfirm 1` raises a confirmation over whatever is open, to
        // look at it without the funds to make a real one. Never sent: its run throws.
        .task {
            guard UserDefaults.standard.bool(forKey: "demoConfirm") else { return }
            try? await Task.sleep(for: .seconds(4))
            tx.requestPrivate(.private(action: "Vote in Groundworks", rows: [("Option A", "60%"), ("Option B", "40%"), ("Sends", "At least 1 transaction")])) { _ in
                throw PrivacyError("demo")
            }
        }
        #endif
        .environment(model)
        .environment(tx)
        .earthThemed()
        .preferredColorScheme(model.phase == .ready && model.isWebAppPresented && model.webAppPrefersDarkChrome ? .dark : .light)
    }
}

public enum Tab: String, CaseIterable, Hashable {
    case wallet, earn, govern, apps

    public var label: String { rawValue.capitalized }

    /// `-demoTab swap` opens on that tab. Simulator-only, and for the same
    /// reason `-demoWallet` exists: nothing can tap a simulator from the
    /// command line, so without it only one tab can ever be looked at.
    static var initialSelection: Tab {
        #if targetEnvironment(simulator)
        if let name = UserDefaults.standard.string(forKey: "demoTab"),
           let tab = Tab(rawValue: name) {
            return tab
        }
        #endif
        return .wallet
    }

    /// SF Symbols rather than the Android vectors.
    ///
    /// Those were drawn for a 24dp Compose viewport and traced into a path
    /// reader here; at 22pt the wallet lost its notch and the govern glyph read
    /// as a pie chart rather than people. The system set is drawn for these
    /// sizes, weights with the label beside it, and stays legible when the bar
    /// tints it.
    ///
    /// The action cards on the home screen keep the Android art — they are
    /// large, filled, and the two sets never appear side by side.
    var icon: String {
        switch self {
        case .wallet: "wallet.bifold"
        case .earn: "chart.line.uptrend.xyaxis"
        case .govern: "person.3"
        case .apps: "safari"
        }
    }
}

struct TabsView: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Environment(TxController.self) private var tx
    @State private var settingsOpen = false
    @State private var handleOpen = false
    @State private var update = AppUpdateModel()
    #if targetEnvironment(simulator)
    /// `-demoSheet settings` opens straight into one, for the same reason
    /// `-demoTab` exists: nothing can tap a simulator from the command line.
    @State private var demoSheet = TabsView.demoSheet

    enum DemoSheet: String, Identifiable {
        case settings, wallets, explorer, notifications, identity, about, handle, notes, security, network, move
        var id: String { rawValue }
    }

    static var demoSheet: DemoSheet? {
        UserDefaults.standard.string(forKey: "demoSheet").flatMap(DemoSheet.init)
    }
    #endif

    private var mainContent: some View {
        VStack(spacing: 0) {
            EarthTopBar(
                // The Wallet tab is named for whose wallet it is; the other
                // tabs are named for what they do. "Wallet" over a balance
                // says nothing the balance does not.
                title: model.tab == .wallet ? model.walletName : model.tab.label,
                handle: model.tab == .wallet && model.isRegistered && !model.handle.isEmpty ? model.handle : nil,
                onHandle: { handleOpen = true },
                // Wallet only. Earn had it too, but `balancesVisible` is read
                // in exactly one place — the wallet's own figures — so the eye
                // there toggled state that masked nothing.
                showsBalances: model.tab == .wallet,
                // Tabs are destinations, not toolbars, so none has an action.
                // Pools live on Earn, behind a selector, not as a Swap action:
                // that would put the deposit sheet two presentations deep, and
                // its confirmation could not draw over them.
                tabAction: nil,
                onSettings: { settingsOpen = true }
            )
            if let available = update.available {
                UpdateBanner(available: available) { update.dismiss() }
            }
            if let lastError = model.lastError {
                ErrorBanner(text: lastError)
                    .padding(.horizontal, theme.space.gutter)
                    .padding(.vertical, theme.space.x4)
            }
            Group {
                switch model.tab {
                case .wallet: WalletScreen()
                case .earn: EarnScreen()
                case .govern: GovernScreen()
                case .apps: AppsScreen()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let activeURL = model.activeWebAppURL, !model.isWebAppPresented {
                MinimizedWebAppBar(
                    title: model.activeWebAppTitle,
                    host: (activeURL.host ?? activeURL.absoluteString)
                        .replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression),
                    onResume: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            model.resumeWebApp()
                        }
                    },
                    onClose: {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            model.closeWebApp()
                        }
                    }
                )
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            EarthTabBar(selection: Binding(get: { model.tab }, set: { model.tab = $0 }))
        }
        .background(theme.colors.bgPrimary.ignoresSafeArea())
        .overlay {
            if let activeURL = model.activeWebAppURL {
                InWalletBrowserView(
                    initialURL: activeURL,
                    onMinimize: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            model.minimizeWebApp()
                        }
                    },
                    onClose: {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            model.closeWebApp()
                        }
                    }
                )
                .id(model.webAppSessionID)
                .opacity(model.isWebAppPresented ? 1 : 0)
                .allowsHitTesting(model.isWebAppPresented)
                .accessibilityHidden(!model.isWebAppPresented)
            }
        }
        .task {
            model.tab = EarthNotifications.Router.shared.tab ?? Tab.initialSelection
            EarthNotifications.Router.shared.tab = nil
            // Once the wallet is open, not at first launch: a prompt before
            // there is anything to be notified about is the one people refuse.
            await EarthNotifications.requestAuthorization()
            // Last: the banner is the least important thing on screen and
            // should not compete for the first round trip.
            await update.check()
        }
        // A notification tapped while the tabs are up.
        .onChange(of: EarthNotifications.Router.shared.tab) { _, tab in
            guard let tab else { return }
            model.tab = tab
            EarthNotifications.Router.shared.tab = nil
        }
        .sheet(isPresented: $settingsOpen) { SettingsSheet().earthThemed() }
        .sheet(isPresented: $handleOpen) { HandleScreen().earthThemed() }
        .sheet(item: Binding<WalletLinkBridge.Request?>(
            get: {
                guard model.phase == .ready,
                      !model.address.isEmpty,
                      let req = WalletLinkBridge.shared.pending,
                      WalletLinkBridge.shared.requiresSheet(req, walletID: model.address) else { return nil }
                return req
            },
            set: { newValue in if newValue == nil { WalletLinkBridge.shared.pending = nil } }
        )) { req in
            WalletLinkSheet(request: req) {
                WalletLinkBridge.shared.pending = nil
            }
            .earthThemed()
        }
        // Auto-respond silently for already-approved apps (`sync` or re-`connect` within granted scope).
        // R2-M6: key on phase + address + pending ID so a link arriving while locked executes upon unlock.
        .task(id: "\(model.phase == .ready)|\(model.address)|\(WalletLinkBridge.shared.pending?.id.uuidString ?? "")") {
            guard model.phase == .ready,
                  !model.address.isEmpty,
                  let req = WalletLinkBridge.shared.pending,
                  !WalletLinkBridge.shared.requiresSheet(req, walletID: model.address) else { return }
            let bridge = WalletLinkBridge.shared
            let walletID = model.address
            switch req.action {
            case .sync:
                guard let existing = bridge.connection(walletID: walletID, for: req.callbackBase) else {
                    bridge.pending = nil
                    bridge.respond(to: req, query: ["status": "revoked", "action": "sync"])
                    return
                }
                await model.refresh()
                guard model.phase == .ready, model.address == walletID else { return }
                bridge.recordSync(walletID: walletID, for: req.callbackBase)
                bridge.pending = nil
                // R2-H1: never return viewing keys on .sync.
                bridge.respond(to: req, query: bridge.connectQuery(
                    model: model,
                    action: "sync",
                    scope: existing.scope,
                    includeViewingKeys: false
                ))
            case let .connect(scope):
                await model.refresh()
                guard model.phase == .ready, model.address == walletID else { return }
                bridge.recordSync(walletID: walletID, for: req.callbackBase)
                bridge.pending = nil
                // R2-H1: silent auto-respond never returns viewing keys.
                bridge.respond(to: req, query: bridge.connectQuery(
                    model: model,
                    action: "connect",
                    scope: scope,
                    includeViewingKeys: false
                ))
            default:
                break
            }
        }
        .onChange(of: tx.outcome?.id) { _, _ in
            guard let active = WalletLinkBridge.shared.activeTxCallback,
                  let outcome = tx.outcome else { return }
            let actionName: String = switch active.request.action {
            case .executeContractPrivate: "execute_contract_private"
            case .executeContract: "execute_contract"
            case .voteCaretaker: "vote_caretaker"
            case .connect: "connect"
            case .sync: "sync"
            }
            switch outcome {
            case let .succeeded(action, hash) where action == active.actionTitle:
                WalletLinkBridge.shared.activeTxCallback = nil
                // R2-H1: return ONLY status, action, and txhash on tx completion (never leak address/handle/balances/FVK).
                WalletLinkBridge.shared.respond(to: active.request, query: [
                    "status": "ok",
                    "action": actionName,
                    "txhash": hash,
                ])
            case let .unconfirmed(action, hash) where action == active.actionTitle:
                WalletLinkBridge.shared.activeTxCallback = nil
                WalletLinkBridge.shared.respond(to: active.request, query: [
                    "status": "ok",
                    "action": actionName,
                    "txhash": hash,
                    "unconfirmed": "1",
                ])
            case let .failed(action, reason) where action == active.actionTitle:
                WalletLinkBridge.shared.activeTxCallback = nil
                WalletLinkBridge.shared.respond(to: active.request, query: [
                    "status": "error",
                    "action": actionName,
                    "error": reason,
                ])
            default:
                break
            }
        }
    }

    var body: some View {
        #if targetEnvironment(simulator)
        mainContent.sheet(item: $demoSheet) { sheet in
            switch sheet {
            case .settings: SettingsSheet().earthThemed()
            case .wallets: WalletsScreen().earthThemed()
            case .explorer: ExploreScreen().earthThemed()
            case .notifications: NotificationsScreen().earthThemed()
            case .identity: IdentityScreen().earthThemed()
            case .about: AboutScreen().earthThemed()
            case .handle: HandleScreen().earthThemed()
            case .notes: NotesScreen().earthThemed()
            case .security: SecurityScreen().earthThemed()
            case .network: NetworkScreen().earthThemed()
            case .move: SwitchIdentityScreen().earthThemed()
            }
        }
        #else
        mainContent
        #endif
    }
}

/// The main bar: which wallet you are in, and the way out to settings.
///
/// One wallet, so the left side identifies rather than switches — no chevron
/// implying a menu that does not exist.
struct EarthTopBar: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model

    /// Whether this tab shows any of your money.
    ///
    /// The eye belongs to the wallet, not to the app: on a tab with nothing of
    /// yours on screen, a control that hides nothing teaches you it does
    /// nothing.
    let title: String
    var handle: String? = nil
    var onHandle: (() -> Void)? = nil
    let showsBalances: Bool
    var tabAction: TabAction?
    let onSettings: () -> Void

    /// An action belonging to this tab, left of settings.
    struct TabAction {
        let icon: String
        let label: String
        let run: () -> Void

        init(icon: String, label: String, run: @escaping () -> Void) {
            self.icon = icon
            self.label = label
            self.run = run
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .center, spacing: 7) {
                    Text(title)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(theme.colors.textPrimary)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if let handle {
                        handleIndicator(handle)
                    }
                }
                if showsBalances { SyncStatus() }
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                if showsBalances {
                    topBarIcon(
                        model.balancesVisible ? "eye" : "eye.slash",
                        label: model.balancesVisible ? "Hide balances" : "Show balances",
                        tint: theme.colors.textTertiary
                    ) {
                        model.toggleBalances()
                    }
                }
                if let tabAction {
                    topBarIcon(tabAction.icon, label: tabAction.label, action: tabAction.run)
                }
                topBarIcon("gearshape", label: "Settings", action: onSettings)
            }
        }
        .padding(.horizontal, theme.space.x20)
        .padding(.vertical, theme.space.x8)
        .background(theme.colors.bgPrimary)
    }

    private func handleIndicator(_ handle: String) -> some View {
        Button {
            onHandle?()
        } label: {
            HStack(spacing: 1) {
                Text("@")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(theme.colors.accentInk)
                Text(handle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.colors.textSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(theme.colors.bgSecondary, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(EarthPressStyle())
        .accessibilityLabel("Handle @\(handle)")
    }

    private func topBarIcon(_ systemName: String, label: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(tint ?? theme.colors.textPrimary)
                .frame(width: 40, height: 40)
                .contentShape(.rect)
        }
        .buttonStyle(EarthPressStyle())
        .accessibilityLabel(label)
    }
}

/// The tab bar.
///
/// Deliberately not SwiftUI's TabView chrome: that arrives with its own
/// material, a tint role and a selection treatment, and bending those back
/// onto these tokens is more work than an HStack. A hairline above it instead
/// of a shadow, matching how the rest of the app separates surfaces.
///
/// Selection is carried by ink and weight together, not colour, so the current
/// tab survives a greyscale screenshot and a colour-blind reader.
struct EarthTabBar: View {
    @Environment(\.earth) private var theme
    @Binding var selection: Tab

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(theme.colors.strokeSecondary)
                .frame(height: 0.5)
            HStack(spacing: 0) {
                ForEach(Tab.allCases, id: \.self) { tab in
                    let selected = tab == selection
                    Button {
                        selection = tab
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 21, weight: selected ? .bold : .regular))
                                .frame(height: 24)
                            Text(tab.label)
                                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                        }
                        .foregroundStyle(selected ? theme.colors.textPrimary : theme.colors.textDisabled)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 6)
            .padding(.bottom, 2)
        }
        .background(theme.colors.bgPrimary)
    }
}

/// A query failure, shown in place rather than as an alert.
///
/// A wallet that cannot reach the chain still has an address to show and a
/// phrase to back up. A modal would block both, and the chain being briefly
/// unreachable is the most ordinary failure there is.
struct ErrorBanner: View {
    @Environment(\.earth) private var theme
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: theme.space.x8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(theme.colors.warnInk)
            Text(text)
                .font(EarthType.bodySmall)
                .foregroundStyle(theme.colors.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(theme.space.x12)
        .background(theme.colors.warnTint, in: .rect(cornerRadius: theme.space.radiusMd))
    }
}

/// Compact floating dock shown above the tab bar when a web app is minimized,
/// keeping the live WKWebView alive in memory while you check Wallet, Earn, or Govern.
private struct MinimizedWebAppBar: View {
    @Environment(\.earth) private var theme
    let title: String
    let host: String
    let onResume: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onResume) {
                HStack(spacing: 10) {
                    Circle()
                        .fill(Palette.Brand.b500)
                        .frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title.isEmpty ? host : title)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text("Tap to return · \(host)")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.62))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Palette.Brand.b500)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            Rectangle()
                .fill(Color.white.opacity(0.14))
                .frame(width: 0.8, height: 22)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.7))
                    .frame(width: 28, height: 28)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close web app")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(red: 0.067, green: 0.075, blue: 0.082), in: Capsule())
        .shadow(color: Color.black.opacity(0.18), radius: 12, y: 4)
    }
}

/// Shown when the wallet cannot be kept on this device at all — no passcode,
/// so the Keychain refuses the phrase. A dead end with a reason beats a
/// spinner that never stops.
struct UnavailableScreen: View {
    @Environment(\.earth) private var theme
    let reason: String
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space.x16) {
            Spacer()
            Image(systemName: "lock.trianglebadge.exclamationmark")
                .font(.system(size: 40))
                .foregroundStyle(theme.colors.accentInk)
            Text("Earth Wallet can't start")
                .font(EarthType.headline)
                .foregroundStyle(theme.colors.textPrimary)
            Text(reason)
                .font(EarthType.body)
                .foregroundStyle(theme.colors.textSecondary)
            Spacer()
            EarthButton(title: "Try again", action: retry)
        }
        .padding(theme.space.gutter)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(theme.colors.bgPrimary)
    }
}
