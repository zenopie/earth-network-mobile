import BigInt
import Foundation

extension PrivacyWallet {
    // MARK: - handles

    /// Claims `handle` for `address` (default: this wallet's shielded
    /// address), renews the one held (the same handle: lease now +
    /// handle_lease_seconds, address updated), or changes to another (the old
    /// one is freed at once). A claim by an identity holding none bounds its
    /// predecessor by the longest lease; a renewal or change does not.
    /// Nothing renews on its own: the app reminds the owner before expiry.
    public func bindHandle(_ handle: String, address: ShieldedAddress? = nil, renewOnly: Bool = false) async throws -> TxResult {
        let mx = await maxActions()
        // The lease this bind gets (Params), validated before anything is sent.
        let leaseNow = try Self.leaseParam(try await reads.personhoodParams().handleLeaseSeconds, "handle lease")
        // Only a live handle renews or changes unbounded; one in its
        // renewal period is bounded like a claim, by the longest lease ever in force.
        let lb = try await leaseBounds()
        return try await locked {
            try require(Handles.valid(handle), "\"\(handle)\" is not a handle: 3-32 of a-z, 0-9 and -, no dash at either end")
            // A renewal binds only the handle held (or, holding none, one this
            // identity may hold): a bind of another would be a change, freeing the held one.
            if renewOnly {
                let held = store.state.handle
                try require(held.isEmpty || held == handle, "this identity holds @\(held); renewing @\(handle) would change to it and free @\(held)")
            }
            let holds = !store.state.handle.isEmpty
            try require(holds || !store.state.handleMovedOut, "this identity moved its handle to another; it cannot claim one again")
            try checkNoMove(PendingMove.handleKind)
            let exp = handleExpiresAtLocked()
            let held: Bool? = !holds || exp == 0 ? nil : exp > lb.blockTime
            let (maxPred, wait) = try leaseStatement(bound: predecessorBound(lb, lease: lb.handleLeaseSeconds), held: held,
                                                     lapsed: .handle(store.state.handle))
            let addr = (address ?? keys.address).encode()
            let m = try membership(scope: PrivacyHash.handleScope(), excludedDsc: .zero, excludedCountry: .zero,
                                   maxActivation: PrivacyHash.noBound, maxPredecessor: maxPred)
            let record = try stateRecord(keys, store.state.generation) { WalletSync.handleMemo(nk: $0, kind: WalletSync.recordHolds, handle: handle, generation: $1) }
            let r = try await boundAttempt(wait) {
                try await run(Act(kind: .handle, counterparty: "@\(handle)")) { fee in
                    Assembled(bundles: [try self.bundle([record], release: [Self.fee: fee], maxActions: mx)], membership: m) { bs, _, mem in
                        MsgBindHandle(fee: bs[0], membership: mem!, handle: handle, address: addr, maxPredecessor: maxPred)
                    }
                }
            }
            // The chain's expires_at (handle_bound), within the lease range; else the block time + the lease.
            let limit = Handles.satAdd(now(), Handles.maxAheadSeconds)
            let bound = r.attr("handle_bound", "expires_at").flatMap(Int64.init).flatMap { $0 > 0 && $0 <= limit ? $0 : nil }
            let at = r.time > 0 ? r.time : now()
            store.mutate {
                $0.handle = handle; $0.handleSetAt = now()
                $0.handleExpiresFor = handle; $0.handleExpiresAt = bound ?? Handles.satAdd(at, leaseNow)
            }
            try store.save()
            return r
        }
    }

    /// When this identity's handle stops being live, as the chain last said
    /// (its bind, or its directory); 0 when the wallet does not know.
    public func handleExpiresAt(generation g: Int? = nil) async -> Int64 { await locked { handleExpiresAtLocked(generation: g) } }

    func handleExpiresAtLocked(generation g: Int? = nil) -> Int64 {
        let s = store.state.slot(g ?? store.state.generation)
        return !s.handle.isEmpty && s.handleExpiresFor == s.handle ? s.handleExpiresAt : 0
    }

