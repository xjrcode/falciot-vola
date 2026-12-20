import FalciotBusinessCentral
import AppKit

// Field names while an OData query option is written.
//
// A request under a Business Central module addresses an entity set; its `$metadata` (the one the assistant reads)
// says which fields that entity has. The values of `$filter`, `$orderby`, `$select` and `$expand` offer them: while
// typing in the request's parameters and in the assistant's own fields, and on Control+Space.

/// Suggestions of a language for a `TemplateField`: what can be written at the caret (text, caret in UTF-16).
struct TemplateWords {
    /// The list opens by itself while a word is typed (and goes when nothing matches), not only when asked for.
    var whileTyping = true
    var find: (String, Int) -> (range: NSRange, items: [TemplateCompletionItem])?
    /// Why `find` has nothing to offer when the list is asked for (still loading, an error): shown in place of the
    /// choices. nil: nothing to say, the usual list is shown.
    var status: (() -> String?)? = nil
    /// The colours of what the field holds, outside its templates (`FilterSyntax`). nil: plain text.
    var colors: ((String) -> [FilterSyntax.Span])? = nil
}

/// The colours of a filter typed into a field: an OData option's value, or a jq filter or JSONPath. A reading aid, not
/// a parser: strings, numbers, field names, the words of the language and what is called as a function.
enum FilterSyntax {
    typealias Span = (range: NSRange, color: NSColor)

    private static let odataWords: Set<String> = ["eq", "ne", "gt", "ge", "lt", "le", "and", "or", "not", "in", "has", "asc", "desc", "true", "false", "null"]
    private static let jqWords: Set<String> = ["and", "or", "not", "if", "then", "elif", "else", "end", "as", "def", "reduce", "foreach", "try", "catch",
                                               "true", "false", "null", "empty"]

    static func odata(_ text: String) -> [Span] { scan(text, odata: true) }
    static func jq(_ text: String) -> [Span] { scan(text, odata: false) }

    private static func scan(_ text: String, odata: Bool) -> [Span] {
        let ns = text as NSString, n = ns.length
        guard n <= 20_000 else { return [] }
        var out: [Span] = [], i = 0
        func at(_ k: Int) -> unichar { k >= 0 && k < n ? ns.character(at: k) : 0 }
        func digit(_ c: unichar) -> Bool { c >= 0x30 && c <= 0x39 }
        func letter(_ c: unichar) -> Bool { (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F || c > 0x7F }
        func hex(_ c: unichar) -> Bool { digit(c) || (c >= 0x41 && c <= 0x46) || (c >= 0x61 && c <= 0x66) }
        func guid(_ s: Int) -> Bool {
            guard s + 36 <= n, !letter(at(s + 36)), !digit(at(s + 36)) else { return false }
            for k in 0..<36 where (k == 8 || k == 13 || k == 18 || k == 23) ? at(s + k) != 0x2D : !hex(at(s + k)) { return false }
            return true
        }
        func add(_ from: Int, _ to: Int, _ color: NSColor) { out.append((NSRange(location: from, length: to - from), color)) }
        while i < n {
            let c = at(i)
            if c == 0x27 || (c == 0x22 && !odata) {
                // OData's strings are '…'; jq's are "…" (with \ escapes) and a JSONPath takes both.
                var j = i + 1
                while j < n, at(j) != c { j += (!odata && at(j) == 0x5C) ? 2 : 1 }
                j = min(n, j + 1)
                add(i, j, CodeTheme.string); i = j
            } else if odata, hex(c), guid(i) {
                add(i, i + 36, CodeTheme.number); i += 36
            } else if digit(c) {
                // A number; in OData also a date or a time (2024-01-15T10:00:00Z).
                var j = i + 1
                while j < n {
                    let d = at(j), next = at(j + 1)
                    if digit(d) || (d == 0x2E && digit(next)) { j += 1 }
                    else if odata, (d == 0x2D || d == 0x3A || d == 0x54) && digit(next) { j += 1 }
                    else if odata, d == 0x5A, !letter(next), !digit(next) { j += 1 }
                    else { break }
                }
                add(i, j, CodeTheme.number); i = j
            } else if letter(c) {
                var j = i + 1
                while j < n, letter(at(j)) || digit(at(j)) { j += 1 }
                let word = ns.substring(with: NSRange(location: i, length: j - i))
                var k = j
                while at(k) == 0x20 { k += 1 }
                if !odata && at(i - 1) == 0x2E { add(i, j, CodeTheme.key) }                       // .field
                else if odata ? odataWords.contains(word.lowercased()) : jqWords.contains(word) { add(i, j, CodeTheme.keyword) }
                else if at(k) == 0x28 || !odata { add(i, j, CodeTheme.attribute) }                 // called; in jq a bare name is one too
                else { add(i, j, CodeTheme.key) }
                i = j
            } else if c == 0x24 {
                // `$filter` inside an `$expand`; jq's variables and a JSONPath's root.
                var j = i + 1
                while j < n, letter(at(j)) || digit(at(j)) { j += 1 }
                add(i, j, odata ? CodeTheme.keyword : CodeTheme.meta); i = j
            } else if c == 0x40, !odata {
                add(i, i + 1, CodeTheme.meta); i += 1                                               // JSONPath's current element
            } else { i += 1 }
        }
        return out
    }
}

enum ODataCompletion {
    typealias Found = (range: NSRange, items: [TemplateCompletionItem])

