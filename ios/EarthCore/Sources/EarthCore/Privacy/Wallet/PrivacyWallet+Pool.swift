import BigInt
import Foundation

extension PrivacyWallet {
    /// What `send` would charge (simulated with placeholder nullifiers, nothing proven): for a confirm sheet.
    public func quoteSend(to: ShieldedAddress, denom: String, amount: UInt64, memo: Data = Data()) async throws -> PrivateTxEngine.Quote {
        try Self.requireTransferable(denom)
        let m = await maxActions()
        return try await locked {
            let out = try NoteOut.to(to, denom: denom, value: amount, memo: memo)
            return try await tipChecked { [self] in
                try await engine.quote({ fee in
                    let b = try self.bundle([out], release: [Self.fee: fee], maxActions: m)
                    return Assembled(bundles: [b]) { bs, _, _ in MsgSend(bundle: bs[0], fee: fee) }
                }, verifiedHeight: store.state.verifiedHeight)
            }
        }
    }

    // MARK: - pool

    /// A private send of `amount` `denom` to `to`; the fee comes out of ERTH notes.
    public func send(to: ShieldedAddress, denom: String, amount: UInt64, memo: Data = Data(), counterparty: String = "") async throws -> TxResult {
        try Self.requireTransferable(denom)
        let m = await maxActions()
        return try await locked {
            let out = try NoteOut.to(to, denom: denom, value: amount, memo: memo)
            return try await run(Act(kind: .send, counterparty: counterparty)) { fee in
                let b = try self.bundle([out], release: [Self.fee: fee], maxActions: m)
                return Assembled(bundles: [b]) { bs, _, _ in MsgSend(bundle: bs[0], fee: fee) }
            }
        }
    }

    /// Unshields so that `receiver` gets exactly `amount` `denom`, the fee
    /// from ERTH notes. With `feeFromAmount` (ERTH only) the receiver gets
    /// `amount` less the fee instead: the bundle releases exactly `amount`,
    /// so the most a wallet holds can leave in one go (Max).
    public func unshield(receiver: String, denom: String, amount: UInt64, feeFromAmount: Bool = false, memo: String = "") async throws -> TxResult {
        try Self.requireTransferable(denom)
        try require(!denom.hasPrefix(Self.lpPrefix), "LP shares leave the pool only by a withdrawal")
        try require(!feeFromAmount || denom == Self.fee, "only an ERTH unshield pays its fee from the amount")
        // The chain refuses an unshield to any module account.
        if let module = PrivateMsgs.moduleAccount(of: Data(try Bech32.decode(receiver).data)) {
            throw PrivacyError("\(receiver) is the \(module) module account; it cannot receive an unshield")
        }
        let m = await maxActions()
        return try await locked {
            // The memo (an exchange's deposit tag) is bound by the sighash.
            try await run(Act(kind: .unshield, counterparty: receiver), memo: memo) { fee in
                let release: [String: UInt64]
                if feeFromAmount {
                    try require(amount > fee, "the amount must exceed the \(fee)uerth fee")
                    release = [Self.fee: amount]
                } else {
                    release = try Self.plus([denom: amount], Self.fee, fee)
                }
                let b = try self.bundle(release: release, maxActions: m)
                return Assembled(bundles: [b]) { bs, _, _ in MsgSend(bundle: bs[0], receiver: receiver, fee: fee) }
            }
        }
    }

    /// Consolidates `denom`: its smallest spendable notes (as many as one
    /// bundle carries) become one, the fee paid from ERTH notes (for ERTH,
    /// from the merged notes themselves). Only needed when a balance is
    /// spread over more notes than max_actions_per_bundle.
    public func merge(denom: String) async throws -> TxResult {
        let m = await maxActions()
        return try await locked {
            try await run(Act(kind: .merge)) { fee in
                let budget = denom == Self.fee ? m : m - 1
                let ns = Array(NoteSelection.spendable(self.store.state.notes, denom: denom).sorted(by: NoteSelection.ascending).prefix(budget))
                try require(ns.count >= 2, "nothing to merge")
                if denom == Self.fee {
                    try require(ns.reduce(UInt64(0)) { PrivateMsgs.saturatingAdd($0, $1.note.value) } > fee,
                                "these notes do not cover the \(fee)uerth fee")
                }
                let b = try self.bundle(release: [Self.fee: fee], forced: ns, maxActions: m)
                return Assembled(bundles: [b]) { bs, _, _ in MsgSend(bundle: bs[0], fee: fee) }
            }
        }
    }

    /// A note to self for MsgShield (transparent coins into the pool; signed,
    /// so built by the caller's key): the chain mints it, so it carries a v2
    /// ciphertext of fresh secrets, which sync opens against the shield's
    /// public amount.
    public func shieldOutput(denom: String, amount: UInt64) throws -> NoteOut {
        let n = try mint(denom)
        expect(.shield, n)
        return n
    }

    /// A generalized, caller-isolated CosmWasm app membership proof request
    /// (matches `earth-network-chain/app/wasm_membership.go`).
    public struct AppMembershipRequest: Equatable, Sendable {
        public static let maxSignalBytes = 1024

        public let appScope: Data
        public let signal: Data
        public let maxActivation: UInt64?
        public let maxPredecessor: UInt64?

        public init(appScope: Data, signal: Data, maxActivation: UInt64? = nil, maxPredecessor: UInt64? = nil) {
            self.appScope = appScope
            self.signal = signal
            self.maxActivation = maxActivation
            self.maxPredecessor = maxPredecessor
        }

