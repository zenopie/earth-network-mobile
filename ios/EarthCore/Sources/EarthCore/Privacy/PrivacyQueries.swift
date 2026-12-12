import BigInt
import Foundation

/// The chain's public state the private msgs are built from, over the LCD.
/// Ports PrivacyQueries (privacy/chain/PrivacyChain.kt).
public struct PrivacyQueries: PrivacyChainReads {
    public let rest: EarthRest

    public init(rest: EarthRest = EarthRest()) { self.rest = rest }

    private func field(_ j: JSON) throws -> Fr {
        let raw = Data(base64Encoded: j.string ?? "") ?? Data()
        return raw.isEmpty ? .zero : try Fr(bytes: raw)
    }

    public func removalBallots() async throws -> [PrivacyReads.RemovalBallot] {
        try await rest.get("/earth/assembly/v1/removal_ballots").ballots.array.map { b in
            PrivacyReads.RemovalBallot(optionID: b.option_id.uint64(default: 0), ballotID: b.ballot_id.uint64(default: 0),
                                       openedAt: b.opened_at.int64(default: 0), closesAt: b.closes_at.int64(default: 0),
                                       yes: b.tally.yes.int64(default: 0), no: b.tally.no.int64(default: 0))
        }
    }

    /// LP share supply of `poolID` (bank supply of dexlp/<id>).
    /// A missing or unreadable amount is a failed read, not a zero supply:
    /// zero prices a deposit with no bound at all.
    public func lpShareSupply(poolID: UInt64) async throws -> String {
        guard let s = try await rest.get("/cosmos/bank/v1beta1/supply/by_denom?denom=dexlp/\(poolID)").amount.amount.string,
              let v = BigInt(s), v >= 0 else { throw PrivacyError("the node did not say pool \(poolID)'s share supply") }
        return v.description
    }

    public func shieldedMinFee() async throws -> UInt64 {
        let v = try await rest.get("/earth/shielded/v1/params").params.min_fee
        guard v.exists else { return 1000 }
        guard let fee = v.uint64, fee <= UInt64(Int64.max) else { throw PrivacyError("x/shielded min_fee is not a fee") }
        return fee
    }

    /// The most actions the wallet lays out in one bundle, whatever the node's param says.
    public static let maxActionsBound = 64

    /// x/shielded params.max_actions_per_bundle (default 16), bounded to [2, 64] whatever the node says.
    public func maxActionsPerBundle() async throws -> Int {
        guard let v = try await rest.get("/earth/shielded/v1/params").params.max_actions_per_bundle.uint64 else { return 16 }
        return v >= 2 ? Int(min(v, UInt64(Self.maxActionsBound))) : 16
    }

    /// The longest chain duration the wallet takes (100 years): longer is refused, never wrapped or trapped on.
    public static let maxDurationSeconds: Int64 = 100 * 365 * 86_400

    /// A protobuf JSON duration ("1814400s", "0.5s") in whole seconds, nil unless finite, non-negative and at most `maxDurationSeconds`.
    public static func durationSeconds(_ d: String) -> Int64? {
        let t = d.hasSuffix("s") ? String(d.dropLast()) : d
        guard let v = Decimal(string: t, locale: Locale(identifier: "en_US_POSIX")), !v.isNaN, v >= 0, v <= Decimal(maxDurationSeconds) else { return nil }
        var x = v, r = Decimal()
        NSDecimalRound(&r, &x, 0, .down)
        return NSDecimalNumber(decimal: r).int64Value
    }

    public func personhoodParams() async throws -> PrivacyReads.PersonhoodParams {
        let p = try await rest.get("/earth/personhood/v1/params").params
        let r = p.caretaker_vote_seconds.int64(default: 0)
        let w = p.identity_root_window_seconds.int64(default: 0)
        let l = p.handle_lease_seconds.int64(default: 0)
        let n = p.handle_renewal_seconds.int64(default: 0)
        let k = p.current_date_max_skew_seconds.int64(default: 0)
        let v = p.registration_validity_seconds.int64(default: 0)
        // Zero falls back to the chain's defaults (365 days; 30 days for the renewal period).
        // Every duration at most Handles.maxAheadSeconds, so no sum of it with a
        // time can trap (a node's 2^63 lease is not one).
        let m = Handles.maxAheadSeconds
        return PrivacyReads.PersonhoodParams(caretakerVoteSeconds: min(r > 0 ? r : 365 * 86_400, m), identityRootWindowSeconds: min(w > 0 ? w : 3_600, m),
                                             handleLeaseSeconds: min(l > 0 ? l : Handles.defaultLeaseSeconds, m),
                                             handleRenewalSeconds: min(n > 0 ? n : Handles.defaultRenewalSeconds, m),
                                             currentDateMaxSkewSeconds: min(max(k, 0), m),
                                             registrationValiditySeconds: min(v > 0 ? v : 365 * 86_400, m))
    }

