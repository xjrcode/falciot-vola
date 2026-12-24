import FalciotBusinessCentral
import SwiftUI
import AppKit

/// QUERY (RFC 10008): safe and idempotent like GET, with a body.
let httpMethods = ["GET", "QUERY", "POST", "PUT", "PATCH", "DELETE", "OPTIONS", "HEAD"]

/// Colour roles for methods (GET surprise, POST success, PUT warning, PATCH notice, DELETE danger, OPTIONS/HEAD info).
/// PATCH's colour: the system yellow on a dark background; on a light one a dark mustard (#946C00, 4.8:1 on white),
/// as the system yellow is nearly unreadable there (about 1.5:1).
let patchColor = NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? .systemYellow : NSColor(srgbRed: 0x94 / 255.0, green: 0x6C / 255.0, blue: 0, alpha: 1)
}

/// The method of a request: a key that opens the choices in a pop-over of the app's own, as the environment and
/// collection choosers (the system's menu keeps coloured text as it is on its highlighted row, where it cannot be
/// read). `extras` come after a divider: request kinds that are not methods (GraphQL, Business Central).
struct MethodChooser: View {
    let shown: String
    let methods: [String]
    let extras: [String]
    let pick: (String) -> Void
    @State private var open = false
    @State private var hovered: String?
    @Environment(\.liquidGlass) private var glass
    @Environment(\.colorScheme) private var scheme

    static func colorKey(_ name: String) -> String {
        if name == GraphQL.label { return "GQL" }
        if name == BusinessCentral.label { return "BC" }
        return name
    }

