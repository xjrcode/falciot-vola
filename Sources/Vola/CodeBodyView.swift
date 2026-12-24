import SwiftUI
import AppKit

// Read-only code view for response bodies: syntax colours, a line-number gutter and folding.
//
// Design: `CodeDocument` is built once per rendered text, off the main thread (tokens, line table, fold regions, where
// very long lines are broken). Folding never analyses again: `CodeFoldController` keeps a row table (which original
// line each displayed row shows, and whether it is a collapsed row) and, on a toggle, replaces only the rows that
// changed with slices of the text plus a short placeholder.
// The gutter is an NSRulerView that numbers rows with their original line numbers, so collapsed ranges skip.
// TextKit 1 with non-contiguous layout: only the visible part of a multi-megabyte text gets laid out.
// A body of any size is shown whole, which two things make possible (measured, MECHANICS.md):
// - the colours are not in the text: the layout manager asks for them as it draws, a screenful at a time
//   (`CodeFoldController.colorRun`), so putting the text in the view does not cost an attribute per token;
// - a line of megabytes (a minified body in Raw Data) is one paragraph, laid out whole before its first character is
//   drawn: it is shown in rows of some thousands of characters (`CodeDocument.breaks`). Those line breaks are only on
//   screen: positions, what is found and what is copied are those of the text.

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

/// A text ready to show: its outline (lines, tokens, folds) and the string in the code font. Immutable.
final class CodeDocument: @unchecked Sendable {
    let text: NSString
    let outline: CodeOutline
    let attributed: NSAttributedString
    let language: CodeLanguage
    /// Lines that get a number; lines of the appended note (truncation message) do not.
    let numberedLines: Int
    let hasFolds: Bool
    /// The lines too long to be one row: where in the line its second row and the ones after it start.
    let breaks: [Int: [Int]]

    /// A row of a line that is broken has about this many UTF-16 units.
    static let rowLength = 10_000
    /// Texts longer than this (UTF-16 units) are shown whole but without colours nor folds: the outline counts in Int32.
    static let analysisLimit = 1_000_000_000

    private init(text: NSString, outline: CodeOutline, attributed: NSAttributedString, language: CodeLanguage, numberedLines: Int) {
        self.text = text; self.outline = outline; self.attributed = attributed
        self.language = language; self.numberedLines = numberedLines; self.hasFolds = outline.hasFolds
        var breaks: [Int: [Int]] = [:]
        for line in 0..<outline.lineCount where outline.lineLength(line) > 2 * Self.rowLength {
            breaks[line] = Self.breaks(text, NSRange(location: outline.lineStarts[line], length: outline.lineLength(line)))
        }
        self.breaks = breaks
    }

    /// Where to break the long line `line` of `text`: after a comma or a space when there is one near, so a value stays
    /// in one row, and never inside a character.
    private static func breaks(_ text: NSString, _ line: NSRange) -> [Int] {
        var out: [Int] = []
        var from = 0
        while line.length - from > 2 * rowLength {
            var cut = from + rowLength
            var k = cut
            while k > cut - 400 {
                let c = text.character(at: line.location + k - 1)
                if c == 0x2C || c == 0x20 { break }
                k -= 1
            }
            if k > cut - 400 { cut = k } else { cut = text.rangeOfComposedCharacterSequence(at: line.location + cut).location - line.location }
            if cut <= from { cut = from + rowLength }       // one endless composed character
            out.append(cut)
            from = cut
        }
        return out
    }

    /// The colour of the character at `offset` (nil: the plain text's) and the characters around it that share it.
    func color(at offset: Int) -> (kind: CodeTokenKind?, range: NSRange) {
        let tokens = outline.tokens
        var lo = 0, hi = tokens.count           // the first token that starts after `offset`
        while lo < hi {
            let mid = (lo + hi) / 2
            if Int(tokens[mid].start) <= offset { lo = mid + 1 } else { hi = mid }
        }
        let next = lo < tokens.count ? Int(tokens[lo].start) : outline.length
        guard lo > 0 else { return (nil, NSRange(location: 0, length: next)) }
        let t = tokens[lo - 1], end = Int(t.start) + Int(t.length)
        if offset < end { return (t.kind, NSRange(location: Int(t.start), length: min(end, next) - Int(t.start))) }
        return (nil, NSRange(location: end, length: max(next, offset + 1) - end))
    }

