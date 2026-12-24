import BigInt
import EarthCore
import Observation
import SwiftUI

/// What the whole app reads from.
///
/// One model rather than one per screen: the tabs overlap heavily — balances
/// appear on three of them, the registration state gates two — and four view
/// models querying the same LCD on every tab switch is both slower and capable
/// of disagreeing with itself on screen.
@Observable
@MainActor
public final class AppModel {

    public enum Phase: Equatable {
        /// Deciding whether there is a wallet at all.
        case launching
        /// The wallet cannot be stored here, and why: the device has no
        /// passcode, so the Keychain refuses the phrase. Shown instead of
        /// waiting on a vault that will never open.
        case unavailable(String)
        /// There is no wallet yet.
        case setup
        /// There is one, and it has not been unlocked this session.
        case locked
        case ready
    }

    public internal(set) var phase: Phase = .launching {
        didSet {
            if phase == .ready {
                hasEnteredReady = true
                restorePersistedWebAppIfNeeded()
            } else if phase == .setup {
                hasEnteredReady = false
                closeWebApp()
            }
        }
    }
    /// True once the user has unlocked this session, so locking in the background
    /// overlays `UnlockScreen` without destroying `TabsView` or any live web app.
    public internal(set) var hasEnteredReady: Bool = false

    /// Persistent in-wallet web app session — survives tab switches, backgrounding, and Face ID lock.
    public internal(set) var activeWebAppURL: URL? = nil
    public internal(set) var activeWebAppTitle: String = ""
    public internal(set) var isWebAppPresented: Bool = false
    public var webAppPrefersDarkChrome: Bool = false
    public internal(set) var webAppSessionID: UUID = UUID()
    /// Bumped whenever the active wallet switches so RootView cancels stale TxController sheets (H-4).
    public internal(set) var walletSwitchCount: Int = 0

    private static let persistedWebAppURLKey = "earth.activeWebAppURL.v1"
    private static let persistedWebAppPresentedKey = "earth.activeWebAppPresented.v1"

    public func openWebApp(_ url: URL) {
        if let current = activeWebAppURL, current.host?.lowercased() == url.host?.lowercased(), current == url {
            isWebAppPresented = true
            UserDefaults.standard.set(true, forKey: Self.persistedWebAppPresentedKey)
            return
        }
        activeWebAppURL = url
        activeWebAppTitle = (url.host ?? url.absoluteString)
            .replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
        webAppSessionID = UUID()
        isWebAppPresented = true
        UserDefaults.standard.set(url.absoluteString, forKey: Self.persistedWebAppURLKey)
        UserDefaults.standard.set(true, forKey: Self.persistedWebAppPresentedKey)
    }

    public func resumeWebApp() {
        guard activeWebAppURL != nil else { return }
        isWebAppPresented = true
        UserDefaults.standard.set(true, forKey: Self.persistedWebAppPresentedKey)
    }

    public func minimizeWebApp() {
        isWebAppPresented = false
        UserDefaults.standard.set(false, forKey: Self.persistedWebAppPresentedKey)
    }

    public func closeWebApp() {
        isWebAppPresented = false
        activeWebAppURL = nil
        activeWebAppTitle = ""
        UserDefaults.standard.removeObject(forKey: Self.persistedWebAppURLKey)
        UserDefaults.standard.removeObject(forKey: Self.persistedWebAppPresentedKey)
    }

    public func updateWebAppPage(url: URL, title: String) {
        guard activeWebAppURL != nil else { return }
        activeWebAppURL = url
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty {
            activeWebAppTitle = cleanTitle
        } else if let host = url.host {
            activeWebAppTitle = host.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
        }
        UserDefaults.standard.set(url.absoluteString, forKey: Self.persistedWebAppURLKey)
    }

