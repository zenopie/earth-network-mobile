import BigInt
import Foundation

extension PrivacyWallet {
    // MARK: - personhood

    /// The notes a registration pays and the binding its passport proof
    /// carries. Hold until `register`. Both notes are chain-minted, so each
    /// carries a v2 ciphertext of fresh secrets to our own address; the
    /// binding covers those ciphertexts, so they are written here, before the
    /// passport is proven, and sent exactly as they are. `gas` is the
    /// /gas/register note (its ciphertext is not bound). `referrer`, when the
    /// registrant names one, is a handle, bound into the affiliate field as
    /// H(TAG_AFFILIATE, Bytes(handle)); the chain mints the referrer's half
    /// itself, to the address the handle resolves to.
    public struct RegistrationPrep: Sendable {
        public let anml: NoteOut
        public let erth: NoteOut
        public let gas: NoteOut
        /// The referrer's handle ("" for none).
        public let referrer: String
        public let binding: Fr
        public let idc: Fr
        /// `idc`'s secret: the proof's id_secret witness, which outputs `idc`.
        /// In memory only, like the keys it comes from.
        public let idSecret: Fr
        /// The identity generation registered (`idc` is its): this wallet's next unused one.
        public var generation: Int = 0
    }

    /// The identity this registration was prepared for has been registered
    /// since (a registration of it landed meanwhile, or the chain refused it
    /// as used, personhood 1130). The wallet moved on to its next identity:
    /// prepare again. Nothing was sent.
    public struct IdentityUsed: Swift.Error, LocalizedError, Equatable {
        public init() {}
        public var errorDescription: String? { PrivacyWallet.identityUsedMessage }
    }

    /// Whether an identity of this wallet has been registered before (a
    /// registration landed: its leaf, live or zeroed since, or a record a
    /// restore found). The chain refuses an idc again (1130), so the next
    /// registration uses the next generation (`nextGeneration`): a re-entry
    /// needs no new recovery phrase.
    public func registeredBefore() -> Bool { snapshot.registeredBefore }

    /// The identity generation the next registration (a first one, a re-entry, a fresh identity) proves with.
    public func nextGeneration() -> Int { snapshot.nextGeneration }

    /// The chain refused `prep`'s identity as registered before (1130; the
    /// wallet's records missed it): the next registration uses a later one.
    /// Only on a structured refusal (CheckTx's code and codespace from an
    /// https node, or the gas service's refusal kind), never on an error's
    /// text. The floor stays below the highest recorded generation plus
    /// `WalletSync.generationLookahead`, so a restore's record scan (which
    /// looks that far past what it has found) always reaches the next
    /// registration. Returns whether the wallet moved on. As Android.
    @discardableResult
    public func identityRefused(_ prep: RegistrationPrep) async -> Bool {
        await locked { identityRefusedLocked(generation: prep.generation) }
    }

    /// The same, for a registration known by the idc it named (the gas service's structured refusal of its message).
    @discardableResult
    public func identityRefused(idc: Data) async -> Bool {
        await locked {
            guard let f = try? Fr(bytes: idc) else { return false }
            let top = store.state.nextGeneration()
            guard let g = (0 ... top).first(where: { keys.idc($0) == f }) else { return false }
            return identityRefusedLocked(generation: g)
        }
    }

    func identityRefusedLocked(generation g: Int) -> Bool {
        let cap = min(PrivacyKeys.maxGeneration, store.state.usedThroughRecorded() + WalletSync.generationLookahead)
        let floor = min(g + 1, cap)
        if store.state.generationFloor < floor {
            store.mutate { $0.generationFloor = floor }
            persistNoThrow()
        }
        return store.state.nextGeneration() > g
    }

    /// A refusal that says, in text alone, that the identity of generation
    /// `g` was registered before: a simulate's message, an http node's, the
    /// gas service's without its kind. Text proves nothing, so the floor
    /// stays; a sync finds the record if one of this wallet's registrations
    /// used it. Returns whether the wallet moved on. As Android.
    public func identityRefusedUnconfirmed(generation g: Int) async -> Bool {
        _ = try? await sync()
        return nextGeneration() > g
    }

    /// The same, by the idc the refused registration named.
    public func identityRefusedUnconfirmed(idc: Data) async -> Bool {
        guard let f = try? Fr(bytes: idc), let g = (0 ... nextGeneration()).first(where: { keys.idc($0) == f }) else { return false }
        return await identityRefusedUnconfirmed(generation: g)
    }

    /// The refusal said the identity was used, but neither the chain's code nor this wallet's records confirm it.
    public struct IdentityRefusalUnconfirmed: Swift.Error, LocalizedError, Equatable {
        public init() {}
        public var errorDescription: String? { PrivacyWallet.identityRefusalUnconfirmedMessage }
    }

    /// The chain refused the identity, and the floor is as far as a restore can find.
    public struct IdentitySkipsExhausted: Swift.Error, LocalizedError, Equatable {
        public init() {}
        public var errorDescription: String? { PrivacyWallet.identitySkipsExhaustedMessage }
    }

    /// Text alone said the identity is used: the caller syncs outside the lock, then decides.
    struct TextRefusal: Swift.Error {}

    /// A referrer named by handle, resolved from the directory: the handle and the address it names now.
    public struct Referrer: Sendable, Equatable {
        public let handle: String
        public let address: ShieldedAddress
        public init(handle: String, address: ShieldedAddress) { self.handle = handle; self.address = address }
    }

    public func prepareRegistration(referrer: Referrer?) async throws -> RegistrationPrep {
        try await locked {
            // A fresh identity of this wallet's: the chain registers each idc once.
            let gen = store.state.nextGeneration()
            let anml = try mint("uanml")
            let erth = try mint("uerth")
            let gas = try mint("uerth")
            store.mutate { s in if let rho = gas.note?.rho { s.activity.expect(rho, .gasGrant) } }
            var aff = Fr.zero
            if let r = referrer {
                try require(Handles.valid(r.handle), "\(r.handle) is not a handle")
                try require(r.address.ownerPK != keys.ownerPK, "a registration cannot name its own wallet as its referrer")
                aff = PrivacyHash.affiliateField(handle: r.handle)
            }
            let idc = keys.idc(gen)
            let binding = PrivacyHash.registrationBinding(chainID: chainID, idc: idc, pcAnml: anml.pc, ctAnml: anml.ciphertext, pcErth: erth.pc,
                                                          ctErth: erth.ciphertext, affiliate: aff)
            return RegistrationPrep(anml: anml, erth: erth, gas: gas, referrer: referrer?.handle ?? "",
                                    binding: binding, idc: idc, idSecret: keys.idSecret(gen), generation: gen)
        }
    }

    /// MsgRegister without its fee bundle: what /gas/register checks.
    public func registerMsg(_ prep: RegistrationPrep, proof: Data, publicSignals: [String], signatureAlgorithm: String, dscDer: Data) -> MsgRegisterPrivate {
        MsgRegisterPrivate(fee: nil, proof: proof, publicSignals: publicSignals, signatureAlgorithm: signatureAlgorithm, dscDer: dscDer,
                           idc: prep.idc.bytes, pcAnml: prep.anml.pc.bytes, ciphertextAnml: prep.anml.ciphertext,
                           pcErth: prep.erth.pc.bytes, ciphertextErth: prep.erth.ciphertext,
                           affiliateHandle: prep.referrer)
    }

