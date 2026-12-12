package network.erth.wallet.privacy

import com.google.protobuf.ByteString
import cosmos.gov.v1.WeightedVoteOption
import network.erth.earth.proto.allocation.AllocationWeight
import network.erth.earth.proto.assembly.MsgProposeRemoval
import network.erth.earth.proto.assembly.MsgVoteProposal
import network.erth.earth.proto.assembly.MsgVoteRemoval
import network.erth.earth.proto.assembly.VoteOption
import network.erth.earth.proto.dex.MsgAddLiquidityShielded
import network.erth.earth.proto.dex.MsgNoteSwap
import network.erth.earth.proto.dex.MsgRemoveLiquidityShielded
import network.erth.earth.proto.personhood.MsgBindHandle
import network.erth.earth.proto.personhood.MsgClaimAnml
import network.erth.earth.proto.personhood.MsgClaimAnmlDays
import network.erth.earth.proto.personhood.MsgMoveCaretaker
import network.erth.earth.proto.personhood.MsgMoveHandle
import network.erth.earth.proto.personhood.MsgRegister
import network.erth.earth.proto.personhood.MsgSetCaretaker
import network.erth.earth.proto.shielded.MsgSend
import network.erth.earth.proto.shieldedstaking.MsgCheckIn
import network.erth.earth.proto.shieldedstaking.MsgDelegate
import network.erth.earth.proto.shieldedstaking.MsgRedelegate
import network.erth.earth.proto.shieldedstaking.MsgRestake
import network.erth.earth.proto.shieldedstaking.MsgStakeVote
import network.erth.earth.proto.shieldedstaking.MsgUndelegate
import network.erth.wallet.chain.math.StakingApr
import network.erth.wallet.privacy.keys.PrivacyKeys
import network.erth.wallet.privacy.keys.ShieldedAddress
import network.erth.wallet.privacy.note.OwnedNote
import network.erth.wallet.privacy.note.OwnedStakeNote
import network.erth.wallet.privacy.note.StakeLabel
import network.erth.wallet.privacy.prove.MembershipWitness
import network.erth.wallet.privacy.prove.VoteLayout
import network.erth.wallet.privacy.prove.VoteSlot
import network.erth.wallet.privacy.prove.VoteWitness
import network.erth.wallet.privacy.sync.PendingUnbond
import network.erth.wallet.privacy.sync.StakeVoteRecord
import network.erth.wallet.privacy.sync.ChainRoots
import network.erth.wallet.privacy.sync.IdentityRecord
import network.erth.wallet.privacy.sync.IdentitySlot
import network.erth.wallet.privacy.sync.PendingMove
import network.erth.wallet.privacy.tx.MoveWitnessSpec
import network.erth.wallet.privacy.prove.MoveWitness
import network.erth.wallet.privacy.sync.PendingRegistration
import network.erth.wallet.privacy.sync.PrivacyIndexer
import network.erth.wallet.privacy.sync.PrivacyStore
import network.erth.wallet.privacy.sync.WalletSync
import network.erth.wallet.privacy.tx.Assembled
import network.erth.wallet.privacy.tx.BundleBuilder
import network.erth.wallet.privacy.tx.BundlePlan
import network.erth.wallet.privacy.tx.MembershipWitnessSpec
import network.erth.wallet.privacy.tx.ClaimWitnessSpec
import network.erth.wallet.privacy.prove.ClaimWitness
import network.erth.wallet.privacy.tx.NoteOut
import network.erth.wallet.privacy.tx.NoteSelection
import network.erth.wallet.privacy.tx.PrivateChain
import network.erth.wallet.privacy.tx.PrivateMsgs
import network.erth.wallet.privacy.tx.PrivateTxEngine
import network.erth.wallet.privacy.tx.Prover
import network.erth.wallet.privacy.tx.StakePlan
import network.erth.wallet.privacy.tx.StakeSelection
import network.erth.wallet.privacy.tx.TxResult
import network.erth.wallet.privacy.tx.VoteWitnessSpec
import network.erth.wallet.privacy.zk.IndexedTree
import network.erth.wallet.privacy.zk.DebtTree
import network.erth.wallet.privacy.zk.Merkle
import network.erth.wallet.privacy.chain.PrivacyQueries
import network.erth.wallet.privacy.zk.Fr
import network.erth.wallet.privacy.zk.Privacy
import network.erth.wallet.privacy.handles.HandleEntry
import network.erth.wallet.privacy.handles.Handles
import java.math.BigDecimal

import network.erth.wallet.privacy.PrivacyWallet.*
import network.erth.wallet.privacy.PrivacyWallet.Companion.FEE
import network.erth.wallet.privacy.PrivacyWallet.Companion.LP_PREFIX
import network.erth.wallet.privacy.PrivacyWallet.Companion.lpDenom

/**
 * Swaps [amountIn] [denomIn] from notes for at least [minOut] [denomOut]
 * (any pools, through the ERTH hub), the output minted to us or to [to]
 * with a value-blind (v2) ciphertext opened against the amount the chain
 * publishes. The fee comes from the bundle's ERTH balance (the one fee
 * rule: a swap of ANML into ERTH needs an ERTH note for it too).
 */
