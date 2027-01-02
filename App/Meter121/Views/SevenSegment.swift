// The reading drawn cell by cell (DigitCell): in the style LCD as the meter's seven-segment glass, each character a cell
// of segments a..g with the unlit segments faint; in the plain styles each character in the system font, lit only.
// The decimal point and the colon belong to the cell before them.

import Meter121Kit
import SwiftUI
import UIKit

struct SevenSegmentText: View {
    @Environment(\.colorScheme) private var scheme
    let text: String
    var cells = 6                       // the main display: a sign cell and five digits
    var lit: Color = Bench.yellow
    var height: CGFloat = 96
    var style: DigitStyle = .lcd

    //   aaa
    //  f   b
    //   ggg
    //  e   c
    //   ddd
    static let masks: [Character: UInt8] = [
        "0": 0b0111111, "1": 0b0000110, "2": 0b1011011, "3": 0b1001111, "4": 0b1100110,
        "5": 0b1101101, "6": 0b1111101, "7": 0b0000111, "8": 0b1111111, "9": 0b1101111,
        "-": 0b1000000, " ": 0, "O": 0b0111111, "F": 0b1110001, "f": 0b1110001, "L": 0b0111000, "E": 0b1111001,
        "A": 0b1110111, "P": 0b1110011, "U": 0b0111110, "n": 0b1010100, "r": 0b1010000, "d": 0b1011110,
        "b": 0b1111100, "C": 0b0111001, "H": 0b1110110, "S": 0b1101101, "t": 0b1111000, "o": 0b1011100,
        "u": 0b0011100, "N": 0b0110111, "D": 0b1011110, "_": 0b0001000,
    ]

    // `height` is the largest size: on a narrow screen the cells shrink with their proportions kept, so the display
    // never makes the page wider than the screen (6 cells at 92 pt are 386 pt, more than an iPhone has beside the unit)
    var body: some View {
        let cellsUsed = DigitCell.layout(text, cells)
        let slashed = DigitCell.slashedZero(cellsUsed)
        let ratio = CGFloat(cellsUsed.count) * 0.70     // width / height: each cell 0.58 h wide, 0.12 h apart
        Canvas { ctx, size in
            let off = Bench.segmentOff(scheme)
            let h = size.height
            let w = h * 0.58
            let slant = h * 0.08                        // italic lean of the glass
            // the system font at the size whose capital height is the height of the LCD digits
            let capPerPoint = UIFont.monospacedDigitSystemFont(ofSize: 100, weight: .regular).capHeight / 100
            let font = Font(UIFont.monospacedDigitSystemFont(ofSize: h / capPerPoint, weight: .regular) as CTFont)
            for (i, cell) in cellsUsed.enumerated() {
                let x0 = CGFloat(i) * (w + h * 0.12)
                // plain characters stand upright at the middle of the leaning LCD digit
                let centre = x0 + w / 2 + slant / 2
                if style == .lcd {
                    let mask = Self.masks[cell.character] ?? 0
                    draw(&ctx, x0: x0, w: w, h: h, mask: 0b1111111, color: off)
                    draw(&ctx, x0: x0, w: w, h: h, mask: mask, color: lit)
                } else if style == .plainSlashed && slashed[i] {
                    drawSlashedZero(&ctx, centre: centre, h: h)
                } else if cell.character != " " {
                    drawPlain(&ctx, cell.character, font: font, centre: centre, w: w, h: h)
                }
                if cell.point || style == .lcd {
                    // the point in the middle of the gap to the next cell, its bottom 0.024 h above the digits' bottom
                    let p = h * 0.09
                    let dot = Path(ellipseIn: CGRect(x: x0 + w + h * 0.06 - p / 2, y: h - h * 0.069 - p / 2, width: p, height: p))
                    ctx.fill(dot, with: .color(cell.point ? lit : off))
                }
                if cell.colon {
                    // two dots in the middle of the gap to the next cell, leaning with the LCD digits
                    let r = h * 0.06
                    for y in [h / 3, h * 2 / 3] {
                        let lean = style == .lcd ? slant * (1 - y / h) : slant / 2
                        let x = x0 + w + h * 0.06 + lean
                        ctx.fill(Path(ellipseIn: CGRect(x: x - r / 2, y: y - r / 2, width: r, height: r)),
                                 with: .color(lit))
                    }
                }
            }
        }
        .aspectRatio(ratio, contentMode: .fit)
        .frame(maxWidth: ratio * height, maxHeight: height)
        .accessibilityLabel(text)
    }

