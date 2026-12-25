package network.erth.wallet.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import network.erth.wallet.Constants
import network.erth.wallet.chain.Dex
import network.erth.wallet.chain.math.StakingApr
import network.erth.wallet.chain.math.SwapMath
import network.erth.wallet.privacy.Amounts
import network.erth.wallet.privacy.PrivacySession
import network.erth.wallet.privacy.PrivacyWallet
import network.erth.wallet.privacy.StakeRound
import network.erth.wallet.privacy.Vintages
import network.erth.wallet.privacy.chain.PrivacyQueries
import network.erth.wallet.privacy.tx.PrivateMsgs
import network.erth.wallet.ui.components.formatUerth
import network.erth.wallet.ui.earn.DelegationRow
import network.erth.wallet.ui.earn.EarnScreen
import network.erth.wallet.ui.earn.MoveStakeSheet
import network.erth.wallet.ui.earn.PrivateStakeRow
import network.erth.wallet.ui.earn.StakeSheet
import network.erth.wallet.ui.earn.UnstakingRow
import network.erth.wallet.ui.earn.longDay
import network.erth.wallet.ui.earn.stakeAmount
import network.erth.wallet.ui.earn.validatorDetail
import network.erth.wallet.ui.swap.LiquidityAction
import network.erth.wallet.ui.swap.LiquiditySheet
import network.erth.wallet.ui.swap.unbondingWaitDescription
import network.erth.wallet.ui.tx.TxConfirmDetails
import network.erth.wallet.ui.tx.TxController
import java.math.BigDecimal
import java.math.BigInteger

/** Which direction the stake sheet was opened in. */
internal enum class StakeIntent { Stake, Unstake, Move }

