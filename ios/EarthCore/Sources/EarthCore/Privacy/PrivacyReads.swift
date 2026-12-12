import BigInt
import Foundation

/// The chain reads the wallet's private msgs are built from. Ports
/// PrivacyChainReads (PrivacyWallet.kt). Nothing here takes a note, a
/// nullifier or an identity of this wallet.
public protocol PrivacyChainReads: Sendable {
    func personhoodParams() async throws -> PrivacyReads.PersonhoodParams
    /// x/personhood Query/LeaseBounds: what every predecessor bound is computed from, never Params.
    func leaseBounds() async throws -> PrivacyReads.LeaseBounds
    func ballotInputs(proposalID: UInt64, optionID: UInt64) async throws -> PrivacyReads.BallotInputs
    func epochNumber() async throws -> UInt64
    func snapshot(proposalID: UInt64) async throws -> PrivacyReads.Snapshot
    /// Every Groundworks vote (chain-wide: a wallet finds its own by its notes' tags).
    func groundworksVotes() async throws -> [PrivacyReads.GroundworksVote]
    /// x/shieldedstaking params.min_position: the least weight (uerth) a Groundworks vote carries.
    func minGroundworksVote() async throws -> UInt64
    /// The Groundworks fund's options a split may name now (not removed); nil: unknown.
    func groundworksOptions() async throws -> Set<UInt64>?
    /// x/shieldedstaking Query/StakeNullifierTree{start, limit} (at most 1000 a page).
    func stakeNullifierTree(start: UInt64, limit: Int) async throws -> PrivacyReads.NfTreePage
    /// x/shieldedstaking Query/DebtTree{start, limit} (at most 1000 a page).
    func debtTree(start: UInt64, limit: Int) async throws -> PrivacyReads.DebtTreePage
    /// x/shieldedstaking Query/Validators, every page at one height: what
    /// every staking quote reads. Never a query about one validator (asked
    /// shortly before a public msg, it would tie the asking IP to that intent).
    func validators() async throws -> PrivacyReads.ValidatorList
    /// x/shieldedstaking params.min_delegation (uerth, and the least derth one may credit).
    func minDelegation() async throws -> UInt64
    /// About when an undelegation booked in `epoch` is paid, from chain-wide
    /// timing alone (the current epoch, epoch length, x/staking's unbonding
    /// time): never a query about this wallet's undelegation. Nil: unknown.
    func unbondDueBy(epoch: UInt64) async -> Int64?
    /// The chain's stake vintages (v1.3.0): its base and current vintage, from
    /// Query/VintageInfo (names no validator: the same question from every
    /// wallet). Nil when the chain does not serve the query (it predates
    /// v1.3.0); throws when the node cannot be read.
    func vintageContext() async throws -> VintageCtx?
    /// Query/VintageBooks read whole: every validator's live, retiring and
    /// retired (not fully withdrawn) vintages, by denom (never a question
    /// about one validator this wallet holds). Nil before v1.3.0.
    func vintageBooks() async throws -> [String: PrivacyReads.VintageBook]?
}

public extension PrivacyChainReads {
    func unbondDueBy(epoch: UInt64) async -> Int64? { nil }
    func vintageContext() async throws -> VintageCtx? { nil }
    func vintageBooks() async throws -> [String: PrivacyReads.VintageBook]? { nil }
    func minGroundworksVote() async throws -> UInt64 { 1_000_000 }
    func groundworksOptions() async throws -> Set<UInt64>? { nil }
}

public enum PrivacyReads {
    public struct PersonhoodParams: Sendable, Equatable {
        public let caretakerVoteSeconds: Int64
        public let identityRootWindowSeconds: Int64
        /// handle_lease_seconds (27) and handle_renewal_seconds (26); zero falls back to the chain's defaults.
        public let handleLeaseSeconds: Int64
        public let handleRenewalSeconds: Int64
        /// current_date_max_skew_seconds (7; 0: the node did not say): how long
        /// a failed registration may still land after its current_date.
        public let currentDateMaxSkewSeconds: Int64
        /// registration_validity_seconds: a registration lapses this long after its block time.
        public let registrationValiditySeconds: Int64
        public init(caretakerVoteSeconds: Int64, identityRootWindowSeconds: Int64,
                    handleLeaseSeconds: Int64 = Handles.defaultLeaseSeconds, handleRenewalSeconds: Int64 = Handles.defaultRenewalSeconds,
                    currentDateMaxSkewSeconds: Int64 = 0, registrationValiditySeconds: Int64 = 365 * 86_400) {
            self.caretakerVoteSeconds = caretakerVoteSeconds; self.identityRootWindowSeconds = identityRootWindowSeconds
            self.handleLeaseSeconds = handleLeaseSeconds; self.handleRenewalSeconds = handleRenewalSeconds
            self.currentDateMaxSkewSeconds = currentDateMaxSkewSeconds; self.registrationValiditySeconds = registrationValiditySeconds
        }
    }

