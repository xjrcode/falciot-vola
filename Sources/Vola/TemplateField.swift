import SwiftUI
import AppKit

// Template variables drawn as pills.
//
// Design: the text storage always holds the raw text (`{{ _.COMPANY_ID }}` stays exactly that string), so typing,
// selection, copy/paste and undo are plain NSTextView behaviour. Pills are drawing only (TextKit 1):
//  - `PillLayoutManager.drawBackground` paints a rounded capsule behind each token, then lets AppKit draw the
//    selection on top;
//  - layout-manager *temporary* attributes colour the name and dim the delimiters (`{{ _.` and ` }}`), so the
//    storage is never modified for colours and nothing of it leaks into copy or undo.
// Deleting a brace simply turns the token back into plain text (the pill disappears), which is the "reveal" case.

/// The variables a request can see (merged environment layers), shared with its fields through the environment.
/// A class so fields can tell "same context" by identity instead of comparing the whole JSON on every update.
final class TemplateVariables: @unchecked Sendable {   // immutable after init
    let context: JSONValue
    /// Top-level keys marked confidential in the environments (`confidentialKeys` in the file): never shown in lists.
    let secretKeys: Set<String>
    /// Requests a `{% response … %}` tag can point at (nil: unknown, the tag is still evaluated when sending).
    let links: TemplateLinks?
    init(_ context: JSONValue, secretKeys: Set<String> = [], links: TemplateLinks? = nil) {
        self.context = context; self.secretKeys = secretKeys; self.links = links
    }
}

/// A request of the collection as autocomplete lists it for `{% response %}`.
struct LinkedRequest: Sendable, Equatable {
    var id: String
    var name: String
    var method: String
    var path: String             // folders from the root, " / " separated
}

/// What response chaining needs to know about the collection: its requests and the last good response of each.
final class TemplateLinks: @unchecked Sendable {   // immutable after init
    let requests: [LinkedRequest]
    let lastResponse: @MainActor (String) -> StoredResponse?
    init(requests: [LinkedRequest], lastResponse: @escaping @MainActor (String) -> StoredResponse?) {
        self.requests = requests; self.lastResponse = lastResponse
    }
}

private struct TemplateVariablesKey: EnvironmentKey {
    static let defaultValue: TemplateVariables? = nil
}

private struct TemplateCompletionVariablesKey: EnvironmentKey {
    static let defaultValue: TemplateVariables? = nil
}

private struct TemplateSubmitKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable () -> Void)? = nil
}

extension EnvironmentValues {
    /// nil = unknown (e.g. folder or collection editors): pills are drawn in the neutral colour, never as warnings.
    var templateVariables: TemplateVariables? {
        get { self[TemplateVariablesKey.self] }
        set { self[TemplateVariablesKey.self] = newValue }
    }
    /// Variables offered by autocomplete where `templateVariables` is nil (folder and collection editors): they never
    /// change how pills are coloured.
    var templateCompletionVariables: TemplateVariables? {
        get { self[TemplateCompletionVariablesKey.self] }
        set { self[TemplateCompletionVariablesKey.self] = newValue }
    }
    /// What Return does in the fields of this part of the window when a field has no action of its own (a request's
    /// fields send it). nil: nothing to do.
    var templateSubmit: (@MainActor @Sendable () -> Void)? {
        get { self[TemplateSubmitKey.self] }
        set { self[TemplateSubmitKey.self] = newValue }
    }
}

// MARK: - Drawing

final class PillLayoutManager: NSLayoutManager {
    struct Pill: Equatable {
        var range: NSRange
        var color: NSColor
    }

    var pills: [Pill] = []

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        if !pills.isEmpty, let container = textContainers.first, let length = textStorage?.length {
            let visibleChars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
            for pill in pills where NSMaxRange(pill.range) <= length && NSIntersectionRange(pill.range, visibleChars).length > 0 {
                let glyphs = glyphRange(forCharacterRange: pill.range, actualCharacterRange: nil)
                let fill = pill.color.withAlphaComponent(0.18)
                enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                        in: container) { rect, _ in
                    let r = rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -1, dy: 1)
                    let radius = min(r.height / 2, 7)
                    fill.setFill()
                    NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
                }
            }
        }
        // Selection (and any background colours) on top of the pills.
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }
}

/// NSTextView built on an explicit TextKit 1 stack with a `PillLayoutManager`.
/// NSTextView does not retain its text storage, so the view keeps it alive.
class PillTextView: NSTextView {
    /// Strong reference to the top of the TextKit 1 stack (storage → layout manager → container).
    var ownedStorage: NSTextStorage?
    /// Template autocomplete (nil: none). See TemplateAutocomplete.swift.
    private(set) var completion: TemplateCompletionController?

    func enableTemplateCompletion(variables: @escaping () -> TemplateVariables?) {
        if completion == nil { completion = TemplateCompletionController(textView: self) }
        completion?.variablesProvider = variables
    }

    /// Adds language suggestions (see `TemplateCompletionController.wordProvider`) to an editor with template completion.
    func setWordCompletion(_ provider: ((String, Int) -> (range: NSRange, items: [TemplateCompletionItem])?)?, status: (() -> String?)? = nil) {
        completion?.wordProvider = provider
        completion?.wordStatus = status
    }