    private func restorePersistedWebAppIfNeeded() {
        guard activeWebAppURL == nil,
              let raw = UserDefaults.standard.string(forKey: Self.persistedWebAppURLKey),
              let url = URL(string: raw),
              url.scheme?.lowercased() == "https" else { return }
        activeWebAppURL = url
        activeWebAppTitle = (url.host ?? raw)
            .replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
        isWebAppPresented = UserDefaults.standard.bool(forKey: Self.persistedWebAppPresentedKey)
    }
    public internal(set) var address: String = ""

    /// Every wallet held, and which one is on screen.
    ///
    /// Loaded lazily: reading them needs the phrase, and the phrase needs a
    /// biometric prompt, so this stays empty until the wallets screen asks.
    public internal(set) var wallets: [WalletStore.Entry] = []
    public internal(set) var selected = 0

    /// The name the current wallet was created under. What the top bar says.
    public internal(set) var walletName: String = "Wallet 1"

    /// Which reads have landed for what is on screen. A figure whose read has
    /// not shows "…" (`Loading`), never the zero it starts at: a zero that is
    /// really "not loaded yet" is the one wrong answer a wallet must never
    /// give. A read that fails leaves the last figure, or "…" if there is none.
    public enum Part: Hashable, Sendable {
        // This wallet's: dropped on a switch.
        case balances, delegations, unbondings, rewards, lpQueue
        // Its private side: dropped with it.
        case privacy, groundworks, personal, retired
        // The chain's: kept across a switch.
        case pools, dexParams, bonded, validators
    }
    public internal(set) var loaded: Set<Part> = []
    public func has(_ part: Part) -> Bool { loaded.contains(part) }
    static let walletParts: Set<Part> = [.balances, .delegations, .unbondings, .rewards, .lpQueue]
    static let privacyParts: Set<Part> = [.privacy, .groundworks, .personal, .retired]

