import AppKit
import FalciotDates
import SwiftUI

typealias DateHintPanel = FalciotDates.DateHintPanel

extension DateHintPanel {
    static let shared = card { DateHint.ago($0) }
    /// The card of a `Max-Age`, which says what it is counted from.
    static let maxAge = card { DateHint.ago($0) + "\n" + L("Contado desde que llegó la respuesta") }

    private static func card(_ relative: @escaping @MainActor (DateHint.Moment) -> String) -> DateHintPanel {
        DateHintPanel { moment in
            .init(relative: relative(moment), seconds: L("Segundos"), milliseconds: L("Milisegundos"),
                  noZone: L("El valor no tiene zona horaria: se lee como UTC."), copy: L("Copiar"))
        }
    }
}

/// The dates of a text of a response (`FoldingTextView`, `HintTextView`): the pointer resting on one shows its card. One tracking area for the
/// whole view, put there once; the date is looked for under the pointer as it moves.
@MainActor
final class CodeDateHover: NSObject {
    /// One date under the pointer: what the card belongs to while the pointer is on it.
    private final class Spot { let range: NSRange; init(_ r: NSRange) { range = r } }

    private weak var view: NSTextView?
    private var spot: Spot?
    /// When the response arrived, where a cookie's `Max-Age` may be; nil: none is looked for.
    var arrived: Date?
    /// The whole text is a `Set-Cookie` value.
    var isCookie = false

    init(view: NSTextView) {
        self.view = view
        super.init()
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                            owner: self, userInfo: nil))
    }

    /// The date drawn under `point` (the view's coordinates), with its place in the view.
    func date(at point: NSPoint) -> (moment: DateHint.Moment, range: NSRange, rect: NSRect, isMaxAge: Bool)? {
        view?.characterIndex(under: point).flatMap(date(atCharacter:))
    }

    /// The date with the character at `i` of the view's text.
    func date(atCharacter i: Int) -> (moment: DateHint.Moment, range: NSRange, rect: NSRect, isMaxAge: Bool)? {
        guard let view, let lm = view.layoutManager, let tc = view.textContainer, let text = view.textStorage?.mutableString else { return nil }
        let date = DateHint.date(in: text, at: i)
        guard let found = date ?? arrived.flatMap({ DateHint.maxAge(in: text, at: i, cookie: isCookie, arrived: $0) }) else { return nil }
        let glyphs = lm.glyphRange(forCharacterRange: found.range, actualCharacterRange: nil)
        let o = view.textContainerOrigin
        return (found.moment, found.range, lm.boundingRect(forGlyphRange: glyphs, in: tc).offsetBy(dx: o.x, dy: o.y), date == nil)
    }

    /// The text changes or the view goes: no exit event will come.
    func retire() {
        if let spot { DateHintPanel.shared.leave(spot); DateHintPanel.maxAge.leave(spot) }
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
        // One card at a time: the other one would stay a moment more.
        (d.isMaxAge ? DateHintPanel.shared : .maxAge).hide()
        (d.isMaxAge ? DateHintPanel.maxAge : .shared).enter(s, d.moment, at: window.convertToScreen(view.convert(d.rect, to: nil)))
    }

    // A tracking area sends its owner these messages by their Objective-C names, given here since on a class that is
    // not a responder Swift would name them otherwise and they would never be called.
    @objc(mouseMoved:) func mouseMoved(with event: NSEvent) { look(event) }
    @objc(mouseEntered:) func mouseEntered(with event: NSEvent) { look(event) }
    @objc(mouseExited:) func mouseExited(with event: NSEvent) { retire() }
}

/// "How long ago" beside a date: drawn after the text of its line, never part of it, so it cannot be selected, copied or found.
struct DateNote: Equatable { var text: String; var x: CGFloat; var baseline: CGFloat }

extension NSTextView {
    private static var noteAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: max(9, CodeTheme.font.pointSize - 1)), .foregroundColor: NSColor.secondaryLabelColor]
    }

    /// Where `note` goes after the character that ends its line; nil without room for it.
    func dateNote(_ note: String, afterCharacter last: Int) -> DateNote? {
        guard let lm = layoutManager, let tc = textContainer else { return nil }
        let o = textContainerOrigin, glyph = lm.glyphIndexForCharacter(at: last)
        let x = lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: tc).maxX + o.x + 14
        guard x + (note as NSString).size(withAttributes: Self.noteAttributes).width <= bounds.width - 6 else { return nil }
        let line = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        return DateNote(text: note, x: x, baseline: line.minY + lm.location(forGlyphAt: glyph).y + o.y)
    }

    func draw(_ notes: [DateNote]) {
        guard !notes.isEmpty else { return }
        let attributes = Self.noteAttributes
        let ascender = (attributes[.font] as? NSFont)?.ascender ?? 0
        for n in notes { (n.text as NSString).draw(at: NSPoint(x: n.x, y: n.baseline - ascender), withAttributes: attributes) }
    }
}

extension View {
    /// The date's card when the pointer rests on this view, which shows it.
    func dateHint(_ moment: DateHint.Moment) -> some View { overlay { DateHintArea(moment: moment) } }
}

/// An area over a view that only looks at the pointer: clicks go through it.
private struct DateHintArea: NSViewRepresentable {
    let moment: DateHint.Moment

    func makeNSView(context: Context) -> Area { Area() }
    func updateNSView(_ v: Area, context: Context) { v.moment = moment }
    static func dismantleNSView(_ v: Area, coordinator: ()) { DateHintPanel.shared.leave(v) }

    final class Area: NSView {
        var moment: DateHint.Moment?
        override init(frame: NSRect) {
            super.init(frame: frame)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func mouseEntered(with event: NSEvent) {
            guard let moment, let window else { return }
            DateHintPanel.shared.enter(self, moment, at: window.convertToScreen(convert(bounds, to: nil)))
        }
        override func mouseExited(with event: NSEvent) { DateHintPanel.shared.leave(self) }
    }
}