    override func keyDown(with event: NSEvent) {
        // Control+Space opens the list (unless an input method is composing). macOS may reserve Control+Space for
        // switching input sources; Option+Esc (`complete:`) does the same.
        if let c = completion, !hasMarkedText(), event.keyCode == 49,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .function]) == .control {
            c.openManually()
            return
        }
        super.keyDown(with: event)
    }

    /// While the list is shown it takes the arrows, Return, Tab and Esc (they reach here through `interpretKeyEvents`).
    override func doCommand(by selector: Selector) {
        if let c = completion, !hasMarkedText(), c.handle(selector) { return }
        super.doCommand(by: selector)
    }

    override func complete(_ sender: Any?) {
        if let c = completion { c.openManually() } else { super.complete(sender) }
    }

    /// Editors with template autocomplete offer response chaining in their context menu, so it can be found without
    /// knowing the `{%` syntax.
    override func menu(for event: NSEvent) -> NSMenu? {
        let m = super.menu(for: event)
        guard completion != nil, isEditable, let m else { return m }
        let item = NSMenuItem(title: L("Insertar respuesta de otra petición…"), action: #selector(insertResponseOfAnotherRequest(_:)), keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: "arrowshape.turn.up.left", accessibilityDescription: nil)
        m.insertItem(item, at: 0)
        m.insertItem(.separator(), at: 1)
        return m
    }

    @objc func insertResponseOfAnotherRequest(_ sender: Any?) {
        // Focused: at the caret (or over the selection). Not focused: at the end of the text.
        let focused = window?.firstResponder === self
        let selection = selectedRange()
        window?.makeFirstResponder(self)
        setSelectedRange(focused ? selection : NSRange(location: (string as NSString).length, length: 0))
        completion?.insertResponseTag()
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { completion?.close() }
        return ok
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { completion?.close() }
        super.viewWillMove(toWindow: newWindow)
    }

    /// Storage + `PillLayoutManager` + container, ready for `init(frame:textContainer:)`; keep the storage in `ownedStorage`.
    static func textKit1Stack(containerSize: NSSize, widthTracksTextView: Bool) -> (NSTextStorage, NSTextContainer) {
        let storage = NSTextStorage()
        let layout = PillLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: containerSize)
        container.widthTracksTextView = widthTracksTextView
        layout.addTextContainer(container)
        return (storage, container)
    }

    /// Plain-text editing for templates: no smart quotes, dashes, links, spelling or completion.
    func configurePlainCode(font: NSFont) {
        isRichText = false
        importsGraphics = false
        usesFontPanel = false
        usesRuler = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticTextCompletionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        smartInsertDeleteEnabled = false
        allowsUndo = true
        isEditable = true
        isSelectable = true
        self.font = font
        textColor = .textColor
        insertionPointColor = .textColor
        typingAttributes = [.font: font, .foregroundColor: NSColor.textColor]
    }
}

@MainActor
enum TemplateHighlighter {
    /// Bigger texts (e.g. a huge JSON body) are left unhighlighted to keep typing fast.
    static let maxLength = 200_000

    struct Style {
        var color: NSColor
        var toolTip: String?
    }

    static func style(for token: TemplateToken, variables: TemplateVariables?, maskValues: Bool = false) -> Style {
        guard let vars = variables else {
            return Style(color: token.kind == .tag ? .systemPurple : ValueColors.variable, toolTip: nil)
        }
        switch token.resolution(in: vars.context) {
        case .defined(let value):
            let shown = maskValues ? "••••••" : value.count > 300 ? String(value.prefix(300)) + "…" : value
            return Style(color: ValueColors.variable, toolTip: "\(token.name) = \(shown)")
        case .undefined:
            return Style(color: .systemOrange, toolTip: String(format: L("%@: no definida en el entorno activo"), token.name))
        case .tag(let supported):
            if supported, token.name == "response", let tip = linkToolTip(token, links: vars.links) {
                return Style(color: .systemPurple, toolTip: tip)
            }
            return supported
                ? Style(color: .systemPurple, toolTip: String(format: L("Etiqueta %@: se evalúa al enviar"), token.name))
                : Style(color: .systemOrange, toolTip: String(format: L("Etiqueta %@: no disponible en esta versión"), token.name))
        }
    }

    /// `{% response 'body', 'req_…', '$.token' %}` → "Respuesta de «POST Login» · $.token": the id alone says nothing.
    static func linkToolTip(_ token: TemplateToken, links: TemplateLinks?) -> String? {
        let args = Renderer.parseArgs(String(token.expression.dropFirst(token.name.count)))
        guard args.count >= 2, let links = links, let rq = links.requests.first(where: { $0.id == args[1] }) else { return nil }
        var tip = String(format: L("Respuesta de «%@»"), "\(rq.method) \(rq.name)")
        let filter = args.count > 2 ? args[2] : ""
        if args[0] != "body" { tip += " · " + args[0] }
        if !filter.isEmpty, !filter.hasPrefix("b64::") { tip += " · " + filter }
        if links.lastResponse(rq.id) == nil { tip += " — " + L("aún sin respuesta: envíala primero") }
        return tip
    }

