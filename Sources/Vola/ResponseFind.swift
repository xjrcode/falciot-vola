import SwiftUI
import AppKit

// The find bar of the response: plain text or a regular expression, looked for in what the section in view shows: the
// body's text (so a filter's result when there is one), a rendered page or a PDF, the headers, the cookies or the
// timeline (`FindPane`). It never touches the filter or the body.
//
// Design: `FindMatcher` is pure and runs off the main actor; its matches are ranges (UTF-16) of the texts it was given
// (one text, or one per table cell or PDF page). Each pane paints them its own way: the code view maps them to what it
// shows (folds) and draws behind the text (`CodeFoldController`, "Find"); the others are in ResponseFindPanes.swift.

/// What the find bar looks for.
struct FindQuery: Equatable, Sendable {
    var text = ""
    var regex = false
    var caseSensitive = false
}

enum FindMatcher {
    /// Matches kept at most: the count then reads "more than".
    static let limit = 100_000

    /// The longest a search may take: an expression that backtracks without end is stopped and said, not left
    /// running with a bar that shows nothing.
    static let timeLimit: TimeInterval = 5

    enum Outcome: Equatable, Sendable {
        /// Ranges of the text in UTF-16 units, in order, none empty and none overlapping.
        case matches([NSRange], capped: Bool)
        /// The regular expression does not compile.
        case invalid
        case cancelled
        /// Stopped at the time limit.
        case tooSlow
        /// The engine gave up on the expression (one of its own limits): what it had found is not a count.
        case failed
    }

    /// Plain text is looked for through the same engine, escaped. `^` and `$` are those of each line.
    static func expression(_ q: FindQuery) -> NSRegularExpression? {
        var options: NSRegularExpression.Options = [.anchorsMatchLines]
        if !q.caseSensitive { options.insert(.caseInsensitive) }
        return try? NSRegularExpression(pattern: q.regex ? q.text : NSRegularExpression.escapedPattern(for: q.text), options: options)
    }

    /// Every match of `q` in `text`. `isCancelled` is asked at each match and, between them, whenever the engine
    /// reports progress, so a slow expression stops too.
    static func find(_ q: FindQuery, in text: String, limit: Int = limit, timeLimit: TimeInterval = timeLimit,
                     isCancelled: () -> Bool = { Task.isCancelled }) -> Outcome {
        find(q, in: text, limit: limit, deadline: deadline(timeLimit), isCancelled: isCancelled)
    }

    private static func deadline(_ timeLimit: TimeInterval) -> UInt64 {
        DispatchTime.now().uptimeNanoseconds &+ UInt64(max(0, min(timeLimit, 3600)) * 1_000_000_000)
    }

    private static func find(_ q: FindQuery, in text: String, limit: Int, deadline: UInt64, isCancelled: () -> Bool) -> Outcome {
        guard !q.text.isEmpty else { return .matches([], capped: false) }
        guard let expression = expression(q) else { return .invalid }
        var found: [NSRange] = []
        var capped = false, cancelled = false, slow = false, failed = false
        let whole = NSRange(location: 0, length: (text as NSString).length)
        expression.enumerateMatches(in: text, options: [.reportProgress], range: whole) { result, flags, stop in
            if isCancelled() { cancelled = true; stop.pointee = true; return }
            if flags.contains(.internalError) { failed = true; stop.pointee = true; return }
            if DispatchTime.now().uptimeNanoseconds > deadline { slow = true; stop.pointee = true; return }
            // An expression that matches nothing (`^`, `x*`) has nothing to show.
            guard let r = result?.range, r.length > 0 else { return }
            if found.count >= limit { capped = true; stop.pointee = true; return }
            found.append(r)
        }
        if cancelled { return .cancelled }
        if failed { return .failed }
        return slow ? .tooSlow : .matches(found, capped: capped)
    }

    /// `find` off the caller's actor; cancelling the calling task stops it.
    @concurrent static func search(_ q: FindQuery, in text: String) async -> Outcome {
        find(q, in: text)
    }

    enum PartsOutcome: Equatable, Sendable {
        /// In the order of the parts and, inside each, of its text. `capped`: there are more than the limit.
        case hits([FindHit], capped: Bool)
        case invalid
        case cancelled
        case tooSlow
        case failed
    }

    /// Every match of `q` in each of `parts`, looked at one by one: a match never runs from one part into the next.
    /// The time limit is for all of them together.
    static func find(_ q: FindQuery, inParts parts: [String], limit: Int = limit, timeLimit: TimeInterval = timeLimit,
                     isCancelled: () -> Bool = { Task.isCancelled }) -> PartsOutcome {
        guard !q.text.isEmpty else { return .hits([], capped: false) }
        guard expression(q) != nil else { return .invalid }
        let deadline = deadline(timeLimit)
        var hits: [FindHit] = []
        for (i, part) in parts.enumerated() {
            switch find(q, in: part, limit: limit - hits.count, deadline: deadline, isCancelled: isCancelled) {
            case .cancelled: return .cancelled
            case .invalid: return .invalid
            case .tooSlow: return .tooSlow
            case .failed: return .failed
            case .matches(let found, let capped):
                hits.append(contentsOf: found.map { FindHit(part: i, range: $0) })
                if capped { return .hits(hits, capped: true) }
            }
        }
        return .hits(hits, capped: false)
    }

