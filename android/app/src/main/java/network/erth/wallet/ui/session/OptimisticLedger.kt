package network.erth.wallet.ui.session

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.json.JSONObject

/**
 * Shared optimistic transaction overlay read across Wallet, Earn, and Swap.
 *
 * Effects are applied the instant a transaction is accepted and reconciled
 * automatically once the confirmed block lands (or expired after TTL).
 */
data class OptimisticEffect(
    val hash: String,
    val createdAtMs: Long = System.currentTimeMillis(),
    val publicDeltas: Map<String, Long> = emptyMap(),
    val shieldedDeltas: Map<String, Long> = emptyMap(),
    val stakedErthDelta: Long = 0L,
    val claimingAnml: Boolean = false,
) {
    fun isExpired(nowMs: Long = System.currentTimeMillis()): Boolean =
        nowMs - createdAtMs > TTL_MS

    companion object {
        private const val TTL_MS = 90_000L
    }
}

object OptimisticLedger {
    private val _effects = MutableStateFlow<List<OptimisticEffect>>(emptyList())
    val effects: StateFlow<List<OptimisticEffect>> = _effects.asStateFlow()

    fun apply(effect: OptimisticEffect) {
        val now = System.currentTimeMillis()
        _effects.value = listOf(effect) + _effects.value.filter {
            !it.isExpired(now) && (effect.hash.isBlank() || !it.hash.equals(effect.hash, ignoreCase = true))
        }
    }

    fun reconcile(hash: String?) {
        val now = System.currentTimeMillis()
        _effects.value = _effects.value.filter {
            !it.isExpired(now) && (hash.isNullOrBlank() || !it.hash.equals(hash, ignoreCase = true))
        }
    }

    fun clear() {
        _effects.value = emptyList()
    }

    fun publicDelta(denom: String): Long {
        val now = System.currentTimeMillis()
        return _effects.value.filter { !it.isExpired(now) }.sumOf { it.publicDeltas[denom] ?: 0L }
    }

    fun shieldedDelta(denom: String): Long {
        val now = System.currentTimeMillis()
        return _effects.value.filter { !it.isExpired(now) }.sumOf { it.shieldedDeltas[denom] ?: 0L }
    }

    fun stakedDelta(): Long {
        val now = System.currentTimeMillis()
        return _effects.value.filter { !it.isExpired(now) }.sumOf { it.stakedErthDelta }
    }
}

/**
 * Lightweight local snapshot cache for strictly non-private public balances.
 * Private notes and shielded balances remain exclusively inside the encrypted
 * PrivacyStore.
 */
object ChainCache {
    private const val PREFS = "earth_chain_cache_v1"

    fun loadPublicBalances(context: Context, address: String): Map<String, String>? {
        val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString("bal_$address", null) ?: return null
        return runCatching {
            val obj = JSONObject(raw)
            buildMap {
                obj.keys().forEach { k -> put(k, obj.getString(k)) }
            }
        }.getOrNull()
    }

    fun savePublicBalances(context: Context, address: String, balances: Map<String, String>) {
        runCatching {
            val obj = JSONObject()
            balances.forEach { (k, v) -> obj.put(k, v) }
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .edit()
                .putString("bal_$address", obj.toString())
                .apply()
        }
    }

    fun clear(context: Context) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().clear().apply()
    }
}