    /// Broadcasts the registration, its fee paid by a fee bundle (the gas
    /// grant's note, on a first registration) that also carries the
    /// registration record note (PRIVACY_FORMATS.md 6: a value-0 note to
    /// ourselves whose memo lets a wallet restored from the mnemonic find the
    /// leaf), and records the registration as pending before anything else,
    /// then tries to resolve it. `publicSignals` are the passport
    /// proof's: [current_date, address, nullifier, dsc_key, idc].
    public func register(_ prep: RegistrationPrep, proof: Data, publicSignals: [String], signatureAlgorithm: String, dscDer: Data) async throws -> TxResult {
        let mx = await maxActions()
        let skewParam = try? await reads.personhoodParams().currentDateMaxSkewSeconds
        let result: TxResult
        do { result = try await locked {
            try require(publicSignals.count == Self.registerSignals, "a passport proof has \(Self.registerSignals) public signals, not \(publicSignals.count)")
            try require(try PrivateMsgs.decimalField(publicSignals[1]) == prep.binding, "the passport proof is bound to other notes")
            // The proof's idc output is the chain's check that the registrant holds
            // the identity's secret; one proven with another's would be refused.
            try require(try PrivateMsgs.decimalField(publicSignals[Self.idcSignal]) == prep.idc, "the passport proof registers another identity")
            try require(prep.idc == keys.idc(prep.generation), "the registration names another wallet's identity")
            // One of this wallet's that landed since it was prepared: the chain would refuse it (1130).
            if prep.generation < store.state.nextGeneration() { throw IdentityUsed() }
            try require(PrivateMsgs.isCalendarDate(publicSignals[0]), "the passport proof's current_date \(publicSignals[0]) is not a calendar date")
            let base = registerMsg(prep, proof: proof, publicSignals: publicSignals, signatureAlgorithm: signatureAlgorithm, dscDer: dscDer)
            // Before any byte leaves: a registration that fails or is refused
            // is public and may still land while its current_date is in the
            // chain's skew, so this identity counts as possibly registered
            // until then.
            let proofDate = PrivateMsgs.calendarDateUnix(publicSignals[0])!
            let skew = Self.keepSkew(skewParam)
            store.mutate { $0.registrationKeepUntil = max($0.registrationKeepUntil, Handles.satAdd(proofDate, skew)) }
            try store.save()
            let dscKey = try PrivateMsgs.decimalField(publicSignals[3])
            let hint = Self.dscCountry(dscDer)
            // The record's tag names the generation: a restore matches the leaf with its idc.
            let record = try NoteOut.to(keys.address, denom: Self.fee, value: 0,
                                        memo: WalletSync.regMemo(nk: keys.nk, dscKey: dscKey, country: hint, builtAt: UInt64(max(0, now())),
                                                                 generation: prep.generation))
            let pending: (String, UInt64) -> Void = { [self] hash, _ in
                // By hash, the moment the node accepts it; the leaf comes later.
                store.mutate {
                    $0.pendingRegistration = PendingRegistration(
                        txHash: hash, leafIndex: nil, dscKey: dscKey, passportNullifier: publicSignals[2],
                        publicSignals: publicSignals, activatedAt: nil, countryHint: hint, generation: prep.generation)
                }
                persistNoThrow()
            }
            let refused: (String) -> Void = { [self] hash in
                if store.state.pendingRegistration?.txHash == hash { store.mutate { $0.pendingRegistration = nil }; persistNoThrow() }
            }
            let result: TxResult
            do {
                result = try await run(Act(kind: .register, receives: [prep.anml, prep.erth]), accepted: pending, rejected: refused) { fee in
                    Assembled(bundles: [try self.bundle([record], release: [Self.fee: fee], maxActions: mx)]) { bs, _, _ in
                        var m = base
                        m.fee = bs[0]
                        return m
                    }
                }
            } catch {
                // Used before, by the chain's own set (1130, refused in the ante at
                // no cost): the next attempt proves with the next generation. The
                // chain's code, from an https node, moves the floor; text (a
                // simulate's message) only prompts a sync for the record.
                // Judged by the node that answered, not the one in use now.
                if Self.identityRefusal(error), let r = error as? UnsignedTx.TxRejected, chainCodesTrusted(r.lcd) {
                    if identityRefusedLocked(generation: prep.generation) { throw IdentityUsed() }
                    throw IdentitySkipsExhausted()
                }
                if Self.identityRefusalText(error) { throw TextRefusal() }
                throw error
            }
            try recordPendingLocked(result)
            // A switch: the move suggestion is drawn now, so its reminder comes
            // even if Identity is never opened.
            if result.attr("register", "switched") == "true" {
                store.mutate { $0.activity.update(result.hash) { $0.kind = .switchIdentity } }
                persistNoThrow()
            }
            if result.attr("register", "switched") == "true", let leaf = result.attr("register", "leaf_index").flatMap(Int64.init) {
                drawMoveSuggestion(leaf: leaf, activatedAt: result.time, generation: prep.generation)
            }
            return result
        } } catch is TextRefusal {
            // The sync takes the lock, so it runs here, after it.
            if await identityRefusedUnconfirmed(generation: prep.generation) { throw IdentityUsed() }
            throw IdentityRefusalUnconfirmed()
        }
        _ = try? await sync()
        return result
    }

    /// Fills the pending registration from its committed tx: the leaf index
    /// from its register event, activated_at its block time. Every later
    /// sync retries until the leaf is in the local identity tree and matches.
    func recordPendingLocked(_ result: TxResult) throws {
        guard let index = result.attr("register", "leaf_index").flatMap(UInt64.init) else {
            throw PrivacyError("registration tx \(result.hash) has no leaf_index")
        }
        guard var p = store.state.pendingRegistration, p.txHash == result.hash else { return }
        p.leafIndex = index; p.activatedAt = UInt64(max(0, result.time)); p.failure = nil
        let updated = p
        store.mutate { $0.pendingRegistration = updated }
        try store.save()
    }

    /// The ISO alpha-2 of the DSC's issuer (C=): the wallet's guess at the
    /// country the chain records for the registration (the verifying CSCA's).
    /// "" when unparsable.
    public static func dscCountry(_ dscDer: Data) -> String {
        guard let c = try? Certificate.issuerCountry(der: dscDer) else { return "" }
        let u = c.uppercased()
        return u.utf8.count == 2 && u.utf8.allSatisfy({ (0x41 ... 0x5a).contains($0) }) ? u : ""
    }

