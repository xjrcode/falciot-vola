import AppKit

// Reading a GraphQL document as it is typed: one walk over its tokens that knows, at each point, which type of the
// schema the text is in. Three things are built on it: the assistant reads the operation the request already has,
// Control+Space lists what can be written at the caret, and the editor colours the text and marks unknown names.
// It is not a validator: text it does not understand is skipped, never rejected.

enum GQLLang {
    enum Kind { case name, number, punct, spread, string, template, comment, variable }

    struct Token {
        var kind: Kind
        var text: String
        var range: NSRange          // UTF-16, as NSTextView counts
    }

    static func tokens(_ text: String) -> [Token] {
        let c = Array(text.utf16)
        var out: [Token] = []
        var i = 0
        func ch(_ k: Int) -> UInt16 { k < c.count ? c[k] : 0 }
        func isNameStart(_ u: UInt16) -> Bool { (u >= 65 && u <= 90) || (u >= 97 && u <= 122) || u == 95 }
        func isDigit(_ u: UInt16) -> Bool { u >= 48 && u <= 57 }
        func add(_ kind: Kind, _ start: Int) {
            out.append(Token(kind: kind, text: String(utf16CodeUnits: Array(c[start..<i]), count: i - start), range: NSRange(location: start, length: i - start)))
        }
        while i < c.count {
            let u = c[i]
            if u == 32 || u == 9 || u == 10 || u == 13 || u == 44 || u == 0xFEFF { i += 1; continue }
            let start = i
            if u == 35 {                                                   // # comment
                while i < c.count, c[i] != 10 { i += 1 }
                add(.comment, start); continue
            }
            if u == 34 {                                                   // "string" or """block"""
                if ch(i + 1) == 34, ch(i + 2) == 34 {
                    i += 3
                    while i < c.count, !(c[i] == 34 && ch(i + 1) == 34 && ch(i + 2) == 34 && c[i - 1] != 92) { i += 1 }
                    i = min(c.count, i + 3)
                } else {
                    i += 1
                    while i < c.count, c[i] != 34, c[i] != 10 { i += c[i] == 92 ? 2 : 1 }
                    i = min(c.count, i + 1)
                }
                add(.string, start); continue
            }
            if u == 123, ch(i + 1) == 123 || ch(i + 1) == 37 {             // {{ … }} / {% … %}
                let close: UInt16 = ch(i + 1) == 123 ? 125 : 37
                i += 2
                while i < c.count, !(c[i] == close && ch(i + 1) == 125) { i += 1 }
                i = min(c.count, i + 2)
                add(.template, start); continue
            }
            if u == 46, ch(i + 1) == 46, ch(i + 2) == 46 { i += 3; add(.spread, start); continue }
            if u == 36 {                                                   // $variable
                i += 1
                while i < c.count, isNameStart(c[i]) || isDigit(c[i]) { i += 1 }
                add(.variable, start); continue
            }
            if isNameStart(u) {
                while i < c.count, isNameStart(c[i]) || isDigit(c[i]) { i += 1 }
                add(.name, start); continue
            }
            if isDigit(u) || (u == 45 && isDigit(ch(i + 1))) {
                i += 1
                while i < c.count, isDigit(c[i]) || c[i] == 46 || c[i] == 101 || c[i] == 69 || c[i] == 43 || c[i] == 45 { i += 1 }
                add(.number, start); continue
            }
            i += 1
            add(.punct, start)
        }
        return out
    }

    // MARK: - Walking

    enum Frame {
        /// `{ … }` of fields; `path` is the prefix of the fields inside ("" or "user/posts/").
        case selection(type: GQLType?, path: String)
        /// `( … )` after a field (`path`: that field) or after a directive (`path` nil).
        case args(field: GQLField?, path: String?)
        case object(type: GQLType?)
        case list(type: GQLTypeRef?)
        case varDefs
    }

    /// What a token is, as far as the schema lets us tell. `known` is nil when there is no type to check against.
    enum Role: Equatable {
        case keyword, field(known: Bool?), alias, argument(known: Bool?), typeName(known: Bool?), fragmentSpread, directive
        case variable, value, string, number, comment, template, punct, other
    }

