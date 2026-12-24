import SwiftUI
import AppKit

// Read-only code view for response bodies: syntax colours, a line-number gutter and folding.
//
// Design: `CodeDocument` is built once per rendered text, off the main thread (tokens, line table, fold
// regions and the fully coloured attributed string). Folding never re-highlights: `CodeFoldController` keeps
// a row table (which original line each displayed row shows, and whether it is a collapsed row) and, on a
// toggle, replaces only the rows that changed with slices of the coloured string plus a short placeholder.
// The gutter is an NSRulerView that numbers rows with their original line numbers, so collapsed ranges skip.
// TextKit 1 with non-contiguous layout: only the visible part of a multi-megabyte text gets laid out.

extension NSAttributedString.Key {
    /// Marks a collapsed row's placeholder and count (a click there expands the row).
    static let volaFoldLine = NSAttributedString.Key("VolaFoldLine")
}

enum CodeTheme {
    static var font: NSFont { MonoFont.ns(-1) }
    static var gutterFont: NSFont { NSFont.monospacedDigitSystemFont(ofSize: max(9, MonoFont.size - 3), weight: .regular) }

    /// A colour that follows the appearance (light / dark, including the high-contrast variants).
    static func dynamic(_ light: UInt32, _ dark: UInt32) -> NSColor {
        func rgb(_ v: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
        }
        let l = rgb(light), d = rgb(dark)
        return NSColor(name: nil) { ap in ap.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? d : l }
    }

    // Close to Xcode's default light / dark themes; Falciot Niu's JSON and editors use the same.
    static let key = dynamic(0x0F68A0, 0x5DB8DB)
    static let string = dynamic(0xC41A16, 0xFC6A5D)
    static let number = dynamic(0x1C00CF, 0xD0BF69)
    static let keyword = dynamic(0x9B2393, 0xFC5FA3)
    static let attribute = dynamic(0x815F03, 0xBF8555)
    static let comment = dynamic(0x5D6C79, 0x7F8C98)
    static let meta = dynamic(0x643820, 0xFD8F3F)
    static let foldFill = dynamic(0xE4E4E8, 0x3A3A40)
    /// Behind what the find bar found; the match it is on is stronger and has an outline.
    static let findMatch = dynamic(0xFFF0A8, 0x4D4416)
    static let findCurrent = dynamic(0xFFD400, 0x8A6A00)
    static let findCurrentEdge = dynamic(0xB36B00, 0xFFD60A)

    static func color(_ k: CodeTokenKind) -> NSColor {
        switch k {
        case .key: return key
        case .string: return string
        case .number: return number
        case .keyword, .tag: return keyword
        case .attribute: return attribute
        case .comment: return comment
        case .meta: return meta
        }
    }
}

/// A text ready to show: its outline (lines, tokens, folds) and the coloured attributed string. Immutable.
final class CodeDocument: @unchecked Sendable {
    let text: NSString
    let outline: CodeOutline
    let attributed: NSAttributedString
    let language: CodeLanguage
    /// Lines that get a number; lines of the appended note (truncation message) do not.
    let numberedLines: Int
    let hasFolds: Bool

    private init(text: NSString, outline: CodeOutline, attributed: NSAttributedString, language: CodeLanguage, numberedLines: Int) {
        self.text = text; self.outline = outline; self.attributed = attributed
        self.language = language; self.numberedLines = numberedLines; self.hasFolds = outline.hasFolds
    }

    /// Analyses and colours `text`; `note` is appended as a dimmed, unnumbered, unparsed tail. Call off the main thread.
    static func make(text: String, note: String = "", language: CodeLanguage) -> CodeDocument {
        var outline = CodeOutline.analyze(text, language: language)
        let numbered = outline.lineCount
        let full = note.isEmpty ? text : text + note
        let base = outline.length
        if !note.isEmpty {
            let nu = Array(note.utf16)
            for (k, c) in nu.enumerated() where c == 0x0A {
                outline.lineStarts.append(base + k + 1)
                outline.folds.append(nil)
            }
            outline.length = base + nu.count
            outline.tokens.append(CodeToken(start: Int32(base), length: Int32(nu.count), kind: .comment))
        }
        let m = NSMutableAttributedString(string: full, attributes: [.font: CodeTheme.font, .foregroundColor: NSColor.textColor])
        m.beginEditing()
        for t in outline.tokens {
            m.addAttribute(.foregroundColor, value: CodeTheme.color(t.kind), range: NSRange(location: Int(t.start), length: Int(t.length)))
        }
        m.endEditing()
        outline.tokens = []     // not needed any more; frees memory for big bodies
        return CodeDocument(text: full as NSString, outline: outline, attributed: m, language: language, numberedLines: numbered)
    }

    static let empty = CodeDocument.make(text: "", language: .plain)
}

extension CodeLanguage {
    init(_ kind: BodyKind) {
        switch kind {
        case .json: self = .json
        case .xml: self = .xml
        case .html: self = .html
        case .yaml: self = .yaml
        default: self = .plain
        }
    }
}

// MARK: - SwiftUI wrapper