    /// MsgMoveHandle moves only a live handle. Nothing was sent.
    public struct HandleNotMovable: Swift.Error, LocalizedError {
        public let handle: String
        public var errorDescription: String? {
            "@\(handle) is past its expiry (in its renewal period), and only a live handle can be moved: renew it first, then move it."
        }
    }

    /// Releases this identity's handle at once (anyone may claim it).
    public func releaseHandle() async throws -> TxResult {
        let mx = await maxActions()
        return try await locked {
            // The chain refuses a release by a holder of none only after taking the fee.
            try require(!store.state.handle.isEmpty, "this identity holds no handle to release")
            try checkNoMove(PendingMove.handleKind)
            let m = try membership(scope: PrivacyHash.handleScope(), excludedDsc: .zero, excludedCountry: .zero,
                                   maxActivation: PrivacyHash.noBound, maxPredecessor: PrivacyHash.noBound)
            let record = try stateRecord(keys, store.state.generation) { WalletSync.handleMemo(nk: $0, kind: WalletSync.recordNone, generation: $1) }
            let r = try await run(Act(kind: .handle, counterparty: "released @\(store.state.handle)")) { fee in
                Assembled(bundles: [try self.bundle([record], release: [Self.fee: fee], maxActions: mx)], membership: m) { bs, _, mem in
                    MsgBindHandle(fee: bs[0], membership: mem!, handle: "", address: "", maxPredecessor: PrivacyHash.noBound)
                }
            }
            store.mutate { $0.handle = ""; $0.handleSetAt = now() }
            try store.save()
            return r
        }
    }

    /// Hands this identity's handle (lease unchanged) to `to`, the identity
    /// that succeeded it under the same passport (see `moveCaretaker`). This
    /// identity may never claim one again (ErrHandleMovedOut, 1125).
    /// `expected`: the handle the confirm sheet named; the move is refused if
    /// this identity's handle is no longer that one.
    public func moveHandle(to: Successor, recorder: MoveRecorder? = nil, expected: String? = nil) async throws -> TxResult {
        try await moveHandle(from: nil, to: to, recorder: recorder, expected: expected)
    }

    /// Moves the handle of this wallet's earlier identity `from` to the one it acts as now (see `moveCaretakerWithin`).
    public func moveHandleWithin(from: Int, expected: String? = nil) async throws -> TxResult {
        try await moveHandle(from: from, to: nil, recorder: nil, expected: expected)
    }

    func moveHandle(from f: Int?, to tt: Successor?, recorder rc: MoveRecorder?, expected: String?) async throws -> TxResult {
        let mx = await maxActions()
        let t = await chainNow()
        return try await locked {
            let from = f ?? store.state.generation
            let to = try tt ?? selfSuccessorLocked(from: from)
            let recorder = f == nil ? rc : withinRecorder()
            let handle = store.state.slot(from).handle
            try require(!handle.isEmpty, "this identity holds no handle to move")
            if let expected { try require(handle == expected, "this identity's handle is no longer @\(expected); nothing was sent") }
            try checkNoMove(PendingMove.handleKind, generation: from)
            // MsgMoveHandle refuses a handle that is not live (its renewal period).
            let exp = handleExpiresAtLocked(generation: from)
            if exp > 0, exp <= t { throw HandleNotMovable(handle: handle) }
            let move = PendingMove(kind: PendingMove.handleKind, txHash: "", timeoutHeight: 0, incoming: false, handle: handle,
                                   target: recorder?.targetID ?? "")
            // State records: moved out for this identity, held for the new one.
            let outs = [
                try stateRecord(keys, from) { WalletSync.handleMemo(nk: $0, kind: WalletSync.recordMovedOut, generation: $1) },
                try stateRecord(to.keys, to.generation) { WalletSync.handleMemo(nk: $0, kind: WalletSync.recordHolds, handle: handle, generation: $1) },
            ]
            let mv = try moveStatement(scope: PrivacyHash.handleScope(), from: from, to: to)
            let placeholder = MoveProof(proof: Data(), root: Data(), oldNullifier: Data(), newNullifier: Data())
            let r = try await moveRun(move, recorder, generation: from) { fee in
                Assembled(bundles: [try self.bundle(outs, release: [Self.fee: fee], maxActions: mx)], move: mv) { bs, _, _ in
                    MsgMoveHandle(fee: bs[0], move: placeholder, handle: handle)
                }
            }
            confirmMove(r.hash)
            try store.save()
            return r
        }
    }

