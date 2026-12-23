import SwiftUI
import AppKit

// The find bar of the response body: plain text or a regular expression, looked for in the text the code view shows
// (so in a filter's result when there is one). It never touches the filter or the body.
//
// Design: `FindMatcher` is pure and runs off the main actor; its matches are ranges of the full text (UTF-16), which
// the code view maps to what it shows (folds) and paints behind the text (`CodeFoldController`, "Find").

/// What the find bar looks for.
struct FindQuery: Equatable, Sendable {
    var text = ""
    var regex = false
    var caseSensitive = false
}

enum FindMatcher {
    /// Matches kept at most: the count then reads "more than".
    static let limit = 100_000

    enum Outcome: Equatable, Sendable {
        /// Ranges of the text in UTF-16 units, in order, none empty and none overlapping.
        case matches([NSRange], capped: Bool)
        /// The regular expression does not compile.
        case invalid
        case cancelled
    }

    /// Plain text is looked for through the same engine, escaped. `^` and `$` are those of each line.
    static func expression(_ q: FindQuery) -> NSRegularExpression? {
        var options: NSRegularExpression.Options = [.anchorsMatchLines]
        if !q.caseSensitive { options.insert(.caseInsensitive) }
        return try? NSRegularExpression(pattern: q.regex ? q.text : NSRegularExpression.escapedPattern(for: q.text), options: options)
    }

    /// Every match of `q` in `text`. `isCancelled` is asked at each match and, between them, whenever the engine
    /// reports progress, so a slow expression stops too.
    static func find(_ q: FindQuery, in text: String, limit: Int = limit, isCancelled: () -> Bool = { Task.isCancelled }) -> Outcome {
        guard !q.text.isEmpty else { return .matches([], capped: false) }
        guard let expression = expression(q) else { return .invalid }
        var found: [NSRange] = []
        var capped = false, cancelled = false
        let whole = NSRange(location: 0, length: (text as NSString).length)
        expression.enumerateMatches(in: text, options: [.reportProgress], range: whole) { result, _, stop in
            if isCancelled() { cancelled = true; stop.pointee = true; return }
            // An expression that matches nothing (`^`, `x*`) has nothing to show.
            guard let r = result?.range, r.length > 0 else { return }
            if found.count >= limit { capped = true; stop.pointee = true; return }
            found.append(r)
        }
        return cancelled ? .cancelled : .matches(found, capped: capped)
    }

    /// `find` off the caller's actor; cancelling the calling task stops it.
    @concurrent static func search(_ q: FindQuery, in text: String) async -> Outcome {
        find(q, in: text)
    }
}

/// What the keyboard asks of the find bar.
enum FindCommand: Equatable, Sendable {
    case open, next, previous, close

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

/// The last search that finished: for which text, and what it found.
struct FindResult {
    /// Held, not just named: while this result is kept no other text can be taken for the one it was made over.
    let document: CodeDocument
    let query: FindQuery
    /// Changes with every result, so the code view knows a new one without comparing the ranges.
    let id: Int
    let ranges: [NSRange]
    let capped: Bool
    let invalid: Bool
}

// MARK: - The bar

struct ResponseFindBar: View {
    enum Status: Equatable {
        /// Nothing typed, or the search is still running.
        case none
        case invalid
        case count(current: Int?, total: Int, capped: Bool)

        var text: String {
            switch self {
            case .none: return ""
            case .invalid: return L("Expresión regular no válida")
            case .count(_, 0, _): return L("Sin coincidencias")
            case .count(let current, let total, let capped):
                return String(format: L(capped ? "%d de más de %d" : "%d de %d"), (current ?? 0) + 1, total)
            }
        }
    }

    @Binding var query: FindQuery
    /// The field takes the keyboard whenever this changes.
    var focus: Int
    var status: Status
    var step: (_ forward: Bool) -> Void
    var close: () -> Void

    private var hasMatches: Bool { if case .count(_, let total, _) = status { return total > 0 } else { return false } }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            FindField(text: $query.text, placeholder: L(query.regex ? "Buscar con una expresión regular" : "Buscar en el cuerpo"),
                      focus: focus, step: step, close: close)
                .frame(minWidth: 80, maxWidth: .infinity)
            if status != .none {
                Text(verbatim: status.text).font(.caption).monospacedDigit().lineLimit(1).fixedSize()
                    .foregroundStyle(status == .invalid ? Color.orange : Color.secondary)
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
        if c.focused != focus {
            c.focused = focus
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
        var focused: Int?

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