    @concurrent static func search(_ q: FindQuery, inParts parts: [String]) async -> PartsOutcome {
        find(q, inParts: parts)
    }
}

/// One match: in which of the texts searched (a table cell, a page of a PDF; 0 when there is one text), and where.
struct FindHit: Equatable, Sendable {
    var part: Int
    var range: NSRange
}

/// What the find bar searches: the section of the response in view and, for the body, how it is shown.
enum FindPane: Equatable, Sendable {
    /// The body as text in the code view (Source Code, Raw Data, a filter's result).
    case body
    /// The body as a rendered HTML page, and as a PDF.
    case page, pdf
    /// The headers as a table (a name and a value per row) and as text.
    case headers, headersText
    case cookies, timeline

    /// What the empty field says.
    var placeholder: String {
        switch self {
        case .body: return L("Buscar en el cuerpo")
        case .page: return L("Buscar en la página")
        case .pdf: return L("Buscar en el PDF")
        case .headers, .headersText: return L("Buscar en las cabeceras")
        case .cookies: return L("Buscar en las cookies")
        case .timeline: return L("Buscar en la línea de tiempo")
        }
    }
}

/// Which text a search was made over: another response, mode, filter, page load or code document is another text.
struct FindSourceID: Equatable {
    var pane: FindPane
    var key: String
    var document: ObjectIdentifier?
}

/// What the keyboard asks of the find bar.
enum FindCommand: Equatable, Sendable {
    case open, next, previous, close

    /// ⌘F, ⌘G and ⇧⌘G, and Escape alone (which closes).
    static func from(_ event: NSEvent) -> FindCommand? {
        guard event.type == .keyDown else { return nil }
        if event.keyCode == 53, event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty { return .close }
        return from(characters: event.charactersIgnoringModifiers, modifiers: event.modifierFlags)
    }

    /// ⌘F, ⌘G and ⇧⌘G.
    static func from(characters: String?, modifiers: NSEvent.ModifierFlags) -> FindCommand? {
        let held = modifiers.intersection([.command, .shift, .option, .control])
        switch (characters?.lowercased(), held) {
        case ("f", [.command]): return .open
        case ("g", [.command]): return .next
        case ("g", [.command, .shift]): return .previous
        default: return nil
        }
    }
}

/// Why a search has no count to give.
enum FindProblem: Equatable, Sendable {
    /// The regular expression does not compile; it took longer than the time limit; the engine gave up on it.
    case invalid, tooSlow, failed

    var text: String {
        switch self {
        case .invalid: return L("Expresión regular no válida")
        case .tooSlow: return L("La expresión tarda demasiado y se ha detenido")
        case .failed: return L("La expresión no se ha podido evaluar")
        }
    }
}

/// The last request for the keyboard that a find field answered. The bar's field is made again whenever the bar comes
/// back (a section without text and back, a filter's error gone), and a new field must not take the keyboard from
/// where the person is typing: only ⌘F and the magnifying glass ask for it.
@MainActor
final class FindFocusLedger {
    var answered = 0
}

/// The last search that finished: for which text, and what it found.
struct FindResult {
    let source: FindSourceID
    /// Held, not just named: while this result is kept no other code document can be taken for the one it was made over.
    let document: CodeDocument?
    let query: FindQuery
    /// Changes with every result, so a view knows a new one without comparing the matches.
    let id: Int
    let hits: [FindHit]
    /// The matches of a search over one text (the body, a page, the headers as text, the timeline).
    let ranges: [NSRange]
    /// For a search over several texts (table cells, PDF pages): which of `hits` are in each.
    let parts: [Int: Range<Int>]
    let capped: Bool
    /// Said beside the field in place of a count; there are no matches then.
    let problem: FindProblem?
    /// Said in place of a count: there was no text to read (a scanned PDF, an empty page, a page still loading).
    let note: String?

    init(source: FindSourceID, document: CodeDocument?, query: FindQuery, id: Int, hits: [FindHit], capped: Bool, problem: FindProblem?, note: String?) {
        self.source = source; self.document = document; self.query = query; self.id = id
        self.hits = hits; self.capped = capped; self.problem = problem; self.note = note
        var parts: [Int: Range<Int>] = [:]
        var from = 0
        for i in hits.indices where i + 1 == hits.count || hits[i + 1].part != hits[i].part {
            parts[hits[i].part] = from..<(i + 1)
            from = i + 1
        }
        self.parts = parts
        ranges = parts.count <= 1 && (hits.first?.part ?? 0) == 0 ? hits.map(\.range) : []
    }