    /// Re-scans the text and refreshes pills and colours. Never changes the characters.
    /// With `toolTips`, also rewrites the `.toolTip` attributes of the storage (single-line fields only: an attribute
    /// change re-lays out the text, too costly for big bodies). Skipped while an input method is composing.
    /// `maskValues`: tooltips show `••••••` instead of variable values (secret fields while hidden).
    /// `syntax`: the colours of the text outside the templates (a filter's language, `FilterSyntax`).
    static func apply(to tv: NSTextView, variables: TemplateVariables?, toolTips: Bool, maskValues: Bool = false,
                      syntax: ((String) -> [FilterSyntax.Span])? = nil) {
        guard let lm = tv.layoutManager as? PillLayoutManager, let storage = tv.textStorage else { return }
        let full = NSRange(location: 0, length: storage.length)
        let tokens = storage.length <= maxLength ? TemplateToken.scan(storage.string) : []
        var pills: [PillLayoutManager.Pill] = []
        var tips: [(NSRange, String)] = []
        lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: full)
        if let syntax, storage.length <= maxLength {
            for s in syntax(storage.string) where NSMaxRange(s.range) <= storage.length {
                lm.addTemporaryAttribute(.foregroundColor, value: s.color, forCharacterRange: s.range)
            }
        }
        for t in tokens {
            let s = style(for: t, variables: variables, maskValues: maskValues)
            pills.append(PillLayoutManager.Pill(range: t.range, color: s.color))
            lm.addTemporaryAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, forCharacterRange: t.range)
            if t.nameRange.length > 0 {
                lm.addTemporaryAttribute(.foregroundColor, value: s.color, forCharacterRange: t.nameRange)
            }
            if let tip = s.toolTip { tips.append((t.range, tip)) }
        }
        lm.pills = pills
        if let secret = tv as? TemplateTextView, secret.isSecret { secret.updateMasking() }   // token boundaries may have moved
        if toolTips && !tv.hasMarkedText() {
            storage.beginEditing()
            storage.removeAttribute(.toolTip, range: full)
            for (range, text) in tips { storage.addAttribute(.toolTip, value: text, range: range) }
            storage.endEditing()
        }
        tv.setNeedsDisplay(tv.visibleRect)
    }
}

// MARK: - Single-line field

/// Single-line NSTextView: Return submits, Tab moves focus, pasted line breaks are removed.
final class TemplateTextView: PillTextView {
    var placeholder = "" { didSet { if placeholder != oldValue { needsDisplay = true } } }
    var onFocusChange: ((Bool) -> Void)?

    // MARK: secret mode
    // The storage always holds the real text; only the glyphs of literal characters are swapped for bullets
    // (`SecretGlyphMasker`, a TextKit 1 layout-manager delegate), so editing, undo, IME and caret movement are unchanged.
    // Template tokens keep their glyphs and stay readable pills. While masked, nothing can leave the field:
    // copy, cut, drag and Services are refused (`writeSelection`), and accessibility reads bullets.

    var isSecret = false { didSet { if isSecret != oldValue { updateMasking() } } }
    var isRevealed = false { didSet { if isRevealed != oldValue { updateMasking() } } }
    var isMasked: Bool { isSecret && !isRevealed }
    private let masker = SecretGlyphMasker()

    /// Re-generates the glyphs (after a toggle, or when an edit moved token boundaries).
    func updateMasking() {
        guard let lm = layoutManager, let storage = textStorage else { return }
        masker.masked = isMasked
        let wanted: NSLayoutManagerDelegate? = isSecret ? masker : nil
        if lm.delegate !== wanted { lm.delegate = wanted }
        let full = NSRange(location: 0, length: storage.length)
        lm.invalidateGlyphs(forCharacterRange: full, changeInLength: 0, actualCharacterRange: nil)
        lm.invalidateLayout(forCharacterRange: full, actualCharacterRange: nil)
        needsDisplay = true
    }

