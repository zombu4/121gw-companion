// The cells of the reading and the styles of the setting "Reading".
import Foundation
import XCTest
@testable import Meter121Kit

final class DigitsTests: XCTestCase {
    func testOffIsThreeCells() {
        XCTAssertEqual(DigitCell.layout("off", 3), [DigitCell("o"), DigitCell("f"), DigitCell("f")])
    }

    func testColonBelongsToTheCellBefore() {
        XCTAssertEqual(DigitCell.layout("12:34", 4),
                       [DigitCell("1"), DigitCell("2", colon: true), DigitCell("3"), DigitCell("4")])
    }

    func testPointsBelongToTheCellBefore() {
        XCTAssertEqual(DigitCell.layout("1.234", 4),
                       [DigitCell("1", point: true), DigitCell("2"), DigitCell("3"), DigitCell("4")])
        XCTAssertEqual(DigitCell.layout("1,5", 3), [DigitCell(" "), DigitCell("1", point: true), DigitCell("5")])
        XCTAssertEqual(DigitCell.layout(".5", 2), [DigitCell(" ", point: true), DigitCell("5")])
    }

    func testSlashOnTheDigitZeroOnly() {
        func slashes(_ text: String) -> Int { DigitCell.slashedZero(DigitCell.layout(text, 6)).filter { $0 }.count }
        XCTAssertEqual(slashes("1.0 OFL"), 1)
        XCTAssertEqual(slashes("OPEN"), 0)
        XCTAssertEqual(slashes("-0.000"), 4)
        let cells = DigitCell.layout("1.0 OFL", 6)
        let marks = DigitCell.slashedZero(cells)
        XCTAssertEqual(marks.count, cells.count)
        XCTAssertEqual(cells.indices.filter { marks[$0] }.map { cells[$0].character }, ["0"])
        XCTAssertFalse(marks[cells.firstIndex { $0.character == "O" }!])
    }

    func testStyleRawValuesAndLabels() {
        XCTAssertEqual(DigitStyle.allCases.map(\.rawValue), ["lcd", "plain", "plainSlashed"])
        XCTAssertEqual(DigitStyle.allCases.map(\.label), ["LCD", "Plain", "Plain, slashed 0"])
    }

    func testStyleCodableRoundTrip() throws {
        let data = try JSONEncoder().encode(DigitStyle.allCases)
        XCTAssertEqual(try JSONDecoder().decode([DigitStyle].self, from: data), DigitStyle.allCases)
        XCTAssertThrowsError(try JSONDecoder().decode([DigitStyle].self, from: Data("[\"other\"]".utf8)))
    }
}