struct CodeBodyView: NSViewRepresentable {
    let document: CodeDocument?
    /// Pass one kept in `@State` so the collapsed set survives tab switches and so buttons outside can drive it.
    var controller: CodeFoldController? = nil
    var lineNumbers = true
    /// Where the folds and the first visible line go when the view is taken down, and come back from when the same
    /// text (`memoryKey`, "" = none yet) is shown in a new view: another request tab, another response section.
    var memory: CodeViewMemory? = nil
    var memoryKey = ""
    /// What the find bar found in this text, to paint and to scroll to; nil paints nothing.
    var find: CodeFind? = nil
    /// The find keys pressed in the window of the view (⌘F, ⌘G, ⇧⌘G, Escape); true when they were used.
    var onFind: ((FindCommand) -> Bool)? = nil

    func makeCoordinator() -> CodeFoldController { controller ?? CodeFoldController() }

    func makeNSView(context: Context) -> NSScrollView {
        let c = context.coordinator
        let scroll = c.makeScrollView(lineNumbers: lineNumbers)
        c.memory = memory; c.memoryKey = memoryKey
        (scroll.documentView as? FoldingTextView)?.onFind = onFind
        c.show(document)
        c.showFind(find)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        c.memory = memory; c.memoryKey = memoryKey
        (scroll.documentView as? FoldingTextView)?.onFind = onFind
        c.show(document)
        c.showFind(find)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: CodeFoldController) {
        coordinator.remember(scrolledTo: scroll.contentView.bounds.minY)
        (scroll.documentView as? FoldingTextView)?.onFind = nil
        (scroll.documentView as? FoldingTextView)?.dates?.retire()
    }
}

/// The matches of the find bar in a text: ranges of the full text (UTF-16), in order and not overlapping.
struct CodeFind {
    /// Another id is another search.
    let id: Int
    let ranges: [NSRange]
    /// The match the bar is on.
    var current: Int?
}

// MARK: - Fold state and rendering

@MainActor
final class CodeFoldController {
    private(set) var document: CodeDocument?
    private(set) var collapsed: Set<Int> = []
    // Row table: one entry per displayed line.
    private var rowLine: [Int] = [0]
    private var rowFolded: [Bool] = [false]
    private var rowStart: [Int] = [0]
    private weak var textView: FoldingTextView?
    private weak var ruler: LineNumberRuler?
    private weak var renderedInto: FoldingTextView?
    /// See `CodeBodyView.memory`. `restoredInto`: the text view the memory was last given back to (once per view).
    var memory: CodeViewMemory?
    var memoryKey = ""
    private weak var restoredInto: FoldingTextView?

    static let placeholder = " … "
    private static let placeholderLength = (placeholder as NSString).length

    var rowCount: Int { rowLine.count }
    func rowLine(_ r: Int) -> Int { rowLine[r] }
    func rowStart(_ r: Int) -> Int { rowStart[r] }
    func isRowFolded(_ r: Int) -> Bool { rowFolded[r] }
    var hasCollapsedRows: Bool { rowFolded.contains(true) }