    /// Balances by denom, in base units.
    public internal(set) var balances: [String: BigInt] = [:]
    /// This wallet's private side: notes, registration, private actions.
    /// Built from the selected wallet's mnemonic when it is unlocked or
    /// switched to, and dropped on lock. Nil while locked.
    public internal(set) var privacy: PrivacyWallet?
    /// Shielded balances by denom (uerth, uanml, derth/<valoper>, ...), spendable notes only.
    public internal(set) var shielded: [String: UInt64] = [:]
    public internal(set) var shieldedAddress: String = ""
    public internal(set) var identityStatus: WalletSync.IdentityStatus = .none
    /// When ANML can next be claimed: 0 for now, nil without a live registration.
    public internal(set) var claimOpensAt: Int64?
    /// What a claim now takes (unclaimed days up to a week, and which msg); nil when unknown.
    public internal(set) var claimOutlook: PrivacyWallet.ClaimOutlook?
    /// The block the private side is synced to (0: not yet), and the chain's
    /// latest as last read (0: unknown). Shown on the wallet screen: notes
    /// and stake are only as current as the first.
    public internal(set) var syncedHeight: UInt64 = 0
    public internal(set) var chainHeight: UInt64 = 0
    /// Why the last privacy sync failed, if it did.
    public internal(set) var privacySyncError: String?
    /// Spendable note counts per denom with more than one note.
    public internal(set) var mergeable: [String: Int] = [:]
    /// The most shielded ERTH one unshield can spend, fee included: its
    /// largest max_actions_per_bundle notes. Under `shieldedErth` only when
    /// the notes are spread over more than that.
    public internal(set) var unshieldableErth: UInt64 = 0
    /// This wallet's Groundworks votes (the chain's votes under our notes' tags).
    public internal(set) var groundworksVotes: [PrivacyWallet.GroundworksVoteView] = []
    /// This wallet's private stake per validator: what may move now, what waits for its window, each vintage apart.
    public internal(set) var stakeHoldings: [PrivacyWallet.StakeHolding] = []
    /// Retired stake: what withdrawing each retired vintage pays and when (Query/VintageBooks, read whole; `.retired` once read).
    public internal(set) var retiredStake: [PrivacyWallet.WithdrawQuote] = []
    /// The chain's label window as last read (0: never): how long moved stake stays put.
    public internal(set) var labelWindowSeconds: UInt64 = 0
    /// Live rate_v (ERTH per derth) of every validator with a book, from the
    /// validator list (read whole, so no read names which ones this wallet
    /// holds). Missing until the first read lands.
    public internal(set) var derthRates: [String: Decimal] = [:]
    /// R: how long a caretaker split counts after it is cast (default 365 days).
    public internal(set) var leaseSeconds: Int64 = 365 * 86_400
    /// registration_validity_seconds: a registration lapses this long after its block time.
    public internal(set) var registrationValiditySeconds: Int64 = 365 * 86_400
    /// What the person should know about their node (NodeSettings.notice): it awaits its check, or failed one.
    public internal(set) var nodeNotice: String?
    /// handle_lease_seconds: a handle's lease from each renewal.
    public internal(set) var handleLeaseSeconds: Int64 = Handles.defaultLeaseSeconds
    /// This identity's handle ("" for none), its directory entry, and whether it moved one away.
    public internal(set) var handle: String = ""
    public internal(set) var handleEntry: HandleEntry?
    public internal(set) var handleMovedOut = false
    /// Why the handle directory could not be read, if it could not.
    public internal(set) var handleDirectoryError: String?
    /// The caretaker split's expiry (0: none) and whether it moved away.
    public internal(set) var caretakerExpiresAt: Int64 = 0
    public internal(set) var caretakerMovedOut = false
    /// This identity replaced another at this time (0: a fresh passport).
    public internal(set) var predecessorAt: UInt64 = 0
    /// What is due (a claim, a renewal): reminders, never actions taken unasked.
    public internal(set) var reminders: [Reminders.Reminder] = []
    /// Non-free directory entries naming this wallet's address.
    public internal(set) var addressedHandles: [HandleEntry] = []
    /// The split is held but was restored without its options.
    public internal(set) var caretakerSplitUnknown = false
    /// This wallet's caretaker split, cast anonymously and kept by the wallet (option id → percent).
    public internal(set) var caretakerSplit: [UInt64: UInt64] = [:]
    /// Registered here before and not live now: Identity offers a renewal, not a first registration.
    public internal(set) var registeredBefore = false
    /// Moves away from this identity not yet confirmed or not yet recorded in the new wallet, and moves to it
    /// the chain has not confirmed.
    public internal(set) var outgoingMoves: [PendingMove] = []
    public internal(set) var incomingMoves: [PendingMove] = []
    /// Undelegations waiting for their payout, from this wallet's own record (nothing asked of the chain).
    public internal(set) var pendingUnbonds: [PendingUnbond] = []

    /// Recent transactions, nil until the first load lands.
    ///
    /// The distinction matters: a zero that is really "not loaded yet" is the
    /// one wrong answer a wallet must never give, so the list shows
    /// placeholders while this is nil rather than "nothing yet".
    var activity: [ActivityEntry]?
    /// The public half of `activity` (txs this wallet signed, looked up by
    /// hash); the private half is read from the sealed store at every publish.
    var publicActivity: [ActivityEntry]?

    public internal(set) var pools: [Dex.Pool] = []
    public internal(set) var swapFeePercent = Decimal(string: "0.3")!
    /// The escrow a withdrawal from a pool waits out, in seconds.
    ///
    /// A chain parameter, so it is read rather than assumed — the withdraw
    /// sheet states the wait before anyone commits to it, and a hardcoded
    /// number would quietly become a lie the day the parameter changed.
    public internal(set) var lpUnbondingSeconds: Int64 = 0
    /// Withdrawals from pools waiting out their escrow.
    ///
    /// Between submitting one and it landing there is nothing in the balance to
    /// show for it — the shares have left and the assets have not arrived — so
    /// without this the wait looks like the funds went nowhere.
    public internal(set) var lpUnbondings: [Dex.Unbonding] = []
    /// Bonded validators, from the validator list (Query/Validators).
    public internal(set) var validators: [Staking.Validator] = []
    /// Bonded validators taking stake now: what the stake and move pickers
    /// offer (a jailed or tombstoned one, or a book settling, the chain refuses).
    public internal(set) var stakeTargets: [String] = []
    /// Every validator's moniker and commission, whatever its status (the list's).
    public internal(set) var validatorNames: [String: (moniker: String, commission: Double)] = [:]
    public internal(set) var delegations: [Staking.Delegation] = []
    public internal(set) var unbondings: [Staking.UnbondingEntry] = []
    public internal(set) var rewards: BigInt = 0
    public internal(set) var totalBonded: BigInt = 0

