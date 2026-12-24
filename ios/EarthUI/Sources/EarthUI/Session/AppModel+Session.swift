import BigInt
import EarthCore
import Observation
import SwiftUI

extension AppModel {
    // MARK: - session

    public func start() {
        // A launch before the device is unlocked (prewarming, a background
        // refresh) can read neither the Keychain nor the install marker in
        // defaults, and would decide "no wallet" — or wipe one as a
        // reinstall. It waits for the device instead.
        guard UIApplication.shared.isProtectedDataAvailable else {
            guard protectedDataObserver == nil else { return }
            protectedDataObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let o = self.protectedDataObserver else { return }
                    NotificationCenter.default.removeObserver(o)
                    self.protectedDataObserver = nil
                    self.start()
                }
            }
            return
        }
        watchDeviceLock()
        watchNode()
        clearIfReinstalled()
        walletName = UserDefaults.standard.string(forKey: "walletName") ?? walletName
        #if targetEnvironment(simulator)
        // `-demoWallet <phrase>` opens the app straight onto the tabs with a
        // known wallet. A simulator has no way to be driven from the command
        // line — no taps, no text — so without this the only screen reachable
        // outside Xcode is the first one, which makes the four tabs impossible
        // to look at while working on them.
        //
        // Simulator-only and compiled out of every device build.
        if let phrase = UserDefaults.standard.string(forKey: "demoWallet"),
           BIP39.isValid(mnemonic: phrase) {
            // A fixed PIN, since nothing can type one either. A simulator
            // with no passcode set refuses the vault (the Keychain item needs
            // one), so the failure is shown rather than leaving the launch
            // spinner up forever.
            Task {
                do {
                    try await adopt(mnemonic: phrase, name: "Wallet 1", method: .pin, pin: "0000")
                } catch {
                    phase = .unavailable(unavailableReason(error))
                }
            }
            return
        }
        #endif
        phase = store.exists ? .locked : .setup
    }

    /// The saved node's full check (genesis, chain, LCD and RPC agreeing)
    /// now, and again whenever its last pass is `recheckSeconds` old while
    /// the app runs: a node re-initialised on another genesis, or one saved
    /// by a build before the check, is not used on its say-so
    /// (NodeSettings.recheck). A change of node refreshes what is shown.
    func watchNode() {
        nodeNotice = NodeSettings.notice
        Task { [weak self] in
            var force = true
            while !Task.isCancelled {
                let changed = await NodeSettings.recheck(force: force)
                force = false
                guard let self else { return }
                self.nodeNotice = NodeSettings.notice
                if changed { await self.refresh() }
                try? await Task.sleep(nanoseconds: NodeSettings.recheckTickSeconds * 1_000_000_000)
            }
        }
    }

    /// Re-reads the node notice (after the Network screen checked or reset a node).
    public func refreshNodeNotice() { nodeNotice = NodeSettings.notice }

    /// How an unlock attempt ended, so the lock screen can say what actually
    /// happened: a Keychain error or an unreadable vault is not a wrong PIN,
    /// and telling a user so sends them hunting for a PIN they never forgot.
    public enum UnlockOutcome: Equatable {
        case unlocked
        case wrongPin
        /// The prompt was dismissed. Not a guess, so nothing is counted.
        case cancelled
        /// Another attempt is in flight, or the backoff is running.
        case busy
        /// The biometric secret is gone; `biometricsInvalidated` says why.
        case invalidated
        case failed(String)
    }

    /// Unlock with the PIN.
    ///
    /// A wrong PIN is counted, because four digits is 10,000 combinations and
    /// the only thing making that a secret is how many guesses are allowed.
    public func unlock(pin: String) async -> UnlockOutcome {
        guard !UnlockAttempts.status().lockedOut, !unlocking else { return .busy }
        unlocking = true
        defer { unlocking = false }

        do {
            let store = self.store
            let secret = try await unlockSecret(pin: pin, reason: "Unlock your Earth wallet")

            // Stretching is deliberately slow — 200,000 rounds — so it runs
            // off the main actor. On the main thread it is a visible freeze on
            // every unlock and, because signing re-opens the vault, on every
            // transaction too.
            let opened = try await Task.detached { try store.open(pin: secret) }.value
            let wallets = opened.wallets
            guard !wallets.isEmpty else { throw WalletStore.Error.notFound }
            UnlockAttempts.recordSuccess()
            sessionPin = secret
            PrivacySession.setDataKey(opened.dataKey)
            self.wallets = wallets
            selected = min(UserDefaults.standard.integer(forKey: "selectedWallet"),
                           wallets.count - 1)
            address = wallets[selected].address
            walletName = wallets[selected].name
            lastError = nil
            hydrateFromCache()
            openPrivacy()
            phase = .ready
            Task { await refresh() }
            return .unlocked
        } catch {
            switch error {
            case WalletStore.Error.wrongPin:
                UnlockAttempts.recordFailure()
                return .wrongPin
            case WalletStore.Error.authenticationFailed:
                // A dismissed prompt is not a wrong PIN, and counting it as
                // one would lock someone out for tapping cancel.
                return .cancelled
            case WalletStore.Error.biometricsInvalidated:
                biometricsInvalidated = true
                return .invalidated
            default:
                return .failed(describe(error))
            }
        }
    }

    /// The secret the vault is sealed under, assembled however this wallet's
    /// method says. Raises the biometric prompt when the method has one.
    ///
    /// A two-factor wallet needs the half held behind the prompt as well —
    /// the PIN on its own decrypts nothing.
    func unlockSecret(pin: String?, reason: String) async throws -> String {
        guard method.usesBiometrics else { return pin ?? "" }
        let store = self.store
        // Off the main actor. `SecItemCopyMatching` blocks its thread until
        // the user answers, and blocking the main thread is what the system
        // needs free to present the prompt at all.
        let half = try await Task.detached { try store.biometricSecret(reason: reason) }.value
        store.upgradeBiometricsIfNeeded(secret: half)
        return method == .both ? WalletStore.combine(pin: pin ?? "", half: half) : half
    }

    /// Proof that the user just authenticated, for the actions that should
    /// not ride on an unlock that happened minutes ago.
    ///
    /// The secret is not public: the only way to get one of these is
    /// `reauthenticate`, so `setMethod` cannot be called on the strength of
    /// the session alone.
    public struct Confirmation {
        public let wallets: [WalletStore.Entry]
        fileprivate let secret: String
    }

    /// Ask for the wallet's unlock again — PIN, prompt or both — and prove it
    /// by opening the vault.
    ///
    /// For revealing a phrase and changing the unlock method. An unlocked
    /// phone left on a table should not hand over either: one is the wallet
    /// itself, the other lets whoever holds the phone replace the PIN.
    /// Wrong PINs count toward the same lockout the unlock screen uses.
    public func reauthenticate(pin: String?, reason: String) async throws -> Confirmation {
        guard phase == .ready, sessionPin != nil else { throw WalletStore.Error.notFound }
        guard !UnlockAttempts.status().lockedOut else { throw WalletStore.Error.authenticationFailed }
        do {
            let store = self.store
            let secret = try await unlockSecret(pin: pin, reason: reason)
            let wallets = try await Task.detached { try store.unlock(pin: secret) }.value
            UnlockAttempts.recordSuccess()
            return Confirmation(wallets: wallets, secret: secret)
        } catch WalletStore.Error.wrongPin {
            UnlockAttempts.recordFailure()
            throw WalletStore.Error.wrongPin
        } catch WalletStore.Error.biometricsInvalidated {
            biometricsInvalidated = true
            throw WalletStore.Error.biometricsInvalidated
        }
    }

    /// Build the secret a new wallet will be sealed under, storing whatever
    /// half belongs behind the prompt.
    /// Build the secret a method implies, staging any biometric half.
    ///
    /// The slot comes back with it and is *not* live yet. Whoever calls this
    /// owns the outcome: commit the slot once the vault is actually sealed
    /// under the secret, discard it if that fails. Until one of those happens
    /// the wallet still opens the way it did before.
    func seal(
        method: WalletStore.Method,
        pin: String?
    ) throws -> (secret: String, slot: String?) {
        switch method {
        case .pin:
            return (pin ?? "", nil)
        case .biometrics:
            // Nothing to remember: the whole key lives behind the prompt.
            let secret = WalletStore.generatedSecret()
            return (secret, try store.stageBiometrics(secret: secret))
        case .both:
            // Only a *half* goes behind the prompt. The other half is the PIN,
            // and the vault opens for neither on its own.
            let half = WalletStore.generatedSecret()
            let slot = try store.stageBiometrics(secret: half)
            return (WalletStore.combine(pin: pin ?? "", half: half), slot)
        }
    }

    /// Unlock biometrically — Face ID, Touch ID, or whatever this device has.
    ///
    /// Only for a wallet sealed under the prompt alone. A two-factor wallet
    /// goes through the PIN path, which asks for both.
    public func unlockWithBiometrics() async -> UnlockOutcome {
        guard method == .biometrics, !unlocking else { return .busy }
        unlocking = true
        defer { unlocking = false }

        do {
            let store = self.store
            let secret = try await unlockSecret(pin: nil, reason: "Unlock your Earth wallet")
            let opened = try await Task.detached { try store.open(pin: secret) }.value
            let wallets = opened.wallets
            guard !wallets.isEmpty else { throw WalletStore.Error.notFound }
            UnlockAttempts.recordSuccess()
            sessionPin = secret
            PrivacySession.setDataKey(opened.dataKey)
            self.wallets = wallets
            selected = min(UserDefaults.standard.integer(forKey: "selectedWallet"),
                           wallets.count - 1)
            address = wallets[selected].address
            walletName = wallets[selected].name
            lastError = nil
            hydrateFromCache()
            openPrivacy()
            phase = .ready
            Task { await refresh() }
            return .unlocked
        } catch {
            // A cancelled prompt is not a failure worth reporting — the PIN
            // pad is still on screen behind it, and on a biometrics-only
            // wallet the button is still there to try again.
            if case WalletStore.Error.authenticationFailed = error { return .cancelled }
            if case WalletStore.Error.biometricsInvalidated = error {
                biometricsInvalidated = true
                return .invalidated
            }
            return .failed(describe(error))
        }
    }

    /// Change how this wallet is opened.
    ///
    /// The vault is re-sealed rather than re-gated: switching to a PIN means
    /// the PIN becomes the key, and switching away from one means it stops
    /// being able to open anything.
    ///
    /// Takes a fresh `Confirmation` rather than the session's secret, so the
    /// old method is asked for again before it can be replaced.
    public func setMethod(_ new: WalletStore.Method, pin: String?, confirmedBy confirmation: Confirmation) throws {
        guard sessionPin != nil else { throw WalletStore.Error.notFound }
        let current = confirmation.secret
        let sealed = try seal(method: new, pin: pin)

        // Re-seal before anything is promoted or thrown away. If this throws,
        // the old secret is still live and still opens the wallet — the staged
        // slot was never more than a spare.
        do {
            try store.reseal(from: current, to: sealed.secret)
        } catch {
            if let slot = sealed.slot { store.discardBiometrics(slot: slot) }
            throw error
        }

        if let slot = sealed.slot {
            store.commitBiometrics(slot: slot)
        } else if !new.usesBiometrics {
            store.forgetBiometrics()
        }
        sessionPin = sealed.secret
        method = new
        UserDefaults.standard.set(new.rawValue, forKey: "unlockMethod")
    }

    /// The PIN, for the paths that need to read the vault again.
    ///
    /// Returns nil when locked, which is the only correct answer then.
    public var pin: String? { sessionPin }

    /// Create the wallet under whichever secret the chosen method implies.
    public func adopt(
        mnemonic: String,
        name: String,
        method: WalletStore.Method,
        pin: String?
    ) async throws {
        // Again here, so no caller can store a phrase that validates but
        // derives a different key than the one it names.
        let mnemonic = BIP39.canonical(mnemonic)
        let sealed = try seal(method: method, pin: pin)
        let secret = sealed.secret
        do {
            try store.create(mnemonic: mnemonic, name: name, pin: secret)
        } catch {
            if let slot = sealed.slot { store.discardBiometrics(slot: slot) }
            throw error
        }
        if let slot = sealed.slot { store.commitBiometrics(slot: slot) }
        self.method = method
        UserDefaults.standard.set(method.rawValue, forKey: "unlockMethod")
        sessionPin = secret
        UnlockAttempts.recordSuccess()
        let opened = try store.open(pin: secret)
        PrivacySession.setDataKey(opened.dataKey)
        wallets = opened.wallets
        walletName = name
        selected = 0
        UserDefaults.standard.set(name, forKey: "walletName")
        UserDefaults.standard.set(0, forKey: "selectedWallet")
        address = try EarthKey(mnemonic: mnemonic).address
        hydrateFromCache()
        openPrivacy()
        phase = .ready
        Task { await refresh() }
    }

    public func forget() {
        endPass()
        closePrivacy()
        // C-2, M-5 & R2-L4: revoke all site/app grants, clear recents & WebView data, close live WebView, clear Govern splits.
        closeWebApp()
        WebAppPermissions.shared.revokeAll()
        WebAppPermissions.shared.clearRecents()
        WebAppPermissions.shared.clearWebsiteData()
        WalletLinkBridge.shared.disconnectAll()
        WalletLinkBridge.shared.pending = nil
        WalletLinkBridge.shared.cancelActiveTxIfPending()
        streams.clearWallet()
        // The wallets' private data goes with them; a failure is shown, not dropped.
        do { try PrivacySession.forgetAll() } catch { privacySyncError = describe(error) }
        // And the activity list's record of what each wallet sent (and any pending referral).
        SentTxLog.standard.clearAll()
        ReferralStore.clear()
        Explorer.forgetLookups()
        ChainCache.clear()
        optimisticEffects = []
        store.delete()
        sessionPin = nil
        PrivacySession.setDataKey(nil)
        wallets = []
        biometricsInvalidated = false
        address = ""
        balances = [:]
        loaded = []
        activity = nil
        publicActivity = nil
        phase = .setup
    }

    /// Treat deleting the app as deleting the wallet.
    ///
    /// iOS keeps Keychain items when an app is removed, so without this a
    /// reinstall silently restores the previous wallet — someone who deleted
    /// the app to be rid of it would still have their phrase on the device,
    /// with no way to know. The container, and so `UserDefaults`, *is* removed,
    /// which is what makes a reinstall detectable at all.
    ///
    /// The cost is the other half of the trade: an accidental delete now
    /// destroys a wallet whose phrase was never written down. That is the
    /// same bargain every self-custody wallet makes, and the phrase is the
    /// backup it asks you to keep for exactly this.
    func clearIfReinstalled() {
        let marker = "installed"
        guard !UserDefaults.standard.bool(forKey: marker) else { return }
        store.delete()
        SentTxLog.standard.clearAll()
        ReferralStore.clear()
        ChainCache.clear()
        // The attempt count lives in the Keychain too, and has nothing left
        // to protect once the vault is gone.
        UnlockAttempts.recordSuccess()
        UserDefaults.standard.removeObject(forKey: "walletName")
        UserDefaults.standard.removeObject(forKey: "selectedWallet")
        UserDefaults.standard.set(true, forKey: marker)
    }

    /// Re-read the wallet list from the vault.
    public func loadWallets() {
        guard let sessionPin else { return }
        wallets = (try? store.unlock(pin: sessionPin)) ?? wallets
        selected = min(UserDefaults.standard.integer(forKey: "selectedWallet"),
                       max(0, wallets.count - 1))
    }

    /// Switch to another wallet.
    ///
    /// Everything on screen belongs to the old one, so the whole app reloads
    /// rather than the address alone. Anything less leaves a stale balance
    /// behind a fresh address.
    public func select(_ index: Int) async {
        guard wallets.indices.contains(index) else { return }
        selected = index
        walletName = wallets[index].name
        address = wallets[index].address
        UserDefaults.standard.set(index, forKey: "selectedWallet")
        UserDefaults.standard.set(walletName, forKey: "walletName")

        // C-2, H-4, M-5: close live WebView (emits accountsChanged(null) in dismantleUIView),
        // cancel stale tx / deep-link prompts, and clear per-wallet Govern splits.
        walletSwitchCount &+= 1
        closeWebApp()
        WalletLinkBridge.shared.pending = nil
        WalletLinkBridge.shared.cancelActiveTxIfPending()
        streams.clearWallet()

        endPass()
        optimisticEffects = []
        balances = [:]
        activity = nil
        publicActivity = nil
        closePrivacy()
        loaded.subtract(Self.walletParts)
        hydrateFromCache()
        openPrivacy()
        delegations = []
        unbondings = []
        lpUnbondings = []
        rewards = 0
        await refresh()
    }

    /// Remove one wallet from this phone: its phrase from the vault, its
    /// private data, its record of sent txs. Behind a fresh confirmation,
    /// whose secret reseals the vault. The last wallet goes the way
    /// `forget` takes everything, back to setup.
    public func deleteWallet(address victim: String, confirmation: Confirmation) async throws {
        guard let entry = confirmation.wallets.first(where: { $0.address == victim }) else { throw WalletStore.Error.notFound }
        if confirmation.wallets.count == 1 {
            forget()
            return
        }
        let wasCurrent = victim == address
        if wasCurrent { endPass(); closePrivacy(); closeWebApp() }
        // C-2: revoke victim wallet's web & deep-link grants and clear WebView site data.
        WebAppPermissions.shared.revokeWallet(victim)
        WalletLinkBridge.shared.disconnectWallet(victim)
        WebAppPermissions.shared.clearWebsiteData()
        let store = self.store, secret = confirmation.secret
        let rest = try await Task.detached { try store.remove(address: victim, pin: secret) }.value
        do { try PrivacySession.forget(mnemonic: entry.mnemonic) } catch { privacySyncError = describe(error) }
        SentTxLog.standard.clear(victim)
        wallets = rest
        let next = wasCurrent ? 0 : (rest.firstIndex { $0.address == address } ?? 0)
        if wasCurrent {
            await select(next)
        } else {
            selected = next
            UserDefaults.standard.set(next, forKey: "selectedWallet")
        }
    }

    /// Rename a wallet. A name is not a secret, so the session's own unlock
    /// reseals the vault: no fresh confirmation.
    public func renameWallet(address target: String, to name: String) async throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let sessionPin else { throw WalletStore.Error.notFound }
        let store = self.store
        wallets = try await Task.detached { try store.rename(address: target, to: name, pin: sessionPin) }.value
        if target == address {
            walletName = name
            UserDefaults.standard.set(name, forKey: "walletName")
        }
    }

    /// Add a wallet and switch to it.
    public func addWallet(mnemonic: String, name: String) async throws {
        guard let sessionPin else { throw WalletStore.Error.notFound }
        let index = try store.add(mnemonic: BIP39.canonical(mnemonic), name: name, pin: sessionPin)
        loadWallets()
        await select(index)
    }

    public func toggleBalances() {
        balancesVisible.toggle()
    }

    /// Drops whatever a refresh in flight was going to write: it was for a
    /// wallet, or a session, no longer on screen.
    func endPass() {
        generation &+= 1
        refreshTask?.cancel()
        refreshTask = nil
    }

    public func lock() {
        endPass()
        optimisticEffects = []
        closePrivacy()
        // H-4: clear cached sensitive account fields on lock so locked pages or views cannot read them.
        address = ""
        balances = [:]
        activity = nil
        publicActivity = nil
        delegations = []
        unbondings = []
        lpUnbondings = []
        rewards = 0
        loaded.subtract(Self.walletParts)
        streams.clearWallet()
        sessionPin = nil
        PrivacySession.setDataKey(nil)
        wallets = []
        lastError = nil
        // Locking a session means there was a wallet. Asking the Keychain
        // here was the bug: this runs as the device locks, when it cannot answer.
        phase = .locked
    }

    /// Follow the scene, locking after `backgroundGrace` away.
    ///
    /// Checked on the way back to `.active` rather than timed in the
    /// background, where a suspended app runs nothing. The privacy cover is
    /// already up by then, so nothing is shown between returning and locking.
    public func scenePhaseChanged(to scenePhase: ScenePhase) {
        switch scenePhase {
        case .background:
            EarthNotifications.scheduleRefresh()
            backgroundedAt = backgroundedAt ?? .now
            holdBackgroundLock()
        case .active:
            defer { backgroundedAt = nil }
            endBackgroundLock()
            guard phase == .ready, let away = backgroundedAt else { return }
            if ContinuousClock.now - away > Self.backgroundGrace {
                lock()
            } else {
                // Funds can arrive, and a tx land, while the app is away.
                Task { await refresh() }
            }
        default:
            break
        }
    }

    /// A suspended app runs nothing, so a check on return alone would keep
    /// the secret and every phrase in memory for as long as it sits
    /// suspended. The background time the system grants is used to lock at
    /// the grace's end, or when that time runs out, whichever comes first,
    /// so the session never outlives the app being in the foreground by
    /// more than the grace.
    func holdBackgroundLock() {
        guard phase == .ready, backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "lock") { [weak self] in
            MainActor.assumeIsolated {
                self?.lock()
                self?.endBackgroundLock()
            }
        }
        backgroundLock = Task { [weak self] in
            try? await Task.sleep(for: Self.backgroundGrace)
            guard !Task.isCancelled, let self else { return }
            self.lock()
            self.endBackgroundLock()
        }
    }

    func endBackgroundLock() {
        backgroundLock?.cancel()
        backgroundLock = nil
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    /// Locks the moment the device does, as Android locks on screen-off.
    func watchDeviceLock() {
        guard deviceLockObserver == nil else { return }
        deviceLockObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.phase == .ready else { return }
                self.lock()
            }
        }
    }

}
