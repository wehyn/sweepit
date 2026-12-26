import AppKit
import SwiftUI

/// A number that changes all the time and rolls the characters that differ. Core Animation does the rolling,
/// because SwiftUI's own (`rollingNumber`) keeps half a CPU core busy when readings arrive every second or so.
struct LiveNumber: View {
    enum Size {
        case large, medium, row, headline, callout, subheadline

        var font: Font {
            switch self {
            case .large: .title.weight(.semibold)
            case .medium: .title3.weight(.semibold)
            case .row: .body.weight(.medium)
            case .headline: .headline
            case .callout: .callout
            case .subheadline: .subheadline
            }
        }

        var nsFont: NSFont {
            let (style, weight): (NSFont.TextStyle, NSFont.Weight) = switch self {
            case .large: (.title1, .semibold)
            case .medium: (.title3, .semibold)
            case .row: (.body, .medium)
            case .headline: (.headline, .bold)
            case .callout: (.callout, .regular)
            case .subheadline: (.subheadline, .regular)
            }
            return .monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: style).pointSize, weight: weight)
        }
    }

    let text: String
    var size = Size.row
    var color = Color.primary

    var body: some View {
        // The clear text gives the layout and is what VoiceOver reads.
        Text(text)
            .font(size.font.monospacedDigit())
            .foregroundStyle(.clear)
            .lineLimit(1)
            .fixedSize()
            // Lines are taller for some preferred languages, such as Thai, so match baselines rather than tops.
            .overlay(alignment: Alignment(horizontal: .leading, vertical: .firstTextBaseline)) {
                RollingGlyphs(text: text, font: size.nsFont, color: color)
                    .alignmentGuide(.firstTextBaseline) { _ in size.nsFont.ascender.rounded() }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

/// One line of text with numbers in it, rolled like `LiveNumber`. When there is no room for all of it, it becomes
/// normal text, which can wrap or be shortened.
struct LiveLine: View {
    let text: String
    let size: LiveNumber.Size
    var color = Color.primary

    var body: some View {
        ViewThatFits(in: .horizontal) {
            LiveNumber(text: text, size: size, color: color)
            Text(text)
                .font(size.font.monospacedDigit())
                .foregroundStyle(color)
                .rollingNumber(text)
        }
    }
}

private struct RollingGlyphs: NSViewRepresentable {
    let text: String
    let font: NSFont
    let color: Color
    /// All of it, so a switch to dark mode or more contrast resolves the colour again.
    @Environment(\.self) private var environment

    func makeNSView(context: Context) -> RollingGlyphsView { RollingGlyphsView() }

    func updateNSView(_ view: RollingGlyphsView, context: Context) {
        view.show(text, font: font, color: color.resolve(in: environment).cgColor, rolls: !environment.accessibilityReduceMotion)
    }
}

private final class RollingGlyphsView: NSView {
    /// Counted from the right, per word, so units and words stay put when a number gets longer.
    private struct Place: Hashable {
        var word = 0
        var character = 0
    }

    private var glyphs: [Place: GlyphLayer] = [:]

    override var isFlipped: Bool { true }

    func show(_ text: String, font: NSFont, color: CGColor, rolls: Bool) {
        wantsLayer = true
        clipsToBounds = true
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .init(kCTForegroundColorAttributeName as String): color]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let isFirst = glyphs.isEmpty
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        var unused = glyphs
        var place = Place()
        var end = text.utf16.count
        for character in text.reversed() {
            if character == " " {
                place = Place(word: place.word + 1)
                end -= 1
                continue
            }
            let glyph = glyphs[place] ?? GlyphLayer()
            if unused.removeValue(forKey: place) == nil {
                glyphs[place] = glyph
                layer?.addSublayer(glyph)
            }
            place.character += 1
            let start = end - character.utf16.count
            let x = CTLineGetOffsetForStringIndex(line, start, nil)
            let width = CTLineGetOffsetForStringIndex(line, end, nil) - x
            end = start
            // Whole points with room for overhang; the character keeps its exact place inside.
            glyph.frame = CGRect(x: floor(x) - 1, y: 0, width: ceil(width) + 3, height: ceil(font.ascender - font.descender))
            glyph.contentsScale = window?.backingScaleFactor ?? 2
            if rolls, !isFirst, glyph.text?.string != String(character) {
                let roll = CATransition()
                roll.type = .push
                roll.subtype = .fromTop
                roll.duration = 0.32
                roll.timingFunction = CAMediaTimingFunction(name: .easeOut)
                glyph.add(roll, forKey: "roll")
            }
            glyph.text = NSAttributedString(string: String(character), attributes: attributes)
            // The baseline is on a whole point, where SwiftUI puts it.
            glyph.origin = CGPoint(x: x - glyph.frame.minX, y: font.ascender.rounded())
            glyph.setNeedsDisplay()
        }
        for (place, glyph) in unused {
            glyph.removeFromSuperlayer()
            glyphs[place] = nil
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        for glyph in glyphs.values {
            glyph.contentsScale = window?.backingScaleFactor ?? 2
            glyph.setNeedsDisplay()
        }
    }
}

private final class GlyphLayer: CALayer {
    var text: NSAttributedString?
    var origin = CGPoint.zero

    /// Without this, Core Animation cross-fades every redraw, even of characters that stay the same.
    override func action(forKey event: String) -> (any CAAction)? { nil }

    override func draw(in context: CGContext) {
        guard let text else { return }
        // The layer is flipped like its view, letters aren't.
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = origin
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
    }
}