        public var resolvedMaxActivation: UInt64 { maxActivation ?? PrivacyHash.noBound }
        public var resolvedMaxPredecessor: UInt64 { maxPredecessor ?? PrivacyHash.noBound }
    }

    /// Output of `proveAppMembership(...)`: 32-byte identity tree root, 32-byte
    /// contract-scoped nullifier, and 14,656-byte UltraHonk membership proof.
    public struct AppMembershipProof: Equatable, Sendable {
        public let root: Data
        public let nullifier: Data
        public let proof: Data
    }

    /// Generates a generalized caller-isolated CosmWasm membership proof
    /// (`AppScope(contract, appScope)` + `AppSignal(chainID, contract, signal)`).
    public func proveAppMembership(
        contract: String,
        request req: AppMembershipRequest
    ) async throws -> AppMembershipProof {
        try require(EarthKey.isValidContractAddress(contract), "invalid contract address")
        try require((1 ... 256).contains(req.appScope.count), "app_scope must be 1..256 bytes")
        try require(req.signal.count <= AppMembershipRequest.maxSignalBytes, "signal exceeds 1024 bytes")
        let scope = PrivacyHash.appScope(contract: contract, appScope: req.appScope)
        let sig = PrivacyHash.appSignal(chainID: chainID, contract: contract, payload: req.signal)
        let maxAct = req.resolvedMaxActivation
        let maxPred = req.resolvedMaxPredecessor
        let witness: MembershipWitness = try await locked {
            let spec = try self.membership(
                scope: scope,
                excludedDsc: .zero,
                excludedCountry: .zero,
                maxActivation: maxAct,
                maxPredecessor: maxPred
            )
            return try spec.witness(signal: sig)
        }
        let proof = try await engine.proveMembership(witness)
        return AppMembershipProof(root: witness.root.bytes, nullifier: witness.nullifier.bytes, proof: proof)
    }

    /// Executes a CosmWasm contract anonymously via `MsgExecuteContractPrivate`,
    /// optionally generating one or more generalized app-scoped membership proofs
    /// and substituting `{{PROOF_<i>_ROOT}}`, `{{PROOF_<i>_NULLIFIER}}`, and
    /// `{{PROOF_<i>_PROOF}}` (base64) into `msgTemplate` before proving the bundle.
    public func executeContractPrivate(
        contract: String,
        msgTemplate: String,
        membershipRequests: [AppMembershipRequest],
        funds: [String: UInt64] = [:],
        wasmGasLimit: UInt64 = 1_000_000,
        counterparty: String = ""
    ) async throws -> TxResult {
        if !membershipRequests.isEmpty {
            _ = try await sync()
        }
        var resolved = msgTemplate
        for (idx, req) in membershipRequests.enumerated() {
            let proof = try await proveAppMembership(contract: contract, request: req)
            resolved = resolved
                .replacingOccurrences(of: "{{PROOF_\(idx)_ROOT}}", with: proof.root.base64EncodedString())
                .replacingOccurrences(of: "{{PROOF_\(idx)_NULLIFIER}}", with: proof.nullifier.base64EncodedString())
                .replacingOccurrences(of: "{{PROOF_\(idx)_PROOF}}", with: proof.proof.base64EncodedString())
        }
        guard let payload = resolved.data(using: .utf8),
              payload.count <= 64 * 1024,
              (try? JSONSerialization.jsonObject(with: payload)) is [String: Any] else {
            throw PrivacyError("resolved contract payload is invalid or exceeds 64 KB")
        }
        return try await executeContractPrivate(
            contract: contract,
            msg: payload,
            funds: funds,
            wasmGasLimit: wasmGasLimit,
            counterparty: counterparty
        )
    }

    /// Executes a CosmWasm contract anonymously via `MsgExecuteContractPrivate`,
    /// optionally depositing shielded funds (`denom`, `amount`) into the contract's
    /// shielded vault (`wasm_vault`) with automatic shielded refund on revert.
    public func executeContractPrivate(
        contract: String,
        msg: Data,
        funds: [String: UInt64] = [:],
        wasmGasLimit: UInt64 = 1_000_000,
        counterparty: String = ""
    ) async throws -> TxResult {
        try require(EarthKey.isValidContractAddress(contract), "invalid contract address")
        for (_, amount) in funds {
            try require(amount <= UInt64(Int64.max), "fund amount exceeds maximum note value")
        }
        let positiveFunds = funds.filter { $0.value > 0 }
        try require(positiveFunds.count <= 1, "executeContractPrivate supports at most one positive fund denom")
        for (d, _) in positiveFunds { try Self.requireTransferable(d) }
        let m = await maxActions()
        return try await locked {
            let refund: NoteOut? = try positiveFunds.keys.first.map { try self.mint($0) }
            return try await run(Act(kind: .send, counterparty: counterparty.isEmpty ? contract : counterparty,
                                     receives: refund.map { [$0] } ?? [])) { fee in
                let release = try Self.plus(positiveFunds, Self.fee, fee)
                let b = try self.bundle(release: release, maxActions: m)
                return Assembled(bundles: [b]) { bs, _, _ in
                    MsgExecuteContractPrivate(
                        bundle: bs[0],
                        contract: contract,
                        msg: msg,
                        wasmGasLimit: wasmGasLimit,
                        fee: fee,
                        refundPC: refund?.pc.bytes ?? Data(),
                        refundCiphertext: refund?.ciphertext ?? Data()
                    )
                }
            }
        }
    }

    static func requireTransferable(_ denom: String) throws {
        try require(!denom.hasPrefix(derthPrefix), "stake is owner-locked: it cannot be sent or unshielded")
    }

}
