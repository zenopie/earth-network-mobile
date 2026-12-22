import Foundation
import XCTest
@testable import EarthCore

final class AppMembershipTests: XCTestCase {
    static let zooContract = "earth14hj2tavq8fpesdwxxcu44rty3hh90vhujrvcmstl4zr3txmfvw9sc2aa9c"
    static let standardAccount = "earth13ysugyz4la7kfrmgsfdhk203ujt0jgcpw2avmg"

    func testContractAddressValidationAccepts20And32ByteBech32() {
        XCTAssertTrue(EarthKey.isValidContractAddress(Self.zooContract))
        XCTAssertTrue(EarthKey.isValidContractAddress(Self.standardAccount))

        // Standard account validation stays strict (20 bytes only).
        XCTAssertTrue(EarthKey.isValidAddress(Self.standardAccount))
        XCTAssertFalse(EarthKey.isValidAddress(Self.zooContract))

        // Reject invalid / wrong HRP / mixed case / bad checksum.
        XCTAssertFalse(EarthKey.isValidContractAddress(""))
        XCTAssertFalse(EarthKey.isValidContractAddress(Self.zooContract.uppercased()))
        XCTAssertFalse(EarthKey.isValidContractAddress("cosmos14hj2tavq8fpesdwxxcu44rty3hh90vhujrvcmstl4zr3txmfvw9s4hmalr"))
        XCTAssertFalse(EarthKey.isValidContractAddress("earth14hj2tavq8fpesdwxxcu44rty3hh90vhujrvcmstl4zr3txmfvw9sc2aa9d"))
    }

    func testAppScopeAndSignalMatchChainGoVectors() {
        let scope = PrivacyHash.appScope(
            contract: Self.zooContract,
            appScope: Data("zoo:round:1:ticket:1".utf8)
        )
        XCTAssertEqual(
            scope.hex,
            "274a35381f1fa2d960ff0e4b463ffe08beb4a11f55deb50f4c8caf41babb121b"
        )

        let signal = PrivacyHash.appSignal(
            chainID: "earth-3",
            contract: Self.zooContract,
            payload: Data("payload-123".utf8)
        )
        XCTAssertEqual(
            signal.hex,
            "1e8b3886a26867a693bee24975ca64cc2f9264bd143ed4cb4622653e76556338"
        )
    }

    func testAppScopeIsolation() {
        let s1 = PrivacyHash.appScope(contract: Self.zooContract, appScope: Data("zoo:round:1:ticket:1".utf8))
        let s2 = PrivacyHash.appScope(contract: Self.zooContract, appScope: Data("zoo:round:1:ticket:2".utf8))
        let otherContract = PrivacyHash.appScope(contract: Self.standardAccount, appScope: Data("zoo:round:1:ticket:1".utf8))

        XCTAssertNotEqual(s1, s2)
        XCTAssertNotEqual(s1, otherContract)
        XCTAssertNotEqual(s1, PrivacyHash.claimScope(day: 1))
        XCTAssertNotEqual(s1, PrivacyHash.caretakerScope())
        XCTAssertNotEqual(s1, PrivacyHash.handleScope())
    }

    func testMsgExecuteContractPrivateSighashWith32ByteContract() throws {
        let msg = MsgExecuteContractPrivate(
            bundle: ShieldedBundle(),
            contract: Self.zooContract,
            msg: Data("{\"private_enter_round\":{}}".utf8),
            wasmGasLimit: 3_500_000,
            fee: 100
        )
        let fields = try msg.sighashFields()
        XCTAssertEqual(fields.count, 6)
        let decoded = try Bech32.decode(Self.zooContract).data
        XCTAssertEqual(decoded.count, 32)
        XCTAssertEqual(fields[0], PrivateMsgs.bytes(Data(decoded)))
    }
}