    /// Every ANML owed: the unclaimed days from the one after the last
    /// claimed through today, up to a week, in one MsgClaimAnmlDays with one
    /// claim proof. A chain before v1.4.0 (LeaseBounds without
    /// claim_earliest_day) takes today's alone, as `claimAnmlDay`. Today is
    /// the chain's (LeaseBounds' block time), the day the run must end on.
    ///
    /// Claims are always a run ending today, so the last claimed day is all
    /// the wallet needs. A day this wallet does not know was claimed (a
    /// restored wallet, a claim by an older app) is refused before the tx
    /// reaches any mempool (1131 at simulate or CheckTx, naming the day); the
    /// run is laid out again after it, within this one confirmed action. Only
    /// then: a tx the node took has spent its fee, and its outcome is final.
    /// The named day is not recorded (the node's word alone); the run that
    /// lands records what it claimed. Ports PrivacyWallet.kt.
    public func claimAnml() async throws -> TxResult {
        let lb = try await leaseBounds()
        if lb.claimEarliestDay <= 0 { return try await claimAnmlDay() }
        guard lb.blockTime >= 0 else { throw PrivacyError("the node's block time is negative") }
        let day = UInt64(lb.blockTime) / UInt64(Self.secondsPerDay)
        let earliest = UInt64(lb.claimEarliestDay)
        let mx = await maxActions()
        var after: UInt64?
        // A run is at most claimWindowDays days, so a pass more than that has
        // always found the run's start or that today is claimed.
        for _ in 0 ... Self.claimWindowDays {
            let attempt = Attempt()
            do {
                return try await locked {
                    guard let first = try claimRunStart(earliest: earliest, day: day, after: after) else {
                        throw PrivacyError("today's ANML is already claimed")
                    }
                    attempt.first = first
                    return try await claimAnmlDaysLocked(first: first, day: day, mx: mx, attempt: attempt)
                }
            } catch {
                guard !attempt.submitted, let first = attempt.first, let named = Self.claimedDay(in: error), named >= first, named <= day else { throw error }
                after = named
                if named == day { chainClaimedDay.value = day }
            }
        }
        throw PrivacyError("the chain keeps naming claimed days; sync, then try again")
    }

    /// One claim attempt: its run's first day, and whether the node took its
    /// tx into a mempool (its fee is spent from then on).
    final class Attempt: @unchecked Sendable {
        var first: UInt64?
        var submitted = false
    }

    /// The first day of the run a claim through `day` takes, or nil when
    /// there is none: after the last day claimed (and `after`, a day the chain
    /// named), no earlier than `earliest`, six days before `day` or the first
    /// day this identity may claim.

    func claimRunStart(earliest: UInt64, day: UInt64, after: UInt64? = nil) throws -> UInt64? {
        let after = [after, chainClaimedDay.value].compactMap { $0 }.max()
        return try Self.claimRunStart(earliest: earliest, day: day, after: after, activatedAt: try identity().activatedAt,
                               claimed: store.state.claimedDays, now: now())
    }

    /// claimRunStart over a given identity and claimed days (the store's,
    /// under the lock, or a snapshot's). Throws NotYet when the identity's
    /// first claim is still ahead.
    static func claimRunStart(earliest: UInt64, day: UInt64, after: UInt64?, activatedAt: UInt64, claimed: Set<UInt64>, now: Int64) throws -> UInt64? {
        guard let eligible = claimEligibleDay(activatedAt: activatedAt) else { return nil }
        if eligible > day {
            throw NotYet(waitSeconds: max(0, Int64(clamping: eligible) &* secondsPerDay &- now))
        }
        let window = day >= UInt64(claimWindowDays - 1) ? day - UInt64(claimWindowDays - 1) : 0
        let last = [claimed.max(), after].compactMap { $0 }.max()
        let first = max(earliest, window, eligible, last.map { $0 + 1 } ?? 0)
        return first <= day ? first : nil
    }

    func claimAnmlDaysLocked(first: UInt64, day: UInt64, mx: Int, attempt: Attempt) async throws -> TxResult {
        try require(first >= 2 && first <= day && day - first < UInt64(Self.claimWindowDays), "a claim takes 1 to \(Self.claimWindowDays) days")
        // Chain-minted: a v2 ciphertext, opened against the mint's public amount (one ANML a day).
        let anml = try mint("uanml")
        // One bound for the run: strictly before the day before first_day began.
        let maxActivation = (first - 1) * UInt64(Self.secondsPerDay) - 1
        let id = try identity()
        if id.activatedAt > maxActivation { throw NotYet(waitSeconds: Int64(clamping: id.activatedAt - maxActivation)) }
        let tree = store.identityTree
        let path = tree.path(id.leafIndex)
        let root = tree.root()
        let idSecret = keys.idSecret(store.state.generation)
        let scopes = (first ... day).map { PrivacyHash.claimScope(day: $0) }
        let spec = try ClaimWitnessSpec { signal in
            try ClaimWitness(idSecret: idSecret, dscKey: id.dscKey, country: id.country, activatedAt: id.activatedAt, predecessorAt: id.predecessorAt,
                             leafIndex: id.leafIndex, siblings: path, root: root, scopes: scopes, signal: signal, maxActivation: maxActivation)
        }
        // accepted runs as the notes are marked, before the broadcast;
        // rejected undoes it when CheckTx refused the tx (no mempool, no fee).
        let r = try await run(Act(kind: .claimAnml, receives: [anml]), accepted: { _, _ in attempt.submitted = true },
                              rejected: { _ in attempt.submitted = false }) { fee in
            Assembled(bundles: [try self.feeBundle(fee, maxActions: mx)], claim: spec) { bs, _, _ in
                MsgClaimAnmlDays(fee: bs[0], claim: ClaimProof(proof: Data(), root: Data(), nullifiers: []), firstDay: first, day: day,
                                 pc: anml.pc.bytes, ciphertext: anml.ciphertext)
            }
        }
        store.mutate { s in for d in first ... day { s.claimedDays.insert(d) } }
        try store.save()
        return r
    }

    /// What a claim now would take: `days` (0 when nothing is owed yet), as
    /// `run` (MsgClaimAnmlDays) or today's MsgClaimAnml.
    public struct ClaimOutlook: Sendable, Equatable {
        public let days: Int
        public let run: Bool
    }

    /// What `claimAnml` would take now, or nil without a live registration.
    /// Asks the chain (LeaseBounds) only when a claim is open.
    public func claimOutlook(bounds: PrivacyReads.LeaseBounds? = nil) async throws -> ClaimOutlook? {
        guard let opens = claimOpensAt() else { return nil }
        if opens != 0 { return ClaimOutlook(days: 0, run: false) }
        let lb: PrivacyReads.LeaseBounds
        if let bounds { lb = bounds } else { lb = try await leaseBounds() }
        if lb.claimEarliestDay <= 0 { return ClaimOutlook(days: 1, run: false) }
        guard lb.blockTime >= 0 else { return nil }
        let day = UInt64(lb.blockTime) / UInt64(Self.secondsPerDay)
        // From the snapshot: no wait behind a sync or a tx in flight.
        let snap = snapshot
        guard let id = snap.identity else { return nil }
        let first = try? Self.claimRunStart(earliest: UInt64(lb.claimEarliestDay), day: day, after: chainClaimedDay.value, activatedAt: id.activatedAt,
                                            claimed: snap.claimedDays, now: now())
        guard let first = first ?? nil else { return ClaimOutlook(days: 0, run: true) }
        return ClaimOutlook(days: Int(day - first + 1), run: true)
    }

    /// x/personhood ClaimWindowDays: the most days one claim takes (circuits/claim's slots).
    public static let claimWindowDays = 7

    /// The first day an identity activated at `activatedAt` may claim: a
    /// claim for day d needs activated_at <= (d - 1) * 86400, so a fresh
    /// registration first claims on the day after next. nil past any day.
    public static func claimEligibleDay(activatedAt: UInt64) -> UInt64? {
        let d = UInt64(secondsPerDay)
        let (r, o) = (activatedAt / d).addingReportingOverflow(2)
        return o ? nil : r
    }