    /// Whether figures are shown or masked.
    ///
    /// Shoulder-surfing is the reason it exists, and the state is deliberately
    /// not persisted: unhiding is a decision about the room you are in, not a
    /// setting.
    /// Which tab is showing.
    ///
    /// On the model rather than in the tab view because screens need to send
    /// you elsewhere — the home screen's Earn card is a link to a tab, and a
    /// card that cannot reach the selection is a button that does nothing.
    public var tab: Tab = .wallet
    /// Where in Govern a reminder asked to go; GovernScreen opens it and clears it.
    public var governLink: GovernLink?
    public enum GovernLink: Equatable, Sendable { case caretaker, groundworks }

    public internal(set) var balancesVisible = true

    public internal(set) var refreshing = false
    /// The last query failure, if the most recent refresh did not complete.
    public internal(set) var lastError: String?

    /// Unified Govern state (Caretaker, Groundworks, Proposals) owned directly
    /// by AppModel so Govern opens instantaneously without re-fetching on tap.
    let streams = StreamsModel()
    /// Chain staking unbonding period (seconds), shared across Earn & Wallet.
    public internal(set) var stakingUnbondingSeconds: Int64?
    /// Active optimistic transaction effects applied immediately after broadcast
    /// and reconciled automatically once the tx's block lands.
    public internal(set) var optimisticEffects: [OptimisticEffect] = []

    /// The unlock secret, held only while the app is unlocked.
    ///
    /// Signing decrypts the vault again with it rather than using `wallets`.
    /// Unlike Android, `wallets` does keep every phrase resident for the
    /// session (the wallet list, a switch's target keys and the private side
    /// read them); either way the secret alone opens the vault, so what bounds
    /// the exposure is how soon the session ends: locking drops both, on
    /// device lock and before the app is suspended in the background
    /// (`scenePhaseChanged`).
    var sessionPin: String?

    /// Guards against a second unlock starting while one is in flight.
    ///
    /// Both entry points raise a system prompt, and both are reachable more
    /// than once — a re-run `task`, a second tap, a re-created view. Without
    /// this the user gets two prompts stacked, and answering the first leaves
    /// the second on screen.
    var unlocking = false

    /// When `refreshMoveDeadline` last read each drawn suggestion's offer (in memory: once per launch at least).
    @ObservationIgnored var deadlineReadAt: [String: Int64] = [:]

    /// When the scene last went to the background, if it is there now.
    ///
    /// A continuous clock rather than `Date`: wall time can be wound back in
    /// Settings, and this one keeps counting while the device sleeps.
    var backgroundedAt: ContinuousClock.Instant?

    /// How long the app may sit in the background before it locks.
    ///
    /// Measured from `.background`, not `.inactive`. The Face ID prompt and the
    /// NFC reader sheet both take the scene only as far as `.inactive`, so
    /// neither starts this clock — and a minute is generous for anything that
    /// does, such as a trip to the Mail app for a code.
    static let backgroundGrace: Duration = .seconds(60)

    /// Set when the biometric secret turned out to be gone because the
    /// enrolled faces or fingers changed.
    ///
    /// The unlock screen needs to tell this apart from a wrong PIN or a
    /// cancelled prompt: it is permanent, and the only way forward is the
    /// recovery phrase.
    public internal(set) var biometricsInvalidated = false

