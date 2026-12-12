import Foundation

/// x/shielded Query/Root: a root the chain recorded, whether it is still an
/// anchor, its tree size, and the height of the block that produced it (nil:
/// the node did not say). `expiresAt`: when it stops being an anchor (0: the
/// latest root, which does not lapse; nil: the node did not say).
public struct NoteRootRecord: Sendable, Equatable {
    public let valid: Bool
    public let treeSize: UInt64
    public let height: UInt64?
    public let expiresAt: Int64?
    public init(valid: Bool, treeSize: UInt64, height: UInt64? = nil, expiresAt: Int64? = nil) {
        self.valid = valid; self.treeSize = treeSize; self.height = height; self.expiresAt = expiresAt
    }
}

/// The chain's latest block: its height and time (unix seconds; nil when the node did not say).
public struct ChainTip: Sendable, Equatable {
    public let height: UInt64
    public let time: UInt64?
    public init(height: UInt64, time: UInt64?) { self.height = height; self.time = time }
}

/// What the chain says of a tx by hash: committed, failed in its block, or unknown to it.
public enum TxStatus: Sendable, Equatable { case committed, failed, missing }

/// A tree's state as the chain reports it: size and latest recorded root
/// (nil for an empty tree); `pinned` only when the node answered at exactly
/// the height asked for (its echoed `x-cosmos-block-height`), false when that
/// height was unavailable or the echo differed and the state is some other
/// height's.
public struct TreeState: Sendable, Equatable {
    public let size: UInt64
    public let root: Fr?
    public let pinned: Bool
    public init(size: UInt64, root: Fr?, pinned: Bool = true) { self.size = size; self.root = root; self.pinned = pinned }
}

/// The chain's own view of the three trees (the LCD in the app, the fake
/// chain in tests), against which every tree the indexer served is checked
/// An indexer can omit, add or forge rows, and a wallet that
/// trusted it would show forged notes and build proofs nobody accepts.
public protocol ChainRoots: Sendable {
    /// x/shielded Query/Root for `root`: nil when the chain never recorded it.
    func noteRoot(_ root: Fr) async throws -> NoteRootRecord?
    /// x/personhood Query/IdentityTree at `height` (latest when nil).
    func identityTree(height: UInt64?) async throws -> TreeState
    /// x/shieldedstaking Query/StakeTree at `height` (latest when nil).
    func stakeTree(height: UInt64?) async throws -> TreeState
    /// x/shielded Query/Nullifier: whether `nf` is spent (nil: the node could not say).
    func nullifierSpent(_ nf: Fr) async -> Bool?
    /// x/shieldedstaking Query/StakeNullifier likewise.
    func stakeNullifierSpent(_ nf: Fr) async -> Bool?
    /// The chain's latest block height (nil: unknown).
    func latestHeight() async -> UInt64?
    /// A block's time (unix seconds): a registration's activated_at. Nil when the node cannot say.
    func blockTime(_ height: UInt64) async -> UInt64?
    /// The LCD's chain id and genesis key (first block hash, 16 hex); nil when it cannot say.
    func chainIdentity() async -> ChainIdentity?
    /// The chain's latest block, with its time when the node says it (every indexer height and time is bounded by it).
    func latestBlock() async -> ChainTip?
    /// x/shielded Query/Tree at `height`: the note tree's size then (nil: the node cannot say).
    func noteTree(height: UInt64?) async -> TreeState?
    /// A tx by `hash` (one this wallet broadcast, so the node knows it
    /// already): nil when the node could not say. A pending note is released
    /// only on missing or failed.
    func txStatus(_ hash: String) async -> TxStatus?
    /// x/shielded Query/Assets: (denom, asset id) pairs, at most
    /// `Denoms.max`; nil when the node cannot say. Each is learned only if
    /// the id is the denom's own hash.
    func assets() async -> [(denom: String, id: Fr)]?
    /// x/staking's validators, every status (public): a stake ciphertext
    /// carries derth/<valoper>'s asset id only, so a wallet restored from the
    /// mnemonic names its stake by trying each (nil: the node cannot say).
    func validatorOperators() async -> [String]?
}

public extension ChainRoots {
    func nullifierSpent(_ nf: Fr) async -> Bool? { nil }
    func stakeNullifierSpent(_ nf: Fr) async -> Bool? { nil }
    func latestHeight() async -> UInt64? { nil }
    func blockTime(_ height: UInt64) async -> UInt64? { nil }
    func chainIdentity() async -> ChainIdentity? { nil }
    func latestBlock() async -> ChainTip? { await latestHeight().map { ChainTip(height: $0, time: nil) } }
    func noteTree(height: UInt64?) async -> TreeState? { nil }
    func txStatus(_ hash: String) async -> TxStatus? { nil }
    func assets() async -> [(denom: String, id: Fr)]? { nil }
    func validatorOperators() async -> [String]? { nil }
}

/// Which chain the LCD serves: its chain id and the first 16 lowercase hex digits of its block 1 hash (nil: unavailable).
public struct ChainIdentity: Sendable, Equatable {
    public let chainID: String
    public let genesis: String?
    public init(chainID: String, genesis: String?) { self.chainID = chainID; self.genesis = genesis }
}