    /// x/personhood Query/LeaseBounds. int64 fields arrive as JSON strings; a
    /// field that is present but not an int64 is refused.
    public func leaseBounds() async throws -> PrivacyReads.LeaseBounds {
        let j = try await rest.get("/earth/personhood/v1/lease_bounds")
        func i64(_ v: JSON, _ name: String) throws -> Int64 {
            guard v.exists else { return 0 }
            guard let x = v.int64 else { throw PrivacyError("lease_bounds \(name) is not an int64") }
            return x
        }
        return PrivacyReads.LeaseBounds(
            blockTime: try i64(j.block_time, "block_time"), activationMarginSeconds: try i64(j.activation_margin_seconds, "activation_margin_seconds"),
            handleLeaseSeconds: try i64(j.handle_lease_seconds, "handle_lease_seconds"), handleClaimBound: try i64(j.handle_claim_bound, "handle_claim_bound"),
            caretakerLeaseSeconds: try i64(j.caretaker_lease_seconds, "caretaker_lease_seconds"),
            caretakerCastBound: try i64(j.caretaker_cast_bound, "caretaker_cast_bound"),
            caretakerLeaseHoldUntil: try i64(j.caretaker_lease_hold_until, "caretaker_lease_hold_until"),
            claimEarliestDay: try i64(j.claim_earliest_day, "claim_earliest_day"))
    }

    public func ballotInputs(proposalID: UInt64, optionID: UInt64) async throws -> PrivacyReads.BallotInputs {
        let q = proposalID != 0 ? "proposal_id=\(proposalID)" : "option_id=\(optionID)"
        let j = try await rest.get("/earth/assembly/v1/ballot_inputs?\(q)")
        return PrivacyReads.BallotInputs(scope: try field(j.scope), excludedDsc: try field(j.excluded_dsc),
                                         excludedCountry: try field(j.excluded_country), maxActivation: j.max_activation.uint64(default: 0),
                                         round: j.round.uint64(default: 0), ballotID: j.ballot_id.uint64(default: 0),
                                         // Absent from an older node: 0, which only a fresh registrant meets.
                                         maxPredecessor: j.max_predecessor.uint64(default: 0))
    }

    /// One page of the handle directory (Query/Handles: handles after
    /// `start`, in order; next "" when exhausted). Only HandleDirectory
    /// calls this, from the first page to the last: never a lookup of one handle.
    public func handlesPage(start: String, limit: Int) async throws -> HandleDirectory.Page {
        var q = URLComponents()
        q.queryItems = [URLQueryItem(name: "start", value: start), URLQueryItem(name: "limit", value: String(min(max(limit, 1), 1000)))]
        let j = try await rest.get("/earth/personhood/v1/handles?" + (q.percentEncodedQuery ?? ""))
        let hs = j.handles.array.map { h in
            HandleEntry(handle: h.handle.string(default: ""), address: h.address.string(default: ""), status: h.status.string(default: ""),
                        expiresAt: h.expires_at.int64(default: 0), renewalUntil: h.renewal_until.int64(default: 0),
                        owner: Handles.owner(h.owner.string))
        }
        return HandleDirectory.Page(handles: hs, next: j.next.string(default: ""))
    }

    public func epoch() async throws -> PrivacyReads.Epoch {
        let e = try await rest.get("/earth/shieldedstaking/v1/epoch").epoch
        return PrivacyReads.Epoch(number: e.number.uint64(default: 0), startTime: e.start_time.int64(default: 0), endTime: e.end_time.int64(default: 0))
    }

    public func epochNumber() async throws -> UInt64 { try await epoch().number }

    public func unbondDueBy(epoch e: UInt64) async -> Int64? {
        guard let cur = try? await epoch(), let t = try? await stakingTiming() else { return nil }
        return PrivacyWallet.unbondDueBy(epoch: e, current: cur.number, currentStart: cur.startTime, currentEnd: cur.endTime,
                                         epochSeconds: t.epochSeconds, unbondingSeconds: t.unbondingSeconds)
    }

