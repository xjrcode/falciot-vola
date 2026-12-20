import AppKit
import FalciotDates

typealias DateHintPanel = FalciotDates.DateHintPanel

extension DateHintPanel {
    static let shared = DateHintPanel { moment in
        .init(relative: DateHint.ago(moment), seconds: L("Segundos"), milliseconds: L("Milisegundos"),
              noZone: L("El valor no tiene zona horaria: se lee como UTC."), copy: L("Copiar"))
    }
}

/// The dates of a code view (`FoldingTextView`): the pointer resting on one shows its card. One tracking area for the
/// whole view, put there once; the date is looked for under the pointer as it moves.
@MainActor
final class CodeDateHover: NSObject {
    /// One date under the pointer: what the card belongs to while the pointer is on it.
    private final class Spot { let range: NSRange; init(_ r: NSRange) { range = r } }

    private weak var view: NSTextView?
    private var spot: Spot?

    init(view: NSTextView) {
        self.view = view
        super.init()
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                            owner: self, userInfo: nil))
    }

    /// The date drawn under `point` (the view's coordinates), with its place in the view.
    func date(at point: NSPoint) -> (moment: DateHint.Moment, range: NSRange, rect: NSRect)? {
        guard let view, let lm = view.layoutManager, let tc = view.textContainer, let text = view.textStorage?.mutableString, text.length > 0 else { return nil }
        let o = view.textContainerOrigin
        let p = NSPoint(x: point.x - o.x, y: point.y - o.y)
        let g = lm.glyphIndex(for: p, in: tc)
        // Past the end of a line the nearest glyph is its last one. A point wider: the line between two glyphs is in neither.
        guard g < lm.numberOfGlyphs, lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc).insetBy(dx: -1, dy: 0).contains(p),
              let found = DateHint.date(in: text, at: lm.characterIndexForGlyph(at: g)) else { return nil }
        let glyphs = lm.glyphRange(forCharacterRange: found.range, actualCharacterRange: nil)
        return (found.moment, found.range, lm.boundingRect(forGlyphRange: glyphs, in: tc).offsetBy(dx: o.x, dy: o.y))
    }

    /// The text changes or the view goes: no exit event will come.
    func retire() {
        if let spot { DateHintPanel.shared.leave(spot) }
        spot = nil
    }

    private func look(_ event: NSEvent) {
        // A button is down: text is being selected.
        guard NSEvent.pressedMouseButtons == 0, let view, let window = view.window,
              let d = date(at: view.convert(event.locationInWindow, from: nil)) else { retire(); return }
        if let spot, spot.range == d.range { return }
        retire()
        let s = Spot(d.range)
        spot = s
        DateHintPanel.shared.enter(s, d.moment, at: window.convertToScreen(view.convert(d.rect, to: nil)))
    }

    // A tracking area sends its owner these messages by their Objective-C names, given here since on a class that is
    // not a responder Swift would name them otherwise and they would never be called.
    @objc(mouseMoved:) func mouseMoved(with event: NSEvent) { look(event) }
    @objc(mouseEntered:) func mouseEntered(with event: NSEvent) { look(event) }
    @objc(mouseExited:) func mouseExited(with event: NSEvent) { retire() }
}