    /// The day a refusal of a claim run names as claimed already
    /// (x/personhood ErrDayClaimed, 1131: "day <N>: a day in this claim has
    /// already been claimed"). Simulate answers with the error's text, not its code.
    public static func claimedDay(in e: Swift.Error) -> UInt64? {
        var text = "\(e) \(e.localizedDescription)"
        if let r = e as? UnsignedTx.TxRejected {
            // A CheckTx refusal carries its code: only ErrDayClaimed's names a claimed day.
            guard r.code == dayClaimed, r.codespace == identityUsedCodespace else { return nil }
            text += " " + r.log
        }
        let ns = text as NSString
        guard let m = claimedDayPattern.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return UInt64(ns.substring(with: m.range(at: 1)))
    }

    /// x/personhood ErrDayClaimed.
    public static let dayClaimed = 1131

    static let claimedDayPattern = try! NSRegularExpression(pattern: "day (\\d+): a day in this claim has already been claimed")

    /// Today's ANML, as MsgClaimAnml: only on a chain before v1.4.0, which
    /// retired it. Opens once the identity was activated before yesterday began.
    public func claimAnmlDay(day: UInt64? = nil) async throws -> TxResult {
        let mx = await maxActions()
        return try await locked {
            let day = day ?? today()
            // Day 0 has no day before it: (day - 1) would underflow.
            try require(day >= 1, "no claim day before day 1")
            // Chain-minted: a v2 ciphertext, opened against the mint's public amount.
            let anml = try mint("uanml")
            // Claims bound the activation only (start of yesterday); the predecessor is no bound.
            let m = try membership(scope: PrivacyHash.claimScope(day: day), excludedDsc: .zero, excludedCountry: .zero,
                                   maxActivation: (day - 1).multipliedReportingOverflow(by: UInt64(Self.secondsPerDay)).partialValue,
                                   maxPredecessor: PrivacyHash.noBound)
            let r = try await run(Act(kind: .claimAnml, receives: [anml])) { fee in
                Assembled(bundles: [try self.feeBundle(fee, maxActions: mx)], membership: m) { bs, _, mem in
                    MsgClaimAnmlPrivate(fee: bs[0], membership: mem!, day: day, pc: anml.pc.bytes, ciphertext: anml.ciphertext)
                }
            }
            store.mutate { _ = $0.claimedDays.insert(day) }
            try store.save()
            return r
        }
    }

    public func claimedToday() -> Bool { snapshot.claimedDays.contains(today()) || chainClaimedDay.value == today() }

    /// When ANML can next be claimed: 0 for now, nil without a live
    /// registration. A claim for day d needs activated_at <= (d - 1) * 86400,
    /// so a fresh registration first claims on the day after next.
    public func claimOpensAt() -> Int64? {
        let snap = snapshot
        guard snap.identityStatus == .live, let id = snap.identity else { return nil }
        // Checked throughout: an activated_at no block can have
        // (sync bounds them; an old store may hold one) has no answer, never a trap.
        guard let eligible = Self.claimEligibleDay(activatedAt: id.activatedAt), eligible <= UInt64(Int64.max) else { return nil }
        let firstDay = Int64(eligible)
        let t = Int64(today())
        let day = max(t + (claimedToday() ? 1 : 0), firstDay)
        let (at, overflow) = day.multipliedReportingOverflow(by: Self.secondsPerDay)
        if overflow { return nil }
        return day == t ? 0 : at
    }

    /// The day every activation bound keeps from now (the largest identity root window).
    public static let activationMargin: Int64 = 86_400

    /// The chain's lease bounds now (Query/LeaseBounds), checked before use:
    /// lease lengths in range, a sane margin, and bounds that are what the
    /// lengths give at its block time. Every max_predecessor below comes from
    /// these lease lengths, never from Params.
    func leaseBounds() async throws -> PrivacyReads.LeaseBounds {
        let lb = try await reads.leaseBounds()
        guard lb.blockTime > 0 else { throw PrivacyError("the node's lease bounds have no block time") }
        _ = try Self.leaseParam(lb.handleLeaseSeconds, "handle lease")
        _ = try Self.leaseParam(lb.caretakerLeaseSeconds, "caretaker lease")
        guard (0 ... Handles.maxAheadSeconds).contains(lb.activationMarginSeconds) else {
            throw PrivacyError("the node's activation margin \(lb.activationMarginSeconds) is out of range")
        }
        guard lb.handleClaimBound == lb.blockTime - lb.handleLeaseSeconds - lb.activationMarginSeconds,
              lb.caretakerCastBound == lb.blockTime - lb.caretakerLeaseSeconds - lb.activationMarginSeconds
        else { throw PrivacyError("the node's lease bounds do not add up") }
        return lb
    }

    /// The max_predecessor a new caretaker split or handle claim names: the
    /// chain needs it strictly below block time - `lease` - the activation
    /// margin, so an identity that replaced another waits until anything its
    /// predecessor could hold there has lapsed. `lease` is the length
    /// LeaseBounds reports (the longest handle lease ever in force; a held
    /// longer caretaker lease after a cut). Rounded down to the hour so it
    /// says nothing about when the tx was made, less a margin for clock skew.
    /// Every wallet names the same bound (a fresh registrant's predecessor_at
    /// 0 meets it), so the proof does not tell a fresh identity from an old one.
    func predecessorBound(_ lb: PrivacyReads.LeaseBounds, lease: Int64) -> UInt64 {
        let bound = Handles.satSub(Handles.satSub(lb.blockTime, lease), Handles.satAdd(lb.activationMarginSeconds, Self.clockMargin))
        return UInt64(max(0, bound / 3600 * 3600))
    }

    /// The max_predecessor for a msg bounded unless the prover holds something
    /// live in its scope, and the wait it implies: the lease bound when this
    /// identity meets it (the chain takes it either way); else no bound when
    /// the wallet believes it holds a live one (`held` true) or cannot tell
    /// (nil), and the chain checks that in its ante, before any fee: a
    /// renewal or refresh of a live one goes through, anything else is
    /// refused at no cost (`boundAttempt` says why, with the wait). Held but
    /// known lapsed (`held` false; a handle in its renewal
    /// period, a split past its expiry) needs the bound like a claim, so
    /// NotYet(`lapsed`) is thrown before anything is sent.
    func leaseStatement(bound: UInt64, held: Bool?, lapsed: NotYet.Lapsed) throws -> (UInt64, Int64?) {
        let id = try identity()
        if id.predecessorAt <= bound { return (bound, nil) }
        let wait = Int64(clamping: id.predecessorAt - bound)
        if held == false { throw NotYet(waitSeconds: wait, lapsed: lapsed) }
        return (PrivacyHash.noBound, wait)
    }

    /// Runs `body`; a chain refusal of its unmet predecessor bound becomes NotYet(notHeld) when `wait` is set.
    func boundAttempt(_ wait: Int64?, _ body: () async throws -> TxResult) async throws -> TxResult {
        guard let wait else { return try await body() }
        do {
            return try await body()
        } catch {
            if "\(error) \(error.localizedDescription)".contains("max_predecessor") { throw NotYet(waitSeconds: wait, notHeld: true) }
            throw error
        }
    }