    public func snapshot(proposalID: UInt64) async throws -> PrivacyReads.Snapshot {
        let s = try await rest.get("/earth/shieldedstaking/v1/snapshots/\(proposalID)").snapshot
        var rates: [String: Decimal] = [:]
        for v in s.validators.array {
            if let r = Decimal(string: v.rate.string(default: "")) { rates[v.validator.string(default: "")] = r }
        }
        let nfRaw = Data(base64Encoded: s.nf_root.string(default: "")) ?? Data()
        return PrivacyReads.Snapshot(root: try field(s.root), treeSize: s.tree_size.uint64(default: 0),
                                     height: s.height.int64(default: 0), rates: rates,
                                     nfRoot: nfRaw.isEmpty ? nil : try Fr(bytes: nfRaw), nfSize: s.nf_size.uint64(default: 0),
                                     vintage: UInt32(clamping: s.vintage.uint64(default: 0)))
    }

    /// Query/StakeNullifierTree: up to `limit` (at most 1000) values from leaf start+1, in insertion order.
    public func stakeNullifierTree(start: UInt64, limit: Int) async throws -> PrivacyReads.NfTreePage {
        let j = try await rest.get("/earth/shieldedstaking/v1/stake_nullifier_tree?start=\(start)&limit=\(min(max(limit, 1), 1000))")
        let values = try j.values.array.prefix(1000).enumerated().map { i, v -> Fr in
            guard let raw = Data(base64Encoded: v.string ?? "") else { throw PrivacyError("stake nullifier \(start + 1 + UInt64(i)) is not base64") }
            return try Fr(bytes: raw)
        }
        return PrivacyReads.NfTreePage(values: values, size: j.size.uint64(default: 0))
    }

    /// Query/DebtTree: up to `limit` (at most 1000) rows from leaf start+1, the tree's size and root, the label window and clear_before.
    public func debtTree(start: UInt64, limit: Int) async throws -> PrivacyReads.DebtTreePage {
        let j = try await rest.get("/earth/shieldedstaking/v1/debt_tree?start=\(start)&limit=\(min(max(limit, 1), 1000))")
        let rows = try j.rows.array.prefix(1000).enumerated().map { i, r -> (key: Fr, retained: UInt64) in
            guard let raw = Data(base64Encoded: r.key.string ?? ""), raw.count == 32 else { throw PrivacyError("debt row \(start + 1 + UInt64(i)): key is not 32 bytes") }
            guard let ret = UInt64(r.retained.string(default: "0")), ret <= UInt64(Int64.max) else { throw PrivacyError("debt row \(start + 1 + UInt64(i)): retained") }
            return (try Fr(bytes: raw), ret)
        }
        guard let rootRaw = Data(base64Encoded: j.root.string ?? ""), rootRaw.count == 32 else { throw PrivacyError("debt_tree: no root") }
        return PrivacyReads.DebtTreePage(rows: rows, size: j.size.uint64(default: 0), root: try Fr(bytes: rootRaw),
                                         windowSeconds: j.window_seconds.uint64(default: 0), clearBefore: j.clear_before.uint64(default: 0))
    }

    /// shieldedstaking params.min_delegation (uerth).
    public func minDelegation() async throws -> UInt64 {
        try await rest.get("/earth/shieldedstaking/v1/params").params.min_delegation.uint64(default: 0)
    }

    /// The last validator list read (`validators()`): what pickers, monikers
    /// and stake values show between reads. Nil until the first.
    public static var cachedValidators: PrivacyReads.ValidatorList? { ValidatorPages.cache.get() }

    /// Query/Validators, every page at one height (ValidatorPages), kept as
    /// `cachedValidators`. Read with every sync and every quote; the only
    /// read of a validator's book, status or redelegations the app makes.
    public func validators() async throws -> PrivacyReads.ValidatorList {
        let rest = self.rest
        let list = try await ValidatorPages.readAll { key, height in
            let path = "/earth/shieldedstaking/v1/validators?pagination.limit=\(ValidatorPages.pageLimit)" +
                (key.isEmpty ? "" : "&pagination.key=" + (key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key))
            guard let height else { return try ValidatorPages.parse(try await rest.get(path)) }
            // Not served at that height (pruned, or a node behind it): read again.
            guard let (j, echo) = try? await rest.getEcho(path, height: UInt64(height)), echo == nil || echo == UInt64(height) else { return nil }
            return try ValidatorPages.parse(j)
        }
        ValidatorPages.cache.set(list)
        return list
    }