    struct Walker {
        let schema: GQLSchema?
        private(set) var stack: [Frame] = []
        private(set) var operation = "query"
        private(set) var operationName = ""
        /// Definitions closed so far (operations and fragments).
        private(set) var definitions = 0
        private(set) var inFragmentDefinition = false
        private var pendingRoot: GQLType?
        private var topKeyword: String?
        private var lastField: GQLField?
        private var lastFieldName: String?
        private var pendingFragment: String?
        private var lastName: String?
        private(set) var currentArg: GQLArg?
        /// After `name:` inside arguments or an input object, or after `$var:` in the variable declarations.
        private(set) var expectValue = false
        private(set) var afterSpread = false
        private(set) var afterOn = false
        private(set) var afterAt = false

        init(schema: GQLSchema?) {
            self.schema = schema
            pendingRoot = schema?.rootType("query")
        }

        private var inList: Bool { if case .list? = stack.last { return true }; return false }

        /// Type of the value being written (argument or input field), inside lists too.
        var valueType: GQLTypeRef? {
            if case .list(let t)? = stack.last { return t }
            return currentArg?.type
        }

        mutating func feed(_ t: Token, next: Token?) -> Role {
            switch t.kind {
            case .comment: return .comment
            case .template: endValue(); return .template
            case .string: endValue(); return .string
            case .number: endValue(); return .number
            case .variable:
                if case .varDefs? = stack.last { expectValue = false } else { endValue() }
                return .variable
            case .spread: afterSpread = true; return .punct
            case .punct: punct(t.text); return .punct
            case .name: return name(t.text, aliased: next?.kind == .punct && next?.text == ":")
            }
        }

        private mutating func endValue() {
            if inList { return }
            if case .varDefs? = stack.last { return }
            expectValue = false
        }

        private mutating func punct(_ p: String) {
            switch p {
            case "{":
                switch stack.last {
                case nil:
                    stack.append(.selection(type: pendingRoot, path: ""))
                case .selection(let type, let path):
                    if let frag = pendingFragment {
                        stack.append(.selection(type: schema?.types[frag], path: path + GQLSelection.fragment(frag) + "/"))
                    } else if afterSpread {
                        stack.append(.selection(type: type, path: path))
                    } else {
                        stack.append(.selection(type: lastField.flatMap { schema?.types[$0.type.base] }, path: path + (lastFieldName ?? "?") + "/"))
                    }
                    pendingFragment = nil; afterSpread = false; afterOn = false
                    lastField = nil; lastFieldName = nil
                case .args, .object, .list:
                    stack.append(.object(type: valueType.flatMap { schema?.types[$0.base] }))
                    currentArg = nil; expectValue = false; lastName = nil
                case .varDefs:
                    break
                }
            case "}":
                guard !stack.isEmpty else { return }
                let closed = stack.removeLast()
                if case .object = closed { endValue() }
                if stack.isEmpty {
                    definitions += 1
                    pendingRoot = schema?.rootType("query"); topKeyword = nil; inFragmentDefinition = false; afterOn = false
                }
            case "(":
                switch stack.last {
                case nil: stack.append(.varDefs)
                case .selection(_, let path):
                    if afterAt { stack.append(.args(field: nil, path: nil)) }
                    else { stack.append(.args(field: lastField, path: lastFieldName.map { path + $0 })) }
                    afterAt = false
                default: stack.append(.args(field: nil, path: nil))
                }
                currentArg = nil; expectValue = false; lastName = nil
            case ")":
                if let top = stack.last, case .selection = top { return }
                if !stack.isEmpty { stack.removeLast() }
                currentArg = nil; expectValue = false
            case "[":
                switch stack.last {
                case .args, .object, .list: if expectValue || inList { stack.append(.list(type: valueType)) }
                default: break
                }
            case "]":
                if inList { stack.removeLast(); endValue() }
            case ":":
                switch stack.last {
                case .selection: lastField = nil; lastFieldName = nil
                case .args(let field, _): currentArg = field?.args.first { $0.name == lastName }; expectValue = true
                case .object(let type): currentArg = type?.inputFields.first { $0.name == lastName }; expectValue = true
                case .varDefs: expectValue = true
                default: break
                }
            case "@":
                afterAt = true
            case "=":
                if case .varDefs? = stack.last { expectValue = false }
            default:
                break
            }
        }