    /// A value-0 state record note (PRIVACY_FORMATS.md 6) to `to`'s own
    /// address, tagged with its nk for identity `generation`.
    func stateRecord(_ to: PrivacyKeys, _ generation: Int, _ memo: (Fr, Int) -> Data) throws -> NoteOut {
        try NoteOut.to(to.address, denom: Self.fee, value: 0, memo: memo(to.nk, generation))
    }

    static func leaseParam(_ v: Int64, _ name: String) throws -> Int64 {
        try require((1 ... Handles.maxAheadSeconds).contains(v), "the node's \(name) (\(v) s) is out of range")
        return v
    }

    static func weights(_ split: [UInt64: UInt64]) -> [Msg.AllocationWeight] {
        split.sorted { $0.key < $1.key }.map { Msg.AllocationWeight(optionID: $0.key, percent: $0.value) }
    }

    /// When the split of identity generation `g` (default: the one the
    /// wallet acts as) lapses: the chain's expires_at, or its cast time + R. 0 for none.
    public func caretakerExpiresAt(generation g: Int? = nil) async -> Int64 {
        let snap = snapshot
        let t = snap.identities[g ?? snap.generation] ?? IdentitySlot()
        if t.caretakerSplit.isEmpty && !t.caretakerSplitUnknown { return 0 }
        if t.caretakerExpiresAt > 0 { return t.caretakerExpiresAt }
        return Self.caretakerExpiry(t, voteSeconds: try? await reads.personhoodParams().caretakerVoteSeconds)
    }

    /// `t`'s split's lapse: the chain's expires_at, or its cast time plus
    /// `voteSeconds` (nil: unknown). 0 for none.
    static func caretakerExpiry(_ t: IdentitySlot, voteSeconds: Int64?) -> Int64 {
        if t.caretakerSplit.isEmpty && !t.caretakerSplitUnknown { return 0 }
        if t.caretakerExpiresAt > 0 { return t.caretakerExpiresAt }
        guard let r = voteSeconds else { return 0 }
        let (v, o) = t.caretakerCastAt.addingReportingOverflow(r)
        return o ? 0 : v
    }

    /// Whether the split this wallet holds is live at chain time `t`: true, or
    /// false when the chain's own expiry has passed (a lapsed split the sweep
    /// has not reached is not held: refreshing it is a new split, bounded),
    /// nil when it holds none or knows only an estimate.
    func caretakerHeldLive(at t: Int64) async -> Bool? {
        let snap = snapshot
        if snap.caretakerSplit.isEmpty && !snap.caretakerSplitUnknown { return nil }
        let exp = await caretakerExpiresAt()
        if exp > t { return true }
        return snap.caretakerExpiresAt > 0 ? false : nil
    }

    /// Whether this wallet's identity (generation `g`; default the one it acts as) holds a caretaker split the chain still counts (as far as it knows).
    public func caretakerLive(generation g: Int? = nil) async -> Bool {
        let snap = snapshot
        let t = snap.identities[g ?? snap.generation] ?? IdentitySlot()
        if t.caretakerSplit.isEmpty && !t.caretakerSplitUnknown { return false }
        return await caretakerExpiresAt(generation: g) > now()
    }

    /// Casts, refreshes or (empty) clears the caretaker split, option id ->
    /// percent. Nothing refreshes it on its own: it lapses at expires_at
    /// unless its owner casts again (the app reminds them).
    public func setCaretaker(split: [UInt64: UInt64]) async throws -> TxResult {
        let mx = await maxActions()
        // Validated before anything is sent: nothing after the broadcast can trap on it.
        // r0: the lease a cast gets now (Params), for the record's expiry estimate. The
        // bound: LeaseBounds' caretaker lease, which a held longer one keeps after a cut.
        let r0 = try Self.leaseParam(try await reads.personhoodParams().caretakerVoteSeconds, "caretaker lease")
        let lb: PrivacyReads.LeaseBounds? = split.isEmpty ? nil : try await leaseBounds()
        let held = await caretakerHeldLive(at: lb?.blockTime ?? 0)
        return try await locked {
            try require(!store.state.caretakerMovedOut || split.isEmpty, "this identity moved its caretaker vote to another; it cannot cast one again")
            try checkNoMove(PendingMove.caretakerKind)
            var (maxPred, wait): (UInt64, Int64?) = (PrivacyHash.noBound, nil)
            if let lb { (maxPred, wait) = try leaseStatement(bound: predecessorBound(lb, lease: lb.caretakerLeaseSeconds), held: held, lapsed: .caretaker) }
            let m = try membership(scope: PrivacyHash.caretakerScope(), excludedDsc: .zero, excludedCountry: .zero,
                                   maxActivation: PrivacyHash.noBound, maxPredecessor: maxPred)
            let w = Self.weights(split)
            // The state record: what a wallet restored from the mnemonic finds. Its
            // expiry is the wallet's estimate; the chain's own (from the result) replaces it here.
            let estimate = Handles.satAdd(now(), r0)
            let record = try stateRecord(keys, store.state.generation) { nk, g in
                split.isEmpty ? WalletSync.caretakerMemo(nk: nk, kind: WalletSync.recordNone, generation: g)
                    : WalletSync.caretakerMemo(nk: nk, kind: WalletSync.recordHolds, expiresAt: estimate, split: split, generation: g)
            }
            let r = try await boundAttempt(wait) {
                try await run(Act(kind: .caretaker)) { fee in
                    Assembled(bundles: [try self.bundle([record], release: [Self.fee: fee], maxActions: mx)], membership: m) { bs, _, mem in
                        MsgSetCaretaker(fee: bs[0], membership: mem!, percentages: w, maxPredecessor: maxPred)
                    }
                }
            }
            // The node's expires_at only within the lease range; else the block time + R, saturating.
            let limit = Handles.satAdd(now(), Handles.maxAheadSeconds)
            let exp = r.attr("set_caretaker", "expires_at").flatMap(Int64.init).flatMap { $0 > 0 && $0 <= limit ? $0 : nil }
            let at = r.time > 0 ? r.time : now()
            store.mutate {
                $0.caretakerCastAt = now(); $0.caretakerSplit = split; $0.caretakerSplitUnknown = false
                $0.caretakerExpiresAt = split.isEmpty ? 0 : (exp ?? Handles.satAdd(at, r0))
            }
            try store.save()
            return r
        }
    }

    /// The identity that succeeded this one under the same passport, on this
    /// phone: another wallet's keys (derived from its recovery phrase) and its
    /// registration as its own store records it. A move proves knowledge of
    /// both identity secrets, so a wallet whose phrase is lost can move nothing.
    public struct Successor: Sendable {
        public let keys: PrivacyKeys
        public let identity: IdentityRecord
        /// The successor's identity generation (its wallet's PrivacyKeys).
        public let generation: Int
        public init(keys: PrivacyKeys, identity: IdentityRecord, generation: Int = 0) {
            self.keys = keys; self.identity = identity; self.generation = generation
        }
        public var idc: Fr { keys.idc(generation) }
    }

    /// A move cannot be made to that identity (nothing was sent).
    public struct MoveNotPossible: Swift.Error, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// The local trees are behind what a move needs: sync, then try again.
    public struct MoveSyncFirst: Swift.Error, LocalizedError {
        public var errorDescription: String? { "This wallet has not synced the new identity's registration yet: sync, then try again." }
    }

