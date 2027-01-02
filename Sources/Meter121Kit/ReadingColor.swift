// The colour of the reading (setting "Reading colour"): the stored form, the preset pairs and the colour arithmetic.
// One stored value per theme, each "auto" or "#rrggbb", so no colour vanishes when the theme changes.

import Foundation

/// A colour as sRGB components, 0...1.
public struct RGB: Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(_ red: Double, _ green: Double, _ blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// From "#rrggbb" as parseHex takes it; nil for anything else.
    public init?(hex: String) {
        guard let h = ReadingColor.parseHex(hex), let v = UInt32(h.dropFirst(), radix: 16) else { return nil }
        self.init(Double(v >> 16 & 0xFF) / 255, Double(v >> 8 & 0xFF) / 255, Double(v & 0xFF) / 255)
    }

    /// "#rrggbb"; components outside 0...1 (a wide-gamut colour converted to sRGB) are clamped.
    public var hex: String {
        func byte(_ v: Double) -> Int { v.isFinite ? Int((min(1, max(0, v)) * 255).rounded()) : 0 }
        return String(format: "#%02x%02x%02x", byte(red), byte(green), byte(blue))
    }
}

public enum ReadingColor {
    public static let auto = "auto"

    /// A swatch of the settings: the colour for the dark theme and the one for the light theme.
    public struct Preset: Equatable, Sendable, Identifiable {
        public let name: String
        public let dark: String
        public let light: String
        public var id: String { name }
    }

    public static let presets: [Preset] = [
        Preset(name: "Yellow", dark: "#ffcc00", light: "#7a5800"),
        Preset(name: "Amber", dark: "#ff9f1c", light: "#8a4b00"),
        Preset(name: "Orange", dark: "#ff6a00", light: "#a33c00"),
        Preset(name: "Red", dark: "#ff3b30", light: "#b0201a"),
        Preset(name: "Pink", dark: "#ff4fa3", light: "#a3175f"),
        Preset(name: "Violet", dark: "#a66bff", light: "#5b2bb5"),
        Preset(name: "Blue", dark: "#3d8bff", light: "#0b4f9c"),
        Preset(name: "Cyan", dark: "#22d3ee", light: "#0e6a7a"),
        Preset(name: "Green", dark: "#34d399", light: "#0b6b2e"),
        Preset(name: "White / black", dark: "#f2f2f2", light: "#15171a"),
    ]

    /// "#" and exactly six hex digits (either case), returned in lower case; nil for anything else.
    public static func parseHex(_ s: String) -> String? {
        let u = Array(s.utf8)
        guard u.count == 7, u[0] == UInt8(ascii: "#"),
              u.dropFirst().allSatisfy({ Character(UnicodeScalar($0)).isHexDigit }) else { return nil }
        return s.lowercased()
    }

    /// A stored value as loaded: "auto", or "#rrggbb" in lower case; anything else is "auto".
    public static func normalize(_ s: String) -> String { parseHex(s) ?? auto }

    /// The panel the reading is drawn on.
    public static func panel(dark: Bool) -> RGB { dark ? RGB(0.085, 0.085, 0.085) : RGB(1, 1, 1) }

    /// The accent of a theme: text, icons and lines in the app's yellow, darkened on the light panel.
    public static func accent(dark: Bool) -> RGB { RGB(hex: dark ? "#ffcc00" : "#7a5800")! }

    /// The reading's colour when the setting is "auto".
    public static func autoColor(dark: Bool) -> RGB { RGB(hex: dark ? "#ffcc00" : "#15171a")! }

    /// The colour to draw with: the stored one of the shown theme, else the automatic one.
    public static func resolve(_ stored: String, dark: Bool) -> RGB { RGB(hex: stored) ?? autoColor(dark: dark) }

    /// Linear in the sRGB components; `t` is the weight of `a`.
    public static func blend(_ a: RGB, _ b: RGB, _ t: Double) -> RGB {
        RGB(a.red * t + b.red * (1 - t), a.green * t + b.green * (1 - t), a.blue * t + b.blue * (1 - t))
    }

    /// The WCAG contrast ratio, 1...21.
    public static func contrast(_ a: RGB, _ b: RGB) -> Double {
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        func luminance(_ c: RGB) -> Double {
            0.2126 * linear(c.red) + 0.7152 * linear(c.green) + 0.0722 * linear(c.blue)
        }
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }
}
