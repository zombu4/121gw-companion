// The colour of the reading (setting "Reading colour").
import XCTest
@testable import Meter121Kit

final class ReadingColorTests: XCTestCase {
    func testPresetsAreReadableOnTheirPanels() throws {
        // the panels of Theme.swift: white 0.085 in dark, white in light
        XCTAssertEqual(ReadingColor.panel(dark: true), RGB(0.085, 0.085, 0.085))
        XCTAssertEqual(ReadingColor.panel(dark: false), RGB(1, 1, 1))
        XCTAssertEqual(ReadingColor.presets.count, 10)
        for p in ReadingColor.presets {
            let dark = try XCTUnwrap(RGB(hex: p.dark), p.name)
            let light = try XCTUnwrap(RGB(hex: p.light), p.name)
            XCTAssertGreaterThanOrEqual(ReadingColor.contrast(dark, ReadingColor.panel(dark: true)), 4.5, p.name)
            XCTAssertGreaterThanOrEqual(ReadingColor.contrast(light, ReadingColor.panel(dark: false)), 4.5, p.name)
        }
    }

    func testContrastEnds() {
        let black = RGB(0, 0, 0), white = RGB(1, 1, 1)
        XCTAssertEqual(ReadingColor.contrast(black, white), 21, accuracy: 1e-9)
        XCTAssertEqual(ReadingColor.contrast(white, black), 21, accuracy: 1e-9)
        XCTAssertEqual(ReadingColor.contrast(white, white), 1, accuracy: 1e-9)
    }

    func testParseHex() {
        XCTAssertEqual(ReadingColor.parseHex("#ffcc00"), "#ffcc00")
        XCTAssertEqual(ReadingColor.parseHex("#FFcC00"), "#ffcc00")
        XCTAssertEqual(ReadingColor.parseHex("#012abc"), "#012abc")
        for bad in ["", "auto", "#abc", "abcdef", "#abcdeg", "#abcdef0", "#abcde", " #abcdef", "#abcdef ", "##bcdef",
                    "#+bcdef", "#ａbcdef"] {
            XCTAssertNil(ReadingColor.parseHex(bad), bad)
        }
    }

    func testNormalize() {
        XCTAssertEqual(ReadingColor.normalize("auto"), "auto")
        XCTAssertEqual(ReadingColor.normalize("#A66BFF"), "#a66bff")
        XCTAssertEqual(ReadingColor.normalize("red"), "auto")
        XCTAssertEqual(ReadingColor.normalize("#abc"), "auto")
    }

    func testHexRoundTripAndClamp() throws {
        for p in ReadingColor.presets {
            XCTAssertEqual(try XCTUnwrap(RGB(hex: p.dark)).hex, p.dark)
            XCTAssertEqual(try XCTUnwrap(RGB(hex: p.light)).hex, p.light)
        }
        XCTAssertEqual(RGB(1.2, -0.1, 0.5).hex, "#ff0080")
    }

    func testBlendEndPoints() {
        let a = RGB(1, 0.8, 0), b = RGB(0.2, 0.4, 0.6)
        XCTAssertEqual(ReadingColor.blend(a, b, 1), a)
        XCTAssertEqual(ReadingColor.blend(a, b, 0), b)
        let m = ReadingColor.blend(a, b, 0.45)
        XCTAssertEqual(m.red, 0.56, accuracy: 1e-9)
        XCTAssertEqual(m.green, 0.58, accuracy: 1e-9)
        XCTAssertEqual(m.blue, 0.33, accuracy: 1e-9)
    }

    func testResolve() {
        XCTAssertEqual(ReadingColor.resolve("auto", dark: true).hex, "#ffcc00")
        XCTAssertEqual(ReadingColor.resolve("auto", dark: false).hex, "#15171a")
        XCTAssertEqual(ReadingColor.resolve("nonsense", dark: true), ReadingColor.autoColor(dark: true))
        XCTAssertEqual(ReadingColor.resolve("#abc", dark: false), ReadingColor.autoColor(dark: false))
        XCTAssertEqual(ReadingColor.resolve("#3D8BFF", dark: true).hex, "#3d8bff")
        XCTAssertEqual(ReadingColor.resolve("#3D8BFF", dark: false).hex, "#3d8bff")
    }
}