    var body: some View {
        key.appPopover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(methods, id: \.self) { row($0) }
                Divider().padding(.vertical, 3)
                ForEach(extras, id: \.self) { row($0) }
            }
            .padding(8)
            .frame(width: 190)
        }
    }

    @ViewBuilder
    private var key: some View {
        // On the dark key the method's colour is lifted: the glass panel brightens what is on it, the flat key does not.
        let label = Text(verbatim: shown).fontWeight(.medium).foregroundStyle(methodColor(Self.colorKey(shown)))
            .brightness(scheme == .dark && !glass ? 0.2 : 0)
        Button { open = true } label: { label }.buttonStyle(SurfaceKeyButtonStyle(indicator: .popUp, glass: glass))
    }

    private func row(_ name: String) -> some View {
        let selected = name == shown
        return Button { open = false; pick(name) } label: {
            HStack(spacing: 8) {
                Text(verbatim: name).fontWeight(.medium).foregroundStyle(methodColor(Self.colorKey(name))).lineLimit(1)
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(Color.paletteText) }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .contentShape(Rectangle())
            .background(selected ? Color.paletteSelection : (hovered == name ? Color.primary.opacity(0.07) : .clear),
                        in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { inside in hovered = inside ? name : (hovered == name ? nil : hovered) }
    }
}

func methodColor(_ m: String) -> Color {
    switch m.uppercased() {
    case "BC": return .cyan
    case "GET": return .purple
    case "QUERY": return .indigo
    case "GQL", "GQLQ": return .pink
    case "GQLM": return .orange
    case "GQLS": return .teal
    case "POST": return .green
    case "PUT": return .orange
    case "PATCH": return Color(nsColor: patchColor)
    case "DELETE": return .red
    case "OPTIONS", "HEAD": return .blue
    default: return .secondary
    }
}

func shortMethod(_ m: String) -> String {
    switch m.uppercased() {
    case "DELETE": return "DEL"
    case "QUERY": return "QRY"
    case "OPTIONS": return "OPT"
    case "PATCH": return "PTCH"
    // GraphQL operations (`GraphQL.badge`)
    case "GQLQ": return "QRY"
    case "GQLM": return "MUT"
    case "GQLS": return "SUB"
    default: return m.uppercased()
    }
}

func statusColor(_ code: Int) -> Color {
    switch code {
    case 200..<300: return .green
    case 300..<400: return .blue
    case 400..<500: return .orange
    case 500..<600: return .red
    default: return .gray
    }
}

/// Plain AppKit text view: monospaced, no smart quotes or autocorrect (they break JSON).
/// `highlightTemplates` draws `{{ … }}` / `{% … %}` as pills (TextKit 1 stack, see TemplateField.swift);
/// without it the view is exactly the default AppKit scrollable text view.
/// The schema a GraphQL editor works against (nil: not loaded) and when it was loaded, to notice a reload.
struct GQLEditing {
    var schema: GQLSchema?
    var stamp: Date?
}

struct CodeTextView: NSViewRepresentable {
    @Binding var text: String
    var editable: Bool = true
    var wrap: Bool = true
    var highlightTemplates: Bool = false
    /// GraphQL document (needs `highlightTemplates`): colours, unknown names underlined and Control+Space from the schema.
    var graphQL: GQLEditing? = nil
    /// JSON text (with `highlightTemplates`, around the templates): names, texts, numbers and literals in the colours of the response viewer.
    var json = false
    /// The timeline of the response that arrived then: its menu offers to open decoded what is encoded in it, and its
    /// dates explain themselves (`HintTextView`).
    var timelineOf: Date? = nil
    /// Where the scroll position is kept in the tab's view state (`TabViewState.scrollMemory`): the editor opens where
    /// it was left in that tab. nil: not kept.
    var scrollSlot: String? = nil
    /// What the response's find bar found in this text (the timeline), painted behind it; the current match is scrolled to.
    var find: CodeFind? = nil
    @Environment(\.templateVariables) private var variables
    @Environment(\.templateCompletionVariables) private var completionVariables
    @Environment(\.tabViewState) private var tabState

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.scrollMemory?.origin = scroll.contentView.bounds.origin
        (scroll.documentView as? HintTextView)?.dates?.retire()
    }

    /// Back to where the editor was left, once its text has been laid out (after this update pass).
    private static func restore(_ origin: CGPoint, in scroll: NSScrollView) {
        DispatchQueue.main.async { [weak scroll] in
            guard let scroll, let tv = scroll.documentView as? NSTextView else { return }
            if let lm = tv.layoutManager, let tc = tv.textContainer { lm.ensureLayout(for: tc) }
            scroll.layoutSubtreeIfNeeded()
            let clip = scroll.contentView
            let doc = tv.frame.size
            let p = NSPoint(x: min(max(0, origin.x), max(0, doc.width - clip.bounds.width)),
                            y: min(max(0, origin.y), max(0, doc.height - clip.bounds.height)))
            clip.scroll(to: p)
            scroll.reflectScrolledClipView(clip)
        }
    }

    static func makeTemplateScrollView() -> NSScrollView {
        let scroll = FillingScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        let size = scroll.contentSize
        let (storage, container) = PillTextView.textKit1Stack(
            containerSize: NSSize(width: size.width, height: CGFloat.greatestFiniteMagnitude), widthTracksTextView: true)
        let tv = PillTextView(frame: NSRect(origin: .zero, size: size), textContainer: container)
        tv.ownedStorage = storage
        tv.minSize = NSSize(width: 0, height: size.height)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        scroll.documentView = tv
        return scroll
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = highlightTemplates ? CodeTextView.makeTemplateScrollView()
            : timelineOf != nil ? CodeTextView.makePlainScrollView(HintTextView.make())
            : json ? CodeTextView.makePlainScrollView(NSTextView(usingTextLayoutManager: false)) : NSTextView.scrollableTextView()
        scroll.automaticallyAdjustsContentInsets = false   // see TemplateFieldView
        let tv = scroll.documentView as! NSTextView
        tv.isRichText = false
        tv.font = MonoFont.ns(-1)
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.smartInsertDeleteEnabled = false
        tv.allowsUndo = true
        tv.isEditable = editable
        tv.isSelectable = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.drawsBackground = true
        tv.backgroundColor = .textBackgroundColor
        tv.delegate = context.coordinator
        if !wrap {
            tv.isHorizontallyResizable = true
            tv.textContainer?.widthTracksTextView = false
            tv.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            scroll.hasHorizontalScroller = true
        }
        tv.string = text
        (tv as? HintTextView)?.dates?.arrived = timelineOf
        if highlightTemplates {
            tv.typingAttributes = [.font: tv.font as Any, .foregroundColor: NSColor.textColor]
            context.coordinator.highlight(tv, variables: variables)
            let c = context.coordinator
            c.completionVariables = completionVariables
            (tv as? PillTextView)?.enableTemplateCompletion { [weak c] in c?.variables ?? c?.completionVariables }
            if graphQL != nil {
                (tv as? PillTextView)?.setWordCompletion { [weak c] text, caret in
                    guard let g = c?.parent.graphQL, let s = GQLLang.suggestions(text, caret: caret, schema: g.schema) else { return nil }
                    return (s.range, s.items)
                }
            }
        }
        if let slot = scrollSlot, let memory = tabState?.scrollMemory(slot) {
            context.coordinator.scrollMemory = memory
            if let o = memory.origin, o != .zero { Self.restore(o, in: scroll) }
        }
        if json, !highlightTemplates { JSONColors.repaint(tv) }
        context.coordinator.showFind(find, in: tv, again: false)
        return scroll
    }

    /// A scroll view around a text view on TextKit 1: its layout manager takes the colours of JSON and says what is
    /// under a point.
    private static func makePlainScrollView(_ tv: NSTextView) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let size = scroll.contentSize
        tv.frame = NSRect(origin: .zero, size: size)
        tv.minSize = NSSize(width: 0, height: size.height)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.containerSize = NSSize(width: size.width, height: .greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = true
        scroll.documentView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.completionVariables = completionVariables
        guard let tv = scroll.documentView as? NSTextView else { return }
        tv.isEditable = editable
        (tv as? HintTextView)?.dates?.arrived = timelineOf
        defer { context.coordinator.showFind(find, in: tv, again: false) }
        if tv.string != text {
            // A new text has nothing painted. Cleared first: the text that replaces another takes the colours of its
            // first character, so a match painted at the very start would colour all of it.
            if context.coordinator.painted != nil, let storage = tv.textStorage {
                storage.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: storage.length))
            }
            context.coordinator.painted = nil
            (tv as? HintTextView)?.dates?.retire()
            let sel = tv.selectedRanges
            tv.string = text
            if editable {
                // An empty list makes AppKit raise, and an exception inside a SwiftUI update takes the app down:
                // when the old selection no longer fits (the text got shorter), the caret goes to the end.
                let length = (text as NSString).length
                let kept = sel.filter { ($0.rangeValue.location + $0.rangeValue.length) <= length }
                tv.selectedRanges = kept.isEmpty ? [NSValue(range: NSRange(location: length, length: 0))] : kept
            }
            if highlightTemplates { context.coordinator.highlight(tv, variables: variables) }
            else if json { JSONColors.repaint(tv) }
        } else if highlightTemplates && (context.coordinator.variables !== variables || context.coordinator.schemaStamp != graphQL?.stamp) {
            context.coordinator.highlight(tv, variables: variables)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodeTextView
        var variables: TemplateVariables?
        var completionVariables: TemplateVariables?
        /// Schema the colours were last computed with.
        var schemaStamp: Date?
        /// Where the scroll position goes when the view is taken down (`scrollSlot`).
        var scrollMemory: ScrollMemory?
        /// The search and match painted now (`CodeTextView.find`).
        var painted: (id: Int, current: Int?)?
        init(_ p: CodeTextView) { parent = p }

        /// Paints `f` behind the text and scrolls to its current match when the search or that match is another.
        /// Colours of the stored text, which is plain: nothing else of it changes, and a copy takes none of them.
        func showFind(_ f: CodeFind?, in tv: NSTextView, again: Bool) {
            if !again, f?.id == painted?.id, f?.current == painted?.current { return }
            guard let storage = tv.textStorage, f != nil || painted != nil else { return }
            let before = painted
            painted = f.map { ($0.id, $0.current) }
            let length = storage.length
            storage.beginEditing()
            storage.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: length))
            if let f {
                for (i, r) in f.ranges.enumerated() where NSMaxRange(r) <= length {
                    storage.addAttribute(.backgroundColor, value: i == f.current ? CodeTheme.findCurrent : CodeTheme.findMatch, range: r)
                }
            }
            storage.endEditing()
            if let f, let i = f.current, i >= 0, i < f.ranges.count, NSMaxRange(f.ranges[i]) <= length,
               before?.id != f.id || before?.current != i {
                tv.scrollRangeToVisible(f.ranges[i])
            }
        }
        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? NSTextView else { return }
            parent.text = tv.string
            if parent.highlightTemplates { highlight(tv, variables: parent.variables) }
            else if parent.json { JSONColors.repaint(tv) }
        }
        func highlight(_ tv: NSTextView, variables: TemplateVariables?) {
            self.variables = variables
            // No tooltips here: they are storage attributes, and changing them re-lays out the whole (possibly big) text.
            TemplateHighlighter.apply(to: tv, variables: variables, toolTips: false)
            if let g = parent.graphQL, let lm = tv.layoutManager as? PillLayoutManager {
                schemaStamp = g.stamp
                lm.pills += GQLLang.highlight(tv, schema: g.schema)
            }
            if parent.json { JSONColors.apply(to: tv) }
        }
    }
}