    /// How this wallet is opened. Not a secret, so it lives in defaults —
    /// knowing that a wallet unlocks biometrically does not help anyone open it.
    public internal(set) var method: WalletStore.Method =
        WalletStore.Method(rawValue: UserDefaults.standard.string(forKey: "unlockMethod") ?? "")
            ?? .pin

    public let client: EarthClient
    public let store: WalletStore

    public init(client: EarthClient = EarthClient(), store: WalletStore = WalletStore()) {
        self.client = client
        self.store = store
    }


    var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    var backgroundLock: Task<Void, Never>?
    var deviceLockObserver: NSObjectProtocol?
    var protectedDataObserver: NSObjectProtocol?


    /// The LP-rewards option's share of the capital stream, which is half of
    /// what a pool pays. Nil until read.
    public var lpOptionShare: Double?


    // MARK: - chain

    /// Everything the tabs need, in one pass.
    ///
    /// Concurrently, because the LCD serves each of these from a different
    /// module and serially this is the difference between a tab that appears
    /// and a tab that populates.
    ///
    /// Latest wins: a call while one is in flight cancels it and starts again,
    /// and every caller waits for the one that finishes. Results from a pass
    /// started for another wallet (or before a lock) are dropped, never shown
    /// under this one's address.
    public func refresh() async {
        refreshTask?.cancel()
        refreshTask = Task { await load() }
        refreshing = true
        defer { if refreshTask == nil { refreshing = false } }
        while let t = refreshTask {
            await t.value
            if refreshTask == t { refreshTask = nil; break }
        }
    }

    @ObservationIgnored var refreshTask: Task<Void, Never>?

    /// Bumped whenever the selected wallet changes or the session ends: what
    /// a pass started before then must not write.
    @ObservationIgnored var generation = 0

    /// Bumped each time fresh chain data lands. Screens that load their own
    /// reads (`.task(id: model.dataVersion)`) reload on it, so a tx, a pull or
    /// a return to the app reaches them without each wiring its own refresh.
    public internal(set) var dataVersion = 0

    /// After a tx this wallet sent: waits for its block (`height`, else
    /// looked up by `hash`, which may still be landing), then for the private
    /// side to have synced through it, then refreshes everything. Without the
    /// wait a refresh lands between the block and the indexer serving it, and
    /// shows the spent notes gone and their change not yet back.
    public func afterTx(hash: String?, height: UInt64? = nil) async {
        let gen = generation
        var h = height
        if h == nil, let hash, !hash.isEmpty { h = await txHeight(hash) }
        if let h, gen == generation, let w = privacy {
            let caughtUp = await w.catchUp(height: h)
            // What the tx minted shows now, not after the public reads below.
            if gen == generation, w === privacy {
                publishPrivacy()
                // Clear optimistic shielded deltas as soon as the synced store
                // contains the tx's block, so balances are never double-counted
                // while public reads finish in `refresh()`.
                if caughtUp { reconcileOptimisticShielded(hash: hash) }
            }
        }
        guard gen == generation else { return }
        // A handle tx changes the directory the cache holds for ten minutes.
        await invalidateHandles()
        await refresh()
        reconcileOptimistic(hash: hash)
    }

    /// The block `hash` landed in, polled for up to three minutes: an
    /// unconfirmed tx can still land after the confirm's own wait gave up.
    func txHeight(_ hash: String) async -> UInt64? {
        for i in 0 ..< 60 {
            if let j = try? await client.rest.get("/cosmos/tx/v1beta1/txs/\(hash)"),
               let h = j.tx_response.height.string.flatMap(UInt64.init), h > 0 {
                return h
            }
            if i < 59 { try? await Task.sleep(for: .seconds(3)) }
        }
        return nil
    }

