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
import network.erth.earth.proto.shielded.MsgExecuteContractPrivate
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
import network.erth.wallet.privacy.PrivacyWallet.Companion.DERTH_PREFIX
import network.erth.wallet.privacy.PrivacyWallet.Companion.FEE
import network.erth.wallet.privacy.PrivacyWallet.Companion.LP_PREFIX

/** A private send of [amount] [denom] to [to]; the fee comes out of ERTH notes. */
internal fun PrivacyWallet.sendImpl(to: ShieldedAddress, denom: String, amount: Long, memo: ByteArray = ByteArray(0), counterparty: String = ""): TxResult {
    requireTransferable(denom)
    return run(Act(PrivateActivityKind.SEND, counterparty), assemble = sendAssembly(to, denom, amount, memo))
}

/** What [send] would charge (simulated with placeholder nullifiers, nothing proven): for a confirm sheet. */
internal fun PrivacyWallet.quoteSendImpl(to: ShieldedAddress, denom: String, amount: Long, memo: ByteArray = ByteArray(0)): PrivateTxEngine.Quote {
    requireTransferable(denom)
    return quote(sendAssembly(to, denom, amount, memo))
}

internal fun PrivacyWallet.sendAssembly(to: ShieldedAddress, denom: String, amount: Long, memo: ByteArray): (Long) -> Assembled = { fee ->
    val b = bundle(listOf(NoteOut.to(to, denom, amount, memo)), mapOf(FEE to fee))
    Assembled(listOf(b)) { bs, _, _ -> MsgSend.newBuilder().setBundle(bs[0]).setFee(fee).build() }
}

/**
 * Unshields so that [receiver] gets exactly [amount] [denom], the fee from
 * ERTH notes. With [feeFromAmount] (ERTH only) the receiver gets [amount]
 * less the fee instead: the bundle releases exactly [amount], so the most
 * a wallet holds can leave in one go (Max).
 */
internal fun PrivacyWallet.unshieldImpl(receiver: String, denom: String, amount: Long, feeFromAmount: Boolean = false, memo: String = ""): TxResult {
    requireTransferable(denom)
    // The chain refuses an unshield to any module account.
    PrivateMsgs.moduleAccountOf(network.erth.wallet.crypto.Bech32.decode(receiver))?.let {
        throw IllegalArgumentException("$receiver is the $it module account; it cannot receive an unshield")
    }
    require(!denom.startsWith(LP_PREFIX)) { "LP shares leave the pool only by a withdrawal" }
    require(!feeFromAmount || denom == FEE) { "only an ERTH unshield pays its fee from the amount" }
    // The memo (an exchange's deposit tag) is bound by the sighash.
    return run(Act(PrivateActivityKind.UNSHIELD, receiver), memo) { fee ->
        val release = if (feeFromAmount) {
            require(amount > fee) { "the amount must exceed the ${fee}uerth fee" }
            mapOf(FEE to amount)
        } else {
            plus(mapOf(denom to amount), FEE, fee)
        }
        val b = bundle(release = release)
        Assembled(listOf(b)) { bs, _, _ -> MsgSend.newBuilder().setBundle(bs[0]).setReceiver(receiver).setFee(fee).build() }
    }
}

/**
 * Consolidates [denom]: its smallest spendable notes (as many as one
 * bundle carries) become one, the fee paid from ERTH notes (for ERTH,
 * from the merged notes themselves). Only needed when a balance is spread
 * over more notes than max_actions_per_bundle.
 */
internal fun PrivacyWallet.mergeImpl(denom: String): TxResult = run(Act(PrivateActivityKind.MERGE)) { fee ->
    val budget = if (denom == FEE) maxActions() else maxActions() - 1
    val ns = NoteSelection.spendable(store.state.notes, denom).sortedBy { it.note.value }.take(budget)
    require(ns.size >= 2) { "nothing to merge" }
    if (denom == FEE) require(Amounts.exactSum(ns) { it.note.value } > fee) { "these notes do not cover the ${fee}uerth fee" }
    val b = bundle(release = mapOf(FEE to fee), forced = ns)
    Assembled(listOf(b)) { bs, _, _ -> MsgSend.newBuilder().setBundle(bs[0]).setFee(fee).build() }
}

/** Spendable note counts per denom holding more than one note. */
internal fun PrivacyWallet.mergeableImpl(): Map<String, Int> =
    store.state.notes.filter { it.unspent && it.pendingAt == null && it.note.value > 0 }
        .groupBy { it.note.denom }.mapValues { it.value.size }
        .filter { (_, n) -> n >= 2 }

/**
 * A note to self for MsgShield (transparent coins into the pool; signed,
 * so built by the caller's key): the chain mints it, so it carries a v2
 * ciphertext of fresh secrets, which sync opens against the shield's
 * public amount.
 */