/// Colours for a JSON text that is being edited (so it may be broken at any moment: the scan never fails, it just
/// colours what it recognises). Template tokens keep the colour their pill gave them.
@MainActor
enum JSONColors {
    /// The colours of a text without templates, whose old ones nobody else takes away.
    static func repaint(_ tv: NSTextView) {
        guard let lm = tv.layoutManager, let storage = tv.textStorage else { return }
        lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: storage.length))
        apply(to: tv)
    }

    static func apply(to tv: NSTextView) {
        guard let lm = tv.layoutManager, let storage = tv.textStorage, storage.length <= TemplateHighlighter.maxLength else { return }
        let s = storage.string as NSString, n = s.length
        let templates = TemplateToken.scan(storage.string).map(\.range)
        func colour(_ c: NSColor, _ r: NSRange) {
            // Around the tokens, never over them.
            var from = r.location
            for t in templates where NSIntersectionRange(t, r).length > 0 {
                if t.location > from { lm.addTemporaryAttribute(.foregroundColor, value: c, forCharacterRange: NSRange(location: from, length: t.location - from)) }
                from = max(from, NSMaxRange(t))
            }
            if NSMaxRange(r) > from { lm.addTemporaryAttribute(.foregroundColor, value: c, forCharacterRange: NSRange(location: from, length: NSMaxRange(r) - from)) }
        }
        func isWord(_ c: unichar) -> Bool { (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 45 || c == 43 || c == 46 }
        var i = 0
        while i < n {
            let c = s.character(at: i)
            if c == 34 { // "
                var j = i + 1
                while j < n {
                    let d = s.character(at: j)
                    if d == 92 { j += 2; continue }   // backslash
                    if d == 34 || d == 10 { break }
                    j += 1
                }
                let end = min(n, j < n && s.character(at: j) == 34 ? j + 1 : j)
                var k = end
                while k < n, s.character(at: k) == 32 || s.character(at: k) == 9 { k += 1 }
                colour(k < n && s.character(at: k) == 58 ? CodeTheme.key : CodeTheme.string, NSRange(location: i, length: end - i))
                i = max(end, i + 1)
            } else if isWord(c) {
                var j = i
                while j < n, isWord(s.character(at: j)) { j += 1 }
                let word = s.substring(with: NSRange(location: i, length: j - i))
                if word == "true" || word == "false" || word == "null" { colour(CodeTheme.keyword, NSRange(location: i, length: j - i)) }
                else if Double(word) != nil { colour(CodeTheme.number, NSRange(location: i, length: j - i)) }
                i = j
            } else { i += 1 }
        }
    }
}