    /// The text as shown: bullets for literal characters, template tokens as they are.
    private var maskedString: String {
        let ns = string as NSString
        let tokens = TemplateToken.scan(string).map { $0.range }
        var out = ""
        var i = 0
        while i < ns.length {
            if let t = tokens.first(where: { $0.location == i }) { out += ns.substring(with: t); i = NSMaxRange(t); continue }
            let r = ns.rangeOfComposedCharacterSequence(at: i)
            out += "•"
            i = NSMaxRange(r)
        }
        return out
    }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        if isMasked { NSSound.beep(); return false }
        return super.writeSelection(to: pboard, types: types)
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if isMasked, let a = item.action, a == #selector(NSText.copy(_:)) || a == #selector(NSText.cut(_:)) { return false }
        return super.validateUserInterfaceItem(item)
    }

    override func dragSelection(with event: NSEvent, offset mouseOffset: NSSize, slideBack: Bool) -> Bool {
        if isMasked { return false }
        return super.dragSelection(with: event, offset: mouseOffset, slideBack: slideBack)
    }

    override func accessibilitySubrole() -> NSAccessibility.Subrole? {
        isSecret ? .secureTextField : super.accessibilitySubrole()
    }
    override func accessibilityValue() -> String? {
        isMasked ? maskedString : super.accessibilityValue()
    }
    override func accessibilitySelectedText() -> String? {
        isMasked ? nil : super.accessibilitySelectedText()
    }
    override func accessibilityString(for range: NSRange) -> String? {
        guard isMasked else { return super.accessibilityString(for: range) }
        let m = maskedString as NSString
        return NSMaxRange(range) <= m.length ? m.substring(with: range) : nil
    }
    override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        guard isMasked else { return super.accessibilityAttributedString(for: range) }
        return accessibilityString(for: range).map { NSAttributedString(string: $0) }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            // Reached with Tab: select everything, like a text field. (A click places the caret itself.)
            if NSApp.currentEvent?.type == .keyDown { selectAll(nil) }
            onFocusChange?(true)
        }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        // Like NSTextField when editing ends: drop the selection and show the start of the text. Before the focus goes:
        // a selection set after it makes AppKit show the caret again, next to the one of the field that took the focus.
        completion?.close()
        setSelectedRange(NSRange(location: 0, length: 0))
        let ok = super.resignFirstResponder()
        if ok {
            scrollRangeToVisible(NSRange(location: 0, length: 0))
            onFocusChange?(false)
        }
        return ok
    }

    /// Multi-line fields (query and header values) keep line breaks; they are layout only and are removed on send.
    var allowsNewlines = false

    /// "Format" / "Compact" for multi-line values, on top of the standard menu.
    override func menu(for event: NSEvent) -> NSMenu? {
        let m = super.menu(for: event)
        guard allowsNewlines, !isMasked, let m else { return m }
        let f = NSMenuItem(title: L("Formatear valor"), action: #selector(formatValue(_:)), keyEquivalent: "")
        let c = NSMenuItem(title: L("Compactar en una línea"), action: #selector(compactValue(_:)), keyEquivalent: "")
        f.target = self; c.target = self
        m.insertItem(f, at: 0); m.insertItem(c, at: 1); m.insertItem(.separator(), at: 2)
        return m
    }

    @objc func formatValue(_ sender: Any?) { replaceAll(with: QueryFormat.pretty(string)) }
    @objc func compactValue(_ sender: Any?) { replaceAll(with: QueryFormat.compact(string)) }

    private func replaceAll(with new: String) {
        guard new != string else { return }
        let all = NSRange(location: 0, length: (string as NSString).length)
        guard shouldChangeText(in: all, replacementString: new) else { return }
        textStorage?.replaceCharacters(in: all, with: new)
        didChangeText()
        setSelectedRange(NSRange(location: (new as NSString).length, length: 0))
    }

    /// Paste and drop: one line only (unless the field is multi-line).
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard let s = pboard.string(forType: .string) else { return super.readSelection(from: pboard, type: type) }
        let clean = allowsNewlines ? s : TemplateTextView.singleLine(s)
        let range = rangeForUserTextChange
        guard range.location != NSNotFound else { return false }
        insertText(clean, replacementRange: range)
        return true
    }

    static func singleLine(_ s: String) -> String {
        guard s.contains(where: { $0.isNewline }) else { return s }
        return s.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).joined()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty && !placeholder.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [.font: font ?? MonoFont.ns(),
                                                         .foregroundColor: NSColor.placeholderTextColor]
            let p = NSPoint(x: textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0), y: textContainerOrigin.y)
            (placeholder as NSString).draw(at: p, withAttributes: attrs)
        }
    }
}

/// Draws every character outside `{{ … }}` / `{% … %}` as a bullet, by substituting glyphs while they are generated
/// (`NSLayoutManagerDelegate`, TextKit 1). Characters are untouched; with a monospaced font the bullet has the same
/// advance, so caret and selection geometry stay right.
final class SecretGlyphMasker: NSObject, NSLayoutManagerDelegate {
    var masked = true

    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties props: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes charIndexes: UnsafePointer<Int>,
                       font aFont: NSFont, forGlyphRange glyphRange: NSRange) -> Int {
        guard masked, glyphRange.length > 0, let storage = layoutManager.textStorage else { return 0 }
        let tokens = TemplateToken.scan(storage.string).map { $0.range }
        var bullet = CGGlyph(0)
        var ch: UniChar = 0x2022
        _ = CTFontGetGlyphsForCharacters(aFont as CTFont, &ch, &bullet, 1)
        let n = glyphRange.length
        var newGlyphs = Array(UnsafeBufferPointer(start: glyphs, count: n))
        var newProps = Array(UnsafeBufferPointer(start: props, count: n))
        for i in 0..<n {
            if newProps[i].contains(.controlCharacter) || newProps[i].contains(.null) { continue }
            let ci = charIndexes[i]
            if tokens.contains(where: { NSLocationInRange(ci, $0) }) { continue }
            if bullet != 0 { newGlyphs[i] = bullet } else { newProps[i].insert(.null) }   // font without a bullet: hide
        }
        layoutManager.setGlyphs(newGlyphs, properties: newProps, characterIndexes: charIndexes, font: aFont, forGlyphRange: glyphRange)
        return n
    }
}

/// Lets vertical scrolling reach the enclosing list (the field itself only scrolls sideways).
final class HorizontalOnlyScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        // A multi-line field taller than its limit scrolls its own text.
        let overflowsVertically = (documentView?.frame.height ?? 0) > contentSize.height + 1
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) || overflowsVertically { super.scrollWheel(with: event) }
        else { nextResponder?.scrollWheel(with: event) }
    }
}

final class TemplateFieldView: NSView {
    static var font: NSFont { MonoFont.ns() }
    let scrollView = HorizontalOnlyScrollView()
    let textView: TemplateTextView

    override init(frame: NSRect) {
        let (storage, container) = PillTextView.textKit1Stack(
            containerSize: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude), widthTracksTextView: false)
        textView = TemplateTextView(frame: NSRect(x: 0, y: 0, width: max(frame.width, 10), height: max(frame.height, 10)), textContainer: container)
        textView.ownedStorage = storage
        super.init(frame: frame)
        textView.configurePlainCode(font: TemplateFieldView.font)
        textView.drawsBackground = false
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.heightTracksTextView = false