    /// Where the succession leaf H(TAG_SUCC, `idcOld`, `idcNew`) sits in the
    /// local identity tree, or nil. The chain appends it right after the new
    /// identity's leaf (`near`), in the same tx; the rest of the tree is
    /// searched only if it is not there. Local: nothing asked names it.
    public func successionIndex(idcOld: Fr, idcNew: Fr, near: UInt64, nearOnly: Bool = false) async -> UInt64? {
        await locked { successionIndexLocked(idcOld: idcOld, idcNew: idcNew, near: near, nearOnly: nearOnly) }
    }

    func successionIndexLocked(idcOld: Fr, idcNew: Fr, near: UInt64, nearOnly: Bool = false) -> UInt64? {
        let want = PrivacyHash.successionLeaf(idcOld: idcOld, idcNew: idcNew)
        let tree = store.identityTree
        if near < tree.size, tree.leaf(near) == want { return near }
        if nearOnly { return nil }
        var i = tree.size
        while i > 0 { i -= 1; if tree.leaf(i) == want { return i } }
        return nil
    }

    /// The move proof's statement in `scope` from this identity to `to`: the
    /// succession leaf (this identity, `to`) and `to`'s live leaf, both under
    /// the local tree's root (verified at the last sync, so one the chain
    /// recorded; a move goes out within the root window of it).
    func moveStatement(scope: Fr, from: Int, to: Successor) throws -> MoveWitnessSpec {
        let id = to.identity
        let newIdc = to.idc
        let oldIdc = keys.idc(from)
        try require(newIdc != oldIdc, "a move goes to another identity")
        let leaf = PrivacyHash.identityLeaf(idc: newIdc, dscKey: id.dscKey, country: id.country, activatedAt: id.activatedAt, predecessorAt: id.predecessorAt)
        let tree = store.identityTree
        guard id.leafIndex < tree.size else { throw MoveSyncFirst() }
        let at = tree.leaf(id.leafIndex)
        if at.isZero {
            throw MoveNotPossible(message: "the new identity is no longer the passport's live one (it switched again or lapsed): a move goes only to the live successor")
        }
        guard at == leaf else { throw MoveNotPossible(message: "the new wallet's registration record does not match the identity tree; sync it, then try again") }
        guard let si = successionIndexLocked(idcOld: oldIdc, idcNew: newIdc, near: id.leafIndex &+ 1) else {
            throw MoveNotPossible(message: "that identity did not directly succeed this one under this passport: a move goes only to the identity the passport registered next")
        }
        let root = tree.root()
        let sp = tree.path(si)
        let lp = tree.path(id.leafIndex)
        let oldSecret = keys.idSecret(from)
        let newSecret = to.keys.idSecret(to.generation)
        return try MoveWitnessSpec { signal in
            try MoveWitness(oldSecret: oldSecret, newSecret: newSecret, successionIndex: si, successionSiblings: sp, dscKey: id.dscKey,
                            country: id.country, activatedAt: id.activatedAt, predecessorAt: id.predecessorAt, leafIndex: id.leafIndex,
                            siblings: lp, root: root, scope: scope, signal: signal)
        }
    }

    /// Hands the live caretaker split (and its expiry) to `to`, the identity
    /// that succeeded this one under the same passport, once its registration
    /// has landed and while it is still the passport's live one: how a switch
    /// keeps its vote. This wallet pays the fee. This identity may never cast
    /// one again (ErrCaretakerMovedOut, 1126).
    public func moveCaretaker(to: Successor, recorder: MoveRecorder? = nil) async throws -> TxResult {
        try await moveCaretaker(from: nil, to: to, recorder: recorder)
    }

    /// Moves the caretaker split of this wallet's earlier identity `from` (a
    /// lapse, then a re-entry; or a fresh identity) to the one it acts as
    /// now: one phrase holds both secrets. Paid from this wallet's ERTH.
    public func moveCaretakerWithin(from: Int) async throws -> TxResult {
        try await moveCaretaker(from: from, to: nil, recorder: nil)
    }

    func moveCaretaker(from f: Int?, to t: Successor?, recorder rc: MoveRecorder?) async throws -> TxResult {
        let mx = await maxActions()
        // Read before the lock (a query); the split itself is read under it.
        let voteSeconds = try? await reads.personhoodParams().caretakerVoteSeconds
        return try await locked {
            // The source generation, its liveness and expiry under the wallet's
            // lock, as moveHandle: a sync between them cannot move `generation`.
            let from = f ?? store.state.generation
            let st = store.state.slot(from)
            let exp = Self.caretakerExpiry(st, voteSeconds: voteSeconds)
            let live = (!st.caretakerSplit.isEmpty || st.caretakerSplitUnknown) && exp > now()
            let to = try t ?? selfSuccessorLocked(from: from)
            let recorder = f == nil ? rc : withinRecorder()
            try require(live, "this identity holds no live caretaker vote to move")
            try checkNoMove(PendingMove.caretakerKind, generation: from)
            let move = PendingMove(kind: PendingMove.caretakerKind, txHash: "", timeoutHeight: 0, incoming: false, split: st.caretakerSplit,
                                   splitUnknown: st.caretakerSplitUnknown, expiresAt: exp, target: recorder?.targetID ?? "")
            // State records: moved out for this identity, held (split, expiry) for the new one.
            let outs = [
                try stateRecord(keys, from) { WalletSync.caretakerMemo(nk: $0, kind: WalletSync.recordMovedOut, generation: $1) },
                try stateRecord(to.keys, to.generation) {
                    WalletSync.caretakerMemo(nk: $0, kind: WalletSync.recordHolds, expiresAt: move.expiresAt, split: move.splitUnknown ? [:] : move.split,
                                             generation: $1)
                },
            ]
            let mv = try moveStatement(scope: PrivacyHash.caretakerScope(), from: from, to: to)
            let placeholder = MoveProof(proof: Data(), root: Data(), oldNullifier: Data(), newNullifier: Data())
            let r = try await moveRun(move, recorder, generation: from) { fee in
                Assembled(bundles: [try self.bundle(outs, release: [Self.fee: fee], maxActions: mx)], move: mv) { bs, _, _ in
                    MsgMoveCaretaker(fee: bs[0], move: placeholder)
                }
            }
            confirmMove(r.hash)
            try store.save()
            return r
        }
    }

    /// Writes a move into the new identity's wallet: before the
    /// broadcast, as pending, so neither a lost answer nor a killed app can
    /// strand what moved; undone only on a definite refusal. `targetID` is
    /// that wallet's store id.
    public protocol MoveRecorder: Sendable {
        var targetID: String { get }
        func record(_ move: PendingMove) throws
        func rollback(_ move: PendingMove) throws
        /// Why the target cannot take `move` (`targetRefusal`), or nil.
        func refusal(_ move: PendingMove) -> String?
    }

    /// Why a target wallet cannot take a move of `kind`:
    /// its identity moved one away already (the chain refuses that owner),
    /// or it holds one of its own (a handle; a live caretaker split) that the
    /// move would overwrite here. Nil: it can.
    public static func targetRefusal(_ s: PrivacyState, kind: String, now: Int64) -> String? { targetRefusal(s.current, kind: kind, now: now) }