/// Keeps its text view at least as tall as the visible area, so a click below the last line still focuses it.
final class FillingScrollView: NSScrollView {
    override func tile() {
        super.tile()
        guard let tv = documentView as? NSTextView, tv.isVerticallyResizable else { return }
        let h = contentSize.height
        if tv.minSize.height != h {
            tv.minSize = NSSize(width: 0, height: h)
            tv.sizeToFit()
        }
    }
}

/// Editable name/value table (query, headers, form fields) with an optional bulk text mode.
struct KeyValueEditor: View {
    @Binding var pairs: [KV]
    var namePlaceholder = L("nombre")
    var valuePlaceholder = L("valor")
    var allowFiles = false
    /// Values wrap and accept line breaks (removed on send): query parameters and headers.
    var multilineValues = false
    /// Where the bulk mode is kept in the tab's view state, so the tab shows it as it was left. nil: this view's own.
    var bulkSlot: String? = nil
    /// Suggestions for a value, by the name beside it (the fields an OData option can name).
    var valueWords: ((String) -> TemplateWords?)? = nil
    @Environment(\.tabViewState) private var tabState
    @State private var ownBulk = false
    @State private var bulkText = ""

    private var bulk: Bool {
        if let s = bulkSlot, let t = tabState { return t.bulkEditing.contains(s) }
        return ownBulk
    }
    private func setBulk(_ on: Bool) {
        if let s = bulkSlot, let t = tabState { t.setBulk(s, on) } else { ownBulk = on }
    }
    nonisolated static func text(of pairs: [KV]) -> String {
        pairs.map { ($0.enabled ? "" : "//") + "\($0.name): \(QueryFormat.compact($0.value))" }.joined(separator: "\n")
    }

