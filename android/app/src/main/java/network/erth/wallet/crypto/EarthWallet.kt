package network.erth.wallet.crypto

import org.bitcoinj.core.ECKey

/**
 * EarthWallet
 *
 * Thin, chain-oriented facade over [WalletCrypto] (which derives earth `earth1…`
 * keys at BIP-44 coin type 118). Kept as a stable name for the `chain/` layer.
 */
object EarthWallet {

    fun deriveKey(mnemonic: String): ECKey = WalletCrypto.deriveKeyFromMnemonic(mnemonic)

    fun address(key: ECKey): String = WalletCrypto.getAddress(key)

    /** Whether [address] is a canonical lowercase Cosmos account address (20-byte payload). */
    fun isValidAddress(address: String): Boolean {
        if (address != address.lowercase()) return false
        return runCatching {
            val decoded = Bech32.decodeWithHrp(address)
            decoded.hrp == network.erth.wallet.Constants.EARTH_PREFIX && decoded.data.size == 20
        }.getOrDefault(false)
    }

    /** Whether [address] is a canonical lowercase Cosmos account (20B) or CosmWasm contract (32B) address. */
    fun isValidContractAddress(address: String): Boolean {
        if (address != address.lowercase()) return false
        return runCatching {
            val decoded = Bech32.decodeWithHrp(address)
            decoded.hrp == network.erth.wallet.Constants.EARTH_PREFIX &&
                (decoded.data.size == 20 || decoded.data.size == 32)
        }.getOrDefault(false)
    }

}
