import BigInt
import Foundation

/// `PrivateChain` over the LCD.
public struct RESTPrivateChain: PrivateChain {
    public let rest: EarthRest
    public init(rest: EarthRest = EarthRest()) { self.rest = rest }

    private static func message(_ e: Swift.Error) -> String {
        if case let EarthRest.Error.http(status, body) = e {
            let msg = (try? JSONSerialization.jsonObject(with: Data(body.utf8))).flatMap { JSON($0).message.string }
            return "(\(status)) \(msg ?? body)"
        }
        return String(describing: e)
    }

    /// Gas the chain charges this tx. In simulate mode the private ante
    /// charges every proof's fixed gas but does not verify it, and still runs
    /// every state check, so a tx carrying placeholder proofs over its real
    /// nullifiers and roots measures what the proven tx will cost and fails
    /// here for the same reasons it would.
    public func simulate(_ tx: Data) async throws -> UInt64 {
        do {
            let j = try await rest.postJSON("/cosmos/tx/v1beta1/simulate", body: ["tx_bytes": tx.base64EncodedString()])
            guard let gas = j.gas_info.gas_used.uint64 else { throw PrivacyError("simulate returned no gas") }
            return gas
        } catch let e as EarthRest.Error {
            throw PrivacyError("simulate failed \(Self.message(e))")
        }
    }

    /// Broadcasts, waits for the block and reads the tx back. Throws on any
    /// non-zero code. `accepted` runs at CheckTx code 0, before the wait.
    public func broadcast(_ tx: Data, accepted: @Sendable (String) -> Void) async throws -> TxResult {
        let j: JSON
        let lcd = rest.lcd
        do {
            j = try await rest.postJSON("/cosmos/tx/v1beta1/txs", body: ["tx_bytes": tx.base64EncodedString(), "mode": "BROADCAST_MODE_SYNC"], base: lcd)
        } catch let e as EarthRest.Error {
            throw PrivacyError("broadcast failed \(Self.message(e))")
        }
        let code = j.tx_response.code.int64(default: 0)
        guard code == 0 else {
            throw UnsignedTx.TxRejected(code: Int(clamping: code), log: j.tx_response.raw_log.string(default: ""),
                                        codespace: j.tx_response.codespace.string(default: ""), lcd: lcd.absoluteString)
        }
        guard let hash = j.tx_response.txhash.string else { throw EarthClient.Error.notCommitted(hash: "") }
        accepted(hash)
        // CheckTx took it, so nothing that fails from here says it was not
        // sent. A dropped connection while waiting is answered by asking for
        // the hash again; still unanswered, the outcome is unknown
        // (notCommitted): the spent notes stay marked until
        // WalletSync.releaseStalePending settles the hash, so no retry can
        // spend them twice.
        for i in 0 ..< Self.commitPolls {
            if let r = try? await self.tx(hash) {
                guard r.code == 0 else { throw EarthClient.Error.executionFailed(code: Int(r.code), log: r.log) }
                return r
            }
            if i < Self.commitPolls - 1 { try? await Task.sleep(for: .milliseconds(800)) }
        }
        throw EarthClient.Error.notCommitted(hash: hash)
    }

    private static let commitPolls = 20

    public func tx(_ hash: String) async throws -> TxResult? {
        do {
            return try await fetch(hash)
        } catch let EarthRest.Error.http(status, _) where status == 404 || status == 400 {
            return nil
        }
    }

    public func gasPrice() async throws -> Decimal { await Fees.price(rest: rest) }

    public func minFee() async throws -> UInt64 { try await PrivacyQueries(rest: rest).shieldedMinFee() }

    public func maxActionsPerBundle() async throws -> Int { try await PrivacyQueries(rest: rest).maxActionsPerBundle() }

    public func tipHeight() async throws -> UInt64 {
        guard let h = await LCDChainRoots(rest: rest).latestHeight() else { throw PrivacyError("the node did not say its latest height") }
        return h
    }

    /// RFC 3339 block time to unix seconds.
    static func parseTime(_ ts: String) -> Int64 {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.date(from: String(ts.prefix(19))).map { Int64($0.timeIntervalSince1970) } ?? 0
    }

    /// A committed tx's height, block time and events.
    public func fetch(_ hash: String) async throws -> TxResult {
        let tr = try await rest.get("/cosmos/tx/v1beta1/txs/\(hash)").tx_response
        let events = tr.events.array.map { e in
            (type: e.type.string(default: ""),
             attributes: Dictionary(e.attributes.array.map { ($0.key.string(default: ""), $0.value.string(default: "")) }, uniquingKeysWith: { a, _ in a }))
        }
        return TxResult(hash: hash, height: tr.height.uint64(default: 0), time: Self.parseTime(tr.timestamp.string(default: "")), events: events,
                        code: Int(clamping: tr.code.int64(default: 0)), log: tr.raw_log.string(default: ""),
                        codespace: tr.codespace.string(default: ""))
    }
}

/// The chain's own view of the three trees (LCD), against which every root
/// the indexer served is checked before the wallet builds anything on it
/// (WalletSync.verifyRoots; PRIVACY_FORMATS 18 says what this trusts). The
/// identity and stake trees are read at the height the indexer's root is
/// from (`x-cosmos-block-height`), pinned only when the node echoes exactly
/// that height; otherwise (a pruned height, another height echoed) the
/// latest state is read and marked unpinned, which can verify equal trees but
/// never condemn different ones. Ports LcdChainRoots.
public struct LCDChainRoots: ChainRoots {
    public let rest: EarthRest

    public init(rest: EarthRest = EarthRest()) { self.rest = rest }

    private static func field(_ j: JSON) -> Fr? {
        guard let raw = Data(base64Encoded: j.string ?? ""), !raw.isEmpty else { return nil }
        return try? Fr(bytes: raw)
    }