    nonisolated static func pairs(of text: String) -> [KV] {
        text.split(separator: "\n", omittingEmptySubsequences: true).map { line in
            var l = String(line)
            let disabled = l.hasPrefix("//")
            if disabled { l = String(l.dropFirst(2)) }
            let parts = l.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            return KV(name: parts[0].trimmingCharacters(in: .whitespaces),
                      value: parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : "",
                      disabled: disabled ? true : nil)
        }
    }

    /// Whether the bulk text still says what `pairs` hold (names, values, on/off). Not when the pairs were changed
    /// from outside the text (a bulk edit of several requests, MCP `update_request`): the text is then made again,
    /// so the next key typed cannot write the old pairs back.
    nonisolated static func text(_ text: String, matches pairs: [KV]) -> Bool {
        let parsed = Self.pairs(of: text)
        return parsed.count == pairs.count && zip(parsed, pairs).allSatisfy {
            $0.name == $1.name.trimmingCharacters(in: .whitespaces) && $0.value == QueryFormat.compact($1.value).trimmingCharacters(in: .whitespaces) && $0.enabled == $1.enabled
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button { pairs.append(KV()) } label: { Label("Añadir", systemImage: "plus") }
                Spacer()
                if !pairs.isEmpty {
                    Button("Desactivar todo") { for i in pairs.indices { pairs[i].disabled = true } }.buttonStyle(LinkButtonStyle())
                    Button("Borrar todo", role: .destructive) { pairs.removeAll() }.buttonStyle(LinkButtonStyle())
                }
                Toggle("Edición en bloque", isOn: Binding(get: { bulk }, set: { v in
                    if v { bulkText = Self.text(of: pairs) }
                    setBulk(v)
                })).toggleStyle(.checkbox)
            }
            .controlSize(.small)
            if bulk {
                CodeTextView(text: Binding(get: { bulkText }, set: { t in
                    bulkText = t
                    pairs = Self.pairs(of: t)
                }))
                .frame(minHeight: 120)
                Text("Una línea por elemento: «nombre: valor». Empieza con // para desactivar.").font(.caption).foregroundStyle(.secondary)
            } else {
                // Room inside the scroll view for the focus ring of the fields at its edges, which it would cut.
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach($pairs) { $kv in
                            row($kv)
                        }
                        if pairs.isEmpty {
                            Text("Nada todavía").foregroundStyle(.tertiary).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                        }
                    }
                    .padding(4)
                }
                .padding(-4)
            }
        }
        // Back to a tab left in bulk mode: the text is made again from the pairs, which are what is stored.
        .onAppear { if bulk { bulkText = Self.text(of: pairs) } }
        .onChange(of: pairs) { _, now in
            if bulk, !Self.text(bulkText, matches: now) { bulkText = Self.text(of: now) }
        }
    }

    @ViewBuilder
    private func row(_ kv: Binding<KV>) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Toggle("", isOn: Binding(get: { kv.wrappedValue.enabled }, set: { kv.wrappedValue.disabled = $0 ? nil : true }))
                .toggleStyle(.checkbox).labelsHidden()
                .help("Activar o desactivar")
                .frame(height: TemplateField.height)
            TemplateField(namePlaceholder, text: kv.name)
                .frame(minWidth: 120)
            if allowFiles && kv.wrappedValue.type == "file" {
                HStack {
                    Text(kv.wrappedValue.fileName.map { ($0 as NSString).lastPathComponent } ?? L("Ningún archivo"))
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Elegir…") {
                        let p = NSOpenPanel(); p.canChooseFiles = true; p.canChooseDirectories = false
                        if p.runModal() == .OK, let u = p.url { kv.wrappedValue.fileName = u.path; FileTrust.picked(u.path) }
                    }
                }
            } else {
                TemplateField(valuePlaceholder, text: kv.value, multiline: multilineValues).words(valueWords?(kv.wrappedValue.name))
            }
            if allowFiles {
                Picker("", selection: Binding(get: { kv.wrappedValue.type == "file" ? "file" : "text" }, set: { kv.wrappedValue.type = $0 == "file" ? "file" : nil })) {
                    Text("Texto").tag("text"); Text("Archivo").tag("file")
                }.valuePopUp()
                .labelsHidden().frame(width: 90)
            }
            Button { pairs.removeAll { $0.id == kv.wrappedValue.id } } label: { Image(systemName: "minus.circle") }
                .iconControl(L("Quitar"))
                .frame(height: TemplateField.height)
        }
        .opacity(kv.wrappedValue.enabled ? 1 : 0.5)
    }
}