    /// x/personhood Query/LeaseBounds: the lease lengths the
    /// chain's predecessor bounds use now (the longest handle lease ever in
    /// force; the caretaker lease including a held longer one after a cut),
    /// the activation margin, and both bounds at `blockTime`. Every
    /// max_predecessor a handle claim or a new caretaker split names comes
    /// from here, never from Params, which may be shorter.
    public struct LeaseBounds: Sendable, Equatable {
        public var blockTime: Int64
        public var activationMarginSeconds: Int64
        public var handleLeaseSeconds: Int64
        public var handleClaimBound: Int64
        public var caretakerLeaseSeconds: Int64
        public var caretakerCastBound: Int64
        public var caretakerLeaseHoldUntil: Int64
        /// The earliest day a MsgClaimAnmlDays run may start now; 0 on a chain without the msg (before v1.4.0).
        public var claimEarliestDay: Int64
        public init(blockTime: Int64, activationMarginSeconds: Int64, handleLeaseSeconds: Int64, handleClaimBound: Int64,
                    caretakerLeaseSeconds: Int64, caretakerCastBound: Int64, caretakerLeaseHoldUntil: Int64 = 0, claimEarliestDay: Int64 = 0) {
            self.blockTime = blockTime; self.activationMarginSeconds = activationMarginSeconds
            self.handleLeaseSeconds = handleLeaseSeconds; self.handleClaimBound = handleClaimBound
            self.caretakerLeaseSeconds = caretakerLeaseSeconds; self.caretakerCastBound = caretakerCastBound
            self.caretakerLeaseHoldUntil = caretakerLeaseHoldUntil; self.claimEarliestDay = claimEarliestDay
        }
    }

    /// x/assembly BallotInputs: the membership statement of a proposal's
    /// current round or an option's removal ballot.
    public struct BallotInputs: Sendable {
        public let scope: Fr
        public let excludedDsc: Fr
        public let excludedCountry: Fr
        public let maxActivation: UInt64
        public let round: UInt64
        public let ballotID: UInt64
        /// max_predecessor (7): the double-vote bound; max_activation is no bound for ballots.
        public let maxPredecessor: UInt64
        public init(scope: Fr, excludedDsc: Fr, excludedCountry: Fr, maxActivation: UInt64, round: UInt64, ballotID: UInt64,
                    maxPredecessor: UInt64 = PrivacyHash.noBound) {
            self.scope = scope; self.excludedDsc = excludedDsc; self.excludedCountry = excludedCountry
            self.maxActivation = maxActivation; self.round = round; self.ballotID = ballotID; self.maxPredecessor = maxPredecessor
        }
    }

    public struct Snapshot: Sendable {
        public let root: Fr
        public let treeSize: UInt64
        /// The block the proposal entered voting at; a position created at
        /// or after it cannot vote. 0 when unknown.
        public let height: Int64
        /// rate_v (ERTH per derth) per validator at the snapshot: what a
        /// stake vote's derth weighs.
        public let rates: [String: Decimal]
        /// The stake nullifier tree's root and size (sentinel included) at the
        /// same moment; nil: a snapshot from before stake votes stopped
        /// spending, which takes no stake vote.
        public let nfRoot: Fr?
        public let nfSize: UInt64
        /// The current stake vintage when the snapshot was taken (v1.3.0; 0
        /// before): a note of a later vintage is not under its root and votes nothing.
        public let vintage: UInt32
        public init(root: Fr, treeSize: UInt64, height: Int64 = 0, rates: [String: Decimal] = [:], nfRoot: Fr? = nil, nfSize: UInt64 = 0,
                    vintage: UInt32 = 0) {
            self.root = root; self.treeSize = treeSize; self.height = height; self.rates = rates; self.nfRoot = nfRoot; self.nfSize = nfSize
            self.vintage = vintage
        }
    }

