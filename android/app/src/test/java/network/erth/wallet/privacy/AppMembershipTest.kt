package network.erth.wallet.privacy

import com.google.protobuf.ByteString
import network.erth.earth.proto.shielded.Bundle
import network.erth.earth.proto.shielded.MsgExecuteContractPrivate
import network.erth.wallet.crypto.Bech32
import network.erth.wallet.crypto.EarthWallet
import network.erth.wallet.privacy.tx.PrivateMsgs
import network.erth.wallet.privacy.zk.Privacy
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class AppMembershipTest {
    companion object {
        const val ZOO_CONTRACT = "earth14hj2tavq8fpesdwxxcu44rty3hh90vhujrvcmstl4zr3txmfvw9sc2aa9c"
        const val STANDARD_ACCOUNT = "earth13ysugyz4la7kfrmgsfdhk203ujt0jgcpw2avmg"
    }

    @Test
    fun contractAddressValidationAccepts20And32ByteBech32() {
        assertTrue(EarthWallet.isValidContractAddress(ZOO_CONTRACT))
        assertTrue(EarthWallet.isValidContractAddress(STANDARD_ACCOUNT))

        assertTrue(EarthWallet.isValidAddress(STANDARD_ACCOUNT))
        assertFalse(EarthWallet.isValidAddress(ZOO_CONTRACT))

        assertFalse(EarthWallet.isValidContractAddress(""))
        assertFalse(EarthWallet.isValidContractAddress(ZOO_CONTRACT.uppercase()))
        assertFalse(EarthWallet.isValidContractAddress("cosmos14hj2tavq8fpesdwxxcu44rty3hh90vhujrvcmstl4zr3txmfvw9s4hmalr"))
        assertFalse(EarthWallet.isValidContractAddress("earth14hj2tavq8fpesdwxxcu44rty3hh90vhujrvcmstl4zr3txmfvw9sc2aa9d"))
    }

    @Test
    fun appScopeAndSignalMatchChainGoVectors() {
        val scope = Privacy.appScope(
            contract = ZOO_CONTRACT,
            appScope = "zoo:round:1:ticket:1".toByteArray(Charsets.UTF_8),
        )
        assertEquals(
            "274a35381f1fa2d960ff0e4b463ffe08beb4a11f55deb50f4c8caf41babb121b",
            scope.toHex(),
        )

        val signal = Privacy.appSignal(
            chainId = "earth-3",
            contract = ZOO_CONTRACT,
            payload = "payload-123".toByteArray(Charsets.UTF_8),
        )
        assertEquals(
            "1e8b3886a26867a693bee24975ca64cc2f9264bd143ed4cb4622653e76556338",
            signal.toHex(),
        )
    }

    @Test
    fun appScopeIsolation() {
        val s1 = Privacy.appScope(ZOO_CONTRACT, "zoo:round:1:ticket:1".toByteArray(Charsets.UTF_8))
        val s2 = Privacy.appScope(ZOO_CONTRACT, "zoo:round:1:ticket:2".toByteArray(Charsets.UTF_8))
        val otherContract = Privacy.appScope(STANDARD_ACCOUNT, "zoo:round:1:ticket:1".toByteArray(Charsets.UTF_8))

        assertNotEquals(s1, s2)
        assertNotEquals(s1, otherContract)
        assertNotEquals(s1, Privacy.claimScope(1))
        assertNotEquals(s1, Privacy.caretakerScope())
        assertNotEquals(s1, Privacy.handleScope())
    }

    @Test
    fun msgExecuteContractPrivateSighashWith32ByteContract() {
        val msg = MsgExecuteContractPrivate.newBuilder()
            .setBundle(Bundle.getDefaultInstance())
            .setContract(ZOO_CONTRACT)
            .setMsg(ByteString.copyFromUtf8("{\"private_enter_round\":{}}"))
            .setWasmGasLimit(3_500_000L)
            .setFee(100L)
            .build()
        val decoded = Bech32.decode(ZOO_CONTRACT)
        assertEquals(32, decoded.size)
        // Must not throw when computing sighash over a 32-byte CosmWasm contract address.
        val sighash = PrivateMsgs.sighash(msg, "earth-4", PrivateMsgs.TxFields())
        assertFalse(sighash.isZero)
    }
}