    /// Progressive streaming refresh: every independent chain read writes to
    /// `@Observable` the instant it arrives instead of blocking behind the
    /// slowest query or full privacy sync.
    func load() async {
        guard !address.isEmpty else { return }
        let gen = generation, address = self.address
        let current = { [unowned self] in !Task.isCancelled && gen == self.generation && address == self.address }
        let client = self.client

        await withTaskGroup(of: Void.self) { group in
            // 1. Reachability probe
            group.addTask { @MainActor in
                let err = await self.probe()
                guard current() else { return }
                self.lastError = err
            }

            // 2. Public balances (lands first — ~150ms)
            group.addTask { @MainActor in
                if let b = try? await client.fetchBalances(address), current() {
                    self.balances = b.compactMapValues { BigInt($0) }
                    self.loaded.insert(.balances)
                    self.dataVersion &+= 1
                }
            }

            // 3. Privacy sync (streams independently without blocking public UI)
            group.addTask { @MainActor in
                await self.syncPrivacy()
                guard current() else { return }
                self.streams.syncPrivateSplits(model: self)
                self.dataVersion &+= 1
            }

            // 4. Pools & DEX params
            group.addTask { @MainActor in
                async let p = try? client.fetchPools()
                async let d = try? client.fetchDexParams()
                let (pools, dex) = await (p, d)
                guard current() else { return }
                if let pools { self.pools = pools; self.loaded.insert(.pools) }
                if let dex {
                    self.swapFeePercent = Decimal(string: dex.swapFeePercent) ?? self.swapFeePercent
                    self.lpUnbondingSeconds = dex.lpUnbondingSeconds
                    self.loaded.insert(.dexParams)
                }
                self.dataVersion &+= 1
            }

            // 5. Validators + total bonded + staking timing
            group.addTask { @MainActor in
                async let v = try? PrivacyQueries(rest: client.rest).validators()
                async let b = try? client.fetchTotalBonded()
                async let timing = try? PrivacyQueries(rest: client.rest).stakingTiming()
                let (validators, bonded, st) = await (v, b, timing)
                guard current() else { return }
                self.applyValidatorList(validators ?? PrivacyQueries.cachedValidators)
                if let bonded { self.totalBonded = BigInt(bonded) ?? 0; self.loaded.insert(.bonded) }
                if let st { self.stakingUnbondingSeconds = st.unbondingSeconds }
                self.dataVersion &+= 1
            }

            // 6. Account staking / LP unbondings / rewards
            group.addTask { @MainActor in
                async let q = try? client.fetchUnbondings(address)
                async let d = try? client.fetchDelegations(address)
                async let u = try? client.fetchUnbondingDelegations(address)
                async let r = try? client.fetchTotalRewards(address)
                let (lpQ, del, unb, rew) = await (q, d, u, r)
                guard current() else { return }
                if let lpQ { self.lpUnbondings = lpQ; self.loaded.insert(.lpQueue) }
                if let del { self.delegations = del; self.loaded.insert(.delegations) }
                if let unb { self.unbondings = unb; self.loaded.insert(.unbondings) }
                if let rew { self.rewards = BigInt(rew) ?? 0; self.loaded.insert(.rewards) }
                self.dataVersion &+= 1
            }

            // 7. Activity & chain tip height
            group.addTask { @MainActor in
                async let txs = client.transactions(hashes: SentTxLog.standard.hashes(for: address))
                async let status = client.status()
                let (transactions, st) = await (txs, status)
                guard current() else { return }
                self.publicActivity = transactions.compactMap { ActivityEntry(tx: $0, self: address) }
                self.mergeActivity()
                if let h = st?.height, h > 0 { self.chainHeight = UInt64(h) }
                self.dataVersion &+= 1
            }

            // 8. Unified Govern (Caretaker, Groundworks + LP emission share, Proposals)
            group.addTask { @MainActor in
                await self.streams.load(model: self)
                guard current() else { return }
                if let total = Double(self.streams.groundworks.stream.totalWeight), total > 0 {
                    let lp = self.streams.groundworks.stream.options
                        .filter { $0.handler == "lp_rewards" }
                        .compactMap { Double($0.amountAllocated) }
                        .reduce(0, +)
                    self.lpOptionShare = lp / total
                } else if self.streams.groundworks.loaded {
                    self.lpOptionShare = 0
                }
                self.dataVersion &+= 1
                await EarthNotifications.notifyNewProposals(self.streams.proposals)
            }
        }

        guard current() else { return }
        pruneExpiredOptimistic()
        persistCache()
    }