        scrollView.drawsBackground = false
        // The detail runs under the title bar area: without this AppKit insets a scroll view placed there and the text slides out of the field.
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.borderType = .noBorder
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.verticalScrollElasticity = .none
        scrollView.horizontalScrollElasticity = .none
        scrollView.documentView = textView
        scrollView.frame = bounds
        scrollView.autoresizingMask = [.width, .height]
        addSubview(scrollView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        fitTextView()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        scrollView.frame = bounds
        fitTextView()
    }

    /// False for a field that wraps but stays one logical line (the URL): Return submits, pasted line breaks are dropped.
    var newlines = true {
        didSet {
            textView.allowsNewlines = multiline && newlines
            // A URL has almost no spaces: break at any character, so every line is filled (as the resolved URL below it).
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = newlines ? .byWordWrapping : .byCharWrapping
            textView.defaultParagraphStyle = style
            textView.typingAttributes[.paragraphStyle] = style
            applyWrapStyle()
        }
    }

    /// Text set from outside does not always pick up the default paragraph style: put it on what is there.
    func applyWrapStyle() {
        guard !newlines, let storage = textView.textStorage, storage.length > 0, let style = textView.defaultParagraphStyle else { return }
        if (storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.lineBreakMode == style.lineBreakMode,
           (storage.attribute(.paragraphStyle, at: storage.length - 1, effectiveRange: nil) as? NSParagraphStyle)?.lineBreakMode == style.lineBreakMode { return }
        storage.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: storage.length))
    }
    /// Multi-line: the text wraps at the field's width and the field grows with it, up to `maxLines`.
    var multiline = false {
        didSet {
            guard multiline != oldValue else { return }
            textView.allowsNewlines = multiline && newlines
            textView.textContainer?.widthTracksTextView = multiline
            textView.isHorizontallyResizable = !multiline
            textView.isVerticallyResizable = multiline
            if !multiline { textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude) }
            fitTextView()
        }
    }
    static let maxLines: CGFloat = 12
    /// Reports the height the field wants (multi-line only), whenever it changes.
    var onHeightChange: ((CGFloat) -> Void)?
    private var reportedHeight: CGFloat = 0

    private func fitMultiline() {
        let size = scrollView.contentSize
        guard size.width > 0, let lm = textView.layoutManager, let container = textView.textContainer else { return }
        let lineHeight = lm.defaultLineHeight(for: TemplateFieldView.font)
        let single = TemplateField.height
        let inset = NSSize(width: 5, height: max(0, floor((single - lineHeight) / 2)))
        if textView.textContainerInset != inset { textView.textContainerInset = inset }
        textView.minSize = NSSize(width: size.width, height: size.height)
        textView.maxSize = NSSize(width: size.width, height: CGFloat.greatestFiniteMagnitude)
        if textView.frame.width != size.width { textView.setFrameSize(NSSize(width: size.width, height: textView.frame.height)) }
        lm.ensureLayout(for: container)
        let lines = max(1, (lm.usedRect(for: container).height / lineHeight).rounded())
        let wanted = max(single, min(lines, TemplateFieldView.maxLines) * lineHeight + 2 * inset.height)
        textView.sizeToFit()
        // Only once someone listens: a height computed before that (at the placeholder width) must not count as told.
        if let report = onHeightChange, abs(wanted - reportedHeight) > 0.5 {
            reportedHeight = wanted
            report(wanted)
        }
    }

    /// Text view as tall as the field with the line centred vertically, and at least as wide as the visible area
    /// (so clicking right of the text places the caret at the end).
    func fitTextView() {
        if multiline { applyWrapStyle(); fitMultiline(); return }
        let size = scrollView.contentSize
        guard size.width > 0, size.height > 0 else { return }
        let lineHeight = textView.layoutManager?.defaultLineHeight(for: TemplateFieldView.font) ?? 16
        let inset = NSSize(width: 5, height: max(0, floor((size.height - lineHeight) / 2)))
        if textView.textContainerInset != inset { textView.textContainerInset = inset }
        textView.minSize = NSSize(width: size.width, height: size.height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: size.height)
        textView.setFrameSize(NSSize(width: max(textView.frame.width, size.width), height: size.height))
        textView.sizeToFit()
    }
}