    /// Chain-wide timing, the same answer for everyone: with the epoch it says
    /// about when an undelegation is paid, so the wallet never has to ask the
    /// node about its own undelegation.
    public func stakingTiming() async throws -> PrivacyReads.StakingTiming {
        let es = try await rest.get("/earth/shieldedstaking/v1/params").params.epoch_seconds.int64(default: 0)
        let ub = try await rest.get("/cosmos/staking/v1beta1/params").params.unbonding_time.string(default: "1814400s")
        guard let seconds = Self.durationSeconds(ub) else { throw PrivacyError("unbonding_time \(ub.prefix(40)) is not a duration") }
        return PrivacyReads.StakingTiming(epochSeconds: es > 0 ? min(es, Self.maxDurationSeconds) : 86_400, unbondingSeconds: seconds)
    }

    /// Whether `e` says the node does not serve the route (a chain before the module's query).
    static func notServed(_ e: Swift.Error) -> Bool {
        if case let EarthRest.Error.http(status, _) = e { return status == 404 || status == 501 }
        return false
    }

    /// Query/VintageBooks pages read before giving up (100 entries a page).
    static let vintageBookPages = 1000

    public func vintageContext() async throws -> VintageCtx? {
        let j: JSON
        do { j = try await rest.get("/earth/shieldedstaking/v1/vintage_info") } catch { if Self.notServed(error) { return nil }; throw error }
        return try Self.vintageCtx(j)
    }

    /// The vintage clock of a VintageInfo or VintageBooks response.
    static func vintageCtx(_ j: JSON) throws -> VintageCtx {
        let cur = UInt32(clamping: j.current_vintage.uint64(default: 0)), base = UInt32(clamping: j.base_vintage.uint64(default: 0))
        guard Vintage.valid(cur), Vintage.valid(base), Vintage.index(base) <= Vintage.index(cur) else {
            throw PrivacyError("the node's stake vintages are not months (current \(cur), base \(base))")
        }
        return VintageCtx(base: base, current: cur)
    }

    public func vintageBooks() async throws -> [String: PrivacyReads.VintageBook]? {
        return try await vintageBooks(attempts: 4)
    }

    private func vintageBooks(attempts: Int) async throws -> [String: PrivacyReads.VintageBook]? {
        var key: String?
        var keys = Set<String>()
        var entries: [JSON] = []
        var ctx: VintageCtx?
        for page in 0 ... Self.vintageBookPages {
            guard page < Self.vintageBookPages else { throw PrivacyError("the node's vintage list does not end") }
            let path = "/earth/shieldedstaking/v1/vintage_books?pagination.limit=100" +
                (key.map { "&pagination.key=" + ($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0) } ?? "")
            let j: JSON
            do { j = try await rest.get(path) } catch { if Self.notServed(error) { return nil }; throw error }
            let c = try Self.vintageCtx(j)
            // One clock for the whole list: a month that turns mid-read is read again (bounded).
            if let ctx, ctx != c {
                guard attempts > 1 else { throw PrivacyError("the node's vintage clock kept changing") }
                return try await vintageBooks(attempts: attempts - 1)
            }
            ctx = c
            entries += j.entries.array
            key = j.pagination.next_key.string.flatMap { $0.isEmpty || $0 == "null" ? nil : $0 }
            guard let k = key, keys.insert(k).inserted else { break }
        }
        let retiring = entries.contains { $0.state.string(default: "") == PrivacyReads.VintageBook.State.retiring.rawValue }
        // The epoch end that books a retiring vintage (chain-wide timing: the same read from every wallet).
        let epochEnd = retiring ? ((try? await epoch())?.endTime ?? 0) : 0
        return Self.vintageBooks(entries, epochEnd: epochEnd)
    }

