import Foundation

extension WalletSync {
    /// Identity leaves and zeroings, up to the height the notes reached (so a
    /// registration's record note is always seen no later than its leaf).
    /// Each appended leaf at the height of an unmatched record note is tried
    /// against it: that is how a wallet restored from the mnemonic finds its
    /// registration, with no query naming it.
    func syncIdentity(_ limit: Int) async throws {
        let ceiling = store.state.notesHeight
        // Zeroings of leaves already held, first: a leaf appended below
        // carries its own zeroed_height.
        while store.state.zeroedNext <= ceiling {
            try tick()
            let page = try await indexer.identityZeroed(fromHeight: store.state.zeroedNext, limit: limit)
            try checkPage(page.blocks.reduce(0) { $0 + $1.items.count }, max(limit, Self.maxHeightPageRows))
            try await checkHeights("identity zeroing", from: store.state.zeroedNext, page)
            var updates: [UInt64: Fr] = [:]
            for (h, idxs) in page.blocks {
                if h > ceiling { break }
                for i in idxs where i < store.identityTree.size { updates[i] = .zero }
            }
            store.identityTree.updateAll(updates)
            store.mutate { $0.zeroedNext = min(page.nextHeight, ceiling &+ 1) }
            if !page.complete { break }
        }
        let recordHeights = Set(store.state.regRecords.map(\.height))
        while true {
            try tick()
            let from = Self.aligned(store.state.identityNext, limit)
            let page = try await indexer.identity(fromIndex: from, limit: limit)
            try checkPage(page.rows.count, limit)
            try await bounded("identity synced", page.syncedHeight)
            for r in page.rows {
                try await bounded("identity", r.height)
                if let z = r.zeroedHeight { try await bounded("identity zeroing", z) }
                // A row's block time is one of this chain's.
                if let t = r.time, t != 0, !timeOK(t) { throw Inconsistent(message: "identity leaf \(r.index) carries block time \(t), outside the chain's") }
            }
            // Rows already held are dropped unchecked: a leaf zeroed since reads differently.
            let rest = try fresh("identity leaf", page.rows, from: from, held: store.state.identityNext, { $0.index }) { _ in true }
            if rest.isEmpty { break }
            let take = Array(rest.prefix { $0.height <= ceiling })
            // A leaf zeroed at or below the ceiling is zero here; one zeroed
            // later is zeroed by a later pass's zeroed stream.
            store.identityTree.appendAll(take.map { r in r.zeroedHeight.map { $0 <= ceiling } == true ? .zero : r.leaf })
            // Each record keeps the leaves of its block as they pass (persisted:
            // never streamed again), and the block's time if the row carries it.
            for r in take { offerIdentityHeight(r.height) }
            for r in take where recordHeights.contains(r.height) {
                let leaf = store.identityTree.leaf(r.index)
                store.mutate { s in
                    for k in s.regRecords.indices where s.regRecords[k].height == r.height {
                        if s.regRecords[k].leaves.count < Self.maxRecordLeaves && !s.regRecords[k].leaves.contains(where: { $0.index == r.index }) {
                            s.regRecords[k].leaves.append(RegRecord.Leaf(index: r.index, leaf: leaf))
                        }
                        if let t = r.time, t > 0, s.regRecords[k].time == nil { s.regRecords[k].time = t }
                    }
                }
            }
            store.mutate { $0.identityNext += UInt64(take.count) }
            if take.count < rest.count || store.state.identityNext >= page.size || page.rows.count < limit { break }
        }
    }

    /// A uniform sample of identity row heights (registration blocks), the cover set's decoys.
    func offerIdentityHeight(_ h: UInt64) {
        store.mutate { s in
            s.identityRowsSeen &+= 1
            if s.identityHeights.count < Self.identityHeightSample { s.identityHeights.append(h); return }
            let j = UInt64.random(in: 0 ..< s.identityRowsSeen)
            if j < UInt64(Self.identityHeightSample) { s.identityHeights[Int(j)] = h }
        }
    }