        private mutating func name(_ text: String, aliased: Bool) -> Role {
            switch stack.last {
            case nil:
                if afterOn {
                    afterOn = false
                    pendingRoot = schema?.types[text]
                    return .typeName(known: schema.map { $0.types[text] != nil })
                }
                if topKeyword == nil, ["query", "mutation", "subscription"].contains(text) {
                    operation = text; topKeyword = text; pendingRoot = schema?.rootType(text)
                    return .keyword
                }
                if topKeyword == nil, text == "fragment" { topKeyword = text; pendingRoot = nil; inFragmentDefinition = true; return .keyword }
                if topKeyword == "fragment", text == "on" { afterOn = true; return .keyword }
                if topKeyword != nil, topKeyword != "fragment", operationName.isEmpty, definitions == 0 { operationName = text }
                return .other
            case .selection(let type, _):
                if afterAt { afterAt = false; return .directive }
                if afterSpread {
                    if text == "on" { afterOn = true; afterSpread = false; return .keyword }
                    afterSpread = false
                    return .fragmentSpread
                }
                if afterOn {
                    afterOn = false; pendingFragment = text
                    return .typeName(known: schema.map { $0.types[text] != nil })
                }
                if aliased { return .alias }
                lastFieldName = text
                lastField = type?.fields.first { $0.name == text }
                return .field(known: type.map { _ in lastField != nil || text.hasPrefix("__") })
            case .args(let field, let path):
                if expectValue { endValue(); return .value }
                lastName = text
                // A directive's arguments are not in what we keep of the schema.
                return .argument(known: path == nil ? nil : field.map { $0.args.contains { $0.name == text } })
            case .object(let type):
                if expectValue { endValue(); return .value }
                lastName = text
                return .argument(known: type.map { $0.inputFields.contains { $0.name == text } })
            case .list:
                return .value
            case .varDefs:
                if expectValue { return .typeName(known: schema.map { $0.types[text] != nil }) }
                return .other
            }
        }
    }

    // MARK: - Reading an operation into the assistant

    struct Parsed: Equatable {
        var selection = GQLSelection()
        var name = ""
        /// nil: the operation has no arguments, so it says nothing about the shape the person prefers.
        var usesVariables: Bool?
        /// Parts the assistant cannot hold (aliases, named fragments, directives, unknown fields, more definitions).
        var unsupported: [String] = []
    }

    /// The first operation of `query` as ticked fields and argument texts. Arguments given as `$variables` take
    /// their text from `variables`, so the assistant shows values, not variable names.
    static func parse(_ query: String, variables: JSONValue?, schema: GQLSchema) -> Parsed {
        var out = Parsed()
        // Some clients store the variables as a JSON text inside the JSON.
        var variables = variables
        if case .string(let text)? = variables { variables = try? OrderedJSON.parse(text) }
        let toks = tokens(query).filter { $0.kind != .comment }
        let ns = query as NSString
        var w = Walker(schema: schema)
        var arg: (key: String, start: Int?)?
        var extra = false

        func valueText(_ v: JSONValue) -> String {
            switch v {
            case .string(let s): return s
            case .null: return "null"
            default: return Renderer.compactJSON(v)
            }
        }
        func closeArgument(at end: Int) {
            defer { arg = nil }
            guard let a = arg, let start = a.start, end >= start else { return }
            let raw = ns.substring(with: NSRange(location: start, length: end - start)).trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n,"))
            guard !raw.isEmpty else { return }
            if raw.hasPrefix("$"), raw.dropFirst().allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
                out.usesVariables = true
                out.selection.args[a.key] = variables?[String(raw.dropFirst())].map(valueText) ?? raw
            } else {
                if out.usesVariables == nil { out.usesVariables = false }
                out.selection.args[a.key] = raw
            }
        }