internal fun PrivacyWallet.noteSwapImpl(denomIn: String, amountIn: Long, denomOut: String, minOut: Long, to: ShieldedAddress? = null, counterparty: String = ""): TxResult {
    require(denomIn != denomOut && amountIn > 0 && minOut > 0)
    requireTransferable(denomIn)
    val out = payout(denomOut, to)
    val mine = to == null || to.ownerPk == keys.ownerPk
    return run(Act(if (mine) PrivateActivityKind.SWAP else PrivateActivityKind.SEND, counterparty, if (mine) listOf(out) else emptyList())) { fee ->
        val b = bundle(release = plus(mapOf(denomIn to amountIn), FEE, fee))
        Assembled(listOf(b)) { bs, _, _ ->
            MsgNoteSwap.newBuilder().setBundle(bs[0]).setDenomIn(denomIn).setAmountIn(amountIn)
                .setDenomOut(denomOut).setMinAmountOut(minOut)
                .setPc(ByteString.copyFrom(out.pc.toBytes())).setCiphertext(ByteString.copyFrom(out.ciphertext)).build()
        }
    }
}

/**
 * Deposits [tokenAmount] [token] and [erthAmount] uerth from notes into
 * [poolId], in one bundle (its token balance the token leg, its uerth
 * balance less the fee the ERTH leg, named as erth_amount). The LP shares
 * are private: minted as a dexlp/<pool> note to a pc of ours. Whatever the
 * pool ratio does not take is minted back to one refund pc (a note per
 * asset, both opened by the one v2 refund ciphertext).
 */
internal fun PrivacyWallet.addLiquidityShieldedImpl(poolId: Long, token: String, tokenAmount: Long, erthAmount: Long, minShares: String): TxResult {
    require(tokenAmount > 0 && erthAmount > 0 && token != FEE)
    val refund = mint(token)
    val shares = mint(lpDenom(poolId))
    return run(Act(PrivateActivityKind.ADD_LIQUIDITY, "pool $poolId", listOf(refund, shares))) { fee ->
        val b = bundle(release = mapOf(token to tokenAmount, FEE to Math.addExact(erthAmount, fee)))
        Assembled(listOf(b)) { bs, _, _ ->
            MsgAddLiquidityShielded.newBuilder().setBundle(bs[0]).setPoolId(poolId).setMinShares(minShares)
                .setRefundPc(ByteString.copyFrom(refund.pc.toBytes())).setRefundCiphertext(ByteString.copyFrom(refund.ciphertext))
                .setSharePc(ByteString.copyFrom(shares.pc.toBytes())).setShareCiphertext(ByteString.copyFrom(shares.ciphertext))
                .setErthAmount(erthAmount).build()
        }
    }
}

/**
 * Withdraws [shares] dexlp/[poolId] from share notes: escrowed for the
 * dex's LP unbonding period with no account named, then both legs
 * (ERTH and [token]) minted to pcs of ours as notes (v2 ciphertexts).
 */
internal fun PrivacyWallet.removeLiquidityShieldedImpl(poolId: Long, token: String, shares: Long): TxResult {
    require(shares > 0)
    val erth = mint(FEE)
    val tok = mint(token)
    // Both legs are minted once the LP unbonding ends: received rows of their own.
    expect(PrivateActivityKind.LP_PAYOUT, erth, tok)
    return run(Act(PrivateActivityKind.REMOVE_LIQUIDITY, "pool $poolId")) { fee ->
        val b = bundle(release = mapOf(lpDenom(poolId) to shares, FEE to fee))
        Assembled(listOf(b)) { bs, _, _ ->
            MsgRemoveLiquidityShielded.newBuilder().setBundle(bs[0]).setPoolId(poolId)
                .setErthPc(ByteString.copyFrom(erth.pc.toBytes())).setErthCiphertext(ByteString.copyFrom(erth.ciphertext))
                .setTokenPc(ByteString.copyFrom(tok.pc.toBytes())).setTokenCiphertext(ByteString.copyFrom(tok.ciphertext))
                .build()
        }
    }
}

/** Private LP shares per pool id (dexlp/<id> notes). */
internal fun PrivacyWallet.lpSharesImpl(): Map<Long, Long> = poolBalances().filterKeys { it.startsWith(LP_PREFIX) }
    .mapNotNull { (d, v) -> d.removePrefix(LP_PREFIX).toLongOrNull()?.let { it to v } }.toMap()

/**
 * The note a pool-1 MsgRemoveLiquidity names for its ANML leg (signed by
 * the provider's transparent key): pc and v2 ciphertext to us, since the
 * payout is priced when the withdrawal matures.
 */
internal fun PrivacyWallet.withdrawalNoteImpl(): NoteOut = payout("uanml", null).also { expect(PrivateActivityKind.LP_PAYOUT, it) }

/**
 * Where a chain-priced payment goes (a swap's or a MsgBuyAnml's output,
 * a withdrawal's token leg): a pc of fresh secrets, ours or [to]'s, with
 * a value-blind (v2) ciphertext the owner opens once the chain publishes
 * the amount.
 */
internal fun PrivacyWallet.payoutImpl(denom: String, to: ShieldedAddress?): NoteOut =
    if (to == null || to.ownerPk == keys.ownerPk) mint(denom) else NoteOut.blindTo(to, denom)