    /// One character with its baseline on the bottom of the cell, narrowed when wider than 0.92 of the cell.
    private func drawPlain(_ ctx: inout GraphicsContext, _ ch: Character, font: Font, centre: CGFloat, w: CGFloat,
                           h: CGFloat) {
        let glyph = ctx.resolve(Text(String(ch)).font(font).foregroundStyle(lit))
        let room = CGSize(width: h * 10, height: h * 10)
        let box = glyph.measure(in: room)
        guard box.width > 0 else { return }
        var cell = ctx
        cell.translateBy(x: centre, y: h - glyph.firstBaseline(in: room))
        cell.scaleBy(x: min(1, w * 0.92 / box.width), y: 1)
        cell.draw(glyph, in: CGRect(x: -box.width / 2, y: 0, width: box.width, height: box.height))
    }

    /// The zero with a slash, drawn here: an outline with rounded ends, 0.52 h wide (inside the 0.58 h cell) and h high, and a line from its
    /// lower left to its upper right.
    private func drawSlashedZero(_ ctx: inout GraphicsContext, centre: CGFloat, h: CGFloat) {
        let t = h * 0.075               // stroke width, as the companion
        let wide = h * 0.52
        let ring = CGRect(x: centre - wide / 2 + t / 2, y: t / 2, width: wide - t, height: h - t)
        let radius = ring.width / 2
        ctx.stroke(Path(roundedRect: ring, cornerRadius: radius, style: .circular), with: .color(lit), lineWidth: t)
        // both ends of the slash lie on the outline, at 45 degrees of its two round ends
        let d = radius * CGFloat(0.5).squareRoot()
        var slash = Path()
        slash.move(to: CGPoint(x: centre - d, y: ring.maxY - radius + d))
        slash.addLine(to: CGPoint(x: centre + d, y: ring.minY + radius - d))
        ctx.stroke(slash, with: .color(lit), lineWidth: t)
    }

    private func draw(_ ctx: inout GraphicsContext, x0: CGFloat, w: CGFloat, h: CGFloat, mask: UInt8, color: Color) {
        let t = h * 0.09                // segment thickness
        let slant = h * 0.08            // italic lean of the glass
        let half = h / 2
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x0 + x + slant * (1 - y / h), y: y) }
        func horizontal(_ y: CGFloat) -> Path {
            var p = Path()
            p.move(to: pt(t * 0.6, y))
            p.addLine(to: pt(t * 1.1, y - t / 2))
            p.addLine(to: pt(w - t * 1.1, y - t / 2))
            p.addLine(to: pt(w - t * 0.6, y))
            p.addLine(to: pt(w - t * 1.1, y + t / 2))
            p.addLine(to: pt(t * 1.1, y + t / 2))
            p.closeSubpath()
            return p
        }
        func vertical(_ x: CGFloat, _ y0: CGFloat, _ y1: CGFloat) -> Path {
            var p = Path()
            p.move(to: pt(x, y0 + t * 0.6))
            p.addLine(to: pt(x + t / 2, y0 + t * 1.1))
            p.addLine(to: pt(x + t / 2, y1 - t * 1.1))
            p.addLine(to: pt(x, y1 - t * 0.6))
            p.addLine(to: pt(x - t / 2, y1 - t * 1.1))
            p.addLine(to: pt(x - t / 2, y0 + t * 1.1))
            p.closeSubpath()
            return p
        }
        let segs: [Path] = [
            horizontal(t / 2),                          // a
            vertical(w - t / 2, 0, half),               // b
            vertical(w - t / 2, half, h),               // c
            horizontal(h - t / 2),                      // d
            vertical(t / 2, half, h),                   // e
            vertical(t / 2, 0, half),                   // f
            horizontal(half),                           // g
        ]
        for (i, s) in segs.enumerated() where mask & (1 << i) != 0 {
            ctx.fill(s, with: .color(color))
        }
    }
}