struct TemplateFieldRepresentable: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var variables: TemplateVariables?
    var completionVariables: TemplateVariables? = nil
    var secret = false
    var revealed = false
    var multiline = false
    var newlines = true
    var words: TemplateWords? = nil
    var onSubmit: (() -> Void)?
    var onFocusChange: (Bool) -> Void
    var onHeightChange: (CGFloat) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> TemplateFieldView {
        let v = TemplateFieldView(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        let tv = v.textView
        let c = context.coordinator
        tv.delegate = c
        tv.isSecret = secret
        tv.isRevealed = revealed
        tv.string = text
        tv.placeholder = placeholder
        v.newlines = newlines
        v.multiline = multiline
        tv.enableTemplateCompletion { [weak c] in c?.variables ?? c?.parent.completionVariables }
        tv.setWordCompletion({ [weak c] text, caret in c?.parent.words?.find(text, caret) }, status: { [weak c] in c?.parent.words?.status?() })
        tv.completion?.wordsWhileTyping = words?.whileTyping ?? false
        c.refresh(tv, variables: variables)
        return v
    }

    func updateNSView(_ v: TemplateFieldView, context: Context) {
        let c = context.coordinator
        c.parent = self
        let tv = v.textView
        tv.placeholder = placeholder
        tv.completion?.wordsWhileTyping = words?.whileTyping ?? false
        let maskChanged = tv.isSecret != secret || tv.isRevealed != revealed
        tv.isSecret = secret
        tv.isRevealed = revealed
        tv.onFocusChange = { [weak c] focused in
            // Not during a SwiftUI update: focus changes can happen while views are being updated.
            DispatchQueue.main.async { c?.parent.onFocusChange(focused) }
        }
        v.onHeightChange = { [weak c] h in
            DispatchQueue.main.async { c?.parent.onHeightChange(h) }
        }
        v.newlines = newlines
        v.multiline = multiline
        if tv.string != text && !tv.hasMarkedText() {
            // Changed from outside (another request selected, field cleared…): the old undo steps no longer apply.
            tv.string = text
            c.undo.removeAllActions()
            let isEditing = tv.window?.firstResponder === tv
            let end = (text as NSString).length
            tv.setSelectedRange(NSRange(location: isEditing ? end : 0, length: 0))
            if !isEditing { tv.scrollRangeToVisible(NSRange(location: 0, length: 0)) }
            c.refresh(tv, variables: variables)
            if multiline { v.fitTextView() }
        } else if c.variables !== variables || maskChanged || c.colored != (words?.colors != nil) {
            c.refresh(tv, variables: variables)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: TemplateFieldRepresentable
        /// Per-field undo, cleared when the text is replaced from outside.
        let undo = UndoManager()
        var variables: TemplateVariables?
        /// The text was last coloured with a language's colours (`TemplateWords.colors`).
        var colored = false

        init(_ p: TemplateFieldRepresentable) { parent = p }

        func refresh(_ tv: NSTextView, variables: TemplateVariables?) {
            self.variables = variables
            colored = parent.words?.colors != nil
            TemplateHighlighter.apply(to: tv, variables: variables, toolTips: true, maskValues: (tv as? TemplateTextView)?.isMasked == true,
                                      syntax: parent.words?.colors)
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? NSTextView else { return }
            parent.text = tv.string
            refresh(tv, variables: variables)
            if parent.multiline { (tv.enclosingScrollView?.superview as? TemplateFieldView)?.fitTextView() }
        }

        func textView(_ tv: NSTextView, shouldChangeTextIn range: NSRange, replacementString s: String?) -> Bool {
            // Line breaks can only arrive from unusual input paths (paste and drop are cleaned in readSelection).
            (parent.multiline && parent.newlines) || !(s ?? "").contains(where: { $0.isNewline })
        }

        func textView(_ tv: NSTextView, doCommandBy sel: Selector) -> Bool {
            switch sel {
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertLineBreak(_:)),
                 #selector(NSResponder.insertParagraphSeparator(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                // Return alone does the field's action (a request's fields send it). A line break in a value that takes
                // them is Option+Return, Control+Return or Shift+Return; and plain Return where there is nothing to do.
                let plain = sel == #selector(NSResponder.insertNewline(_:)) && NSApp.currentEvent?.modifierFlags.contains(.shift) != true
                if parent.multiline && parent.newlines && !(plain && parent.onSubmit != nil) {
                    // A new line that keeps the indentation of the current one.
                    let ns = tv.string as NSString
                    let line = ns.substring(with: ns.lineRange(for: NSRange(location: tv.selectedRange().location, length: 0)))
                    tv.insertText("\n" + String(line.prefix(while: { $0 == " " || $0 == "\t" })), replacementRange: tv.selectedRange())
                    return true
                }
                parent.onSubmit?()
                return true
            case #selector(NSResponder.insertTab(_:)):
                moveFocus(from: tv, forward: true)
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                moveFocus(from: tv, forward: false)
                return true
            case #selector(NSTextView.complete(_:)):                  // Option+Esc: template autocomplete
                (tv as? PillTextView)?.completion?.openManually()
                return true
            case #selector(NSResponder.insertTabIgnoringFieldEditor(_:)),
                 #selector(NSResponder.cancelOperation(_:)):     // Esc in NSTextView opens word completion
                return true
            default:
                return false
            }
        }

        private func moveFocus(from tv: NSTextView, forward: Bool) {
            guard let w = tv.window else { return }
            if forward { w.selectKeyView(following: tv) } else { w.selectKeyView(preceding: tv) }
            guard w.firstResponder === tv, let root = w.contentView else { return }
            // The key view loop does not know this view (SwiftUI may not link representables into it):
            // go to the next/previous focusable control in reading order, like a recalculated key view loop.
            var views: [NSView] = []
            func collect(_ v: NSView) {
                if v.isHiddenOrHasHiddenAncestor || v.visibleRect.isEmpty { return }
                let isFieldEditor = (v as? NSTextView)?.isFieldEditor == true
                if v === tv || (v.canBecomeKeyView && !isFieldEditor && !(v is NSScrollView) && !(v is NSClipView)) { views.append(v) }
                for sub in v.subviews { collect(sub) }
            }
            collect(root)
            func key(_ v: NSView) -> (CGFloat, CGFloat) {
                let r = v.convert(v.visibleRect, to: nil)
                return (-r.maxY.rounded(), r.minX.rounded())     // window coordinates: top first, then left
            }
            views.sort { key($0) < key($1) }
            guard let i = views.firstIndex(where: { $0 === tv }), views.count > 1 else { return }
            let next = views[(i + (forward ? 1 : views.count - 1)) % views.count]
            w.makeFirstResponder(next)
        }
    }
}