    /// Row that contains display offset `offset`.
    func rowIndex(at offset: Int) -> Int {
        var lo = 0, hi = rowStart.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if rowStart[mid] <= offset { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    func makeScrollView(lineNumbers: Bool) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        scroll.hasVerticalScroller = true
        scroll.automaticallyAdjustsContentInsets = false   // see TemplateFieldView
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        let size = scroll.contentSize
        let storage = NSTextStorage()
        let lm = NSLayoutManager()
        lm.allowsNonContiguousLayout = true
        storage.addLayoutManager(lm)
        let tc = NSTextContainer(containerSize: NSSize(width: size.width, height: CGFloat.greatestFiniteMagnitude))
        tc.widthTracksTextView = true
        lm.addTextContainer(tc)
        let tv = FoldingTextView(frame: NSRect(origin: .zero, size: size), textContainer: tc)
        tv.ownedStorage = storage
        tv.controller = self
        tv.dates = CodeDateHover(view: tv)
        tv.minSize = NSSize(width: 0, height: size.height)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.isRichText = false
        tv.isEditable = false
        tv.isSelectable = true
        tv.allowsUndo = false
        tv.usesFindBar = false          // the response has its own find bar (ResponseFind.swift)
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.drawsBackground = true
        tv.backgroundColor = .textBackgroundColor
        tv.font = CodeTheme.font
        scroll.documentView = tv
        textView = tv
        renderedInto = nil
        if lineNumbers {
            let r = LineNumberRuler(scrollView: scroll, textView: tv, controller: self)
            lm.delegate = r
            scroll.verticalRulerView = r
            scroll.hasVerticalRuler = true
            scroll.rulersVisible = true
            ruler = r
        } else {
            ruler = nil
        }
        return scroll
    }

    /// Shows `doc`. The same text again (a SwiftUI update, a re-created view) keeps the collapsed set.
    func show(_ doc: CodeDocument?) {
        let doc = doc ?? CodeDocument.empty
        var changed = false
        if doc !== document {
            if let d = document, d.language == doc.language, d.text.length == doc.text.length, d.text.isEqual(to: doc.text as String) {
                // Same content in a new object: keep the current one and its folds.
            } else {
                document = doc
                collapsed = []
                changed = true
            }
        }
        guard let tv = textView else { return }
        // A new view showing the text it was taken down with: the same folds, and the same first line once laid out.
        var restoreTop: Int?
        if let m = memory, !memoryKey.isEmpty, m.key == memoryKey, restoredInto !== tv, let d = document, d !== CodeDocument.empty {
            restoredInto = tv
            let folds = d.outline.folds
            collapsed = m.collapsed.filter { $0 >= 0 && $0 < folds.count && folds[$0] != nil }
            restoreTop = m.topLine
        }
        if changed || renderedInto !== tv || restoreTop != nil {
            renderAll(keepingTopLine: nil)
            renderedInto = tv
            if changed && restoreTop == nil {
                tv.setSelectedRange(NSRange(location: 0, length: 0))
                tv.scroll(.zero)
            }
        }
        if let top = restoreTop, top > 0 {
            // After this update pass: the view gets its real width (and so its line positions) when it is placed.
            DispatchQueue.main.async { [weak self, weak tv] in
                guard let self, let tv, self.textView === tv else { return }
                tv.enclosingScrollView?.layoutSubtreeIfNeeded()
                self.scrollToLine(top)
            }
        }
    }

    /// The view is being taken down: its folds and first visible line (from the clip view's offset `y`, which is still
    /// there when the view has left its window) go to `memory`, for the text it was showing.
    func remember(scrolledTo y: CGFloat) {
        guard let m = memory, !memoryKey.isEmpty, let d = document, d !== CodeDocument.empty else { return }
        m.key = memoryKey
        m.collapsed = collapsed
        m.topLine = topLine(atY: y) ?? 0
    }

    // MARK: Actions

    func toggle(line: Int) {
        guard let doc = document, line < doc.outline.folds.count, doc.outline.folds[line] != nil,
              let storage = textView?.textStorage else { return }
        let oldLine = rowLine, oldFolded = rowFolded, oldStart = rowStart
        let oldLength = storage.length
        if collapsed.contains(line) { collapsed.remove(line) } else { collapsed.insert(line) }
        rebuildRows()
        // Rows before the first difference and after the last one are unchanged: replace only the middle.
        var head = 0
        let common = min(oldLine.count, rowLine.count)
        while head < common, oldLine[head] == rowLine[head], oldFolded[head] == rowFolded[head] { head += 1 }
        var oldTail = oldLine.count, newTail = rowLine.count
        while oldTail > head, newTail > head, oldLine[oldTail - 1] == rowLine[newTail - 1], oldFolded[oldTail - 1] == rowFolded[newTail - 1] {
            oldTail -= 1; newTail -= 1
        }
        guard head < oldTail || head < newTail else { return }
        let from = head < oldStart.count ? oldStart[head] : oldLength
        let to = oldTail < oldLine.count ? oldStart[oldTail] : oldLength
        let replacement = renderRows(head..<newTail)
        // Delete, then insert: see renderAll for why not one replace.
        storage.beginEditing()
        storage.deleteCharacters(in: NSRange(location: from, length: to - from))
        storage.endEditing()
        storage.beginEditing()
        storage.insert(replacement, at: from)
        storage.endEditing()
        textView?.needsDisplay = true   // the notes beside the dates are not text: nothing else redraws them
        ruler?.needsDisplay = true
    }

    /// Collapses every fold below the outermost level (all of them if there is only one level).
    func collapseAll() {
        guard let doc = document, doc.hasFolds else { return }
        let folds = doc.outline.folds
        let minDepth: Int32 = folds.contains { ($0?.depth ?? 0) >= 1 } ? 1 : 0
        var s = Set<Int>()
        for (i, f) in folds.enumerated() where (f?.depth ?? -1) >= minDepth { s.insert(i) }
        collapsed = s
        renderAll(keepingTopLine: topLine())
    }

    func expandAll() {
        guard !collapsed.isEmpty else { return }
        collapsed = []
        renderAll(keepingTopLine: topLine())
    }

    // MARK: Rendering

    private func renderAll(keepingTopLine top: Int?) {
        guard let doc = document, let storage = textView?.textStorage else { return }
        textView?.dates?.retire()
        rebuildRows()
        let content = hasCollapsedRows ? renderRows(0..<rowLine.count) : doc.attributed
        // Emptying first is much faster: replacing a text of many short attribute runs in one go took seconds
        // for a 4 MB JSON (measured), while delete + insert takes a few milliseconds.
        storage.beginEditing()
        storage.deleteCharacters(in: NSRange(location: 0, length: storage.length))
        storage.endEditing()
        storage.beginEditing()
        storage.setAttributedString(content)
        storage.endEditing()
        textView?.needsDisplay = true
        ruler?.updateThickness()
        ruler?.needsDisplay = true
        if let top { scrollToLine(top) }
    }

    private func rebuildRows() {
        rowLine.removeAll(keepingCapacity: true)
        rowFolded.removeAll(keepingCapacity: true)
        rowStart.removeAll(keepingCapacity: true)
        guard let o = document?.outline else { rowLine = [0]; rowFolded = [false]; rowStart = [0]; return }
        let n = o.lineCount
        var i = 0, off = 0
        let any = !collapsed.isEmpty
        while i < n {
            rowLine.append(i); rowStart.append(off)
            if any, collapsed.contains(i), let f = o.folds[i] {
                rowFolded.append(true)
                off += collapsedLength(i, f)
                i = Int(f.endLine) + 1
            } else {
                rowFolded.append(false)
                off += o.lineLength(i)
                i += 1
            }
            if i < n { off += 1 }
        }
    }

    /// The rows in `range` as they are shown, each followed by a line break except the last row of the text.
    /// Everything but the placeholders and counts is a slice of the coloured text, so this is a few
    /// substring copies per collapsed row and one per run of plain rows.
    private func renderRows(_ range: Range<Int>) -> NSAttributedString {
        guard let doc = document, !range.isEmpty else { return NSAttributedString() }
        let o = doc.outline, a = doc.attributed
        let out = NSMutableAttributedString()
        let lastRow = rowLine.count - 1
        var sliceStart = o.lineStarts[rowLine[range.lowerBound]]
        func flush(to end: Int) {
            if end > sliceStart { out.append(a.attributedSubstring(from: NSRange(location: sliceStart, length: end - sliceStart))) }
        }
        var lastEnd = sliceStart
        for r in range {
            let line = rowLine[r]
            if rowFolded[r], let f = o.folds[line] {
                flush(to: o.lineStarts[line] + prefixLength(line, f))
                out.append(Self.placeholderString)
                let suffix = suffixRange(f)
                sliceStart = suffix.location
                flush(to: NSMaxRange(suffix))
                if let b = badgeString(f.count) { out.append(b) }
                sliceStart = NSMaxRange(suffix)      // the line break after the row comes from the text
                lastEnd = NSMaxRange(suffix)
            } else {
                lastEnd = o.lineStarts[line] + o.lineLength(line)
            }
        }
        flush(to: range.upperBound - 1 < lastRow ? lastEnd + 1 : lastEnd)
        return out
    }

    private func prefixLength(_ line: Int, _ f: FoldRegion) -> Int {
        max(0, min(Int(f.prefixEnd), document?.outline.lineLength(line) ?? 0))
    }

    private func suffixRange(_ f: FoldRegion) -> NSRange {
        guard let o = document?.outline else { return NSRange(location: 0, length: 0) }
        let e = Int(f.endLine)
        let len = o.lineLength(e)
        let s = max(0, min(Int(f.suffixStart), len))
        return NSRange(location: o.lineStarts[e] + s, length: len - s)
    }

    nonisolated static func badge(_ count: Int32) -> String {
        if count <= 0 { return "" }
        return "  " + (count == 1 ? L("1 elemento") : String(format: L("%d elementos"), Int(count)))
    }

    private static let placeholderString = NSAttributedString(string: placeholder, attributes: [
        .font: CodeTheme.font, .foregroundColor: NSColor.secondaryLabelColor, .backgroundColor: CodeTheme.foldFill,
        .volaFoldLine: true, .cursor: NSCursor.pointingHand,
    ])
    private var badgeCache: [Int32: NSAttributedString] = [:]

    /// The dimmed "  3 elementos" after a collapsed row, shared between rows with the same count.
    private func badgeString(_ count: Int32) -> NSAttributedString? {
        if count <= 0 { return nil }
        if let b = badgeCache[count] { return b }
        let b = NSAttributedString(string: Self.badge(count), attributes: [
            .font: CodeTheme.font, .foregroundColor: NSColor.tertiaryLabelColor,
            .volaFoldLine: true, .cursor: NSCursor.pointingHand,
        ])
        badgeCache[count] = b
        return b
    }

    private func collapsedLength(_ line: Int, _ f: FoldRegion) -> Int {
        prefixLength(line, f) + Self.placeholderLength + suffixRange(f).length + (badgeString(f.count)?.length ?? 0)
    }

    /// The fold behind a click at display offset `offset`, if it falls on a collapsed row's placeholder or count.
    func foldLine(atDisplayOffset offset: Int) -> Int? {
        let r = rowIndex(at: offset)
        return rowFolded[r] ? rowLine[r] : nil
    }

    // MARK: Positions

    private func topLine() -> Int? {
        guard let tv = textView else { return nil }
        return topLine(atY: tv.visibleRect.minY)
    }

    /// The line shown at the top when the text view is scrolled to `y`.
    private func topLine(atY y: CGFloat) -> Int? {
        guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer, (tv.textStorage?.length ?? 0) > 0 else { return nil }
        let p = NSPoint(x: 0, y: y - tv.textContainerOrigin.y + 1)
        let g = lm.glyphIndex(for: p, in: tc)
        return rowLine[rowIndex(at: lm.characterIndexForGlyph(at: g))]
    }

    private func scrollToLine(_ line: Int) {
        guard let tv = textView, let lm = tv.layoutManager else { return }
        // The row that shows `line`, or the collapsed row that hides it.
        var lo = 0, hi = rowLine.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if rowLine[mid] <= line { lo = mid } else { hi = mid - 1 }
        }
        let start = rowStart[lo]
        guard start < (tv.textStorage?.length ?? 0) else { return }
        let g = lm.glyphIndexForCharacter(at: start)
        let rect = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        tv.scroll(NSPoint(x: 0, y: max(0, rect.minY + tv.textContainerOrigin.y - 1)))
    }