    /// The query options whose value names fields.
    static let options: Set<String> = ["$filter", "$orderby", "$select", "$expand"]

    static func isOption(_ name: String) -> Bool { options.contains(name.trimmingCharacters(in: .whitespaces).lowercased()) }

    /// What a request URL as written addresses: the API family and the path segments after it, without their keys
    /// (`companies({{ _.bc_company_id }})/customers(…)/salesOrders` → `companies`, `customers`, `salesOrders`).
    /// nil when the URL is not one of the three families'.
    static func resource(_ url: String) -> (family: BusinessCentral.Family, segments: [String])? {
        let path = url.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? url
        let api = path.range(of: "/api/"), web = path.range(of: "/ODataV4/", options: .caseInsensitive)
        let webFirst = web.map { w in api.map { w.lowerBound < $0.lowerBound } ?? true } ?? false
        guard let start = webFirst ? web : api else { return nil }
        // Slashes inside a key (`('a/b')`) or a template do not separate segments.
        var parts: [String] = [], current = "", depth = 0, braces = 0
        var quoted = false
        for c in path[start.upperBound...] {
            if c == "'", depth > 0, braces == 0 { quoted.toggle() }
            if quoted { current.append(c); continue }
            switch c {
            case "(": depth += 1
            case ")": guard depth > 0 else { return nil }; depth -= 1
            case "{": braces += 1
            case "}": guard braces > 0 else { return nil }; braces -= 1
            default: break
            }
            if c == "/", depth == 0, braces == 0 { parts.append(current); current = "" } else { current.append(c) }
        }
        guard depth == 0, braces == 0, !quoted else { return nil }
        parts.append(current)
        let names = parts.map { p in String(p.prefix(while: { $0 != "(" })).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if webFirst { return (.webServices, names) }
        guard let first = names.first else { return nil }
        if first == "beta" || first.range(of: #"^v\d+\.\d+$"#, options: .regularExpression) != nil {
            return (.standard(first), Array(names.dropFirst()))
        }
        guard names.count >= 3 else { return nil }
        return (.custom(names[0...2].joined(separator: "/")), Array(names.dropFirst(3)))
    }

    /// The entity type the segments end at: each one an entity set, or a navigation property of the type before it.
    /// nil when a segment is neither (a bound action, a typo) or there is none.
    static func entityType(_ segments: [String], in csdl: CSDL) -> CSDL.EntityType? {
        var current: CSDL.EntityType?
        for s in segments {
            if s.hasPrefix("$") { break }       // `$count`, `$value`
            if let t = current, let nav = t.navigation.first(where: { $0.name == s }), let next = csdl.entityType(nav.type) {
                current = next
            } else if let set = csdl.entitySet(s), let next = csdl.entityType(set.entityType) {
                current = next
            } else {
                return nil
            }
        }
        return current
    }

    /// Each operator, its sign (its badge in the list), what it says and the plain words that also find it (`equal` → `eq`).
    private static let operators: [(name: String, sign: String, says: String, words: String)] = [
        ("eq", "=", "igual a", "equal equals igual"), ("ne", "≠", "distinto de", "not equal distinct different diferent distinto"),
        ("gt", ">", "mayor que", "greater than mayor major"), ("ge", "≥", "mayor o igual que", "greater or equal mayor major igual"),
        ("lt", "<", "menor que", "less than menor"), ("le", "≤", "menor o igual que", "less or equal menor igual"),
        ("and", "&", "", ""), ("or", "|", "", ""), ("not", "!", "", ""), ("in", "∈", "", "")]
    private static let comparisons: Set<String> = ["eq", "ne", "gt", "ge", "lt", "le"]
    private static let functions = ["contains", "startswith", "endswith", "tolower", "toupper"]

    private static func isWord(_ c: unichar) -> Bool {
        (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F
    }

    /// What the value of `option` can take at the caret: the fields of `type` (of the type a `navigation/` path before
    /// the caret leads to), and with them what the option's own language has (`$filter`: operators and functions;
    /// `$orderby`: the directions; `$expand`: the navigation properties instead). nil inside a text literal, in a
    /// number, and for any other option.
    /// In a `$filter`, a comparison with a yes/no field offers `true` and `false`, and after a date field's (`createdAt ge |`) `today`, `yesterday`, `tomorrow` and
    /// `now` write the date: the day for a date, the instant that day starts here (or this one) for a date and time.
    static func suggestions(option: String, text: String, caret: Int, type: CSDL.EntityType, csdl: CSDL,
                            now: Date = Date(), calendar: Calendar = .current, _ tr: (String) -> String = L) -> Found? {
        let name = option.trimmingCharacters(in: .whitespaces).lowercased()
        guard options.contains(name) else { return nil }
        let ns = text as NSString
        guard caret >= 0, caret <= ns.length else { return nil }
        // Inside '…' a field name is just text.
        var quotes = 0
        for i in 0..<caret where ns.character(at: i) == 0x27 { quotes += 1 }
        guard quotes % 2 == 0 else { return nil }
        var start = caret
        while start > 0, isWord(ns.character(at: start - 1)) { start -= 1 }
        // A number or part of one (`2026-11-20T00`, `1.5`).
        if start < caret, let first = Unicode.Scalar(ns.character(at: start)), CharacterSet.decimalDigits.contains(first) { return nil }
        if start > 0, ns.character(at: start - 1) == 0x2E { return nil }
        // `customer/paymentTerm/co|`: the navigation properties before the word.
        var path: [String] = [], at = start
        while at > 0, ns.character(at: at - 1) == 0x2F {
            var s = at - 1
            while s > 0, isWord(ns.character(at: s - 1)) { s -= 1 }
            guard s < at - 1 else { return nil }
            path.insert(ns.substring(with: NSRange(location: s, length: at - 1 - s)), at: 0)
            at = s
        }
        var current = type
        for p in path {
            guard let nav = current.navigation.first(where: { $0.name == p }), let next = csdl.entityType(nav.type) else { return nil }
            current = next
        }
        func short(_ t: String) -> String { t.hasPrefix("Edm.") ? String(t.dropFirst(4)) : (CSDL.elementType(t).split(separator: ".").last.map(String.init) ?? t) }
        let fields = tr("Campos"), relations = tr("Relaciones"), language = tr("Operadores y funciones")
        var items: [TemplateCompletionItem] = []
        let navs = current.navigation.sorted { BCSort.before($0.name, $1.name) }
        if name == "$expand" {
            guard path.isEmpty else { return nil }
            items = navs.map { TemplateCompletionItem(mark: .path, kind: .plain, label: $0.name, detail: short($0.type), body: $0.name, group: relations) }
        } else {
            items = current.properties.sorted { BCSort.before($0.name, $1.name) }
                .map { TemplateCompletionItem(mark: .field, kind: .plain, label: $0.name, detail: short($0.type), body: $0.name, group: fields) }
            if name == "$filter" || name == "$orderby" {
                // Only a single-valued navigation property can be followed in a path.
                items += navs.filter { !$0.type.hasPrefix("Collection(") }.map {
                    TemplateCompletionItem(mark: .path, kind: .plain, label: $0.name + "/", detail: short($0.type), body: $0.name + "/", next: .reopen, group: relations)
                }
            }
            if name == "$filter", path.isEmpty {
                // After a comparison comes a value: the ones known for the field's type first, and no operator.
                let compared = comparedType(before: start, in: ns, type: type, csdl: csdl)
                if let compared {
                    items = values(of: compared, now: now, calendar: calendar, tr) + items
                } else {
                    items += operators.map {
                        TemplateCompletionItem(mark: .word, kind: .plain, label: $0.name, detail: $0.says.isEmpty ? "" : tr($0.says), body: $0.name,
                                               keywords: $0.words, group: language, sign: $0.sign)
                    }
                }
                items += functions.map {
                    TemplateCompletionItem(mark: .function, kind: .plain, label: $0, detail: $0 + "(…)", body: $0 + "(\(TemplateCompletionItem.selStart))", group: language)
                }
            }
            if name == "$orderby", path.isEmpty {
                items += ["asc", "desc"].map { TemplateCompletionItem(mark: .word, kind: .plain, label: $0, detail: "", body: $0, group: language, sign: $0 == "asc" ? "↑" : "↓") }
            }
        }
        guard !items.isEmpty else { return nil }
        return (NSRange(location: start, length: caret - start), items)
    }

    /// The type of the field the word at `start` is compared with (`field op |`; "" when the field is not known);
    /// nil where there is no comparison before it.
    private static func comparedType(before start: Int, in ns: NSString, type: CSDL.EntityType, csdl: CSDL) -> String? {
        var i = start
        func skipSpaces() { while i > 0, ns.character(at: i - 1) == 0x20 || ns.character(at: i - 1) == 0x0A { i -= 1 } }
        skipSpaces()
        var end = i
        while i > 0, isWord(ns.character(at: i - 1)) { i -= 1 }
        guard comparisons.contains(ns.substring(with: NSRange(location: i, length: end - i)).lowercased()) else { return nil }
        skipSpaces()
        end = i
        while i > 0, isWord(ns.character(at: i - 1)) || ns.character(at: i - 1) == 0x2F { i -= 1 }
        let names = ns.substring(with: NSRange(location: i, length: end - i)).split(separator: "/").map(String.init)
        var current = type
        for p in names.dropLast() {
            guard let nav = current.navigation.first(where: { $0.name == p }), let next = csdl.entityType(nav.type) else { return "" }
            current = next
        }
        return current.properties.first { $0.name == names.last }?.type ?? ""
    }

    /// The values offered for a field of `type`: the dates by name, or true and false. None for any other type.
    private static func values(of type: String, now: Date, calendar: Calendar, _ tr: (String) -> String) -> [TemplateCompletionItem] {
        if type == "Edm.Boolean" {
            return [("true", "✓", "yes sí si"), ("false", "✗", "no")].map {
                TemplateCompletionItem(mark: .value, kind: .plain, label: $0.0, detail: "Boolean", body: $0.0, keywords: $0.2, group: tr("Valores"), sign: $0.1)
            }
        }
        guard type == "Edm.Date" || type == "Edm.DateTimeOffset" else { return [] }
        let group = tr("Fechas")
        let day = calendar.startOfDay(for: now)
        func text(_ d: Date, time: Bool) -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.calendar = Calendar(identifier: .gregorian)
            f.timeZone = time ? TimeZone(identifier: "UTC") : calendar.timeZone
            f.dateFormat = time ? "yyyy-MM-dd'T'HH:mm:ss'Z'" : "yyyy-MM-dd"
            return f.string(from: d)
        }
        let time = type == "Edm.DateTimeOffset"
        var out: [(String, Date, String)] = [("today", day, "hoy avui"),
                                             ("yesterday", calendar.date(byAdding: .day, value: -1, to: day) ?? day, "ayer ahir"),
                                             ("tomorrow", calendar.date(byAdding: .day, value: 1, to: day) ?? day, "mañana demà")]
        if time { out.append(("now", now, "ahora ara")) }
        return out.map { TemplateCompletionItem(mark: .date, kind: .plain, label: $0.0, detail: text($0.1, time: time), body: text($0.1, time: time), keywords: $0.2, group: group) }
    }

    /// The suggestions of one option's field, for a `TemplateField`.
    static func words(option: String, type: CSDL.EntityType, csdl: CSDL) -> TemplateWords? {
        guard isOption(option) else { return nil }
        return TemplateWords(find: { text, caret in suggestions(option: option, text: text, caret: caret, type: type, csdl: csdl) }, colors: FilterSyntax.odata)
    }
}

/// What a request of a Business Central module addresses, as far as its URL says.
struct ODataTarget: Equatable {
    var moduleID: String
    var family: BusinessCentral.Family
    var segments: [String]
    /// The key the family's `$metadata` is kept under (`AppModel.bcFamilyKey`).
    var key: String
}

extension AppModel {
    /// The key of a family's `$metadata` for one module as it is now (its root, and its environment when a setting is
    /// a template): known without resolving a URL, so a view can ask for what is already in memory.
    func bcFamilyKey(_ moduleID: String, _ family: BusinessCentral.Family) -> String? {
        bcStateKey(moduleID).map { $0 + "|" + family.path }
    }