    public static func targetRefusal(_ s: IdentitySlot, kind: String, now: Int64) -> String? {
        if kind == PendingMove.handleKind {
            if s.handleMovedOut { return "that wallet's identity already moved a handle away; it can never hold one again" }
            if !s.handle.isEmpty { return "that wallet already holds @\(s.handle)" }
            return nil
        }
        if s.caretakerMovedOut { return "that wallet's identity already moved a caretaker vote away; it can never hold one again" }
        if s.caretakerExpiresAt > now, !s.caretakerSplit.isEmpty || s.caretakerSplitUnknown { return "that wallet already holds a caretaker vote" }
        return nil
    }

    /// The wallet this identity's moves must go to: the one a
    /// confirmed move went to, else the one a move still in flight names
    /// (empty: any).
    func switchTargetNow(generation g: Int) -> String {
        let s = store.state.slot(g)
        if !s.switchTarget.isEmpty { return s.switchTarget }
        return s.pendingMoves.first { !$0.incoming && !$0.confirmed && !$0.target.isEmpty }?.target ?? ""
    }

    /// Frees the switch target when nothing moved: no handle or
    /// split moved out and no move of this identity confirmed or in flight.
    /// Returns whether it changed.
    @discardableResult
    static func clearSwitchTargetIfUnmoved(_ s: inout IdentitySlot) -> Bool {
        if s.switchTarget.isEmpty || s.handleMovedOut || s.caretakerMovedOut || s.pendingMoves.contains(where: { !$0.incoming }) { return false }
        s.switchTarget = ""
        return true
    }

    func checkNoMove(_ kind: String, generation g: Int? = nil) throws {
        try require(!store.state.slot(g ?? store.state.generation).pendingMoves.contains { !$0.incoming && $0.kind == kind && !$0.confirmed },
                    "a move of this identity's \(kind) is waiting for the chain")
    }

    /// This wallet's identity as the successor of its earlier identity `from`: verified, live, and a later generation.
    func selfSuccessorLocked(from: Int) throws -> Successor {
        let g = store.state.generation
        try require(from >= 0 && from < g, "a move within this wallet goes from an earlier identity to the one it acts as")
        guard let id = store.state.identity, id.verified else {
            throw PrivacyError("This wallet's registration has not been verified yet; sync, then try again.")
        }
        return Successor(keys: keys, identity: id, generation: g)
    }

    /// Writes a move within this wallet into the identity it acts as (its
    /// slot in the same store), like another wallet's `MoveRecorder`.
    struct WithinRecorder: MoveRecorder, @unchecked Sendable {
        let store: PrivacyStore
        let generation: Int
        let now: @Sendable () -> Int64
        var targetID: String { PrivacyWallet.withinTarget + String(generation) }
        func record(_ move: PendingMove) throws { try PrivacyWallet.recordIncoming(store, move, now: now(), generation: generation) }
        func rollback(_ move: PendingMove) throws { try PrivacyWallet.rollbackIncoming(store, move, now: now(), generation: generation) }
        func refusal(_ move: PendingMove) -> String? { PrivacyWallet.targetRefusal(store.state.slot(generation), kind: move.kind, now: now()) }
    }

    func withinRecorder() -> MoveRecorder { WithinRecorder(store: store, generation: store.state.generation, now: now) }

    /// Runs a move: recorded here (outgoing) and in the target (incoming)
    /// before the broadcast; a refusal undoes both; a confirmed tx is applied
    /// by the caller (`confirmMove`); anything else (a wait that timed out, a
    /// tx that may yet land or fail) stays pending for `resolvePendingMoves`.
    func moveRun(_ move: PendingMove, _ recorder: MoveRecorder?, generation g: Int,
                         _ assemble: (UInt64) throws -> Assembled) async throws -> TxResult {
        if let rc = recorder {
            // The target a confirmed move went to, or one a move
            // still in flight names; a refused, failed or expired move frees it.
            let fixed = switchTargetNow(generation: g)
            try require(fixed.isEmpty || fixed == rc.targetID, "this identity already moved to another wallet; switch to that one")
            if let why = rc.refusal(move) { throw PrivacyError(why) }
        }
        let party = move.kind == PendingMove.handleKind ? "@\(move.handle)" : "caretaker vote"
        return try await run(Act(kind: .move, counterparty: party), accepted: { [self] hash, timeout in
            var p = move
            p.txHash = hash; p.timeoutHeight = timeout
            var ok = true
            if let rc = recorder {
                var inc = p
                inc.incoming = true; inc.target = ""; inc.recorded = true
                ok = (try? rc.record(inc)) != nil
            }
            p.recorded = ok
            let pm = p
            store.mutate { $0.withSlot(g) { s in s.pendingMoves.append(pm) } }
            persistNoThrow()
        }, rejected: { [self] hash in
            store.mutate {
                $0.withSlot(g) { s in
                    s.pendingMoves.removeAll { $0.txHash == hash && !$0.incoming }
                    Self.clearSwitchTargetIfUnmoved(&s)
                }
            }
            persistNoThrow()
            if let rc = recorder {
                var inc = move
                inc.txHash = hash; inc.incoming = true
                try? rc.rollback(inc)
            }
        }, assemble)
    }

    /// The move `hash` is in a block and succeeded: the identity that moved
    /// no longer holds what it moved (every slot: a move within this wallet
    /// is in two of them, outgoing and incoming).
    func confirmMove(_ hash: String) {
        let t = now()
        store.mutate { st in
            for g in st.identities.keys.sorted() {
                st.withSlot(g) { s in
                    guard let i = s.pendingMoves.firstIndex(where: { $0.txHash == hash && !$0.confirmed }) else { return }
                    let p = s.pendingMoves[i]
                    if !p.incoming {
                        if p.kind == PendingMove.handleKind { s.handle = ""; s.handleMovedOut = true; s.handleSetAt = t }
                        else { s.caretakerSplit = [:]; s.caretakerSplitUnknown = false; s.caretakerExpiresAt = 0; s.caretakerMovedOut = true }
                        // The target is fixed only by a confirmed move.
                        if s.switchTarget.isEmpty, !p.target.isEmpty { s.switchTarget = p.target }
                    }
                    if p.incoming || p.recorded { s.pendingMoves.remove(at: i) } else { s.pendingMoves[i].confirmed = true }
                }
            }
        }
    }

    /// The move `p` of generation `g`'s slot is definitely not in the chain (refused, failed in its block, or gone past its timeout_height).
    func dropMove(_ p: PendingMove, generation g: Int) {
        let t = now()
        store.mutate {
            $0.withSlot(g) { s in
                s.pendingMoves.removeAll { $0.txHash == p.txHash && $0.incoming == p.incoming }
                if p.incoming { Self.undoIncoming(&s, p, now: t) } else { Self.clearSwitchTargetIfUnmoved(&s) }
            }
        }
    }

    /// Settles every move in flight by its tx: committed, it is
    /// applied; failed in its block, or unknown to the chain past its
    /// timeout_height, it is undone (and its state records void). A move the
    /// chain cannot say anything about yet stays. Returns whether any is
    /// still unconfirmed.
    @discardableResult
    public func resolvePendingMoves() async -> Bool {
        await locked { await resolvePendingMovesLocked() }
    }