/// Single-line templated text field with variable pills; looks like a rounded-border text field.
/// `secret`: literal characters are drawn as bullets unless `revealed` (template pills stay readable).
struct TemplateField: View {
    let placeholder: String
    @Binding var text: String
    var onSubmit: (() -> Void)?
    var secret = false
    var revealed = false
    /// The text wraps, Return adds a line and the field grows (query and header values).
    var multiline = false
    /// With `multiline`: false keeps the value on one logical line that only wraps (the URL); Return submits.
    var newlines = true
    /// A language's suggestions for what is written outside the templates (an OData option's field names).
    var words: TemplateWords? = nil
    @Environment(\.templateVariables) private var variables
    @Environment(\.templateCompletionVariables) private var completionVariables
    @Environment(\.templateSubmit) private var submit
    @Environment(\.onChromeSurface) private var onSurface
    @State private var focused = false
    @State private var height: CGFloat = TemplateField.height

    init(_ placeholder: String, text: Binding<String>, onSubmit: (() -> Void)? = nil, secret: Bool = false, revealed: Bool = false, multiline: Bool = false, newlines: Bool = true) {
        self.multiline = multiline
        self.newlines = newlines
        self.placeholder = placeholder
        self._text = text
        self.onSubmit = onSubmit
        self.secret = secret
        self.revealed = revealed
    }

    func words(_ w: TemplateWords?) -> TemplateField {
        var copy = self
        copy.words = w
        return copy
    }

    /// Height of a native bezeled text field with the same font, so the field lines up with its neighbours.
    @MainActor static var height: CGFloat {
        let key = MonoFont.revision
        if let c = heightCache, c.key == key { return c.value }
        let f = NSTextField(string: "Xg")
        f.font = TemplateFieldView.font
        f.isBezeled = true
        f.bezelStyle = .roundedBezel
        let v = max(22, ceil(f.intrinsicContentSize.height))
        heightCache = (key, v)
        return v
    }
    @MainActor private static var heightCache: (key: String, value: CGFloat)?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        TemplateFieldRepresentable(text: $text, placeholder: placeholder, variables: variables, completionVariables: completionVariables,
                                   secret: secret, revealed: revealed, multiline: multiline, newlines: newlines, words: words, onSubmit: onSubmit ?? submit,
                                   onFocusChange: { focused = $0 }, onHeightChange: { if height != $0 { height = $0 } })
            .frame(height: multiline ? height : TemplateField.height)
            .frame(maxWidth: .infinity)
            .clipShape(shape)
            .background(shape.fill(Color(nsColor: .textBackgroundColor)))
            // On the chrome surface the edge is the keys' hairline: the system separator over the grey is too faint.
            .overlay(shape.strokeBorder(Color(nsColor: onSurface ? ChromeSurface.keyEdge : .separatorColor), lineWidth: 1).allowsHitTesting(false))
            .overlay {
                if focused {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
                        .padding(-1.5)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// Secret value (password, token, client secret…) that also accepts `{{ _.VARIABLE }}` / `{% tag %}` pills: literal text is
/// masked, pills stay readable, the eye button reveals the text. A value that is still ciphertext (`EncryptedValue`) gets a warning with
/// a one-click "clear".
struct SecretTemplateField: View {
    let placeholder: String
    @Binding var text: String
    @State private var revealed = false

    init(_ placeholder: String, text: Binding<String>) {
        self.placeholder = placeholder
        self._text = text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                TemplateField(placeholder, text: $text, secret: true, revealed: revealed)
                Button { revealed.toggle() } label: { Image(systemName: revealed ? "eye.slash" : "eye") }
                    .iconControl(revealed ? L("Ocultar el valor") : L("Mostrar el valor"))
            }
            if EncryptedValue.isEncrypted(text) {
                HStack(spacing: 4) {
                    Image(systemName: "lock.trianglebadge.exclamationmark").foregroundStyle(.orange)
                    Text(EncryptedValue.isLocked(text) ? L("Cifrado con otra clave: pon la clave correcta en Configuración › General.") : L("Vino cifrado en el archivo importado: escríbelo de nuevo o usa una variable de entorno."))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Vaciar") { text = "" }
                        .buttonStyle(LinkButtonStyle())
                        .help("Borra el valor cifrado para escribir uno nuevo")
                }
                .font(.caption)
            }
        }
    }
}

// MARK: - Resolved URL

/// What the editor shows under the URL: the variables of the request and the URL it would be sent to.
struct URLPreview {
    var requestID: String?
    var variables: TemplateVariables?
    var url: String?
    var error: String?
}

struct ResolvedURLLabel: View {
    @Environment(AppModel.self) var model
    let preview: URLPreview
    var hidden: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            if hidden {
                EmptyView()
            } else if let e = preview.error {
                Image(systemName: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(.orange)
                    .frame(height: WrappingURLText.lineHeight)
                WrappingURLText(text: e, color: .systemOrange, maxLines: 3)
            } else if let u = preview.url {
                WrappingURLText(text: u, color: .secondaryLabelColor, maxLines: WrappingURLText.maxLines)
                Button { copy(u) } label: { Image(systemName: "doc.on.doc").font(.caption).foregroundStyle(Color.paletteIcon) }
                    .buttonStyle(.borderless)
                    .frame(height: WrappingURLText.lineHeight)
                    .help("Copiar URL")
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 16)
        .contextMenu {
            if !hidden, let u = preview.url { Button("Copiar URL") { copy(u) } }
        }
    }