    /// Analyses `text`; `note` is appended as a dimmed, unnumbered, unparsed tail. Call off the main thread.
    static func make(text: String, note: String = "", language: CodeLanguage) -> CodeDocument {
        let language = text.utf8.count > analysisLimit ? .plain : language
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
        let whole = NSAttributedString(string: full, attributes: [.font: CodeTheme.font, .foregroundColor: NSColor.textColor])
        // The attributed string's own copy of the text: characters are read from it by position.
        return CodeDocument(text: whole.string as NSString, outline: outline, attributed: whole, language: language, numberedLines: numbered)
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
    /// Whether what is on screen is not the text itself: a collapsed row, or a long line broken into rows.
    var isShownApart: Bool { document?.breaks.isEmpty == false || hasCollapsedRows }

    /// Where the row starts in its line: 0, but for the second row and the ones after it of a broken line.
    private func rowOffset(_ r: Int) -> Int {
        let line = rowLine[r]
        guard !rowFolded[r], let breaks = document?.breaks[line] else { return 0 }
        let k = r - row(forLine: line)
        return k == 0 ? 0 : breaks[k - 1]
    }

    /// Whether the row goes on with the line of the row before it.
    func isContinuation(_ r: Int) -> Bool { r > 0 && rowLine[r - 1] == rowLine[r] }
    /// All the rows of the line that row `r` shows.
    func rowsOfLine(_ r: Int) -> ClosedRange<Int> {
        let first = row(forLine: rowLine[r])
        return first...(first + (rowFolded[first] ? 0 : document?.breaks[rowLine[r]]?.count ?? 0))
    }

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
        lm.delegate = tv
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
        let content = isShownApart ? renderRows(0..<rowLine.count) : doc.attributed
        // Emptying first is much faster: replacing a text of many short attribute runs in one go took seconds
        // for a 4 MB JSON (measured, when the colours were attributes), while delete + insert takes a few milliseconds.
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
        let breaks = document?.breaks ?? [:]
        while i < n {
            rowLine.append(i); rowStart.append(off)
            if any, collapsed.contains(i), let f = o.folds[i] {
                rowFolded.append(true)
                off += collapsedLength(i, f)
                i = Int(f.endLine) + 1
            } else {
                rowFolded.append(false)
                if !breaks.isEmpty, let more = breaks[i] {
                    let start = off
                    for (k, b) in more.enumerated() {
                        rowLine.append(i); rowFolded.append(false); rowStart.append(start + b + k + 1)
                    }
                    off += more.count
                }
                off += o.lineLength(i)
                i += 1
            }
            if i < n { off += 1 }
        }
    }

    /// The rows in `range` as they are shown, each followed by a line break except the last row of the text.
    /// Everything but the placeholders, the counts and the breaks of long lines is a slice of the text, so this is a
    /// few substring copies per collapsed row and one per run of plain rows.
    private func renderRows(_ range: Range<Int>) -> NSAttributedString {
        guard let doc = document, !range.isEmpty else { return NSAttributedString() }
        let o = doc.outline, a = doc.attributed
        let out = NSMutableAttributedString()
        let lastRow = rowLine.count - 1
        var sliceStart = o.lineStarts[rowLine[range.lowerBound]] + rowOffset(range.lowerBound)
        let breaks = doc.breaks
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
                if !breaks.isEmpty, r < lastRow, rowLine[r + 1] == line {
                    lastEnd = o.lineStarts[line] + rowOffset(r + 1)
                    flush(to: lastEnd)
                    out.append(Self.breakString)
                    sliceStart = lastEnd
                    if r == range.upperBound - 1 { return out }
                }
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
    private static let breakString = NSAttributedString(string: "\n", attributes: [.font: CodeTheme.font, .foregroundColor: NSColor.textColor])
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
        let start = rowStart[row(forLine: line)]
        guard start < (tv.textStorage?.length ?? 0) else { return }
        let g = lm.glyphIndexForCharacter(at: start)
        let rect = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        tv.scroll(NSPoint(x: 0, y: max(0, rect.minY + tv.textContainerOrigin.y - 1)))
    }

    /// Maps a position in the shown text to one in the full text. Inside a placeholder a start maps to after the
    /// opening bracket and an end to the closing one, so a selection across a collapsed row covers what it hides.
    /// The place in the full text of the shown character `d`.
    func originalOffset(at d: Int) -> Int { originalOffset(d, isEnd: false) }