@Composable
internal fun EarthEarnRoute(env: EarthRouteEnv) {
    val tx = env.tx
    val state = env.state
    val loaded = env.loaded
    val host = env.host
    val earnState = env.earnState
    val privacyState = env.privacyState
    val marketsState = env.marketsState

    LaunchedEffect(Unit) { env.privacy.refresh() }
    EarnScreen(
        state = earnState,
        pools = marketsState?.pools,
        swapFeePercent = marketsState?.swapFeePercent,
        lpOptionShare = marketsState?.lpOptionShare ?: 0.0,
        lpUnbondings = marketsState?.unbondings.orEmpty(),
        lpShares = env.shares,
        onAddLiquidity = { host.liquidity = LiquidityAction.Add to it },
        onRemoveLiquidity = { host.liquidity = LiquidityAction.Remove to it },
        onStake = { host.stakingFor = it; host.staking = StakeIntent.Stake },
        onUnstake = { host.stakingFor = it; host.staking = StakeIntent.Unstake },
        onMove = { host.stakingFor = it; host.staking = StakeIntent.Move },
        canStake = privacyState != null,
        balancesVisible = env.balancesVisible,
        // The wallet's stake notes per validator (StakeRound.lines).
        privateStake = privacyState?.let { ps ->
            StakeRound.lines(
                notes = ps.stakeNotes,
                leaving = ps.leaving,
                rate = { v -> earnState?.derthRates?.get(v) ?: BigDecimal.ONE },
            ).map { line ->
                val h = privacyState.stake.firstOrNull { it.denom == line.denom }
                val q = earnState?.all?.firstOrNull { it.validator == line.validator }
                PrivateStakeRow(
                    validator = line.validator,
                    moniker = env.monikerOf(line.validator),
                    derth = line.derth,
                    valueUerth = h?.retiredValue ?: line.value,
                    earningUerth = if (h?.retired == true) 0.0 else StakingApr.earningPart(line.derth, q?.supply, q?.delegation),
                    free = h?.free ?: 0L,
                    locked = h?.locked ?: 0L,
                    lockedUerth = env.derthValue(h?.locked ?: 0L, line.validator),
                    lockedUntil = h?.lockedUntil,
                    notes = h?.notes ?: 0,
                    mergeable = h?.mergeable ?: false,
                    standing = earnState?.all?.firstOrNull { it.validator == line.validator }?.let { StakeRound.Standing.of(it) },
                    commission = earnState?.commissionOf(line.validator) ?: 0.0,
                    denom = line.denom,
                    retiresAt = h?.retiresAt ?: 0L,
                    retired = h?.retired ?: false,
                    retiring = h?.retiring ?: false,
                    withdrawFrom = h?.withdrawFrom ?: 0L,
                )
            }
        },
        unstaking = state?.unstaking?.map { u ->
            UnstakingRow(
                key = u.txHash,
                validator = u.validator,
                moniker = env.monikerOf(u.validator),
                valueUerth = u.value ?: env.derthValue(u.derth, u.validator),
                dueBy = u.dueBy,
            )
        },
        onMerge = { denom ->
            tx.requestPrivate(
                details = TxConfirmDetails(
                    action = "Merge stake notes",
                    msgTypeUrl = PrivateMsgs.RESTAKE,
                    balanceUerth = 0L,
                    recipient = Vintages.parse(denom)?.validator ?: denom,
                    recipientLabel = "Validator",
                ),
                shieldedErth = loaded.shieldedErthUerth,
                run = { ctx -> PrivacySession.wallet(ctx).restake(denom).hash },
            )
        },
        // Every check-in due, on one confirmation: a tx per note, in turn.
        onCheckIn = {
            env.scope.launch {
                val items = withContext(Dispatchers.IO) { runCatching { PrivacySession.wallet(env.context).checkIns() } }
                items.onFailure { tx.showFailure("Check in", it) }.onSuccess { list ->
                    if (list.isEmpty()) {
                        tx.showFailure("Check in", IllegalStateException("Nothing to check in right now."))
                        return@onSuccess
                    }
                    val total = Amounts.satSum(list) { env.derthValue(it.amount, it.validator) }
                    val kept = list.filter { it.keptExposed > 0 }
                    tx.requestPrivate(
                        details = TxConfirmDetails(
                            action = "Check in stake",
                            msgTypeUrl = PrivateMsgs.CHECK_IN,
                            balanceUerth = 0L,
                            amountLabel = "Stake",
                            amountValue = "${formatUerth(total)} ERTH",
                            recipient = if (list.size == 1) "1 transaction" else "${list.size} transactions, one per note",
                            recipientLabel = "Sends",
                            rows = listOf("Earns until" to longDay(Vintages.retiresAt(Vintages.monthOf(env.now)))),
                            notes = listOfNotNull(
                                // An open move label's exposure must stay in its vintage.
                                kept.takeIf { it.isNotEmpty() }?.let { k ->
                                    val until = k.mapNotNull { it.keptUntil }.maxOrNull()
                                    "${formatUerth(Amounts.satSum(k) { env.derthValue(it.keptExposed, it.validator) })} ERTH moved here recently stays behind" +
                                        (until?.let { " until ${longDay(it)}" } ?: "") + "; check it in after that."
                                },
                                haircutNote(Amounts.satSum(list) { it.haircut }, null),
                            ),
                        ),
                        shieldedErth = loaded.shieldedErthUerth,
                        run = { ctx ->
                            PrivacySession.wallet(ctx).checkInAll().lastOrNull()?.hash
                                ?: throw IllegalStateException("Nothing to check in right now.")
                        },
                    )
                }
            }
        },
        // A retired row: its payout, now or at the held payout's maturity.
        onWithdraw = { denom ->
            env.scope.launch {
                val quote = withContext(Dispatchers.IO) { runCatching { PrivacySession.wallet(env.context).quoteWithdraw(denom) } }
                quote.onFailure { tx.showFailure("Withdraw", it) }.onSuccess { q ->
                    tx.requestPrivate(
                        details = TxConfirmDetails(
                            action = "Withdraw stake",
                            msgTypeUrl = PrivateMsgs.UNDELEGATE,
                            balanceUerth = 0L,
                            amountLabel = "You receive",
                            amountValue = "${formatUerth(q.value)} ERTH",
                            recipient = env.monikerOf(q.validator),
                            recipientLabel = "From validator",
                            rows = listOf(
                                "Arrives" to when {
                                    q.paysNow -> "In the next block"
                                    q.paysAt != null -> "About ${longDay(q.paysAt)}"
                                    else -> "When its unbonding completes"
                                },
                            ),
                            notes = listOfNotNull(
                                "Not earning since ${longDay(q.retiredAt)}.",
                                // One withdrawal pays at most one note's worth: a larger share leaves in parts.
                                if (q.parts > 1) "Sent as ${q.parts} transactions." else null,
                                haircutNote(q.haircut, null),
                            ),
                        ),
                        shieldedErth = loaded.shieldedErthUerth,
                        run = { ctx -> PrivacySession.wallet(ctx).withdraw(q).hash },
                    )
                }
            }
        },
        modifier = env.inset,
    )
}