    /// Maps a position in the shown text to one in the full text. Inside a placeholder a start maps to after the
    /// opening bracket and an end to the closing one, so a selection across a collapsed row covers what it hides.
    private func originalOffset(_ d: Int, isEnd: Bool) -> Int {
        guard let o = document?.outline else { return d }
        let r = rowIndex(at: d)
        let line = rowLine[r]
        let x = d - rowStart[r]
        guard rowFolded[r], let f = o.folds[line] else { return o.lineStarts[line] + min(x, o.lineLength(line)) }
        let p = prefixLength(line, f), k = Self.placeholderLength
        let suffix = suffixRange(f)
        if x <= p { return o.lineStarts[line] + x }
        if x < p + k { return isEnd ? suffix.location : o.lineStarts[line] + p }
        if x <= p + k + suffix.length { return suffix.location + (x - p - k) }
        return NSMaxRange(suffix)
    }

    /// The full text behind a range of the shown text (collapsed rows expanded).
    func originalText(_ range: NSRange) -> String {
        guard let doc = document else { return "" }
        let s = originalOffset(range.location, isEnd: false)
        let e = max(s, originalOffset(NSMaxRange(range), isEnd: true))
        return doc.text.substring(with: NSRange(location: s, length: e - s))
    }

    /// The display range of row `r` without its line break.
    func rowRange(_ r: Int) -> NSRange {
        let len = textView?.textStorage?.length ?? 0
        let end = r + 1 < rowStart.count ? rowStart[r + 1] - 1 : len
        return NSRange(location: rowStart[r], length: max(0, end - rowStart[r]))
    }