    private func originalOffset(_ d: Int, isEnd: Bool) -> Int {
        guard let o = document?.outline else { return d }
        let r = rowIndex(at: d)
        let line = rowLine[r]
        let x = d - rowStart[r]
        guard rowFolded[r], let f = o.folds[line] else {
            guard document?.breaks[line] != nil else { return o.lineStarts[line] + min(x, o.lineLength(line)) }
            let from = rowOffset(r)
            let to = r + 1 < rowLine.count && rowLine[r + 1] == line ? rowOffset(r + 1) : o.lineLength(line)
            return o.lineStarts[line] + min(from + x, to)
        }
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

    /// The colour of the shown character at `d` (nil: leave it as it is) and the shown characters it holds for: what the
    /// layout manager asks as it draws. A placeholder and a count have their own colours in the text.
    func colorRun(at d: Int) -> (color: NSColor?, range: NSRange) {
        let r = rowIndex(at: d)
        guard let doc = document, !doc.outline.tokens.isEmpty, r < rowLine.count else {
            return (nil, NSRange(location: 0, length: max(d + 1, textView?.textStorage?.length ?? 0)))
        }
        // The piece of the row `d` is in: where it is shown, and where it is in the text.
        var shown = rowRange(r)
        shown.length += 1                       // with its line break
        var from = doc.outline.lineStarts[rowLine[r]] + rowOffset(r)
        if rowFolded[r], let f = doc.outline.folds[rowLine[r]] {
            let p = prefixLength(rowLine[r], f), suffix = suffixRange(f), x = d - rowStart[r], k = p + Self.placeholderLength
            if x < p {
                shown.length = p
            } else if x >= k, x < k + suffix.length {
                shown = NSRange(location: rowStart[r] + k, length: suffix.length)
                from = suffix.location
            } else {
                return x < k ? (nil, NSRange(location: rowStart[r] + p, length: k - p))
                             : (nil, NSRange(location: rowStart[r] + k + suffix.length, length: NSMaxRange(shown) - rowStart[r] - k - suffix.length))
            }
        }
        let run = doc.color(at: from + d - shown.location)
        let range = NSRange(location: run.range.location - from + shown.location, length: run.range.length)
        let here = NSIntersectionRange(range, shown)
        return (run.kind.map(CodeTheme.color), here.length > 0 ? here : NSRange(location: d, length: 1))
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

    /// The row that shows `line` (the first of them), or the collapsed row that hides it.
    private func row(forLine line: Int) -> Int {
        var lo = 0, hi = rowLine.count          // the first row of a line from `line` on
        while lo < hi {
            let mid = (lo + hi) / 2
            if rowLine[mid] < line { lo = mid + 1 } else { hi = mid }
        }
        return lo < rowLine.count && rowLine[lo] == line ? lo : max(0, lo - 1)
    }

    /// Where the character at `offset` of the full text is in the shown text; nil when a collapsed row hides it.
    func displayOffset(_ offset: Int) -> Int? {
        guard textView != nil, let o = document?.outline, offset >= 0, offset < o.length else { return nil }
        let line = o.line(at: offset)
        let r = row(forLine: line)
        let x = offset - o.lineStarts[line]
        if !rowFolded[r] {
            guard rowLine[r] == line else { return nil }
            // One more for each row of a broken line before the one `x` is in: its line break is only on screen.
            return rowStart[r] + x + (document?.breaks[line].map { rowsBefore(x, $0) } ?? 0)
        }
        guard let f = o.folds[rowLine[r]] else { return nil }
        let p = prefixLength(rowLine[r], f)
        if line == rowLine[r] { return x < p ? rowStart[r] + x : nil }
        guard line == Int(f.endLine) else { return nil }
        let suffix = suffixRange(f)
        let k = offset - suffix.location
        return k >= 0 && k < suffix.length ? rowStart[r] + p + Self.placeholderLength + k : nil
    }

    /// How many of a broken line's `breaks` are at or before offset `x` of it.
    private func rowsBefore(_ x: Int, _ breaks: [Int]) -> Int {
        var lo = 0, hi = breaks.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if breaks[mid] <= x { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// The breaks of long lines, which are only on screen, between two offsets of the full text.
    private func breakCount(from a: Int, to b: Int) -> Int {
        guard let doc = document, !doc.breaks.isEmpty else { return 0 }
        let first = doc.outline.line(at: a), last = doc.outline.line(at: b)
        var n = 0
        for (line, breaks) in doc.breaks where line >= first && line <= last {
            let start = doc.outline.lineStarts[line]
            n += rowsBefore(b - start, breaks) - (line == first ? rowsBefore(a - start, breaks) : 0)
        }
        return n
    }

    /// The shown range of a range of the full text; nil when any of it is hidden.
    func displayRange(_ range: NSRange) -> NSRange? {
        guard range.length > 0, let a = displayOffset(range.location), let b = displayOffset(NSMaxRange(range) - 1),
              b - a == range.length - 1 + breakCount(from: range.location, to: NSMaxRange(range) - 1) else { return nil }
        return NSRange(location: a, length: b - a + 1)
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

final class FoldingTextView: NSTextView, NSLayoutManagerDelegate {
    /// TextKit 1: the storage owns the layout manager, so someone has to own the storage.
    var ownedStorage: NSTextStorage?
    weak var controller: CodeFoldController?
    /// The card of the date under the pointer.
    var dates: CodeDateHover?
    /// The find keys pressed in the window (⌘F, ⌘G, ⇧⌘G) and Escape in the text; true when they were used. Kept here and
    /// not in the controller: the controller lives in the state of the view that gives this handler, which uses that
    /// state, so the two would keep each other alive.
    var onFind: ((FindCommand) -> Bool)?

    // MARK: Colours

    /// The colours of the text, asked for as it is drawn (`CodeFoldController.colorRun`).
    nonisolated func layoutManager(_ layoutManager: NSLayoutManager, shouldUseTemporaryAttributes attrs: [NSAttributedString.Key: Any] = [:],
                                   forDrawingToScreen toScreen: Bool, atCharacterIndex charIndex: Int,
                                   effectiveRange effectiveCharRange: NSRangePointer?) -> [NSAttributedString.Key: Any]? {
        nonisolated(unsafe) var out = attrs
        nonisolated(unsafe) let range = effectiveCharRange
        MainActor.assumeIsolated {
            guard let run = controller?.colorRun(at: charIndex) else { return }
            if let range {
                // Of what was given, only the part that shares this colour (the given attributes hold for all of it).
                let here = NSIntersectionRange(range.pointee, run.range)
                range.pointee = here.length > 0 ? here : NSRange(location: charIndex, length: 1)
            }
            if let color = run.color { out[.foregroundColor] = color }
        }
        return out
    }

    nonisolated func layoutManager(_ layoutManager: NSLayoutManager, didCompleteLayoutFor textContainer: NSTextContainer?, atEnd layoutFinishedFlag: Bool) {
        MainActor.assumeIsolated { enclosingScrollView?.verticalRulerView?.needsDisplay = true }
    }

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
        // A text view taken out of its scroll view may be asked to draw once more, and with nothing around it that means
        // the whole text: seconds and gigabytes for a big body, for a drawing nobody sees.
        guard superview != nil else { return }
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

    /// The selected text as it is in the full text: collapsed rows give what they stand for, not the placeholder, and a
    /// long line has no breaks. nil when what is on screen is the text itself, or nothing is selected.
    private var selectedOriginal: String? {
        guard let c = controller, c.isShownApart else { return nil }
        let ranges = selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
        return ranges.isEmpty ? nil : ranges.map { c.originalText($0) }.joined(separator: "\n")
    }

    /// ⌘C over collapsed rows copies the full text they stand for.
    override func copy(_ sender: Any?) {
        guard let text = selectedOriginal else { super.copy(sender); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// The same for a drag and a service.
    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let text = selectedOriginal else { return super.writeSelection(to: pboard, types: types) }
        pboard.declareTypes([.string], owner: nil)
        return pboard.setString(text, forType: .string)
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
        if controller?.document?.hasFolds == true {
            for (i, item) in foldMenuItems().enumerated() { menu.insertItem(item, at: i) }
            menu.insertItem(.separator(), at: 2)
        }
        DecodeMenu.add(offers(at: convert(event.locationInWindow, from: nil)), to: menu)
        return menu
    }

    /// What is encoded at a point (the view's coordinates): in the selection when the point is on it, else in the JSON
    /// text under it, as the text it stands for; in another language, in the run of characters under it.
    func offers(at point: NSPoint) -> [EncodedValue] {
        guard let c = controller, let doc = c.document, let shown = characterIndex(under: point) else { return [] }
        if let r = selectedRanges.map(\.rangeValue).first(where: { $0.length > 0 && NSLocationInRange(shown, $0) }) {
            return EncodedValue.detect(c.originalText(r))
        }
        let at = c.originalOffset(at: shown)
        guard doc.language == .json else { return EncodedValue.offers(in: doc.text, at: at) }
        let token = doc.color(at: at)
        guard token.kind == .string || token.kind == .key else { return [] }
        let literal = doc.text.substring(with: token.range) as NSString
        guard let value = try? JSONText.unescape(literal as String) else { return [] }
        // The whole text first; else the run under the pointer (a parameter of a URL), told in the text as written,
        // which has the same characters unless something in it is escaped.
        let all = EncodedValue.detect(value)
        return all.isEmpty ? EncodedValue.offers(in: literal, at: at - token.range.location) : all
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
final class LineNumberRuler: NSRulerView {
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
            if c.isContinuation(r) { r += 1; continue }        // the number is on the line's first row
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
        let rows = c.rowsOfLine(r)
        tv.setSelectedRange(NSUnionRange(c.rowRange(rows.lowerBound), c.rowRange(rows.upperBound)))
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let tv = codeView, controller?.document?.hasFolds == true else { return nil }
        let m = NSMenu()
        tv.foldMenuItems().forEach { m.addItem($0) }
        return m
    }
}
