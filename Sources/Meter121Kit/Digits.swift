// The reading's digits: the three styles of the app setting "Reading", the cells both kinds of drawing use, and which
// cells get the slash of "Plain, slashed 0".

public enum DigitStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    case lcd, plain, plainSlashed

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .lcd: "LCD"
        case .plain: "Plain"
        case .plainSlashed: "Plain, slashed 0"
        }
    }
}

/// One cell of the display: its character, and the decimal point and colon that follow it.
public struct DigitCell: Equatable, Sendable {
    public var character: Character
    public var point: Bool
    public var colon: Bool

    public init(_ character: Character, point: Bool = false, colon: Bool = false) {
        self.character = character
        self.point = point
        self.colon = colon
    }

    /// The cells of a text, right-aligned in `count` (more when the text needs more).  '.' and ',' set the point and
    /// ':' the colon of the cell before; at the start of a text they get a blank cell of their own.
    public static func layout(_ text: String, _ count: Int) -> [DigitCell] {
        var out: [DigitCell] = []
        for ch in text {
            if ch == "." || ch == "," || ch == ":" {
                if out.isEmpty { out.append(DigitCell(" ")) }
                if ch == ":" { out[out.count - 1].colon = true } else { out[out.count - 1].point = true }
            } else {
                out.append(DigitCell(ch))
            }
        }
        if out.count < count { out = Array(repeating: DigitCell(" "), count: count - out.count) + out }
        return out
    }

    /// True for each cell that holds the digit zero (never the letter O of OFL or OPEN).
    public static func slashedZero(_ cells: [DigitCell]) -> [Bool] {
        cells.map { $0.character == "0" }
    }
}