    // MARK: Find

    private var find: CodeFind?
    /// The search and match last scrolled to: a view made again for the same ones stays where it was.
    private var revealed: (id: Int, current: Int)?

    var hasFind: Bool { find?.ranges.isEmpty == false }

    /// Paints `f` and, when its search or its current match is new, brings that match into view.
    func showFind(_ f: CodeFind?) {
        let old = find
        find = f
        if old?.id != f?.id || old?.current != f?.current { textView?.needsDisplay = true }
        guard let f, let i = f.current, i >= 0, i < f.ranges.count else { return }
        if revealed?.id != f.id || revealed?.current != i {
            revealed = (f.id, i)
            reveal(f.ranges[i])
        }
    }

    /// Offset in the full text of the first character in view (0 at the top): a search starts on the first match from
    /// there. The character, not its line: a body of one long wrapped line is scrolled through too.
    var topOffset: Int {
        guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer, document != nil,
              (tv.textStorage?.length ?? 0) > 0 else { return 0 }
        let y = tv.visibleRect.minY - tv.textContainerOrigin.y
        guard y > 0 else { return 0 }
        let glyph = lm.glyphIndex(for: NSPoint(x: 0, y: y + 1), in: tc)
        return originalOffset(lm.characterIndexForGlyph(at: glyph), isEnd: false)
    }

    /// The row that shows `line`, or the collapsed row that hides it.
    private func row(forLine line: Int) -> Int {
        var lo = 0, hi = rowLine.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if rowLine[mid] <= line { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// Where the character at `offset` of the full text is in the shown text; nil when a collapsed row hides it.
    func displayOffset(_ offset: Int) -> Int? {
        guard textView != nil, let o = document?.outline, offset >= 0, offset < o.length else { return nil }
        let line = o.line(at: offset)
        let r = row(forLine: line)
        let x = offset - o.lineStarts[line]
        if !rowFolded[r] { return rowLine[r] == line ? rowStart[r] + x : nil }
        guard let f = o.folds[rowLine[r]] else { return nil }
        let p = prefixLength(rowLine[r], f)
        if line == rowLine[r] { return x < p ? rowStart[r] + x : nil }
        guard line == Int(f.endLine) else { return nil }
        let suffix = suffixRange(f)
        let k = offset - suffix.location
        return k >= 0 && k < suffix.length ? rowStart[r] + p + Self.placeholderLength + k : nil
    }

    /// The shown range of a range of the full text; nil when any of it is hidden.
    func displayRange(_ range: NSRange) -> NSRange? {
        guard range.length > 0, let a = displayOffset(range.location), let b = displayOffset(NSMaxRange(range) - 1),
              b - a == range.length - 1 else { return nil }
        return NSRange(location: a, length: range.length)
    }

    /// The matches inside a range of the shown text, as shown ranges. Only what is being drawn is looked at, so the
    /// number of matches in the whole text does not count.
    func findHighlights(inDisplay shown: NSRange) -> [(range: NSRange, current: Bool)] {
        guard let f = find, !f.ranges.isEmpty, let doc = document, shown.length > 0 else { return [] }
        let from = originalOffset(shown.location, isEnd: false)
        let to = max(from, originalOffset(NSMaxRange(shown), isEnd: true))
        // The first match that ends after `from`.
        var lo = 0, hi = f.ranges.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if NSMaxRange(f.ranges[mid]) <= from { lo = mid + 1 } else { hi = mid }
        }
        var out: [(range: NSRange, current: Bool)] = []
        var i = lo
        while i < f.ranges.count, f.ranges[i].location <= to {
            let r = f.ranges[i]
            if NSMaxRange(r) <= doc.text.length, let d = displayRange(r) { out.append((d, i == f.current)) }
            i += 1
        }
        return out
    }

    /// Brings a range of the full text into view: the collapsed rows that hide it are opened, and the view scrolls
    /// only when the range is not in sight. The selection is left alone.
    private func reveal(_ range: NSRange) {
        guard let tv = textView, let doc = document, range.length > 0, NSMaxRange(range) <= doc.text.length else { return }
        let o = doc.outline
        let top = topLine()
        if displayRange(range) == nil {
            // Every collapsed row that hides part of the range, opened in one go: the rows are rebuilt once however
            // many there are (a match over many lines, rows collapsed inside collapsed rows).
            let hiding = collapsed.filter { line in
                guard line < o.folds.count, let f = o.folds[line] else { return false }
                let from = o.lineStarts[line] + prefixLength(line, f), to = suffixRange(f).location
                return range.location < to && NSMaxRange(range) > from
            }
            if !hiding.isEmpty {
                collapsed.subtract(hiding)
                renderAll(keepingTopLine: top)
            }
        }
        guard let lm = tv.layoutManager, let tc = tv.textContainer,
              let shown = displayRange(range) ?? displayOffset(range.location).map({ NSRange(location: $0, length: 1) }),
              NSMaxRange(shown) <= (tv.textStorage?.length ?? 0) else { return }
        // Far from what is laid out a position is an estimate (non-contiguous layout), and it moves as the text on the
        // way gets laid out: look, scroll and lay out what is then in view, until the range is in sight.
        let origin = tv.textContainerOrigin
        for _ in 0..<6 {
            lm.ensureLayout(forCharacterRange: shown)
            let glyphs = lm.glyphRange(forCharacterRange: shown, actualCharacterRange: nil)
            let rect = lm.boundingRect(forGlyphRange: glyphs, in: tc).offsetBy(dx: 0, dy: origin.y)
            let visible = tv.visibleRect
            if rect.minY >= visible.minY, rect.maxY <= visible.maxY { break }
            tv.scroll(NSPoint(x: 0, y: max(0, rect.midY - visible.height / 3)))
            lm.ensureLayout(forBoundingRect: tv.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y), in: tc)
        }
    }
}