    /// The matches in text `part`, with their place among all of them.
    func hits(inPart part: Int) -> ArraySlice<FindHit> { parts[part].map { hits[$0] } ?? [] }
}

// MARK: - The bar

struct ResponseFindBar: View {
    enum Status: Equatable {
        /// Nothing typed, or the search is still running.
        case none
        case problem(FindProblem)
        case count(current: Int?, total: Int, capped: Bool)
        /// Words in place of a count: there is no text to search here.
        case note(String)

        static var invalid: Status { .problem(.invalid) }

        var isProblem: Bool { if case .problem = self { return true } else { return false } }

        var text: String {
            switch self {
            case .none: return ""
            case .note(let words): return words
            case .problem(let problem): return problem.text
            case .count(_, 0, _): return L("Sin coincidencias")
            case .count(let current, let total, let capped):
                return String(format: L(capped ? "%d de más de %d" : "%d de %d"), (current ?? 0) + 1, total)
            }
        }
    }

    @Binding var query: FindQuery
    /// What the empty field says: where it looks.
    var placeholder = L("Buscar en el cuerpo")
    /// The field takes the keyboard when this is a request `ledger` has not seen answered.
    var focus: Int
    var ledger = FindFocusLedger()
    var status: Status
    var step: (_ forward: Bool) -> Void
    var close: () -> Void

    private var hasMatches: Bool { if case .count(_, let total, _) = status { return total > 0 } else { return false } }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            FindField(text: $query.text, placeholder: query.regex ? L("Buscar con una expresión regular") : placeholder,
                      focus: focus, ledger: ledger, step: step, close: close)
                .frame(minWidth: 80, maxWidth: .infinity)
            if status != .none {
                Text(verbatim: status.text).font(.caption).monospacedDigit().lineLimit(1).fixedSize()
                    .foregroundStyle(status.isProblem ? Color.orange : Color.secondary)
            }
            option("Aa", $query.caseSensitive, L("Distinguir mayúsculas y minúsculas"))
            option(".*", $query.regex, L("Expresión regular"))
            Button { step(false) } label: { Image(systemName: "chevron.up") }
                .iconControl(L("Coincidencia anterior"), help: L("Coincidencia anterior (⇧↩ o ⇧⌘G)")).disabled(!hasMatches)
            Button { step(true) } label: { Image(systemName: "chevron.down") }
                .iconControl(L("Coincidencia siguiente"), help: L("Coincidencia siguiente (↩ o ⌘G)")).disabled(!hasMatches)
            Button { close() } label: { Image(systemName: "xmark") }
                .iconControl(L("Cerrar la búsqueda"), help: L("Cerrar la búsqueda (Esc)"))
        }
        .controlSize(.small)
        .padding(.horizontal, 12).padding(.vertical, 6)
    }

    /// A two-letter switch: filled with the accent when on.
    private func option(_ glyph: String, _ on: Binding<Bool>, _ label: String) -> some View {
        Button { on.wrappedValue.toggle() } label: {
            Text(verbatim: glyph).font(MonoFont.ui(-1))
                .frame(minWidth: 24, minHeight: 18)
                .foregroundStyle(on.wrappedValue ? Color.white : Color.secondary)
                .background(on.wrappedValue ? Color.accentColor : Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label).accessibilityLabel(Text(verbatim: label))
        .accessibilityAddTraits(on.wrappedValue ? .isSelected : [])
    }
}

/// The bar's text field. AppKit's, for its keys: Return and Shift-Return step through the matches and Escape closes
/// the bar, without a beep and whatever the text is.
struct FindField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var focus: Int
    var ledger: FindFocusLedger
    var step: (_ forward: Bool) -> Void
    var close: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.font = MonoFont.ns(-1)
        field.bezelStyle = .roundedBezel
        field.controlSize = .small
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        let c = context.coordinator
        c.parent = self
        if field.stringValue != text { field.stringValue = text }
        if field.placeholderString != placeholder {
            field.placeholderString = placeholder
            field.setAccessibilityLabel(placeholder)
        }
        // Only a request nobody answered yet: a field made again for the same one leaves the keyboard where it is.
        if ledger.answered != focus {
            ledger.answered = focus
            // After this update pass: a field just made is not in its window yet.
            DispatchQueue.main.async { [weak field] in
                guard let field, let window = field.window else { return }
                window.makeFirstResponder(field)     // selects what was typed, as a find field does
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: FindField

        init(_ parent: FindField) { self.parent = parent }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.insertNewline(_:)) {
                parent.step(NSApp.currentEvent?.modifierFlags.contains(.shift) != true)
                return true
            }
            if selector == #selector(NSResponder.cancelOperation(_:)) {
                parent.close()
                return true
            }
            return false
        }
    }
}