    /// Matches record notes to the leaves appended at their heights (several
    /// registrations may share a block), newest record first, stopping at the
    /// newest that matched (it is the identity). Bounded, and never asking
    /// the LCD about this wallet's own registration block alone:
    ///
    ///  1. activated_at is the registration block's time. The indexer's
    ///     identity rows carry it (the record keeps it as the leaves pass):
    ///     every country (hint, unknown, then A..Z) at exactly that time, at
    ///     most 677 hashes a leaf.
    ///  2. When the rows carry no time (or it did not match), the LCD is asked
    ///     for the block times of a cover set: the record's height among
    ///     `coverSet` - 1 others drawn uniformly from the chain so far, in a
    ///     shuffled order, the same set on every retry. Its time is tried the
    ///     same way; known and unmatched, the record is given up.
    ///  3. Only when no block time can be had, the device clock's built_at is
    ///     searched outward, hinted countries over [-1h, +24h], then every
    ///     other over [-10min, +1h], resumably: the cursor and the hashes
    ///     spent are persisted, each sync spends at most `searchBudget`
    ///     hashes over all records and a record at most `recordSearchCap`.
    ///
    /// A time already tried is not tried again; a new one (or new leaves at
    /// the record's height) is, even after the record was given up.
    func matchRecords() async {
        var budget = Int64(searchBudget)
        let perTime = Self.predecessors * UInt64(Self.allCountries.count)
        for rec0 in store.state.regRecords.sorted(by: { $0.height > $1.height }) {
            if rec0.status == .matched { return }
            let leaves = rec0.leaves.filter { $0.leaf != .zero }
            if leaves.isEmpty { continue }
            guard let k = store.state.regRecords.firstIndex(where: { $0.position == rec0.position }) else { continue }
            var rec = rec0
            // New leaves since the last attempt: every time is worth trying again.
            if leaves.count > rec.leavesTried {
                rec.tried = []; rec.leavesTried = leaves.count; rec.cursor = 0
                if rec.status == .exhausted { rec.status = .open }
            }
            var found: (UInt64, Fr, UInt64, UInt64)?
            var lcdTime: UInt64?
            // 1. The indexer's block time (bounded by the chain's tip as it streamed).
            let rowTime = rec.time.flatMap { timeOK($0) ? $0 : nil }
            if let t = rowTime, !rec.tried.contains(t) {
                found = tryTime(rec, leaves, t)
                rec.tried.append(t); rec.work &+= perTime * UInt64(leaves.count)
            }
            // 2. The LCD's, asked with a cover set.
            if found == nil, rowTime.map({ rec.tried.contains($0) }) ?? true {
                let (t0, r) = await coverTime(rec)
                let t = t0.flatMap { timeOK($0) ? $0 : nil }
                rec = r
                lcdTime = t
                if let t, !rec.tried.contains(t) {
                    found = tryTime(rec, leaves, t)
                    rec.tried.append(t); rec.work &+= perTime * UInt64(leaves.count)
                }
                if found == nil, t != nil { rec.status = .exhausted }
            }
            // 3. The bounded fallback, only while no chain time is known.
            if found == nil, lcdTime == nil, rec.status == .open {
                let before = rec.work
                let r = search(rec, leaves, budget: UInt64(max(budget, 0)))
                found = r.found
                rec = r.rec
                budget -= Int64(clamping: rec.work &- before)
            }
            if found != nil { rec.status = .matched }
            let updated = rec
            store.mutate { $0.regRecords[k] = updated }
            if let (index, country, at, pred) = found {
                // The newest match is the identity: its generation's, which the wallet acts as from now on.
                let g = rec.generation
                let cur = store.state.slot(g).identity
                // At an index at least the identity's: a match there replaces
                // one made before (an identity from an unverified
                // tree, or another time, is re-matched rather than kept).
                if cur == nil || index >= cur!.leafIndex {
                    let nullifier = (cur?.leafIndex == index ? cur?.passportNullifier : nil) ?? ""
                    store.mutate {
                        $0.withSlot(g) {
                            $0.identity = IdentityRecord(leafIndex: index, dscKey: rec.dscKey, country: country, activatedAt: at, passportNullifier: nullifier,
                                                         verified: true, predecessorAt: pred)
                        }
                    }
                }
                store.mutate { $0.actAs(g) }
                return
            }
            if budget <= 0 { return }
        }
    }