    /// What the request addresses, when it is inside a Business Central module and its URL is one of the families'.
    func odataTarget(requestID: String, url: String) -> ODataTarget? {
        guard let r = ODataCompletion.resource(url), let d = doc(containing: requestID),
              let m = BusinessCentral.context(of: requestID, in: d.file.collection ?? []),
              let key = bcFamilyKey(m.id, r.family) else { return nil }
        return ODataTarget(moduleID: m.id, family: r.family, segments: r.segments, key: key)
    }

    /// The suggestions for the value of the query parameter `name` of that request (nil for any other parameter).
    /// What is in memory is looked at when the list is asked for, not when the field is drawn: metadata that arrives
    /// later is used at the next key, and while there is none the list says why.
    func odataWords(_ target: ODataTarget?, parameter name: String) -> TemplateWords? {
        guard let target, ODataCompletion.isOption(name) else { return nil }
        return TemplateWords(find: { [weak self] text, caret in
            MainActor.assumeIsolated {
                guard let self else { return nil }
                guard let csdl = self.bcStore.familyMetadata[target.key] else { self.wantODataMetadata(target); return nil }
                guard let type = ODataCompletion.entityType(target.segments, in: csdl) else { return nil }
                return ODataCompletion.suggestions(option: name, text: text, caret: caret, type: type, csdl: csdl)
            }
        }, status: { [weak self] in
            MainActor.assumeIsolated { self?.odataStatus(target) }
        }, colors: FilterSyntax.odata)
    }