    /// Query/StakeNullifierTree: the values at leaf start+1.. in insertion order, and the tree's current size.
    public struct NfTreePage: Sendable {
        public let values: [Fr]
        public let size: UInt64
        public init(values: [Fr], size: UInt64) { self.values = values; self.size = size }
    }

    /// A Groundworks vote (public): a stake note's derth at `validator`
    /// voting `splits`, stored under the note's tag H(TAG_GW, nk, rho); its
    /// owner is not known. `weight`: derth x the validator's epoch rate (0
    /// when a reset made it stale).
    public struct GroundworksVote: Sendable, Equatable, Identifiable {
        public let id: UInt64
        public let validator: String
        public let derth: UInt64
        public let weight: UInt64
        public let tag: Fr
        public let splits: [UInt64: UInt64]
        /// When the vote stops counting (a chain before v1.3.0); 0 since it:
        /// the field is reserved and absent (a stake vote has no lease, it ends
        /// with its vintage).
        public let splitExpiresAt: Int64
        /// Moved-in derth voting pending: counted from `maturesAt` (when its move's window closes).
        public let pending: UInt64
        public let maturesAt: Int64
        /// The voting note's stake vintage (YYYYMM; 0 before v1.3.0).
        public let vintage: UInt32
        public init(id: UInt64, validator: String, derth: UInt64, weight: UInt64 = 0, tag: Fr, splits: [UInt64: UInt64], splitExpiresAt: Int64,
                    pending: UInt64 = 0, maturesAt: Int64 = 0, vintage: UInt32 = 0) {
            self.id = id; self.validator = validator; self.derth = derth; self.weight = weight; self.tag = tag
            self.splits = splits; self.splitExpiresAt = splitExpiresAt; self.pending = pending; self.maturesAt = maturesAt
            self.vintage = vintage
        }
    }

    /// One (validator, vintage) of Query/VintageBooks: a live vintage (msgs
    /// accepted), a retiring one (past `retiresAt`, still earning in the
    /// validator's book, refusing every msg; withdrawable from `withdrawFrom`,
    /// the epoch end that books it) or a retired one not fully withdrawn,
    /// which its notes withdraw from pro rata.
    public struct VintageBook: Sendable, Equatable {
        public enum State: String, Sendable { case live, retiring, retired }
        public let validator: String
        public let vintage: UInt32
        public let denom: String
        public let state: State
        /// 00:00 UTC on the 1st of vintage + 13 (unix seconds).
        public let retiresAt: Int64
        /// Retired: what is left to withdraw (supply and its value).
        public let remainingSupply: BigUInt
        public let remainingValue: BigUInt
        /// Retired: when the retirement was booked (unix seconds; the epoch end).
        public let retiredAt: Int64
        /// The chain's expected_completion (unix seconds): when a retiring or
        /// retired vintage's held value is paid (exact while its unbonding
        /// runs, an estimate before it is undelegated); 0 when it has matured
        /// (a withdrawal is paid in the next block) or for a live vintage.
        public let expectedCompletion: Int64
        /// Retiring: about when it can be withdrawn (the current epoch's end; 0 otherwise).
        public let withdrawFrom: Int64
        /// Immutable power-of-10 derth scale for this vintage (>= 1; 1 before v1.6.0).
        public let scale: UInt64

        public init(validator: String, vintage: UInt32, denom: String, state: State, retiresAt: Int64,
                    remainingSupply: BigUInt = 0, remainingValue: BigUInt = 0, retiredAt: Int64 = 0,
                    expectedCompletion: Int64 = 0, withdrawFrom: Int64 = 0, scale: UInt64 = 1) {
            self.validator = validator; self.vintage = vintage; self.denom = denom; self.state = state; self.retiresAt = retiresAt
            self.remainingSupply = remainingSupply; self.remainingValue = remainingValue; self.retiredAt = retiredAt
            self.expectedCompletion = expectedCompletion; self.withdrawFrom = withdrawFrom; self.scale = max(1, scale)
        }

        /// Whether a retired vintage's held payout has matured: a withdrawal is then paid in the next block.
        public var matured: Bool { state == .retired && expectedCompletion == 0 }