    /// The predecessor_at with which `leaf` is ours at (`dscKey`, `country`,
    /// activated_at `t`), or nil. The chain sets it to the registration's own
    /// block time for a switch or re-entry, 0 for a passport never seen
    /// before, so those are the only two values to try.
    func predecessorOf(_ idc: Fr, _ leaf: Fr, dscKey: Fr, country: Fr, t: UInt64) -> UInt64? {
        (t == 0 ? [0] : [0, t]).first { PrivacyHash.identityLeaf(idc: idc, dscKey: dscKey, country: country, activatedAt: t, predecessorAt: $0) == leaf }
    }

    /// (index, country, `t`, predecessor_at) if a leaf of `rec` is ours (its generation's idc) at activated_at = `t`.
    func tryTime(_ rec: RegRecord, _ leaves: [RegRecord.Leaf], _ t: UInt64) -> (UInt64, Fr, UInt64, UInt64)? {
        var countries = [Self.countryOrZero(rec.country)]
        for c in Self.allCountries where c != countries[0] { countries.append(c) }
        let idc = keys.idc(rec.generation)
        for l in leaves {
            for c in countries {
                if let p = predecessorOf(idc, l.leaf, dscKey: rec.dscKey, country: c, t: t) { return (l.index, c, t, p) }
            }
        }
        return nil
    }

    /// `rec`'s block time from the LCD, asked together with a cover set of
    /// other heights (chosen once, uniformly over the chain so far, persisted
    /// with the record so a retry asks the same set), in a shuffled order. At
    /// most `maxCoverTries` fetches; once the LCD answered, its answer is kept
    /// and never asked again.
    func coverTime(_ rec0: RegRecord) async -> (UInt64?, RegRecord) {
        var rec = rec0
        if let t = rec.chainTime { return (t, rec) }
        if rec.coverTries >= Self.maxCoverTries { return (nil, rec) }
        if rec.cover.isEmpty {
            // Never past the chain's tip: a decoy the chain has
            // not reached yet is no decoy, the LCD sees which height is real.
            var tipHeight = rec.height
            if let t = tip { tipHeight = t.height } else if let t = try? await readTip() { tipHeight = t.height }
            let top = max(min(max(store.state.notesHeight, rec.height), tipHeight), 1)
            var set: [UInt64] = [rec.height]
            // Decoys are other registrations' blocks first (a block time is
            // asked for exactly those when restoring), then any height.
            for h in Array(Set(store.state.identityHeights.filter { $0 >= 1 && $0 <= top && $0 != rec.height })).shuffled()
                .prefix(Self.coverSet - 1) { set.append(h) }
            let want = Int(min(UInt64(Self.coverSet), max(top, 1)))
            while set.count < want {
                let h = UInt64.random(in: 1 ... max(top, 1))
                if !set.contains(h) { set.append(h) }
            }
            rec.cover = set
        }
        var t: UInt64?
        for h in rec.cover.shuffled() {
            let x = await chain.blockTime(h)
            if h == rec.height { t = x }
        }
        rec.coverTries += 1
        rec.chainTime = t
        return (t, rec)
    }