    /// Why the request's fields are not offered: nil when they are.
    func odataStatus(_ target: ODataTarget) -> String? {
        if let csdl = bcStore.familyMetadata[target.key] {
            if ODataCompletion.entityType(target.segments, in: csdl) != nil { return nil }
            return String(format: L("El $metadata de %@ no describe lo que indica la URL."), target.family.path)
        }
        if let e = bcStore.familyErrors[target.key] { return String(format: L("No se han podido leer los campos ($metadata): %@"), e) }
        if readOnly { return nil }
        return L("Leyendo los campos ($metadata)…")
    }

    /// Asks for the metadata in the background, unless it is being asked for or failed already.
    private func wantODataMetadata(_ target: ODataTarget) {
        guard !readOnly, !bcStore.familyLoading.contains(target.key), bcStore.familyErrors[target.key] == nil else { return }
        Task { await loadODataMetadata(target) }
    }

    /// Asks for the `$metadata` the request's suggestions need, once. Never in a read-only model.
    func loadODataMetadata(_ target: ODataTarget) async {
        guard !readOnly, bcStore.familyMetadata[target.key] == nil, !bcStore.familyLoading.contains(target.key) else { return }
        bcStore.familyLoading.insert(target.key)
        defer {
            bcStore.familyLoading.remove(target.key)
            NotificationCenter.default.post(name: .templateWordsChanged, object: nil)
        }
        await loadBusinessCentralMetadata(target.moduleID, target.family)
    }
}