    /// Query/VintageBooks entries by denom; an entry that does not parse, or
    /// whose denom is not its (validator, vintage)'s, is left out.
    static func vintageBooks(_ entries: [JSON], epochEnd: Int64) -> [String: PrivacyReads.VintageBook] {
        var out: [String: PrivacyReads.VintageBook] = [:]
        for e in entries {
            let v = e.validator.string(default: ""), denom = e.denom.string(default: "")
            guard let m = UInt32(exactly: e.vintage.uint64(default: 0)), Vintage.valid(m),
                  let state = PrivacyReads.VintageBook.State(rawValue: e.state.string(default: "")),
                  let p = Vintage.parse(denom), p.valoper == v, p.month == 0 || p.month == m
            else { continue }
            let retiresAt = Vintage.retiresAt(m)
            let completion = max(0, e.expected_completion.int64(default: 0))
            let scale = max(1, e.scale.uint64(default: 1))
            switch state {
            case .live:
                out[denom] = .init(validator: v, vintage: m, denom: denom, state: .live, retiresAt: retiresAt, scale: scale)
            case .retiring:
                out[denom] = .init(validator: v, vintage: m, denom: denom, state: .retiring, retiresAt: retiresAt,
                                   expectedCompletion: completion, withdrawFrom: max(epochEnd, retiresAt), scale: scale)
            case .retired:
                let rv = e.retired
                guard let sup = BigUInt(rv.remaining_supply.string(default: "0")), let val = BigUInt(rv.remaining_value.string(default: "0"))
                else { continue }
                out[denom] = .init(validator: v, vintage: m, denom: denom, state: .retired, retiresAt: retiresAt,
                                   remainingSupply: sup, remainingValue: val, retiredAt: rv.retired_at.int64(default: 0),
                                   expectedCompletion: completion, scale: scale)
            }
        }
        return out
    }

    /// x/shieldedstaking params.min_position (uerth).
    /// Every page (the chain serves at most 100 options a page).
    public func groundworksOptions() async throws -> Set<UInt64>? {
        var out = Set<UInt64>()
        var key: String?
        var keys = Set<String>()
        repeat {
            // Capped: a node serving new keys forever is not followed.
            guard keys.count < 10_000 else { throw PrivacyError("the node's listing does not end") }
            let path = "/earth/allocation/v1/options/STREAM_ID_GROUNDWORKS" +
                (key.map { "?pagination.key=" + ($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0) } ?? "")
            let j = try await rest.get(path)
            for o in j.options.array where !o.removed.bool(default: false) { out.insert(o.id.uint64(default: 0)) }
            key = j.pagination.next_key.string.flatMap { $0.isEmpty || $0 == "null" ? nil : $0 }
            if let k = key, !keys.insert(k).inserted { throw PrivacyError("the node's options listing repeats a page") }
        } while key != nil
        return out
    }

    public func minGroundworksVote() async throws -> UInt64 {
        try await rest.get("/earth/shieldedstaking/v1/params").params.min_position.uint64(default: 1_000_000)
    }

    /// Every Groundworks vote (public); the wallet finds its own by its
    /// notes' tags. Each id once (the first served): a page repeated by a
    /// proxy or a node must not count a vote twice.
    /// One GroundworksVote as the LCD serves it. split_expires_at (11) is
    /// gone since v1.3.0 (reserved: a stake vote ends with its vintage); a
    /// chain before it still sends the lease end, read when present.
    static func groundworksVote(_ v: JSON) throws -> PrivacyReads.GroundworksVote {
        var splits: [UInt64: UInt64] = [:]
        for s in v.splits.array { splits[s.option_id.uint64(default: 0)] = s.percent.uint64(default: 0) }
        let raw = Data(base64Encoded: v.tag.string ?? "") ?? Data()
        return PrivacyReads.GroundworksVote(id: v.id.uint64(default: 0), validator: v.validator.string(default: ""),
                                            derth: v.derth.uint64(default: 0), weight: v.weight.uint64(default: 0),
                                            tag: raw.isEmpty ? .zero : try Fr(bytes: raw), splits: splits,
                                            splitExpiresAt: max(0, v.split_expires_at.int64(default: 0)),
                                            pending: v.pending.uint64(default: 0), maturesAt: max(0, v.matures_at.int64(default: 0)),
                                            vintage: UInt32(clamping: v.vintage.uint64(default: 0)))
    }

    public func groundworksVotes() async throws -> [PrivacyReads.GroundworksVote] {
        var out: [PrivacyReads.GroundworksVote] = []
        var seen = Set<UInt64>()
        var keys = Set<String>()
        var key: String?
        repeat {
            // Capped: a node serving new keys forever is not followed.
            guard keys.count < 10_000 else { throw PrivacyError("the node's listing does not end") }
            let path = "/earth/shieldedstaking/v1/groundworks_votes" +
                (key.map { "?pagination.key=" + ($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0) } ?? "")
            let j = try await rest.get(path)
            for v in j.votes.array {
                guard seen.insert(v.id.uint64(default: 0)).inserted else { continue }
                out.append(try Self.groundworksVote(v))
            }
            key = j.pagination.next_key.string.flatMap { $0.isEmpty || $0 == "null" ? nil : $0 }
            if let k = key, !keys.insert(k).inserted { throw PrivacyError("the node's groundworks votes listing repeats a page") }
        } while key != nil
        return out
    }
}

