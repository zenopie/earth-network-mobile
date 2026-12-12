package network.erth.wallet.privacy.sync

import network.erth.wallet.privacy.zk.Fr

/**
 * x/shielded Query/Root: a root the chain recorded, whether it is still an
 * anchor, its tree size, and the height of the block that produced it (null:
 * the node did not say). [expiresAt]: when the root stops being an anchor (0:
 * the latest root, which does not lapse; null: the node did not say).
 */
data class NoteRootRecord(val valid: Boolean, val treeSize: Long, val height: Long? = null, val expiresAt: Long? = null)

/** The chain's latest block: its height and time (unix seconds; null when the node did not say). */
data class ChainTip(val height: Long, val time: Long?)

/** What the chain says of a tx by hash: committed, failed in its block, or unknown to it. */
enum class TxStatus { COMMITTED, FAILED, MISSING }

/**
 * A tree's state as the chain reports it: size and latest recorded root
 * (null for an empty tree); [pinned] only when the node answered at exactly
 * the height asked for (its echoed `x-cosmos-block-height`), false when that
 * height was unavailable or the echo differed and the state is some other
 * height's.
 */
data class TreeState(val size: Long, val root: Fr?, val pinned: Boolean = true)

/**
 * The chain's own view of the three trees (the LCD in the app, the fake
 * chain in tests), against which every tree the indexer served is
 * checked: an indexer can omit, add or forge rows, and a wallet that
 * trusted it would show forged notes and build proofs nobody accepts.
 */
interface ChainRoots {
    /** x/shielded Query/Root for [root]: null when the chain never recorded it. */
    fun noteRoot(root: Fr): NoteRootRecord?
    /** x/personhood Query/IdentityTree at [height] (latest when null). */
    fun identityTree(height: Long?): TreeState
    /** x/shieldedstaking Query/StakeTree at [height] (latest when null). */
    fun stakeTree(height: Long?): TreeState
    /** x/shielded Query/Nullifier: whether [nf] is spent (null: the node could not say). */
    fun nullifierSpent(nf: Fr): Boolean? = null
    /** x/shieldedstaking Query/StakeNullifier likewise. */
    fun stakeNullifierSpent(nf: Fr): Boolean? = null
    /** The chain's latest block height (null: unknown). */
    fun latestHeight(): Long? = null
    /** A block's time (unix seconds): a registration's activated_at. Null when the node cannot say. */
    fun blockTime(height: Long): Long? = null
    /** The LCD's chain id and genesis key (first block hash, 16 hex); null when it cannot say. */
    fun chainIdentity(): ChainIdentity? = null
    /** The chain's latest block, with its time when the node says it (every indexer height and time is bounded by it). */
    fun latestBlock(): ChainTip? = latestHeight()?.let { ChainTip(it, null) }
    /** x/shielded Query/Tree at [height]: the note tree's size then (null: the node cannot say). */
    fun noteTree(height: Long?): TreeState? = null
    /**
     * A tx by [hash] (one this wallet broadcast, so the node knows it
     * already): null when the node could not say. A pending note is released
     * only on MISSING or FAILED.
     */
    fun txStatus(hash: String): TxStatus? = null
    /**
     * x/shielded Query/Assets: (denom, asset id) pairs, at most
     * [network.erth.wallet.privacy.note.Denoms.MAX]; null when the node
     * cannot say. Each is learned only if the id is the denom's own hash.
     */
    fun assets(): List<Pair<String, Fr>>? = null
    /**
     * Every validator of Query/Validators (every status, and books whose
     * validator x/staking removed; public): a stake ciphertext carries
     * derth/<valoper>'s asset id only, so a wallet restored from the
     * mnemonic names its stake by trying each (null: the node cannot say).
     */
    fun validatorOperators(): List<String>? = null
}

/** Which chain the LCD serves: its chain id and the first 16 lowercase hex digits of its block 1 hash (null: unavailable). */
data class ChainIdentity(val chainId: String, val genesis: String?)

