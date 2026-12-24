package network.erth.wallet.crypto

import network.erth.wallet.Constants
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class Bech32AddressTest {

    @Test
    fun decodeWithHrpRoundTripsValidAddresses() {
        val payload20 = ByteArray(20) { (it + 1).toByte() }
        val payload32 = ByteArray(32) { (it + 7).toByte() }

        val acct = Bech32.encode(Constants.EARTH_PREFIX, Bech32.convertBits(payload20, 8, 5, true))
        val contract = Bech32.encode(Constants.EARTH_PREFIX, Bech32.convertBits(payload32, 8, 5, true))

        val decAcct = Bech32.decodeWithHrp(acct)
        assertEquals(Constants.EARTH_PREFIX, decAcct.hrp)
        assertArrayEquals(payload20, decAcct.data)
        assertTrue(EarthWallet.isValidAddress(acct))
        assertTrue(EarthWallet.isValidContractAddress(acct))

        val decContract = Bech32.decodeWithHrp(contract)
        assertEquals(Constants.EARTH_PREFIX, decContract.hrp)
        assertArrayEquals(payload32, decContract.data)
        assertFalse(EarthWallet.isValidAddress(contract))
        assertTrue(EarthWallet.isValidContractAddress(contract))
    }

    @Test
    fun rejectsSpoofedMultiSeparatorHrp() {
        val payload20 = ByteArray(20) { 0x2a }
        val payload32 = ByteArray(32) { 0x3b }

        // H-3 regression: an address whose HRP itself starts with "earth1" (e.g. "earth1spoof")
        // has a valid Bech32 checksum under HRP "earth1spoof" and startsWith("earth1"),
        // but must NEVER pass EarthWallet.isValidAddress or isValidContractAddress.
        val spoof20 = Bech32.encode("earth1spoof", Bech32.convertBits(payload20, 8, 5, true))
        val spoof32 = Bech32.encode("earth1spoof", Bech32.convertBits(payload32, 8, 5, true))

        assertTrue(spoof20.startsWith("earth1"))
        assertTrue(spoof32.startsWith("earth1"))
        assertEquals("earth1spoof", Bech32.decodeWithHrp(spoof20).hrp)
        assertEquals("earth1spoof", Bech32.decodeWithHrp(spoof32).hrp)

        assertFalse(EarthWallet.isValidAddress(spoof20))
        assertFalse(EarthWallet.isValidContractAddress(spoof20))
        assertFalse(EarthWallet.isValidAddress(spoof32))
        assertFalse(EarthWallet.isValidContractAddress(spoof32))
    }

    @Test
    fun rejectsWrongHrpUppercaseAndBadLength() {
        val payload20 = ByteArray(20) { 0x11 }
        val payload16 = ByteArray(16) { 0x11 }

        val cosmos = Bech32.encode("cosmos", Bech32.convertBits(payload20, 8, 5, true))
        val valoper = Bech32.encode("earthvaloper", Bech32.convertBits(payload20, 8, 5, true))
        val shortEarth = Bech32.encode(Constants.EARTH_PREFIX, Bech32.convertBits(payload16, 8, 5, true))
        val validEarth = Bech32.encode(Constants.EARTH_PREFIX, Bech32.convertBits(payload20, 8, 5, true))

        assertFalse(EarthWallet.isValidAddress(cosmos))
        assertFalse(EarthWallet.isValidContractAddress(cosmos))
        assertFalse(EarthWallet.isValidAddress(valoper))
        assertFalse(EarthWallet.isValidContractAddress(valoper))
        assertFalse(EarthWallet.isValidAddress(shortEarth))
        assertFalse(EarthWallet.isValidContractAddress(shortEarth))
        assertFalse(EarthWallet.isValidAddress(validEarth.uppercase()))
        assertFalse(EarthWallet.isValidContractAddress(validEarth.uppercase()))
    }
}
