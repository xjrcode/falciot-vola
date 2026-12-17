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
        for c in path[start.upperBound...] {
            switch c {
            case "(": depth += 1
            case ")": depth = max(0, depth - 1)
            case "{": braces += 1
            case "}": braces = max(0, braces - 1)
            default: break
            }
            if c == "/", depth == 0, braces == 0 { parts.append(current); current = "" } else { current.append(c) }
        }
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
            } else if let set = csdl.entitySets.first(where: { $0.name == s }), let next = csdl.entityType(set.entityType) {
                current = next
            } else {
                return nil
            }
        }
        return current
    }

    private static let operators: [(String, String)] = [("eq", "="), ("ne", "≠"), ("gt", ">"), ("ge", "≥"), ("lt", "<"), ("le", "≤"),
                                                         ("and", ""), ("or", ""), ("not", ""), ("in", "")]
    private static let functions = ["contains", "startswith", "endswith", "tolower", "toupper"]

    private static func isWord(_ c: unichar) -> Bool {
        (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F
    }

    /// What the value of `option` can take at the caret: the fields of `type` (of the type a `navigation/` path before
    /// the caret leads to), and with them what the option's own language has (`$filter`: operators and functions;
    /// `$orderby`: the directions; `$expand`: the navigation properties instead). nil inside a text literal, in a
    /// number, and for any other option.
    static func suggestions(option: String, text: String, caret: Int, type: CSDL.EntityType, csdl: CSDL,
                            _ tr: (String) -> String = L) -> Found? {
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
            items = navs.map { TemplateCompletionItem(kind: .plain, label: $0.name, detail: short($0.type), body: $0.name, group: relations) }
        } else {
            items = current.properties.sorted { BCSort.before($0.name, $1.name) }
                .map { TemplateCompletionItem(kind: .plain, label: $0.name, detail: short($0.type), body: $0.name, group: fields) }
            if name == "$filter" || name == "$orderby" {
                // Only a single-valued navigation property can be followed in a path.
                items += navs.filter { !$0.type.hasPrefix("Collection(") }.map {
                    TemplateCompletionItem(kind: .plain, label: $0.name + "/", detail: short($0.type), body: $0.name + "/", next: .reopen, group: relations)
                }
            }
            if name == "$filter", path.isEmpty {
                items += operators.map { TemplateCompletionItem(kind: .plain, label: $0.0, detail: $0.1, body: $0.0, group: language) }
                items += functions.map {
                    TemplateCompletionItem(kind: .plain, label: $0, detail: $0 + "(…)", body: $0 + "(\(TemplateCompletionItem.selStart))", group: language)
                }
            }
            if name == "$orderby", path.isEmpty {
                items += ["asc", "desc"].map { TemplateCompletionItem(kind: .plain, label: $0, detail: "", body: $0, group: language) }
            }
        }
        guard !items.isEmpty else { return nil }
        return (NSRange(location: start, length: caret - start), items)
    }

    /// The suggestions of one option's field, for a `TemplateField`.
    static func words(option: String, type: CSDL.EntityType, csdl: CSDL) -> TemplateWords? {
        guard isOption(option) else { return nil }
        return TemplateWords { text, caret in suggestions(option: option, text: text, caret: caret, type: type, csdl: csdl) }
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

    /// The suggestions for the value of the query parameter `name` of that request; nil while its `$metadata` is not
    /// in memory, when the URL addresses nothing the metadata knows, and for any other parameter.
    func odataWords(_ target: ODataTarget?, parameter name: String) -> TemplateWords? {
        guard let target, ODataCompletion.isOption(name), let csdl = bcStore.familyMetadata[target.key],
              let type = ODataCompletion.entityType(target.segments, in: csdl) else { return nil }
        return ODataCompletion.words(option: name, type: type, csdl: csdl)
    }

    /// Asks for the `$metadata` the request's suggestions need, once. Never in a read-only model.
    func loadODataMetadata(_ target: ODataTarget) async {
        guard !readOnly, bcStore.familyMetadata[target.key] == nil else { return }
        await loadBusinessCentralMetadata(target.moduleID, target.family)
    }
}
