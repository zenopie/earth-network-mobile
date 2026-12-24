import SwiftUI
#if os(iOS)
import UIKit
#endif

/// The window `TxOverlay` draws in: above the app's own, so above every sheet,
/// dialog and sheet-being-dismissed the app can present. See `TxOverlay` for
/// why an overlay on a view could not be.
///
/// Placed once, on the root, as a background: the probe view it adds is how it
/// finds the scene, and the root's `onChange` is what shows and hides it, since
/// a hidden window's own views are not promised an update to show themselves.
struct TxWindow: View {
    let model: AppModel
    let tx: TxController

    var body: some View {
        #if os(iOS)
        SceneProbe { scene in TxWindowHost.install(in: scene, model: model, tx: tx) }
            .frame(width: 0, height: 0)
            // Observe both `tx.phase` and `model.phase` so `TxWindow` is hidden
            // immediately whenever the wallet locks (H-4).
            .onChange(of: tx.phase, initial: true) { _, phase in
                TxWindowHost.sync(phase: phase, isReady: model.phase == .ready, tx: tx)
            }
            .onChange(of: model.phase, initial: true) { _, appPhase in
                TxWindowHost.sync(phase: tx.phase, isReady: appPhase == .ready, tx: tx)
            }
        #else
        EmptyView()
        #endif
    }
}

#if os(iOS)
/// Reports the window scene it lands in.
private struct SceneProbe: UIViewRepresentable {
    let found: (UIWindowScene) -> Void

    func makeUIView(context: Context) -> Probe { Probe(found: found) }
    func updateUIView(_ uiView: Probe, context: Context) {}

    final class Probe: UIView {
        let found: (UIWindowScene) -> Void
        init(found: @escaping (UIWindowScene) -> Void) {
            self.found = found
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let scene = window?.windowScene { found(scene) }
        }
    }
}

@MainActor
private enum TxWindowHost {
    private static var window: UIWindow?
    /// Bumped on every phase change so a hide queued behind an earlier one is dropped.
    private static var generation = 0

    static func install(in scene: UIWindowScene, model: AppModel, tx: TxController) {
        guard window?.windowScene !== scene else { return }
        let w = UIWindow(windowScene: scene)
        // Above the app's window and below the privacy cover (.alert + 1),
        // which must hide this too.
        w.windowLevel = .alert
        // The app is light only (EarthWalletApp sets it on its own window,
        // which this is not).
        w.overrideUserInterfaceStyle = .light
        let host = UIHostingController(
            rootView: TxOverlay().environment(model).environment(tx).earthThemed()
        )
        host.view.backgroundColor = .clear
        w.rootViewController = host
        w.isHidden = !(model.phase == .ready && tx.isPresenting)
        window = w
    }

    static func sync(phase: TxController.PresentationPhase, isReady: Bool, tx: TxController) {
        generation += 1
        guard let window else { return }
        // H-4: immediately hide TxWindow whenever the app is locked or not ready.
        guard isReady else {
            window.isHidden = true
            return
        }
        if phase != .idle {
            // A field focused in a sheet underneath keeps the keyboard up,
            // and the keyboard's window is above this one.
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            window.windowLevel = .alert
            window.isHidden = false
            return
        }
        // Hidden once the card has slid away, not at once: hiding now would
        // cut the exit animation off mid-frame. Re-check `tx.isPresenting`
        // when waking up so a new phase can never be hidden by a stale timer.
        let g = generation
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            if g == generation, !tx.isPresenting {
                window.isHidden = true
            }
        }
    }
}
#endif
