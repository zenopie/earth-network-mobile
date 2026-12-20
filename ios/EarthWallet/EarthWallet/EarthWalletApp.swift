import EarthCore
import EarthUI
import SwiftUI
import UIKit

/// The app, which is almost nothing.
///
/// Everything is in `EarthUI` and `EarthCore` so it can be typechecked from the
/// command line without a simulator runtime, and so the domain layer stays
/// runnable on a Mac. What is left here is what only an app bundle can carry:
/// an entry point, an Info.plist, the NFC entitlement, the two heavyweight
/// dependencies that would sink either of those packages — Barretenberg and the
/// passport reader — and the one piece of UIKit that has no SwiftUI equivalent,
/// which orientations a screen allows.
@main
struct EarthWalletApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        // EarthUI is a library and cannot see the delegate, so it is handed a
        // setter rather than reaching for one.
        AppOrientation.install { AppDelegate.orientations = $0 }

        // The two halves of registration that only exist in an app bundle. The
        // flow asks `PassportChip` and `PassportProving` for these rather than
        // reaching for CoreNFC and Barretenberg itself, which is what keeps
        // `EarthUI` buildable without either — and what let the whole passport
        // pipeline be checked on a Mac before a device could run any of it.
        ChipReader.install()
        DeviceProver.install()

        // Before launch finishes: iOS refuses a background task registered later.
        EarthNotifications.install()

        // Learn the node's minimum gas price before any screen quotes a fee.
        // Fees.forGas is synchronous — it is read while laying out a sheet and
        // while working out a spendable balance — so it answers from cache or a
        // fallback, and this is what fills the cache. Detached and unawaited: a
        // node that cannot be reached must not delay launch, and the fallback
        // is the right answer on this chain anyway.
        Task.detached(priority: .utility) { await Fees.prime() }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                // Referral links (https://erth.network/ref/<handle>) and companion-app
                // wallet bridge requests (earthwallet://v1/...).
                .onOpenURL { url in
                    if !WalletLinkBridge.shared.capture(url) {
                        ReferralStore.capture(url)
                    }
                }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { ReferralStore.capture($0.webpageURL) }
                // Cover the whole app in the multitasking snapshot rather than
                // the phrase and PIN screens individually. iOS takes that
                // snapshot on the way out of `.active`, so covering per screen
                // means auditing every view and every sheet that could be
                // frontmost when it happens — and getting one wrong is silent.
                // Covering the window costs nothing but the switcher thumbnail.
                //
                // Screenshots are a separate matter and are not preventable on
                // iOS at all; Android blocks both with one flag (SecureScreen).
                .privacyCovered()
                // Light only, deliberately. The palette has a full dark ramp
                // and `EarthTheme.resolve` still honours it, so this is one
                // line to remove — but the app is designed and checked in
                // light, and a half-checked dark mode is worse than none.
                //
                // Set on the window rather than on a view, so sheets presented
                // over it follow. A view-level modifier leaves anything
                // presented above it on the system appearance, which is how an
                // app ends up with a light screen and a dark confirmation.
                .preferredColorScheme(.light)
        }
    }
}

/// Orientation, which SwiftUI cannot express.
///
/// The app is portrait everywhere but the MRZ scanner, and a screen cannot
/// declare that for itself — `supportedInterfaceOrientationsFor` is asked of
/// the delegate, so the current allowance lives here and screens set it.
final class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientations: UIInterfaceOrientationMask = .portrait

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        Self.orientations
    }
}