    private func copy(_ u: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(u, forType: .string)
        model.banner = L("URL copiada.")
    }
}

/// Selectable caption that wraps at any character (URLs have no spaces), up to `maxLines`; longer text ends with "…"
/// and the whole text is in the tooltip, the copy button and the selection (Cmd-A, Cmd-C copy the real text).
struct WrappingURLText: NSViewRepresentable {
    static var font: NSFont { MonoFont.ns(-2) }
    static let maxLines = 5
    @MainActor static var lineHeight: CGFloat { ceil(NSLayoutManager().defaultLineHeight(for: font)) }

    let text: String
    var color: NSColor
    var maxLines: Int

    func makeNSView(context: Context) -> NSTextField {
        let f = NSTextField(wrappingLabelWithString: text)
        f.font = WrappingURLText.font
        f.isSelectable = true
        f.isEditable = false
        f.drawsBackground = false
        f.isBordered = false
        f.cell?.wraps = true
        f.cell?.isScrollable = false
        f.cell?.truncatesLastVisibleLine = true
        f.lineBreakMode = .byCharWrapping
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        if f.stringValue != text { f.stringValue = text }
        f.textColor = color
        f.maximumNumberOfLines = maxLines
        f.toolTip = text
    }

    /// Height for the proposed width: the wrapped text, at most `maxLines` lines.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView f: NSTextField, context: Context) -> CGSize? {
        let width = max(40, (proposal.width ?? 400).isFinite ? (proposal.width ?? 400) : 400)
        guard let cell = f.cell else { return nil }
        let needed = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height
        // One line that fits: hug the text, so the copy button sits right after it (like the old single-line label).
        let natural = ceil(cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)).width)
        return CGSize(width: min(width, natural), height: ceil(min(needed, WrappingURLText.height(lines: maxLines))))
    }

    /// Height the cell needs for exactly `lines` lines (measured, so the cell's own insets are included).
    @MainActor static func height(lines: Int) -> CGFloat {
        let probe = NSTextFieldCell(textCell: Array(repeating: "X", count: max(1, lines)).joined(separator: "\n"))
        probe.font = font
        probe.wraps = true
        return probe.cellSize(forBounds: NSRect(x: 0, y: 0, width: 1000, height: CGFloat.greatestFiniteMagnitude)).height
    }
}

/// Layout of long query values. Line breaks and the indentation around them are only for reading: `compact` removes
/// them (this is what gets sent), `pretty` breaks OData-style groups `name(a;b)` over several lines.
enum QueryFormat {
    /// Removes every line break together with the spaces and tabs around it. Spaces inside a line are kept.
    static func compact(_ s: String) -> String {
        guard s.contains(where: { $0.isNewline }) else { return s }
        return s.replacingOccurrences(of: "[ \\t]*(\\r\\n|\\n|\\r)[ \\t]*", with: "", options: .regularExpression)
    }

    /// One line per `;`-separated part of every parenthesised group that has more than one part. Groups without
    /// `;`, quoted text and templates are left as they are.
    static func pretty(_ input: String, indent: String = "    ") -> String {
        let c = Array(compact(input))
        // First pass: which "(" open a group with a ";" directly inside.
        var breaks = Set<Int>()
        var stack: [Int] = []
        scan(c) { i, ch in
            switch ch {
            case "(": stack.append(i)
            case ")": _ = stack.popLast()
            case ";": if let o = stack.last { breaks.insert(o) }
            default: break
            }
        }
        var out = ""
        var open: [Bool] = []       // per open group: is it broken over lines
        var last = 0
        func pad(_ n: Int) -> String { String(repeating: indent, count: n) }
        scan(c) { i, ch in
            out += String(c[last..<i]); last = i + 1
            switch ch {
            case "(":
                let b = breaks.contains(i)
                open.append(b)
                out += b ? "(\n" + pad(open.filter { $0 }.count) : "("
            case ")":
                let b = open.popLast() ?? false
                out += b ? "\n" + pad(open.filter { $0 }.count) + ")" : ")"
            case ";":
                out += (open.last ?? false) ? ";\n" + pad(open.filter { $0 }.count) : ";"
            default:
                out.append(ch)
            }
        }
        out += String(c[last...])
        return out
    }

    /// Calls `visit` for every "(", ")" and ";" outside quotes and outside `{{ }}` / `{% %}`.
    private static func scan(_ c: [Character], _ visit: (Int, Character) -> Void) {
        var i = 0
        var quoted = false
        while i < c.count {
            let ch = c[i]
            if quoted { if ch == "'" { quoted = false }; i += 1; continue }
            if ch == "'" { quoted = true; i += 1; continue }
            if ch == "{", i + 1 < c.count, c[i + 1] == "{" || c[i + 1] == "%" {
                let close: Character = c[i + 1] == "{" ? "}" : "%"
                var j = i + 2
                while j + 1 < c.count, !(c[j] == close && c[j + 1] == "}") { j += 1 }
                i = min(j + 2, c.count); continue
            }
            if ch == "(" || ch == ")" || ch == ";" { visit(i, ch) }
            i += 1
        }
    }
}