// MARK: - Text view

final class FoldingTextView: NSTextView {
    /// TextKit 1: the storage owns the layout manager, so someone has to own the storage.
    var ownedStorage: NSTextStorage?
    weak var controller: CodeFoldController?
    /// The card of the date under the pointer.
    var dates: CodeDateHover?
    /// The find keys pressed in the window (⌘F, ⌘G, ⇧⌘G) and Escape in the text; true when they were used. Kept here and
    /// not in the controller: the controller lives in the state of the view that gives this handler, which uses that
    /// state, so the two would keep each other alive.
    var onFind: ((FindCommand) -> Bool)?

    // MARK: How long ago, beside a date

    /// One note: "3 weeks ago", and where it goes (the view's coordinates; `baseline` is its line's).
    struct DateNote: Equatable { var text: String; var x: CGFloat; var baseline: CGFloat }

    private static var noteAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: max(9, CodeTheme.font.pointSize - 1)), .foregroundColor: NSColor.secondaryLabelColor]
    }

    /// The notes of the lines that touch `rect`: after the end of a line with one or two dates as values, "how long ago"
    /// each is. They are drawn, not part of the text, so they cannot be selected, copied or found. A collapsed row has
    /// none, nor a line without room for it.
    func dateNotes(in rect: NSRect) -> [DateNote] {
        guard let c = controller, let doc = c.document, doc.language != .plain, let lm = layoutManager, let tc = textContainer,
              let text = textStorage?.mutableString, text.length > 0 else { return [] }
        let o = textContainerOrigin
        let glyphs = lm.glyphRange(forBoundingRect: rect.offsetBy(dx: -o.x, dy: -o.y), in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        guard chars.length > 0 else { return [] }
        var out: [DateNote] = []
        for r in c.rowIndex(at: chars.location)...c.rowIndex(at: NSMaxRange(chars) - 1) where !c.isRowFolded(r) {
            let row = c.rowRange(r)
            guard row.length > 0, row.length <= 4096 else { continue }
            let dates = DateHint.values(in: text.substring(with: row) as NSString, language: doc.language)
            guard (1...2).contains(dates.count) else { continue }
            let note = dates.map { DateHint.ago($0) }.joined(separator: " · ")
            let last = lm.glyphIndexForCharacter(at: NSMaxRange(row) - 1)
            let end = lm.boundingRect(forGlyphRange: NSRange(location: last, length: 1), in: tc)
            let x = end.maxX + o.x + 14
            guard x + (note as NSString).size(withAttributes: Self.noteAttributes).width <= bounds.width - 6 else { continue }
            let line = lm.lineFragmentRect(forGlyphAt: last, effectiveRange: nil)
            out.append(DateNote(text: note, x: x, baseline: line.minY + lm.location(forGlyphAt: last).y + o.y))
        }
        return out
    }

    // MARK: What the find bar found

    /// The boxes behind the matches that touch `rect` (the view's coordinates), the current one marked. Drawn, not
    /// attributes of the text: folding and unfolding leave them right, and copying takes none of it.
    func findRects(in rect: NSRect) -> [(rect: NSRect, current: Bool)] {
        guard let c = controller, c.hasFind, let lm = layoutManager, let tc = textContainer, (textStorage?.length ?? 0) > 0 else { return [] }
        let o = textContainerOrigin
        let glyphs = lm.glyphRange(forBoundingRect: rect.offsetBy(dx: -o.x, dy: -o.y), in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var out: [(rect: NSRect, current: Bool)] = []
        for h in c.findHighlights(inDisplay: chars) {
            let g = lm.glyphRange(forCharacterRange: h.range, actualCharacterRange: nil)
            lm.enumerateEnclosingRects(forGlyphRange: g, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: tc) { r, _ in
                out.append((r.offsetBy(dx: o.x, dy: o.y), h.current))
            }
        }
        return out
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        for box in findRects(in: rect) {
            (box.current ? CodeTheme.findCurrent : CodeTheme.findMatch).setFill()
            NSBezierPath(roundedRect: box.rect, xRadius: 2, yRadius: 2).fill()
            guard box.current else { continue }
            CodeTheme.findCurrentEdge.setStroke()
            NSBezierPath(roundedRect: box.rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 2, yRadius: 2).stroke()
        }
    }

    /// ⌘F opens the find bar and ⌘G / ⇧⌘G step through its matches wherever the keyboard is in the window: a key
    /// equivalent goes down the whole view tree, and this view is there exactly when there is a text to search.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window != nil, !isHiddenOrHasHiddenAncestor,
           let command = FindCommand.from(characters: event.charactersIgnoringModifiers, modifiers: event.modifierFlags),
           onFind?(command) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// Escape with the keyboard in the text closes the find bar when it is open.
    override func doCommand(by selector: Selector) {
        if selector == #selector(cancelOperation(_:)), onFind?(.close) == true { return }
        super.doCommand(by: selector)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let attributes = Self.noteAttributes
        let ascender = (attributes[.font] as? NSFont)?.ascender ?? 0
        for n in dateNotes(in: dirtyRect) {
            (n.text as NSString).draw(at: NSPoint(x: n.x, y: n.baseline - ascender), withAttributes: attributes)
        }
    }

    override func setFrameSize(_ size: NSSize) {
        let wider = size.width != frame.width
        super.setFrameSize(size)
        if wider { needsDisplay = true }   // a note may now have room, or no longer
    }

    /// ⌘C over collapsed rows copies the full text they stand for, not the placeholder.
    override func copy(_ sender: Any?) {
        guard let c = controller, c.hasCollapsedRows else { super.copy(sender); return }
        let ranges = selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
        guard !ranges.isEmpty else { super.copy(sender); return }
        let text = ranges.map { c.originalText($0) }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1, event.modifierFlags.intersection([.shift, .command, .option]).isEmpty,
           let line = foldLine(at: convert(event.locationInWindow, from: nil)) {
            controller?.toggle(line: line)
            return
        }
        super.mouseDown(with: event)
    }

    private func foldLine(at point: NSPoint) -> Int? {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let p = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        var fraction: CGFloat = 0
        let g = lm.glyphIndex(for: p, in: tc, fractionOfDistanceThroughGlyph: &fraction)
        guard lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc).contains(p) else { return nil }
        let c = lm.characterIndexForGlyph(at: g)
        guard c < storage.length else { return nil }
        guard storage.attribute(.volaFoldLine, at: c, effectiveRange: nil) != nil else { return nil }
        return controller?.foldLine(atDisplayOffset: c)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        guard controller?.document?.hasFolds == true else { return menu }
        for (i, item) in foldMenuItems().enumerated() { menu.insertItem(item, at: i) }
        menu.insertItem(.separator(), at: 2)
        return menu
    }

    func foldMenuItems() -> [NSMenuItem] {
        let collapse = NSMenuItem(title: L("Contraer todo"), action: #selector(collapseAllFolds(_:)), keyEquivalent: "")
        collapse.target = self
        let expand = NSMenuItem(title: L("Expandir todo"), action: #selector(expandAllFolds(_:)), keyEquivalent: "")
        expand.target = self
        return [collapse, expand]
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(expandAllFolds(_:)) { return controller?.collapsed.isEmpty == false }
        if item.action == #selector(collapseAllFolds(_:)) { return controller?.document?.hasFolds == true }
        return super.validateMenuItem(item)
    }

    @objc func collapseAllFolds(_ sender: Any?) { controller?.collapseAll() }
    @objc func expandAllFolds(_ sender: Any?) { controller?.expandAll() }
}

// MARK: - Gutter

/// Line numbers (of the full text, so collapsed ranges skip numbers) and fold triangles.
final class LineNumberRuler: NSRulerView, NSLayoutManagerDelegate {
    private weak var codeView: FoldingTextView?
    private weak var controller: CodeFoldController?
    private var foldColumn: CGFloat = 0

    init(scrollView: NSScrollView, textView: FoldingTextView, controller: CodeFoldController) {
        self.codeView = textView
        self.controller = controller
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        reservedThicknessForMarkers = 0
        reservedThicknessForAccessoryView = 0
        clipsToBounds = true    // not the default since macOS 14; the background fill must stay inside the gutter
        scrollView.contentView.postsBoundsChangedNotifications = true
        textView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: NSView.frameDidChangeNotification, object: textView)
        updateThickness()
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    @objc private func refresh() { needsDisplay = true }

    nonisolated func layoutManager(_ layoutManager: NSLayoutManager, didCompleteLayoutFor textContainer: NSTextContainer?, atEnd layoutFinishedFlag: Bool) {
        MainActor.assumeIsolated { needsDisplay = true }
    }

    func updateThickness() {
        let doc = controller?.document
        let digits = max(2, String(max(1, doc?.numberedLines ?? 1)).count)
        let digitWidth = ("8" as NSString).size(withAttributes: [.font: CodeTheme.gutterFont]).width
        foldColumn = doc?.hasFolds == true ? 14 : 4
        let t = ceil(8 + CGFloat(digits) * digitWidth + foldColumn)
        if ruleThickness != t { ruleThickness = t }
    }

    private var numbersRight: CGFloat { bounds.width - foldColumn - 1 }

    override func drawHashMarksAndLabels(in rect: NSRect) {}

    override func draw(_ rect: NSRect) {
        let dirtyRect = rect.intersection(bounds)
        guard !dirtyRect.isEmpty else { return }
        NSColor.textBackgroundColor.setFill()
        dirtyRect.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.maxX - 1, y: dirtyRect.minY, width: 1, height: dirtyRect.height).fill()
        guard let tv = codeView, let lm = tv.layoutManager, let tc = tv.textContainer,
              let c = controller, let doc = c.document else { return }
        let length = tv.textStorage?.length ?? 0
        let origin = tv.textContainerOrigin
        let visible = tv.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = lm.glyphRange(forBoundingRect: visible, in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let attrs: [NSAttributedString.Key: Any] = [.font: CodeTheme.gutterFont, .foregroundColor: NSColor.tertiaryLabelColor]
        let numberAscent = CodeTheme.gutterFont.ascender
        let markHeight = CodeTheme.font.xHeight
        var r = c.rowIndex(at: chars.location)
        while r < c.rowCount {
            let start = c.rowStart(r)
            if start > NSMaxRange(chars) { break }
            let fragment: NSRect
            let baseline: CGFloat
            if start >= length {
                fragment = lm.extraLineFragmentRect
                if fragment.isEmpty { break }
                baseline = CodeTheme.font.ascender
            } else {
                let g = lm.glyphIndexForCharacter(at: start)
                fragment = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
                baseline = lm.location(forGlyphAt: g).y
            }
            let top = convert(NSPoint(x: 0, y: fragment.minY + origin.y), from: tv).y
            if top > dirtyRect.maxY { break }
            let baselineY = top + baseline
            let line = c.rowLine(r)
            if line < doc.numberedLines {
                let s = NSAttributedString(string: String(line + 1), attributes: attrs)
                s.draw(at: NSPoint(x: numbersRight - s.size().width, y: baselineY - numberAscent))
            }
            if line < doc.outline.folds.count, doc.outline.folds[line] != nil {
                drawTriangle(collapsed: c.isRowFolded(r), center: NSPoint(x: bounds.width - foldColumn / 2 - 1, y: baselineY - markHeight / 2))
            }
            r += 1
        }
    }

    private func drawTriangle(collapsed: Bool, center: NSPoint) {
        let s: CGFloat = 3.5
        let path = NSBezierPath()
        if collapsed {      // ▸
            path.move(to: NSPoint(x: center.x - s * 0.6, y: center.y - s))
            path.line(to: NSPoint(x: center.x + s * 0.8, y: center.y))
            path.line(to: NSPoint(x: center.x - s * 0.6, y: center.y + s))
        } else {            // ▾ (flipped view: +y is down)
            path.move(to: NSPoint(x: center.x - s, y: center.y - s * 0.6))
            path.line(to: NSPoint(x: center.x + s, y: center.y - s * 0.6))
            path.line(to: NSPoint(x: center.x, y: center.y + s * 0.8))
        }
        path.close()
        (collapsed ? NSColor.labelColor : NSColor.secondaryLabelColor).setFill()
        path.fill()
    }

    /// Click on a triangle folds / unfolds; click on a number selects that line.
    override func mouseDown(with event: NSEvent) {
        guard let tv = codeView, let lm = tv.layoutManager, let tc = tv.textContainer, let c = controller,
              let doc = c.document, (tv.textStorage?.length ?? 0) > 0 else { return }
        let p = convert(event.locationInWindow, from: nil)
        let inText = convert(p, to: tv)
        let g = lm.glyphIndex(for: NSPoint(x: 0, y: inText.y - tv.textContainerOrigin.y), in: tc)
        let r = c.rowIndex(at: lm.characterIndexForGlyph(at: g))
        let line = c.rowLine(r)
        if p.x >= numbersRight, line < doc.outline.folds.count, doc.outline.folds[line] != nil {
            c.toggle(line: line)
            return
        }
        tv.window?.makeFirstResponder(tv)
        tv.setSelectedRange(c.rowRange(r))
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let tv = codeView, controller?.document?.hasFolds == true else { return nil }
        let m = NSMenu()
        tv.foldMenuItems().forEach { m.addItem($0) }
        return m
    }
}