        /// What withdrawing `derth` pays: floor(derth x remaining_value /
        /// remaining_supply), all of remaining_value for the whole supply (the
        /// chain's withdrawal). Nil past one note's value (the chain refuses
        /// it, 1103: withdraw in parts) or past the supply.
        public func value(_ derth: UInt64) -> UInt64? {
            guard state == .retired, remainingSupply > 0, BigUInt(derth) <= remainingSupply else { return nil }
            let w = BigUInt(derth) == remainingSupply ? remainingValue : BigUInt(derth) * remainingValue / remainingSupply
            return w <= BigUInt(Int64.max) ? UInt64(w) : nil
        }

        /// The most derth one withdrawal takes: the largest d whose share
        /// floor(d x remaining_value / remaining_supply) fits one note (2^63-1).
        public var maxWithdrawal: UInt64 {
            guard state == .retired, remainingSupply > 0 else { return 0 }
            let cap = BigUInt(Int64.max)
            if remainingValue <= cap { return UInt64(Swift.min(remainingSupply, BigUInt(UInt64.max))) }
            // d x V < (cap + 1) x S  <=>  d <= ((cap + 1) x S - 1) / V
            let d = ((cap + 1) * remainingSupply - 1) / remainingValue
            return UInt64(Swift.min(d, remainingSupply, BigUInt(UInt64.max)))
        }
    }

    /// x/assembly's open removal ballots (public; every one).
    public struct RemovalBallot: Sendable, Identifiable {
        public let optionID: UInt64
        public let ballotID: UInt64
        public let openedAt: Int64
        public let closesAt: Int64
        public let yes: Int64
        public let no: Int64
        public var id: UInt64 { optionID }
    }

    public struct Epoch: Sendable {
        public let number: UInt64
        public let startTime: Int64
        public let endTime: Int64
    }

    /// shieldedstaking params.epoch_seconds and x/staking params.unbonding_time, in seconds.
    public struct StakingTiming: Sendable {
        public let epochSeconds: Int64
        public let unbondingSeconds: Int64
    }

    public static let bondStatusBonded = "BOND_STATUS_BONDED"
    public static let bondStatusUnbonded = "BOND_STATUS_UNBONDED"

    /// One entry of x/shieldedstaking Query/Validators (ORCHARD_DESIGN 12.2):
    /// what a delegation, undelegation, redelegation or stake vote at
    /// `validator` is quoted from. B = `backing`, S = `supply` (rate = B / S,
    /// exact integers; `rate` the chain's LegacyDec of it, for display), the
    /// queue P = `pendingDelegation`, U = `pendingUndelegation`, the module's
    /// delegation D = `delegation` and unwithdrawn rewards W = `rewards`
    /// (B = D + W + P - U), x/staking's `status` ("" for a book whose
    /// validator x/staking removed), `jailed`, `tombstoned`, whether a
    /// delegation or a redelegation into it is taken now (`delegatable`, else
    /// `refusal`, the chain's reason), and the module's redelegation record
    /// out of it per destination (`redelegations`, what MsgRedelegate's gas
    /// grows with). Ports PrivacyChainReads.ValidatorQuote.
    public struct ValidatorQuote: Sendable, Equatable {
        public var validator: String
        public var backing: BigUInt
        public var supply: BigUInt
        public var pendingDelegation: BigUInt
        public var pendingUndelegation: BigUInt
        public var delegation: BigUInt
        public var rewards: BigUInt
        public var rate: Decimal
        /// The rate at the last epoch end (book.epoch_rate): what a Groundworks vote weighs at.
        public var epochRate: Decimal
        public var status: String
        public var jailed: Bool
        public var tombstoned: Bool
        public var delegatable: Bool
        public var refusal: String
        public var moniker: String
        /// x/staking's commission rate, a fraction (0.10 for 10%).
        public var commission: Double
        /// x/staking's bonded tokens (the validator's whole stake, not the module's).
        public var tokens: BigUInt
        public var redelegations: [String: RedelegationLoad]
        /// Current finest derth scale of the validator book (power of 10, >= 1).
        public var scale: UInt64