    /// One list: the public rows and the private ones, newest first. Private
    /// txs are never looked up (that would tell the node which are ours):
    /// their rows come from the sealed store and the notes sync found.
    func mergeActivity() {
        guard let pub = publicActivity else { return }
        let priv = privacy?.activity().map { ActivityEntry(private: $0) } ?? []
        activity = ActivityEntry.merge(public: pub, private: priv)
    }

    /// Nil when the chain answered, else what the banner says.
    func probe() async -> String? {
        do {
            _ = try await client.rest.get("/cosmos/base/tendermint/v1beta1/syncing")
            return nil
        } catch {
            return "Cannot reach \(client.rest.lcd.host ?? "the chain"). Showing the last known state."
        }
    }


    public func loadLPShare() async {
        guard let stream = try? await client.fetchStream(.groundworks) else { return }
        guard let total = Double(stream.totalWeight), total > 0 else { lpOptionShare = 0; return }
        // Matched on the handler rather than the description: a rename in
        // governance should not silently detach the APR from its source.
        let lp = stream.options
            .filter { $0.handler == "lp_rewards" }
            .compactMap { Double($0.amountAllocated) }
            .reduce(0, +)
        lpOptionShare = lp / total
    }

    /// What the unavailable screen says.
    func unavailableReason(_ error: Swift.Error) -> String {
        if case WalletStore.Error.noDeviceLock = error {
            return "Set a device passcode to use Earth Wallet. Your recovery phrase is stored behind it, and without one there is nothing to protect it with."
        }
        return describe(error)
    }

    /// Back to the start, for the unavailable screen's retry.
    public func retryLaunch() {
        phase = .launching
    }

    func describe(_ error: Swift.Error) -> String {
        switch error {
        case WalletStore.Error.authenticationFailed: "Authentication failed."
        case WalletStore.Error.notFound: "No wallet on this device."
        case WalletStore.Error.noDeviceLock:
            "Set a passcode on this device first. Your recovery phrase is stored behind it, and without one there is nothing to protect it with."
        case WalletStore.Error.invalidMnemonic: "That is not a valid recovery phrase."
        case WalletStore.Error.biometricsInvalidated:
            // Not a PIN fallback on a two-factor wallet: the vault is sealed
            // under PIN and prompt together, so the PIN alone opens nothing.
            // Android's UnlockGate says the same thing for the same reason.
            "\(WalletStore.biometryName) changed since this wallet was set up — a face or fingerprint was added or removed — so it can no longer open it. Restore the wallet from its recovery phrase."
        case WalletStore.Error.wrongPin: "Incorrect PIN."
        case WalletStore.Error.corrupt: "The stored wallet could not be read."
        // errSecMissingEntitlement: a build without Keychain access (an
        // unsigned simulator build) cannot hold a vault at all.
        case WalletStore.Error.keychain(-34018):
            "This build has no Keychain access, so it cannot store a wallet. Install a signed build."
        case let WalletStore.Error.keychain(status): "The Keychain refused to store the wallet (status \(status))."
        case _ where ChainErrors.explain(error) != nil: ChainErrors.explain(error)!
        case let EarthClient.Error.rejected(code, log): "Rejected (code \(code)): \(log)"
        case let EarthClient.Error.executionFailed(code, log): "Failed (code \(code)): \(log)"
        case let e as LocalizedError where e.errorDescription != nil: e.errorDescription!
        default: String(describing: error)
        }
    }
}
