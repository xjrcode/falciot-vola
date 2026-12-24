import AppKit
import SwiftUI

/// A read-only text of a response that is not in the code view (a header, a cookie, the timeline): selectable, and its
/// context menu offers to open decoded what is encoded in it.
class HintTextView: NSTextView {
    /// The text is one value (a header's), and not lines of them.
    var isOneValue = false

    /// With TextKit 1, whose layout manager says what is under a point.
    static func make() -> HintTextView {
        let storage = NSTextStorage(), lm = NSLayoutManager()
        storage.addLayoutManager(lm)
        let tc = NSTextContainer(containerSize: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        lm.addTextContainer(tc)
        let tv = HintTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 20), textContainer: tc)
        tv.ownedStorage = storage
        tv.isEditable = false
        tv.isSelectable = true
        tv.isRichText = false
        tv.allowsUndo = false
        tv.usesFindBar = false
        return tv
    }

    /// TextKit 1: the storage owns the layout manager, so someone has to own the storage.
    private var ownedStorage: NSTextStorage?

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        DecodeMenu.add(offers(at: convert(event.locationInWindow, from: nil)), to: menu)
        return menu
    }

    /// What is encoded at a point (the view's coordinates), or in the selection when the point is on it.
    func offers(at point: NSPoint) -> [EncodedValue] {
        guard let i = characterIndex(under: point) else { return [] }
        let text = string as NSString
        let selected = selectedRanges.map(\.rangeValue).first { $0.length > 0 && NSLocationInRange(i, $0) }
        return EncodedValue.offers(in: text, at: i, selected: selected.map { text.substring(with: $0) }, whole: isOneValue)
    }
}

extension NSTextView {
    /// The character drawn under `point` (the view's coordinates); nil beside the text.
    func characterIndex(under point: NSPoint) -> Int? {
        guard let lm = layoutManager, let tc = textContainer, let length = textStorage?.length, length > 0 else { return nil }
        let p = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let g = lm.glyphIndex(for: p, in: tc)
        // Past the end of a line the nearest glyph is its last one. A point wider: the line between two glyphs is in neither.
        guard g < lm.numberOfGlyphs, lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc).insetBy(dx: -1, dy: 0).contains(p) else { return nil }
        let i = lm.characterIndexForGlyph(at: g)
        return i < length ? i : nil
    }
}

/// "Open decoded" in the context menu of a text of a response.
@MainActor
enum DecodeMenu {
    static func title(_ kind: EncodedValue.Kind) -> String {
        switch kind {
        case .jwt: L("Abrir el JWT en Utilidades")
        case .json: L("Abrir el JSON en Utilidades")
        case .base64: L("Abrir descodificado de Base64")
        case .url: L("Abrir descodificado de URL")
        }
    }

    static func items(_ offers: [EncodedValue]) -> [NSMenuItem] {
        offers.map {
            let item = NSMenuItem(title: title($0.kind), action: #selector(Opener.open(_:)), keyEquivalent: "")
            item.target = Opener.shared
            item.representedObject = $0
            return item
        }
    }

    /// At the top of `menu`, apart from what it had.
    static func add(_ offers: [EncodedValue], to menu: NSMenu) {
        guard !offers.isEmpty else { return }
        if menu.numberOfItems > 0 { menu.insertItem(.separator(), at: 0) }
        for item in items(offers).reversed() { menu.insertItem(item, at: 0) }
    }

    /// A menu item keeps its target weakly, so there is one for all of them.
    @MainActor private final class Opener: NSObject {
        static let shared = Opener()
        @objc func open(_ sender: NSMenuItem) {
            if let value = sender.representedObject as? EncodedValue { UtilitiesModel.shared.open(value) }
        }
    }
}

/// One value of a response in a row of a list (a header's, a cookie): it wraps at the row's width and is as tall as it
/// needs. An AppKit text because a SwiftUI one cannot say what is under the pointer.
struct ValueText: NSViewRepresentable {
    let text: String
    /// What the find bar found in it, and the match the bar is on (a place among all the matches: `FoundText.marked`).
    var hits: ArraySlice<FindHit> = []
    var current: Int?

    func makeNSView(context: Context) -> HintTextView {
        let tv = HintTextView.make()
        tv.isOneValue = true
        tv.drawsBackground = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        tv.isVerticallyResizable = false
        return tv
    }

    func updateNSView(_ tv: HintTextView, context: Context) {
        let s = NSMutableAttributedString(string: text, attributes: [.font: MonoFont.ns(), .foregroundColor: NSColor.labelColor])
        for i in hits.indices where NSMaxRange(hits[i].range) <= s.length {
            s.addAttribute(.backgroundColor, value: i == current ? CodeTheme.findCurrent : CodeTheme.findMatch, range: hits[i].range)
        }
        // Left alone when it is the same: what is selected stays selected.
        if tv.textStorage?.isEqual(to: s) != true { tv.textStorage?.setAttributedString(s) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView tv: HintTextView, context: Context) -> CGSize? {
        // Measured apart from the view, whose container follows its own width.
        let wide = proposal.width.map { $0.isFinite ? max(40, $0) : .greatestFiniteMagnitude } ?? .greatestFiniteMagnitude
        guard let s = tv.textStorage else { return nil }
        let box = s.boundingRect(with: NSSize(width: wide, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        let line = tv.layoutManager.map { $0.defaultLineHeight(for: MonoFont.ns()) } ?? 16
        return CGSize(width: min(wide, ceil(box.width) + 1), height: max(line, ceil(box.height)))
    }
}
