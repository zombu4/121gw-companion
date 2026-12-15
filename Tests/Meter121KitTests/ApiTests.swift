import XCTest
@testable import Meter121Kit

/// The meter API of firmware F-1.33 (ble/bfapi.s): the WHERE answer and the reasons SHOW is refused.
final class ApiTests: XCTestCase {
    func testWhereDecoded() {
        let w = MeterWhere([2, 0, 48, 0, 0])
        XCTAssertEqual(w?.dial, 2)
        XCTAssertEqual(w?.item, 48)
        XCTAssertEqual(w?.onLd, false)
        XCTAssertNil(w?.refusal)
        XCTAssertNil(MeterWhere([2, 0, 48, 0]))
    }

    func testPageLdFlag() {
        XCTAssertEqual(MeterWhere([2, 0, 39, 0, 1])?.onLd, true)
    }

    func testRefusals() {
        XCTAssertEqual(MeterWhere([2, 0, 0, 0, 1 << 1])?.refusal, "it is logging")
        XCTAssertEqual(MeterWhere([2, 0, 0, 0, 1 << 2])?.refusal, "it shows the MEM view")
        XCTAssertEqual(MeterWhere([2, 0, 0, 0, 1 << 3 | 1 << 1])?.refusal, "it is in calibration mode")
        XCTAssertEqual(MeterWhere([2, 0, 0, 0, 1 << 5])?.refusal, "it was just switched on (wait 2 s)")
        XCTAssertEqual(MeterWhere([2, 0, 0, 0, 1 << 6])?.refusal, "it restarts for an install")
        XCTAssertEqual(MeterWhere([2, 0, 22, 1, 0])?.refusal, "a SETUP page is being changed on it")
        XCTAssertNil(MeterWhere([2, 0, 0, 0, 1 << 4])?.refusal)      // MIN/MAX on: SHOW is taken
    }

    func testStallsInTheDiagnosisText() {
        let v = [0, 0, 0, 0, 0, 0, 0]
        XCTAssertTrue(TransferDiagnosis.explain(v, stalls: 2).hasSuffix("; 2 read stall(s) ended with CMD12 and the sector read again"))
        XCTAssertFalse(TransferDiagnosis.explain(v).contains("read stall"))
        XCTAssertTrue(TransferDiagnosis.explain([0, 0, 0, 0x0401, 0, 0, 0]).contains("last read: card did not return to the transfer state after the CMD12 of a stall"))   // F-1.40
        XCTAssertTrue(Version(1, 3, 9).has(.readStall))
        XCTAssertFalse(Version(1, 3, 8).has(.readStall))
    }

    func testFeatureVersion() {
        XCTAssertTrue(Version(1, 3, 3).has(.meterAPI))
        XCTAssertFalse(Version(1, 3, 2).has(.meterAPI))
    }
}