/// Optional [KV] as a non-optional binding.
func nonOptional(_ b: Binding<[KV]?>) -> Binding<[KV]> {
    Binding(get: { b.wrappedValue ?? [] }, set: { b.wrappedValue = $0.isEmpty ? nil : $0 })
}

/// A request's method badge in the sidebar, sized by the sidebar's density (`SidebarDensity.methodFont`); placed by
/// `MethodRowLabel`.
struct MethodLabel: View {
    let method: String
    @Environment(\.sidebarDensity) private var density
    var body: some View {
        Text(shortMethod(method))
            .font(.system(size: density.methodFont, weight: .bold, design: .monospaced))
            .foregroundStyle(methodColor(method))
            // Its own width, never cut: in a row it may be wider than the icon slot it is right-aligned on.
            .fixedSize()
    }
}

/// Text prompt sheet (rename, new collection…)
struct NamePrompt: View {
    let title: String
    @State var text: String

    let onDone: (String?) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            TextField("Nombre", text: $text).textFieldStyle(.roundedBorder).frame(width: 320)
                .onSubmit { if !text.trimmingCharacters(in: .whitespaces).isEmpty { onDone(text) } }
            HStack {
                Spacer()
                Button("Cancelar") { onDone(nil) }.keyboardShortcut(.cancelAction)
                Button("Aceptar") { onDone(text) }.primaryAction()
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
    }
}