@Suppress("UNUSED_PARAMETER")
internal fun PrivacyWallet.shieldOutputImpl(denom: String, amount: Long): NoteOut = mint(denom).also { expect(PrivateActivityKind.SHIELD, it) }

internal fun PrivacyWallet.proveAppMembershipImpl(
    contract: String,
    request: AppMembershipRequest,
): AppMembershipProof {
    require(network.erth.wallet.crypto.EarthWallet.isValidContractAddress(contract)) { "invalid contract address" }
    require(request.appScope.size in 1..256) { "app_scope must be 1..256 bytes" }
    require(request.signal.size <= 4096) { "signal exceeds 4096 bytes" }
    val scope = Privacy.appScope(contract, request.appScope)
    val sig = Privacy.appSignal(chainId, contract, request.signal)
    val maxAct = if (request.maxActivation == 0L) Privacy.NO_BOUND else request.maxActivation
    val maxPred = if (request.maxPredecessor == 0L) Privacy.NO_BOUND else request.maxPredecessor
    val witness = synchronized(this) {
        val spec = membership(
            scope = scope,
            excludedDsc = Fr.ZERO,
            excludedCountry = Fr.ZERO,
            maxActivation = maxAct,
            maxPredecessor = maxPred,
        )
        spec.witness(sig)
    }
    val proof = engine.proveMembership(witness)
    return AppMembershipProof(
        root = witness.root.toBytes(),
        nullifier = witness.nullifier.toBytes(),
        proof = proof,
    )
}

internal fun PrivacyWallet.executeContractPrivateTemplateImpl(
    contract: String,
    msgTemplate: String,
    membershipRequests: List<AppMembershipRequest>,
    funds: Map<String, Long> = emptyMap(),
    wasmGasLimit: Long = 1_000_000L,
    counterparty: String = "",
): TxResult {
    if (membershipRequests.isNotEmpty()) {
        sync()
    }
    var resolved = msgTemplate
    for ((idx, req) in membershipRequests.withIndex()) {
        val proof = proveAppMembership(contract, req)
        resolved = resolved
            .replace("{{PROOF_${idx}_ROOT}}", okio.ByteString.of(*proof.root).base64())
            .replace("{{PROOF_${idx}_NULLIFIER}}", okio.ByteString.of(*proof.nullifier).base64())
            .replace("{{PROOF_${idx}_PROOF}}", okio.ByteString.of(*proof.proof).base64())
    }
    val payload = resolved.toByteArray(Charsets.UTF_8)
    require(payload.size <= 64 * 1024) { "resolved contract payload exceeds 64 KB" }
    // Validate JSON object shape
    org.json.JSONObject(resolved)
    return executeContractPrivate(
        contract = contract,
        msg = payload,
        funds = funds,
        wasmGasLimit = wasmGasLimit,
        counterparty = counterparty,
    )
}

/**
 * Executes a CosmWasm contract anonymously via `MsgExecuteContractPrivate`,
 * optionally depositing shielded funds into the contract's shielded vault
 * (`wasm_vault`) with automatic shielded refund on revert.
 */
internal fun PrivacyWallet.executeContractPrivateImpl(
    contract: String,
    msg: ByteArray,
    funds: Map<String, Long> = emptyMap(),
    wasmGasLimit: Long = 1_000_000L,
    counterparty: String = "",
): TxResult {
    require(network.erth.wallet.crypto.EarthWallet.isValidContractAddress(contract)) { "invalid contract address" }
    require(funds.values.all { it >= 0L }) { "funds must be non-negative" }
    val positiveFunds = funds.filterValues { it > 0L }
    require(positiveFunds.size <= 1) { "executeContractPrivate supports at most one positive fund denom" }
    positiveFunds.keys.forEach { requireTransferable(it) }
    val refund = positiveFunds.keys.firstOrNull()?.let { mint(it) }
    return run(Act(PrivateActivityKind.SEND, counterparty.ifEmpty { contract }, listOfNotNull(refund))) { fee ->
        val release = plus(positiveFunds, FEE, fee)
        val b = bundle(release = release)
        Assembled(listOf(b)) { bs, _, _ ->
            MsgExecuteContractPrivate.newBuilder()
                .setBundle(bs[0])
                .setContract(contract)
                .setMsg(ByteString.copyFrom(msg))
                .setWasmGasLimit(wasmGasLimit)
                .setFee(fee)
                .setRefundPc(ByteString.copyFrom(refund?.pc?.toBytes() ?: ByteArray(0)))
                .setRefundCiphertext(ByteString.copyFrom(refund?.ciphertext ?: ByteArray(0)))
                .build()
        }
    }
}

internal fun PrivacyWallet.requireTransferable(denom: String) {
    require(!denom.startsWith(DERTH_PREFIX)) { "stake is owner-locked: it cannot be sent or unshielded" }
}