@Composable
internal fun EarthEarnSheets(env: EarthRouteEnv) {
    val tx = env.tx
    val state = env.state
    val loaded = env.loaded
    val host = env.host
    val earnState = env.earnState
    val privacyState = env.privacyState
    val marketsState = env.marketsState

    host.staking?.let { intent ->
        // What may leave each validator's live vintage now: moved-in stake
        // whose window is open stays where it is (refused up front,
        // explained); a retired vintage is only withdrawn. A row's key is its
        // stake denom; a validator held in more than one vintage says which.
        val holdings = privacyState?.stake.orEmpty().filter { !it.retired }
        val derthRows = holdings.filter { it.free > 0 }.map { h ->
            val several = holdings.count { it.validator == h.validator } > 1
            DelegationRow(
                validatorOperator = h.denom,
                moniker = env.monikerOf(h.validator) + if (several && h.retiresAt > 0) " · until ${longDay(h.retiresAt)}" else "",
                amountUerth = h.free,
                commission = earnState?.commissionOf(h.validator) ?: 0.0,
            )
        }
        if (intent == StakeIntent.Move) {
            MoveStakeSheet(
                initial = host.stakingFor,
                sourceDetail = { "${stakeAmount(env.derthValue(it.amountUerth, it.validatorOperator))} ERTH" },
                destinationDetail = { validatorDetail(earnState?.totalBondedUerth ?: 0L, it.commission) },
                sources = derthRows,
                destinations = earnState?.validators.orEmpty(),
                onDismiss = { host.staking = null },
                onConfirm = { src, dst, amount ->
                    host.staking = null
                    env.scope.launch {
                        // The chain's own numbers first (live rates, the
                        // debt tree): the sheet shows what the tx will carry.
                        val quote = withContext(Dispatchers.IO) { runCatching { PrivacySession.wallet(env.context).quoteMove(src, dst, amount) } }
                        quote.onFailure { tx.showFailure("Move stake", it) }.onSuccess { q ->
                            tx.requestPrivate(
                                details = TxConfirmDetails(
                                    action = "Move stake",
                                    msgTypeUrl = PrivateMsgs.REDELEGATE,
                                    balanceUerth = 0L,
                                    amountLabel = "Moves",
                                    amountValue = "${formatUerth(q.amount)} derth (${formatUerth(q.value)} ERTH)",
                                    recipient = "${env.monikerOf(q.src)} → ${env.monikerOf(q.dst)}\n${q.dst}",
                                    recipientLabel = "From → to",
                                    rows = listOf("Arrives as" to "${formatUerth(q.dstDerth)} derth or more"),
                                    notes = listOfNotNull(
                                        // A consequence, not an explanation: the stake is held there for the window.
                                        "Can't move, unstake or lock it again for about ${q.windowSeconds / 86_400} days.",
                                        haircutNote(q.haircut, env.monikerOf(q.src)),
                                    ),
                                ),
                                shieldedErth = loaded.shieldedErthUerth,
                                run = { ctx -> PrivacySession.wallet(ctx).redelegate(q).hash },
                            )
                        }
                    }
                },
            )
            return@let
        }
        val stake = intent == StakeIntent.Stake
        StakeSheet(
            title = if (stake) "Stake" else "Unstake",
            choices = if (stake) earnState?.pickList.orEmpty() else derthRows,
            initial = host.stakingFor,
            unit = if (stake) "ERTH" else "derth",
            rowLabel = if (stake) "To" else "From",
            pickFirst = !stake,
            detailFor = { v ->
                if (stake) validatorDetail(earnState?.totalBondedUerth ?: 0L, v.commission)
                else "${stakeAmount(env.derthValue(v.amountUerth, v.validatorOperator))} ERTH"
            },
            capFor = { v ->
                if (stake) {
                    // M-3: reserve the private gas estimate (50,000 uerth) so Max fits the confirmation sheet.
                    (loaded.shieldedErthUerth - TxController.feeFor(TxController.PRIVATE_GAS_ESTIMATE)).coerceAtLeast(0)
                } else {
                    v.amountUerth
                }
            },
            confirmLabel = if (stake) "Stake" else "Unstake",
            onDismiss = { host.staking = null },
            onConfirm = { validator, amount ->
                host.staking = null
                env.scope.launch {
                    if (stake) {
                        // The quote: the derth the chain credits at the live rate, less a margin.
                        val quote = withContext(Dispatchers.IO) { runCatching { PrivacySession.wallet(env.context).quoteDelegate(validator, amount) } }
                        quote.onFailure { tx.showFailure("Stake ERTH", it) }.onSuccess { q ->
                            tx.requestPrivate(
                                details = TxConfirmDetails(
                                    action = "Stake ERTH",
                                    msgTypeUrl = PrivateMsgs.DELEGATE,
                                    balanceUerth = 0L,
                                    amountLabel = "Amount",
                                    amountValue = "${formatUerth(q.amount)} ERTH",
                                    recipient = validator,
                                    recipientLabel = "Validator",
                                    rows = listOf("You receive" to "${formatUerth(q.derth)} derth"),
                                    notes = listOfNotNull(
                                        haircutNote(q.haircut, null),
                                    ),
                                ),
                                shieldedErth = loaded.shieldedErthUerth,
                                run = { ctx -> PrivacySession.wallet(ctx).delegate(q).hash },
                            )
                        }
                    } else {
                        // The quote: the value at the validator's live rate, and any cleared label's cut.
                        val quote = withContext(Dispatchers.IO) { runCatching { PrivacySession.wallet(env.context).quoteUndelegate(validator, amount) } }
                        quote.onFailure { tx.showFailure("Unstake", it) }.onSuccess { q ->
                            val cut = q.haircut
                            tx.requestPrivate(
                                details = TxConfirmDetails(
                                    action = "Unstake",
                                    msgTypeUrl = PrivateMsgs.UNDELEGATE,
                                    balanceUerth = 0L,
                                    amountLabel = "Amount",
                                    amountValue = "${formatUerth(amount)} derth (${formatUerth(q.value)} ERTH)",
                                    recipient = q.validator,
                                    recipientLabel = "From validator",
                                    notes = listOfNotNull(haircutNote(cut, null)),
                                ),
                                shieldedErth = loaded.shieldedErthUerth,
                                // A stake proof spends two notes (at most one
                                // holding moved-in stake): spread over more, it
                                // is refused with "merge them first".
                                run = { ctx -> PrivacySession.wallet(ctx).undelegate(q.denom, amount, maxHaircut = cut).hash },
                            )
                        }
                    }
                }
            },
        )
    }

    host.liquidity?.let { (action, pool) ->
        LiquiditySheet(
            action = action,
            pool = pool,
            // The fee comes out of the same ERTH being deposited, so the
            // spendable figure has to exclude it or "max" builds a deposit the
            // ante handler cannot charge for. A reserve rather than a single
            // fee, for the same reason as staking: withdrawing this liquidity
            // later is itself a transaction that has to be payable.
            // Pool 1's token is ANML, which only notes hold: both legs and
            // the fee come from shielded balances there, in one bundle, and
            // its LP shares are share notes.
            erthAvailable = (
                if (pool.tokenDenom == Dex.SHIELDED_ONLY) {
                    loaded.shieldedErthUerth - TxController.feeFor(TxController.PRIVATE_GAS_ESTIMATE)
                } else {
                    loaded.balanceUerth - TxController.GAS_RESERVE_UERTH
                }
                ).coerceAtLeast(0),
            tokenAvailable = if (pool.tokenDenom == Dex.SHIELDED_ONLY) {
                loaded.shielded[pool.tokenDenom] ?: 0L
            } else {
                loaded.holdings.firstOrNull { it.denom == pool.tokenDenom }?.amount ?: 0L
            },
            // Pool 1's shares are private: share notes (dexlp/<id>) in the pool.
            shareBalance = if (pool.tokenDenom == Dex.SHIELDED_ONLY) {
                loaded.shielded[Dex.shareDenom(pool.id)] ?: 0L
            } else {
                loaded.holdings.firstOrNull { it.denom == Dex.shareDenom(pool.id) }?.amount ?: 0L
            },
            balancesKnown = state != null,
            unbondingSeconds = marketsState?.lpUnbondingSeconds ?: 0L,
            onDismiss = { host.liquidity = null },
            onConfirm = { chosenAction, erthIn, tokenIn, sharesOut ->
                host.liquidity = null
                val adding = chosenAction == LiquidityAction.Add
                val tokenSym = pool.tokenDenom.removePrefix("u").uppercase()
                val waitDesc = unbondingWaitDescription(marketsState?.lpUnbondingSeconds ?: 0L)
                if (adding && pool.tokenDenom == Dex.SHIELDED_ONLY) {
                    tx.requestPrivate(
                        details = TxConfirmDetails(
                            action = "Add liquidity",
                            msgTypeUrl = PrivateMsgs.ADD_LIQUIDITY_SHIELDED,
                            balanceUerth = 0L,
                            amountLabel = "Deposit",
                            amountValue = "${formatUerth(erthIn.toLong())} ERTH + ${formatUerth(tokenIn.toLong())} $tokenSym",
                            recipient = "your private balance",
                            recipientLabel = "LP shares to",
                        ),
                        shieldedErth = loaded.shieldedErthUerth,
                        run = { ctx ->
                            PrivacySession.wallet(ctx).addLiquidityShielded(
                                pool.id, pool.tokenDenom, tokenIn.toLong(), erthIn.toLong(),
                                minShares(pool.id, erthIn, tokenIn),
                            ).hash
                        },
                    )
                    return@LiquiditySheet
                }
                if (!adding && pool.tokenDenom == Dex.SHIELDED_ONLY) {
                    // Share notes: a private withdrawal, both legs paid as
                    // notes when it matures; no account appears anywhere.
                    tx.requestPrivate(
                        details = TxConfirmDetails(
                            action = "Withdraw liquidity",
                            msgTypeUrl = PrivateMsgs.REMOVE_LIQUIDITY_SHIELDED,
                            balanceUerth = 0L,
                            amountLabel = "Shares",
                            amountValue = formatUerth(sharesOut.toLong()),
                            rows = listOf(
                                "Pool" to "ERTH / $tokenSym",
                                "Wait" to waitDesc,
                            ),
                            recipient = "your private balance",
                            recipientLabel = "Paid to",
                        ),
                        shieldedErth = loaded.shieldedErthUerth,
                        run = { ctx ->
                            // Both legs are notes: refused here, before proving, when too large.
                            PrivacyWallet.checkWithdrawalNoteLegs(
                                sharesOut, PrivacyQueries.lpShareSupply(pool.id),
                                pool.erthReserve.toBigInteger(), pool.tokenReserve.toBigInteger(), pool.tokenDenom, erthNote = true, tokenNote = true,
                            )
                            PrivacySession.wallet(ctx).removeLiquidityShielded(pool.id, pool.tokenDenom, sharesOut.toLong()).hash
                        },
                    )
                    return@LiquiditySheet
                }
                tx.request(
                    details = TxConfirmDetails(
                        action = if (adding) "Add liquidity" else "Withdraw liquidity",
                        msgTypeUrl = if (adding) {
                            "/earth.dex.v1.MsgAddLiquidity"
                        } else {
                            "/earth.dex.v1.MsgRemoveLiquidity"
                        },
                        balanceUerth = loaded.balanceUerth,
                        amountLabel = if (adding) "Deposit" else "Shares",
                        amountValue = if (adding) {
                            "${formatUerth(erthIn.toLong())} ERTH + " +
                                "${formatUerth(tokenIn.toLong())} $tokenSym"
                        } else {
                            formatUerth(sharesOut.toLong())
                        },
                        rows = if (adding) {
                            listOf("Pool" to "ERTH / $tokenSym")
                        } else {
                            listOf(
                                "Pool" to "ERTH / $tokenSym",
                                "Wait" to waitDesc,
                            )
                        },
                    ),
                    build = { ctx ->
                        val creator = walletAddress(ctx)
                        listOf(
                            if (adding) {
                                Dex.msgAddLiquidity(
                                    creator,
                                    pool.id,
                                    Constants.UERTH_DENOM,
                                    erthIn.toString(),
                                    pool.tokenDenom,
                                    tokenIn.toString(),
                                    // The same bound as the shielded deposit's.
                                    minShares(pool.id, erthIn, tokenIn),
                                )
                            } else {
                                // The ANML leg is paid as a note to us.
                                val note = if (pool.tokenDenom == Dex.SHIELDED_ONLY) {
                                    PrivacyWallet.checkWithdrawalNoteLegs(
                                        sharesOut, PrivacyQueries.lpShareSupply(pool.id),
                                        pool.erthReserve.toBigInteger(), pool.tokenReserve.toBigInteger(), pool.tokenDenom, erthNote = false, tokenNote = true,
                                    )
                                    PrivacySession.wallet(ctx).withdrawalNote()
                                } else null
                                Dex.msgRemoveLiquidity(
                                    creator,
                                    pool.id,
                                    Dex.shareDenom(pool.id),
                                    sharesOut.toString(),
                                    pc = note?.pc?.toBytes(),
                                    ciphertext = note?.ciphertext,
                                )
                            },
                        )
                    },
                )
            },
        )
    }
}