        public init(validator: String, backing: BigUInt, supply: BigUInt, pendingDelegation: BigUInt = 0, pendingUndelegation: BigUInt = 0,
                    delegation: BigUInt? = nil, rewards: BigUInt = 0, rate: Decimal? = nil, epochRate: Decimal? = nil,
                    status: String = PrivacyReads.bondStatusBonded,
                    jailed: Bool = false, tombstoned: Bool = false, delegatable: Bool = true, refusal: String = "", moniker: String = "",
                    commission: Double = 0, tokens: BigUInt = 0, redelegations: [String: RedelegationLoad] = [:], scale: UInt64 = 1) {
            self.validator = validator; self.backing = backing; self.supply = supply
            self.pendingDelegation = pendingDelegation; self.pendingUndelegation = pendingUndelegation
            self.delegation = delegation ?? (backing + pendingUndelegation > pendingDelegation ? backing + pendingUndelegation - pendingDelegation : 0)
            self.rewards = rewards
            self.rate = rate ?? (supply == 0 ? 1 : (Decimal(string: String(backing)) ?? 0) / (Decimal(string: String(supply)) ?? 1))
            self.epochRate = epochRate ?? self.rate
            self.status = status; self.jailed = jailed; self.tombstoned = tombstoned; self.delegatable = delegatable
            self.refusal = refusal; self.moniker = moniker; self.commission = commission; self.tokens = tokens
            self.redelegations = redelegations; self.scale = max(1, scale)
        }

        public var removed: Bool { status.isEmpty }
        public var bonded: Bool { status == PrivacyReads.bondStatusBonded }

        /// Whether a move out of here leaves the queue first (8.7 step 3): no
        /// slash can reach the stake (x/staking unbonded or removed it, or the
        /// bonded part D - U is nothing). Otherwise the value leaves the queue
        /// and the bonded stake pro rata.
        public var queueFirst: Bool { removed || status == PrivacyReads.bondStatusUnbonded || delegation <= pendingUndelegation }

        /// The queue a move draws on: P, and W, which a move withdraws into it first.
        public var queue: BigUInt { pendingDelegation + rewards }
    }

    /// RedelegationLoad: the pair's x/staking record, its `entries` and `countedEntries` (those of positive height).
    public struct RedelegationLoad: Sendable, Equatable {
        public let entries: UInt64
        public let countedEntries: UInt64
        public init(entries: UInt64, countedEntries: UInt64) { self.entries = entries; self.countedEntries = countedEntries }
    }

    /// Query/Validators, every page, read at one `height`.
    public struct ValidatorList: Sendable, Equatable {
        public let height: Int64
        public let validators: [ValidatorQuote]
        private let byOperator: [String: Int]

        public init(height: Int64, validators: [ValidatorQuote]) {
            self.height = height; self.validators = validators
            var m: [String: Int] = [:]
            for (i, v) in validators.enumerated() where m[v.validator] == nil { m[v.validator] = i }
            byOperator = m
        }

        public subscript(_ valoper: String) -> ValidatorQuote? { byOperator[valoper].map { validators[$0] } }

        /// x/staking's bonded tokens, every bonded validator's: what the staking emission is shared over.
        public var bondedTokens: BigUInt { validators.filter(\.bonded).reduce(BigUInt(0)) { $0 + $1.tokens } }

        /// `valoper`'s entry; a validator the list does not carry has no book and no x/staking record.
        public func of(_ valoper: String) throws -> ValidatorQuote {
            guard let v = self[valoper] else { throw PrivacyError("the chain lists no validator \(valoper)") }
            return v
        }
    }

    /// x/shieldedstaking Query/DebtTree{start, limit}: the
    /// slash debt tree's rows from leaf start+1 in insertion order (each with
    /// its latest retained), its size (sentinel included, 0 before the first
    /// row) and current root, the label window and the clear_before a proof
    /// may name now. The whole tree, paged: nothing names a move of ours.
    public struct DebtTreePage: Sendable {
        public let rows: [(key: Fr, retained: UInt64)]
        public let size: UInt64
        public let root: Fr
        public let windowSeconds: UInt64
        public let clearBefore: UInt64
        public init(rows: [(key: Fr, retained: UInt64)], size: UInt64, root: Fr, windowSeconds: UInt64, clearBefore: UInt64) {
            self.rows = rows; self.size = size; self.root = root; self.windowSeconds = windowSeconds; self.clearBefore = clearBefore
        }
    }
}