    /// (body, pinned): at `height` when the node answers at exactly it (the
    /// echoed header), else the latest state, never taken as pinned.
    private func at(_ path: String, _ height: UInt64?) async throws -> (JSON, Bool) {
        if let height, height > 0, let (j, echo) = try? await rest.getEcho(path, height: height) {
            return (j, echo == height)
        }
        return (try await rest.get(path), false)
    }

    private func spent(_ path: String) async -> Bool? {
        guard let j = try? await rest.get(path) else { return nil }
        return j.spent.bool(default: false)
    }

    public func nullifierSpent(_ nf: Fr) async -> Bool? { await spent("/earth/shielded/v1/nullifiers/\(nf.hex)") }

    public func stakeNullifierSpent(_ nf: Fr) async -> Bool? { await spent("/earth/shieldedstaking/v1/stake_nullifiers/\(nf.hex)") }

    public func latestHeight() async -> UInt64? { await latestBlock()?.height }

    public func latestBlock() async -> ChainTip? {
        guard let h = (try? await rest.get("/cosmos/base/tendermint/v1beta1/blocks/latest"))?.block.header, let height = h.height.uint64 else { return nil }
        let t = RESTPrivateChain.parseTime(h.time.string(default: ""))
        return ChainTip(height: height, time: t > 0 ? UInt64(t) : nil)
    }

    /// x/shielded Query/Tree at `height` (pinned when the node echoes it).
    public func noteTree(height: UInt64?) async -> TreeState? {
        guard let (j, pinned) = try? await at("/earth/shielded/v1/tree", height), let size = j.tree_size.uint64 else { return nil }
        return TreeState(size: size, root: nil, pinned: pinned)
    }

    /// x/shielded Query/Assets, every page, at most `Denoms.max` entries
    /// The caller learns an entry only if its id is the denom's own.
    public func assets() async -> [(denom: String, id: Fr)]? {
        var out: [(denom: String, id: Fr)] = []
        var key = ""
        while out.count < Denoms.max {
            let q = "pagination.limit=500" + (key.isEmpty ? "" : "&pagination.key=" + (key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key))
            guard let j = try? await rest.get("/earth/shielded/v1/assets?" + q) else { return nil }
            let a = j.assets.array
            for e in a {
                if out.count >= Denoms.max { break }
                guard let id = Self.field(e.asset_id) else { continue }
                out.append((e.denom.string(default: ""), id))
            }
            let next = j.pagination.next_key.string(default: "")
            if next.isEmpty || next == key || a.isEmpty { break }
            key = next
        }
        return out
    }

    /// Every validator with a book or an x/staking record, from the
    /// validator list read now (whole, as every sync reads it): asked only for
    /// a stake note no held denom names, which a cached list from before its
    /// validator existed would leave unnamed. At most Denoms.max; nil when
    /// the list cannot be read.
    public func validatorOperators() async -> [String]? {
        let list = try? await PrivacyQueries(rest: rest).validators()
        return list.map { Array($0.validators.map(\.validator).prefix(Denoms.max)) }
    }

    /// A tx this wallet broadcast, by hash: 404 missing, a non-zero code failed.
    public func txStatus(_ hash: String) async -> TxStatus? {
        do {
            let tr = try await rest.get("/cosmos/tx/v1beta1/txs/\(hash)").tx_response
            guard tr.exists else { return nil }
            return tr.code.int64(default: 0) == 0 ? .committed : .failed
        } catch let EarthRest.Error.http(status, _) where status == 404 {
            return .missing
        } catch {
            return nil
        }
    }

    public func blockTime(_ height: UInt64) async -> UInt64? {
        guard let h = (try? await rest.get("/cosmos/base/tendermint/v1beta1/blocks/\(height)"))?.block.header,
              h.height.uint64 == height else { return nil }
        let t = RESTPrivateChain.parseTime(h.time.string(default: ""))
        return t > 0 ? UInt64(t) : nil
    }

    /// node_info's network and block 1's hash (the indexer's genesis key: its first 16 hex digits).
    public func chainIdentity() async -> ChainIdentity? {
        guard let net = (try? await rest.get("/cosmos/base/tendermint/v1beta1/node_info"))?.default_node_info.network.string,
              !net.isEmpty else { return nil }
        let hash = (try? await rest.get("/cosmos/base/tendermint/v1beta1/blocks/1"))?.block_id.hash.string
            .flatMap { Data(base64Encoded: $0) }.flatMap { $0.count == 32 ? $0 : nil }
        return ChainIdentity(chainID: net, genesis: hash.map { String($0.hexString.prefix(16)) })
    }

    public func noteRoot(_ root: Fr) async throws -> NoteRootRecord? {
        let j = try await rest.get("/earth/shielded/v1/roots/\(root.hex)")
        guard j.record.exists, Self.field(j.record.root) == root else { return nil }
        return NoteRootRecord(valid: j.valid.bool(default: false), treeSize: j.record.tree_size.uint64(default: 0), height: j.record.height.uint64,
                              expiresAt: j.expires_at.exists ? j.expires_at.int64 : nil)
    }

    public func identityTree(height: UInt64?) async throws -> TreeState {
        let (j, pinned) = try await at("/earth/personhood/v1/identity_tree", height)
        return TreeState(size: j.size.uint64(default: 0), root: Self.field(j.latest_root), pinned: pinned)
    }

    public func stakeTree(height: UInt64?) async throws -> TreeState {
        let (j, pinned) = try await at("/earth/shieldedstaking/v1/stake_tree", height)
        return TreeState(size: j.size.uint64(default: 0), root: Self.field(j.root), pinned: pinned)
    }
}