    /// Records what a switch moved to this wallet's identity (the other
    /// wallet's moves named its nullifiers): the handle, and the split with
    /// its expiry. Its renewal or refresh then takes no predecessor bound.
    public func adoptMoved(handle: String?, split: [UInt64: UInt64]?, splitExpiresAt: Int64) async throws {
        try await locked {
            if let handle {
                try Self.recordIncoming(store, PendingMove(kind: PendingMove.handleKind, txHash: "", timeoutHeight: 0, incoming: true, handle: handle), now: now())
            }
            if let split, !split.isEmpty {
                try Self.recordIncoming(store, PendingMove(kind: PendingMove.caretakerKind, txHash: "", timeoutHeight: 0, incoming: true,
                                                           split: split, expiresAt: splitExpiresAt), now: now())
            }
        }
    }

    /// Squares the store's handle with the
    /// chain's directory `dir`, read at `readAt` (wallet clock): a handle the
    /// chain swept (absent or free), or one whose entry names another owner,
    /// is dropped; with none held, the one entry whose owner is this
    /// identity's handle-scope nullifier is taken as held (a restore lost
    /// it). An entry merely naming this wallet's address is never adopted:
    /// anyone may bind a handle to any address. Nothing changes while a move
    /// is in flight or when the directory predates the store's last change.
    /// Returns, while no handle is held, the non-free entries naming this
    /// wallet's address whose owner is not someone else (unverified: a
    /// directory without owners), for the cards and reminders.
    public func reconcileHandle(_ dir: [String: HandleEntry], readAt: Int64) async -> [HandleEntry] {
        await locked {
            let t = now()
            let own = keys.address.encode()
            let mine = handleOwner
            let addressed = dir.values.filter { $0.address == own && $0.status(at: t) != HandleEntry.free && ($0.owner.isEmpty || $0.owner == mine) }
                .sorted { $0.handle < $1.handle }
            let owned = dir.values.filter { $0.owner == mine && $0.status(at: t) != HandleEntry.free }
            let s = store.state
            let moving = s.pendingMoves.contains { $0.kind == PendingMove.handleKind && !$0.confirmed }
            if !moving, readAt > s.handleSetAt {
                if !s.handle.isEmpty {
                    if let e = dir[s.handle], e.status(at: t) != HandleEntry.free, e.owner.isEmpty || e.owner == mine {} else {
                        store.mutate { $0.handle = ""; $0.handleSetAt = t }; persistNoThrow()
                    }
                }
                if store.state.handle.isEmpty, !store.state.handleMovedOut, owned.count == 1 {
                    let h = owned[0].handle
                    store.mutate { $0.handle = h; $0.handleSetAt = t }; persistNoThrow()
                }
                // The chain's expiry of the handle held: whether it is live.
                let cur = store.state
                if !cur.handle.isEmpty, let e = dir[cur.handle], e.status(at: t) != HandleEntry.free,
                   cur.handleExpiresFor != cur.handle || cur.handleExpiresAt != e.expiresAt {
                    store.mutate { $0.handleExpiresFor = cur.handle; $0.handleExpiresAt = e.expiresAt }; persistNoThrow()
                }
            }
            // While a handle is held, no other entry is offered (a bind of it would change, freeing the held one).
            return store.state.handle.isEmpty ? addressed : []
        }
    }

    /// This identity's handle-scope nullifier as a directory entry's owner (64 lowercase hex).
    public var handleOwner: String { PrivacyHash.scopeNullifier(idSecret: keys.idSecret(store.state.generation), scope: PrivacyHash.handleScope()).hex }

}