        for (i, t) in toks.enumerated() {
            if w.definitions > 0 { extra = true; break }
            let before = w.stack.last
            let depth = w.stack.count
            let role = w.feed(t, next: i + 1 < toks.count ? toks[i + 1] : nil)
            if w.inFragmentDefinition { continue }
            switch (role, before) {
            case (.field(let known), .selection(_, let path)?):
                if known == true, !t.text.hasPrefix("__") { out.selection.selected.insert(path + t.text) }
                else if known == false { out.unsupported.append(t.text) }
            case (.alias, _): out.unsupported.append(t.text + ":")
            case (.fragmentSpread, _): out.unsupported.append("..." + t.text)
            case (.directive, _): out.unsupported.append("@" + t.text)
            case (.argument, .args(_, let path?)?):
                closeArgument(at: t.range.location)
                arg = (path + "#" + t.text, nil)
            case (.punct, .args(_, .some)?):
                if t.text == ":", arg != nil, arg?.start == nil { arg?.start = NSMaxRange(t.range) }
                if t.text == ")" { closeArgument(at: t.range.location) }
            default: break
            }
            // An inline fragment is ticked as its own row (`... on Type`).
            if w.stack.count > depth, case .selection(let type, let path)? = w.stack.last, type != nil, path.hasSuffix("/") {
                let own = String(path.dropLast())
                if (own.split(separator: "/").last ?? "").hasPrefix("... on ") { out.selection.selected.insert(own) }
            }
        }
        if extra || w.inFragmentDefinition { out.unsupported.append("…") }
        out.selection.operation = schema.rootType(w.operation) != nil ? w.operation : "query"
        out.name = w.operationName
        return out
    }

    // MARK: - What can be written at the caret

    struct Suggestions {
        var range: NSRange                       // the word being typed, replaced by the pick
        var items: [TemplateCompletionItem]
    }

    /// nil when the caret is inside a string, a template tag or a comment: the schema says nothing there.
    static func suggestions(_ text: String, caret: Int, schema: GQLSchema?) -> Suggestions? {
        let ns = text as NSString
        guard caret >= 0, caret <= ns.length else { return nil }
        var start = caret
        while start > 0 {
            let u = ns.character(at: start - 1)
            guard (u >= 65 && u <= 90) || (u >= 97 && u <= 122) || (u >= 48 && u <= 57) || u == 95 || u == 36 else { break }
            start -= 1
        }
        let all = tokens(text)
        // A string or tag still being typed has no end yet: the caret at its last character is inside it.
        func closed(_ t: Token) -> Bool {
            if t.kind == .string { return t.text.count >= 2 && t.text.hasSuffix("\"") }
            return t.text.count >= 4 && (t.text.hasSuffix("}}") || t.text.hasSuffix("%}"))
        }
        let inside = all.contains { t in
            // A comment runs to the end of its line, so the caret right after it is still in it.
            (t.kind == .comment && t.range.location < caret && NSMaxRange(t.range) >= caret)
                || ((t.kind == .string || t.kind == .template) && t.range.location < caret && (NSMaxRange(t.range) > caret || !closed(t)))
        }
        if inside { return nil }
        let before = all.filter { NSMaxRange($0.range) <= start && $0.kind != .comment }
        var w = Walker(schema: schema)
        for (i, t) in before.enumerated() { _ = w.feed(t, next: i + 1 < before.count ? before[i + 1] : nil) }

        func item(_ label: String, _ detail: String, insert: String? = nil, variable: Bool = false) -> TemplateCompletionItem {
            TemplateCompletionItem(kind: variable ? .plainVariable : .plain, label: label, detail: detail, body: insert ?? label)
        }
        func note(_ type: String, _ description: String?) -> String {
            guard let d = description?.split(whereSeparator: \.isNewline).first, !d.isEmpty else { return type }
            return type + " · " + (d.count > 70 ? String(d.prefix(70)) + "…" : String(d))
        }
        var declared: [String] = []
        for t in all where t.kind == .variable && t.text.count > 1 && t.range.location != start && !declared.contains(t.text) { declared.append(t.text) }

        func values(_ type: GQLTypeRef?) -> [TemplateCompletionItem] {
            var out: [TemplateCompletionItem] = []
            if let type, let t = schema?.types[type.base] {
                if t.kind == "ENUM" { out += t.enumValues.map { item($0, t.name) } }
                if t.name == "Boolean" { out += [item("true", "Boolean"), item("false", "Boolean")] }
            }
            return out + declared.map { item($0, L("variable declarada"), variable: true) }
        }
        func arguments(_ list: [GQLArg]) -> [TemplateCompletionItem] {
            list.map { item($0.name + ($0.type.isRequired ? " *" : ""), note($0.type.text, $0.description), insert: $0.name + ": ") }
        }

        var items: [TemplateCompletionItem] = []
        switch w.stack.last {
        case nil:
            var words = ["query"]
            if schema == nil || schema?.mutationType != nil { words.append("mutation") }
            if schema?.subscriptionType != nil { words.append("subscription") }
            items = (words + ["fragment"]).map { item($0, L("operación")) }
        case .selection(let type, _):
            guard let type else { break }
            let members = type.possibleTypes.isEmpty ? [type.name] : type.possibleTypes
            if w.afterOn {
                items = members.map { item($0, L("fragmento")) }
            } else if w.afterSpread {
                items = members.map { item("on " + $0, L("fragmento")) }
            } else if w.afterAt {
                items = [item("include", "if: Boolean!", insert: "include(if: "), item("skip", "if: Boolean!", insert: "skip(if: ")]
            } else {
                items = type.fields.map { f in
                    let args = f.args.isEmpty ? "" : "(" + f.args.map { $0.name + ($0.type.isRequired ? "*" : "") }.joined(separator: ", ") + ") "
                    return item(f.name, note(args + f.type.text, f.description))
                }
                items.append(item("__typename", "String!"))
                items += type.possibleTypes.map { item(GQLSelection.fragment($0), L("fragmento")) }
            }
        case .args(let field, _):
            items = w.expectValue ? values(w.valueType) : arguments(field?.args ?? [])
        case .object(let type):
            items = w.expectValue ? values(w.valueType) : arguments(type?.inputFields ?? [])
        case .list:
            items = values(w.valueType)
        case .varDefs:
            if w.expectValue, let schema {
                let builtin = ["String", "Int", "Float", "Boolean", "ID"]
                let rest = schema.types.values.filter { ["SCALAR", "ENUM", "INPUT_OBJECT"].contains($0.kind) && !$0.name.hasPrefix("__") && !builtin.contains($0.name) }
                    .sorted { $0.name < $1.name }
                items = builtin.map { item($0, "scalar") } + rest.map { item($0.name, $0.kind.lowercased().replacingOccurrences(of: "_", with: " ")) }
            }
        }
        return Suggestions(range: NSRange(location: start, length: caret - start), items: items)
    }

    // MARK: - Colours

    /// Colours the document through temporary attributes (no layout, no change to the text) and returns the pills
    /// for the words that open a definition. Names the schema does not have get a dotted red underline.
    @MainActor
    static func highlight(_ tv: NSTextView, schema: GQLSchema?) -> [PillLayoutManager.Pill] {
        guard let lm = tv.layoutManager, let storage = tv.textStorage else { return [] }
        let full = NSRange(location: 0, length: storage.length)
        lm.removeTemporaryAttribute(.underlineStyle, forCharacterRange: full)
        lm.removeTemporaryAttribute(.underlineColor, forCharacterRange: full)
        guard storage.length <= TemplateHighlighter.maxLength else { return [] }
        let toks = tokens(storage.string)
        var w = Walker(schema: schema)
        var pills: [PillLayoutManager.Pill] = []
        func colour(_ c: NSColor, _ r: NSRange) { lm.addTemporaryAttribute(.foregroundColor, value: c, forCharacterRange: r) }
        func unknown(_ r: NSRange) {
            lm.addTemporaryAttributes([.underlineStyle: NSUnderlineStyle.patternDot.union(.single).rawValue, .underlineColor: NSColor.systemRed], forCharacterRange: r)
        }
        let code = toks.filter { $0.kind != .comment }
        var k = 0
        for t in toks {
            if t.kind == .comment { colour(.tertiaryLabelColor, t.range); continue }
            k += 1
            let top = w.stack.isEmpty
            switch w.feed(t, next: k < code.count ? code[k] : nil) {
            case .keyword:
                colour(.systemPink, t.range)
                if top, t.text != "on" { pills.append(PillLayoutManager.Pill(range: t.range, color: .systemPink)) }
            case .field(let known): if known == false { unknown(t.range) }
            case .alias: colour(.secondaryLabelColor, t.range)
            case .argument(let known):
                colour(.systemTeal, t.range)
                if known == false { unknown(t.range) }
            case .typeName(let known):
                colour(.systemBlue, t.range)
                if known == false { unknown(t.range) }
            case .fragmentSpread, .directive: colour(.systemBlue, t.range)
            case .variable: colour(.systemOrange, t.range)
            case .value, .number: colour(.systemIndigo, t.range)
            case .string: if !t.text.contains("{{") && !t.text.contains("{%") { colour(.systemGreen, t.range) }   // template pills keep their colours
            case .punct: colour(.secondaryLabelColor, t.range)
            case .comment, .template, .other: break
            }
        }
        return pills
    }
}