/**
 * The fewest LP shares a pool deposit accepts (public and shielded alike):
 * the shares the pool would mint now (the chain's deposit maths over fresh
 * reserves and share supply), less 1% for trades landing first. Blocking;
 * "" (no bound) only for an empty pool, which seeds at sqrt(erth x token)
 * instead. A pool or supply the node cannot read refuses the
 * deposit rather than sending it unbounded.
 */
private fun minShares(poolId: Long, erthIn: BigInteger, tokenIn: BigInteger): String {
    val pool = Dex.pools().firstOrNull { it.id == poolId } ?: throw IllegalStateException("could not read pool $poolId to bound the deposit; try again")
    val supply = PrivacyQueries.lpShareSupply(poolId)
    // Priced off the ERTH reserve the deposit will meet, pending LP rewards
    // settled in; the stored one when the node cannot simulate.
    val erthReserve = Dex.settledErthReserve(pool) ?: pool.erthReserve.toBigInteger()
    return SwapMath.minShares(erthIn, tokenIn, erthReserve, pool.tokenReserve.toBigInteger(), supply, 100)
}

/**
 * The sentence a confirm sheet shows when the tx settles a slash's cut of
 * stake moved in from another validator (the label clears at what the debt
 * tree says it is worth). Null when nothing is cut.
 */
private fun haircutNote(haircut: Long, from: String?): String? = if (haircut <= 0) null else
    "A slash of the validator this stake was moved from${from?.let { " ($it)" } ?: ""} reached it before its window closed: " +
        "${formatUerth(haircut)} derth of it is gone, and this transaction settles that."