    /// The fallback search for `rec` from its persisted cursor, spending at
    /// most `budget` hashes (and the record's cap).
    func search(_ rec: RegRecord, _ leaves: [RegRecord.Leaf], budget: UInt64) -> (found: (UInt64, Fr, UInt64, UInt64)?, rec: RegRecord) {
        var hinted = [Self.countryOrZero(rec.country)]
        if hinted[0] != .zero { hinted.append(.zero) }
        let hs = Set(hinted)
        let others = Self.allCountries.filter { !hs.contains($0) }
        let narrowSteps = Self.narrowBefore + Self.narrowAfter + 1
        let total = narrowSteps + Self.wideBefore + Self.wideAfter + 1
        var out = rec
        var spent: UInt64 = 0
        let idc = keys.idc(rec.generation)
        while out.cursor < total {
            let narrow = out.cursor < narrowSteps
            let countries = narrow ? hinted : others
            let cost = Self.predecessors * UInt64(countries.count * leaves.count)
            if spent > 0 && spent + cost > budget { break }
            if out.work + cost > Self.recordSearchCap { out.status = .exhausted; return (nil, out) }
            let off = narrow ? Self.offsetAt(out.cursor, before: Self.narrowBefore, after: Self.narrowAfter)
                : Self.offsetAt(out.cursor - narrowSteps, before: Self.wideBefore, after: Self.wideAfter)
            out.cursor += 1
            out.work += cost
            spent += cost
            // Checked: a candidate that wraps, or that cannot be a block time, is skipped.
            let (t, o) = Int64(clamping: rec.builtAt).addingReportingOverflow(off)
            if o || t < 0 || !timeOK(UInt64(t)) { continue }
            for l in leaves {
                for c in countries {
                    if let p = predecessorOf(idc, l.leaf, dscKey: rec.dscKey, country: c, t: UInt64(t)) {
                        out.status = .matched
                        return ((l.index, c, UInt64(t), p), out)
                    }
                }
            }
        }
        out.status = out.cursor >= total ? .exhausted : .open
        return (nil, out)
    }

    /// A committed registration whose leaf the wallet has not matched
    /// yet. Once the local identity tree holds its index, the leaf is
    /// recomputed for the hinted country, unknown, and every A..Z pair; the
    /// identity record replaces the pending one. It is never dropped
    /// unmatched: a failure is recorded for the UI and retried.
    func resolvePending() {
        guard var p = store.state.pendingRegistration else { return }
        // Not committed yet as far as the wallet knows (PrivacyWallet.sync looks it up by hash).
        guard let index = p.leafIndex, let activatedAt = p.activatedAt else { return }
        if index >= store.identityTree.size {
            p.failure = nil
            store.mutate { $0.pendingRegistration = p }
            return
        }
        let leaf = store.identityTree.leaf(index)
        if let (country, pred) = countryFor(leaf: leaf, dscKey: p.dscKey, activatedAt: activatedAt, hint: p.countryHint, generation: p.generation) {
            // The registration's generation: the wallet acts as it from now on.
            store.mutate {
                $0.withSlot(p.generation) {
                    $0.identity = IdentityRecord(leafIndex: index, dscKey: p.dscKey, country: country, activatedAt: activatedAt,
                                                 passportNullifier: p.passportNullifier, verified: true, predecessorAt: pred)
                }
                $0.actAs(p.generation)
                $0.pendingRegistration = nil
            }
        } else {
            p.failure = leaf == .zero ? "the registration's leaf \(index) has been zeroed" : "leaf \(index) does not match this registration"
            store.mutate { $0.pendingRegistration = p }
        }
    }

    /// (country, predecessor_at) with which `leaf` is ours at `activatedAt`, or nil.
    func countryFor(leaf: Fr, dscKey: Fr, activatedAt: UInt64, hint: String = "", generation: Int = 0) -> (Fr, UInt64)? {
        if leaf == .zero { return nil }
        let idc = keys.idc(generation)
        for c in [Self.countryOrZero(hint)] + Self.allCountries {
            if let p = predecessorOf(idc, leaf, dscKey: dscKey, country: c, t: activatedAt) { return (c, p) }
        }
        return nil
    }

    public func identityStatus() -> IdentityStatus {
        Self.identityStatus(store: store, keys: keys)
    }

    static func identityStatus(store: PrivacyStore, keys: PrivacyKeys) -> IdentityStatus {
        guard let id = store.state.identity, id.leafIndex < store.identityTree.size else { return .none }
        // The identity the wallet acts as: its generation's idc.
        let want = PrivacyHash.identityLeaf(idc: keys.idc(store.state.generation), dscKey: id.dscKey, country: id.country, activatedAt: id.activatedAt,
                                            predecessorAt: id.predecessorAt)
        return store.identityTree.leaf(id.leafIndex) == want ? .live : .zeroed
    }
}