    func resolvePendingMovesLocked() async -> Bool {
        for g in store.state.identities.keys.sorted() {
            // A target fixed by a move that never landed (a store from an earlier version) is freed.
            store.mutate { $0.withSlot(g) { Self.clearSwitchTargetIfUnmoved(&$0) } }
            for p in store.state.slot(g).pendingMoves where !p.confirmed {
                // Settled already through the other slot of a move within the wallet.
                guard store.state.slot(g).pendingMoves.contains(p) else { continue }
                let r = try? await chain.tx(p.txHash)
                if let r { outcome(r) }
                if let r, r.code == 0 { confirmMove(p.txHash) }
                else if let r { store.mutate { _ = $0.voidRecordHeights.insert(r.height) }; dropMove(p, generation: g) }
                // A timeout no sane tip gives is settled by the tx's status alone.
                else if !PrivateTxEngine.timeoutSane(p.timeoutHeight, verifiedNow: store.state.verifiedHeight) {
                    if await roots.txStatus(p.txHash) == .missing { dropMove(p, generation: g) }
                }
                else if let tip = try? await chain.tipHeight(), tip > p.timeoutHeight { dropMove(p, generation: g) }
            }
        }
        persistNoThrow()
        return store.state.identities.values.contains { $0.pendingMoves.contains { !$0.confirmed } }
    }

    /// Moves away from identity generation `g` (default: the one this
    /// wallet acts as) that the chain has not confirmed yet, and confirmed
    /// ones not yet recorded in their target.
    public func outgoingMoves(generation g: Int? = nil) -> [PendingMove] {
        let snap = snapshot
        return (snap.identities[g ?? snap.generation] ?? IdentitySlot()).pendingMoves.filter { !$0.incoming }
    }

    /// When the wallet suggests bringing the predecessor's handle and
    /// caretaker split to this identity: a delay drawn once per registration,
    /// uniformly from `moveDelayMinSeconds` to `moveDelayMaxSeconds`, after
    /// the registration's block time. A move that lands right after a switch
    /// links the handle, its owner_pk and the split to the passport's public
    /// registration by timing (ORCHARD_DESIGN 6.6). But the move has a
    /// deadline: `deadline`, the earliest lease end of what the predecessor
    /// holds (0: none known; nil: the one last read). Past it the old
    /// identity can neither move nor renew it, and this one cannot claim a
    /// handle or cast a vote for up to a year, so the suggestion is never
    /// later than `moveDeadlineMarginSeconds` before it (now, when there is
    /// not that long left). The deadline is kept for the reminder. Only a
    /// suggestion: the user chooses, and nothing is sent unasked. 0 without a
    /// verified registration. As Android.
    public func suggestedMoveAt(deadline: Int64? = nil) async -> Int64 {
        await locked {
            guard let id = store.state.identity, id.verified else { return 0 }
            let s = store.state
            let drawn = s.moveSuggestedLeaf == Int64(id.leafIndex) && s.moveSuggestedAt > 0
                ? s.moveSuggestedAt : drawMoveSuggestion(leaf: Int64(id.leafIndex), activatedAt: Int64(id.activatedAt))
            let d = max(0, deadline ?? s.moveDeadline)
            if store.state.moveDeadline != d { store.mutate { $0.moveDeadline = d }; persistNoThrow() }
            return Self.cappedMoveAt(drawn, deadline: d)
        }
    }

    @discardableResult
    func drawMoveSuggestion(leaf: Int64, activatedAt: Int64, generation g: Int? = nil) -> Int64 {
        let at = Handles.satAdd(activatedAt, Int64.random(in: Self.moveDelayMinSeconds ... Self.moveDelayMaxSeconds))
        // The registered generation's: the wallet may not act as it yet (its leaf not matched).
        store.mutate { $0.withSlot(g ?? $0.generation) { $0.moveSuggestedAt = at; $0.moveSuggestedLeaf = leaf } }
        persistNoThrow()
        return at
    }

    /// Nothing is left for a move to bring here (the predecessor holds
    /// nothing, or everything moved): the suggestion and its reminder end.
    public func clearMoveSuggestion() async {
        await lockedNoThrow {
            guard store.state.moveSuggestedAt > 0 || store.state.moveDeadline != 0 else { return }
            store.mutate { if $0.moveSuggestedAt > 0 { $0.moveSuggestedAt = -1 }; $0.moveDeadline = 0 }
            persistNoThrow()
        }
    }

    /// The suggested move time (capped at the deadline) once it has come, for the reminder (0: none due).
    public func moveSuggestionDue() -> Int64 {
        let snap = snapshot
        guard snap.moveSuggestedAt > 0 else { return 0 }
        let at = max(1, Self.cappedMoveAt(snap.moveSuggestedAt, deadline: snap.moveDeadline))
        return at <= now() ? at : 0
    }

    /// The move's deadline as last read (Identity, the switch screen, or the reminder's refresh; 0: none known).
    public func moveDeadline() -> Int64 { snapshot.moveDeadline }

    /// Marks a confirmed move recorded in its target (a retried `MoveRecorder.record` succeeded).
    public func markRecorded(_ hash: String) async {
        await lockedNoThrow {
            store.mutate { st in
                guard let g = st.identities.first(where: { $0.value.pendingMoves.contains { $0.txHash == hash && !$0.incoming } })?.key else { return }
                st.withSlot(g) { s in
                    guard let i = s.pendingMoves.firstIndex(where: { $0.txHash == hash && !$0.incoming }) else { return }
                    if s.pendingMoves[i].confirmed { s.pendingMoves.remove(at: i) } else { s.pendingMoves[i].recorded = true }
                }
            }
            persistNoThrow()
        }
    }

    /// Writes `p` (a move to this store's identity) into `store`: what it now
    /// holds, and the move as pending until its own wallet settles it by hash
    /// Used by the mover for the other wallet's store.
    public static func recordIncoming(_ store: PrivacyStore, _ p: PendingMove, now: Int64, generation: Int? = nil) throws {
        store.mutate { st in st.withSlot(generation ?? st.generation) { s in
            if p.kind == PendingMove.handleKind { s.handle = p.handle; s.handleSetAt = now }
            else {
                s.caretakerSplit = p.split; s.caretakerSplitUnknown = p.splitUnknown || p.split.isEmpty
                s.caretakerExpiresAt = min(max(p.expiresAt, 0), Handles.satAdd(now, Handles.maxAheadSeconds)); s.caretakerCastAt = now
            }
            if !p.txHash.isEmpty, !s.pendingMoves.contains(where: { $0.txHash == p.txHash && $0.incoming }) {
                var inc = p
                inc.incoming = true; inc.target = ""; inc.recorded = true; inc.confirmed = false
                s.pendingMoves.append(inc)
            }
        } }
        try store.save()
    }

    /// Undoes `recordIncoming` for a move that definitely did not happen.
    public static func rollbackIncoming(_ store: PrivacyStore, _ p: PendingMove, now: Int64, generation: Int? = nil) throws {
        store.mutate { st in st.withSlot(generation ?? st.generation) { s in
            s.pendingMoves.removeAll { $0.txHash == p.txHash && $0.incoming }
            undoIncoming(&s, p, now: now)
        } }
        try store.save()
    }

    static func undoIncoming(_ s: inout IdentitySlot, _ p: PendingMove, now: Int64) {
        if p.kind == PendingMove.handleKind {
            if s.handle == p.handle { s.handle = ""; s.handleSetAt = now }
        } else if s.caretakerSplit == p.split && s.caretakerSplitUnknown == (p.splitUnknown || p.split.isEmpty) {
            s.caretakerSplit = [:]; s.caretakerSplitUnknown = false; s.caretakerExpiresAt = 0
        }
    }

}
