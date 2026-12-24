import AppKit

// Autocomplete for template editors (single-line `TemplateTextView` and the multi-line template `CodeTextView`).
//
// Opens when `{{` or `{%` has just been typed, and on Control+Space or `complete:` (Option+Esc, and Esc in the
// multi-line editor) anywhere. Lists the environment variables the request can see and the built-in tags.
// The list lives in a borderless child panel that can never become key, so the text view keeps first responder and
// keeps receiving every key: the view forwards the navigation commands (`doCommand(by:)`) while the list is shown.
// Nothing happens while an input method is composing (`hasMarkedText()`), so dead keys and IME work as usual.

struct TemplateCompletionItem {
    /// `plain` / `plainVariable`: inserted as they are (GraphQL names and `$variables`), without delimiters.
    /// `link`: an argument of `{% response %}` (a request, a field of its response…), inserted as it is.
    enum Kind { case variable, tag, plain, plainVariable, link }
    /// What happens after inserting: reopen the list at the caret, or jump into the next quoted argument first.
    enum Next { case none, reopen, advance }
    /// What a language's item is, for its own badge in the list (the colours are the ones the field paints it with).
    enum Mark { case field, path, word, function, date, value }
    var mark: Mark? = nil
    var kind: Kind
    var label: String            // what the list shows and what the filter matches
    var detail: String           // value (masked when secret) or the tag text
    /// Text inside the delimiters. For tags, U+0001/U+0002 mark the range to select after inserting (U+0001 alone: caret).
    var body: String
    var pickFile = false         // `file` tag: choose the path with an open panel
    var next = Next.none
    var keywords = ""            // extra text the filter matches (request folder and id, other words for a tag)
    /// One line on what a built-in tag does (shown under its name; the filter matches it too).
    var info = ""
    /// Section of the list the item is shown under ("" = none). Localised.
    var group = ""
    /// `{% response %}`: the list footer offers the help on response chaining.
    var chaining = false
    /// The badge of an operator (`≥`, `&`…).
    var sign = ""

    static let selStart: Character = "\u{1}"
    static let selEnd: Character = "\u{2}"

    /// Full text to insert and the range to select in it (UTF-16, relative to the inserted text).
    var insertion: (text: String, selection: NSRange) {
        let wrapped = kind == .variable ? "{{ \(body) }}" : kind == .tag ? "{% \(body) %}" : body
        var out = ""
        var selStart: Int?
        var selEnd: Int?
        for c in wrapped {
            if c == TemplateCompletionItem.selStart { selStart = out.utf16.count; continue }
            if c == TemplateCompletionItem.selEnd { selEnd = out.utf16.count; continue }
            out.append(c)
        }
        let start = selStart ?? out.utf16.count
        return (out, NSRange(location: start, length: max(0, (selEnd ?? start) - start)))
    }
}

enum TemplateCompletionCatalog {
    /// Names that look like credentials: their values are never shown in the list.
    static func looksSecret(_ path: String) -> Bool {
        let l = path.lowercased()
        return ["secret", "password", "passwd", "pwd", "token", "key", "credential", "private"].contains { l.contains($0) }
    }

    /// `{{ … }}` expression for a path: `_.a.b`, or `_['a-b']` / `_.list[0]` when a part is not an identifier.
    static func expression(_ parts: [String]) -> String {
        var s = "_"
        for p in parts {
            if let first = p.first, first.isLetter || first == "_" || first == "$",
               p.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" }), p.unicodeScalars.allSatisfy({ $0.isASCII }) {
                s += "." + p
            } else if Int(p) != nil {
                s += "[\(p)]"
            } else {
                s += "['" + p.replacingOccurrences(of: "'", with: "\\'") + "']"
            }
        }
        return s
    }

    /// Leaves of the merged environment (objects flattened up to 4 levels), in environment order.
    static func variableItems(_ vars: TemplateVariables?) -> [TemplateCompletionItem] {
        guard let vars = vars, case .object(let top) = vars.context else { return [] }
        let group = L("Variables del entorno")
        var out: [TemplateCompletionItem] = []
        func add(_ parts: [String], _ v: JSONValue) {
            if out.count >= 1000 { return }
            if case .object(let o) = v, parts.count < 4, !o.isEmpty {
                for kv in o { add(parts + [kv.key], kv.value) }
                return
            }
            let path = parts.joined(separator: ".")
            let raw: String
            switch v {
            case .string(let s): raw = s
            case .null: raw = ""
            case .object, .array: raw = Renderer.compactJSON(v)
            default: raw = v.string ?? ""
            }
            let secret = parts.contains(where: looksSecret) || vars.secretKeys.contains(parts[0]) || EncryptedValue.isEncrypted(raw)
            let oneLine = raw.replacingOccurrences(of: "\n", with: " ")
            let shown = secret ? (raw.isEmpty ? "" : "••••••") : (oneLine.count > 80 ? String(oneLine.prefix(80)) + "…" : oneLine)
            let expr = expression(parts)
            out.append(TemplateCompletionItem(kind: .variable, label: path, detail: shown, body: expr, group: group))
        }
        for kv in top { add([kv.key], kv.value) }
        return out
    }

    /// Built-in tags with ready-to-edit arguments (syntax: quoted arguments separated by ", "), in the interface language.
    static let tagItems: [TemplateCompletionItem] = makeTagItems(L)

    /// Words that find the response-chaining entries in any interface language (people search for what they want
    /// to do, not for the tag name).
    static let chainingKeywords = "response respuesta resposta another other otra altra request petición petició token login chain encadenar"

    /// The tag catalogue with its texts translated by `tr` (`L` in the app; a given table in the self-test).
    /// Sections, in this order: the response of another request first, worded apart from the data of the request being
    /// edited (`request · …` entries were taken for the way to use another request's response), then the rest.
    static func makeTagItems(_ tr: (String) -> String) -> [TemplateCompletionItem] {
        let s = String(TemplateCompletionItem.selStart), e = String(TemplateCompletionItem.selEnd)
        let chain = tr("Respuesta de otra petición"), this = tr("Esta petición"), time = tr("Fechas e identificadores"),
            code = tr("Codificación y hash"), data = tr("Archivos, cookies y JSON"), mac = tr("Este Mac"), fake = tr("Datos de prueba")
        // (label, tag text, description, section)
        var list: [(String, String, String, String)] = [
            (chain + " · " + tr("campo del cuerpo"), "response 'body', '\(s)\(e)', '', 'never', 60",
             tr("Un valor del JSON que devolvió otra petición, como un token"), chain),
            (chain + " · " + tr("cabecera"), "response 'header', '\(s)\(e)', '', 'never', 60",
             tr("Una cabecera que devolvió otra petición"), chain),
            (this + " · " + tr("nombre"), "request 'name'", tr("El nombre de la petición que se envía"), this),
            (this + " · " + tr("carpeta"), "request 'folder', '', \(s)0\(e)", tr("El nombre de una carpeta suya (0 = la más cercana)"), this),
            (this + " · URL", "request 'url'", tr("La URL de esta petición, ya resuelta"), this),
            (this + " · " + tr("parámetro"), "request 'parameter', '\(s)\(e)'", tr("Un parámetro de consulta de esta petición"), this),
            (this + " · " + tr("cabecera"), "request 'header', '\(s)\(e)'", tr("Una cabecera que envía esta petición"), this),
            (this + " · cookie", "request 'cookie', '\(s)\(e)'", tr("Una cookie que esta petición enviaría"), this),
            ("uuid", "uuid 'v4'", tr("Identificador único aleatorio (v4)"), time),
            ("now · ISO-8601", "now 'iso-8601'", tr("Fecha y hora actuales en ISO 8601"), time),
            ("now · millis", "now 'millis'", tr("Hora actual en milisegundos desde 1970"), time),
            ("now · unix", "now 'unix'", tr("Hora actual en segundos desde 1970"), time),
            ("now · custom", "now 'custom', '\(s)yyyy-MM-dd HH:mm:ss\(e)'", tr("Fecha y hora actuales con el formato que escribas"), time),
            ("timestamp", "timestamp", tr("Hora actual en milisegundos desde 1970"), time),
            ("DateTimeAdd", "DateTimeAdd 0, 0, \(s)1\(e), 0, 0, 0, 'YYYY-MM-DD'", tr("La fecha de hoy más o menos años, meses, días…"), time),
            ("base64 · encode", "base64 'encode', 'normal', '\(s)\(e)'", tr("Codifica un texto en Base64"), code),
            ("base64 · decode", "base64 'decode', 'normal', '\(s)\(e)'", tr("Decodifica un texto en Base64"), code),
        ]
        list += ["sha256", "sha1", "sha512", "md5"].map {
            ("hash · \($0)", "hash '\($0)', 'hex', '\(s)\(e)'", String(format: tr("Resumen %@ de un texto, en hexadecimal"), $0.uppercased()), code)
        }
        list += [
            ("file", "file '\(s)\(e)'", tr("El contenido de un archivo de este Mac"), data),
            ("jsonpath", "jsonpath '\(s)\(e)', '$.'", tr("Un valor de un texto JSON, con JSONPath"), data),
            ("cookie", "cookie '', '\(s)\(e)'", tr("Una cookie guardada en la colección"), data),
        ]
        let osInfo = [("arch", tr("Arquitectura del procesador")), ("cpus", tr("Número de procesadores")),
                      ("freemem", tr("Memoria libre, en bytes")), ("hostname", tr("Nombre de este Mac en la red")),
                      ("platform", tr("Sistema operativo (darwin)")), ("release", tr("Versión del núcleo del sistema")),
                      ("userInfo", tr("Usuario de la sesión"))]
        list += osInfo.map { ("os · \($0.0)", "os '\($0.0)'", $0.1, mac) }
        var items = list.map { label, body, info, group -> TemplateCompletionItem in
            let clean = body.filter { $0 != TemplateCompletionItem.selStart && $0 != TemplateCompletionItem.selEnd }
            let chaining = body.hasPrefix("response ")
            // `response`: the list reopens with the collection's requests, then with the fields of the chosen one.
            return TemplateCompletionItem(kind: .tag, label: label, detail: "{% \(clean) %}", body: body, pickFile: label == "file",
                                          next: chaining ? .reopen : .none, keywords: chaining ? chainingKeywords : "",
                                          info: info, group: group, chaining: chaining)
        }
        let fakeInfo = tr("Dato de prueba aleatorio")
        items += Faker.names.map {
            TemplateCompletionItem(kind: .tag, label: "faker · \($0)", detail: "{% faker '\($0)' %}", body: "faker '\($0)'", info: fakeInfo, group: fake)
        }
        return items
    }

    /// Items whose label (or tag text, description, keywords) contains every word of the query, case-insensitively;
    /// prefix matches first.
    static func filter(_ items: [TemplateCompletionItem], query: String) -> [TemplateCompletionItem] {
        let words = query.lowercased().split(whereSeparator: { $0 == " " || $0 == "'" || $0 == "\"" || $0 == "," || $0 == "·" }).map(String.init)
        guard !words.isEmpty else { return items }
        var first: [TemplateCompletionItem] = [], rest: [TemplateCompletionItem] = []
        for it in items {
            if it.mark != nil {
                // A language's item: the other words for it count from their start (`to` is not `distinto`).
                let label = it.label.lowercased(), others = it.keywords.lowercased().split(separator: " ")
                guard words.allSatisfy({ w in label.contains(w) || others.contains { $0.hasPrefix(w) } }) else { continue }
            } else {
                let hay = (it.label + " " + (it.kind == .tag ? it.body + " " + it.info : "") + " " + it.keywords).lowercased()
                guard words.allSatisfy({ hay.contains($0) }) else { continue }
            }
            if it.label.lowercased().hasPrefix(words[0]) { first.append(it) } else { rest.append(it) }
        }
        return first + rest
    }

    /// Keeps each section together, sections in the order of their first item (so the best match still leads).
    static func grouped(_ items: [TemplateCompletionItem]) -> [TemplateCompletionItem] {
        var order: [String] = []
        var bySection: [String: [TemplateCompletionItem]] = [:]
        for it in items {
            if bySection[it.group] == nil { order.append(it.group) }
            bySection[it.group, default: []].append(it)
        }
        return order.flatMap { bySection[$0] ?? [] }
    }

    // MARK: response chaining

    /// The quoted argument of `{% response … ` the caret is in. `inner` is the text between `{%` and the caret;
    /// offsets are UTF-16, relative to `inner`. Quoting follows `Renderer.parseArgs` (no escapes).
    struct ArgumentSpot: Equatable {
        var index: Int               // 0 field, 1 request id, 2 filter, 3 trigger
        var contentStart: Int        // first character after the opening quote
        var quote: unichar
        var earlier: [String]        // values of the arguments before this one
    }

    static func responseArgument(_ inner: String) -> ArgumentSpot? {
        let ns = inner as NSString
        let name = "response" as NSString
        var i = 0
        while i < ns.length, ns.character(at: i) == 0x20 { i += 1 }
        guard ns.length > i + name.length, ns.substring(with: NSRange(location: i, length: name.length)) == name as String,
              ns.character(at: i + name.length) == 0x20 else { return nil }
        i += name.length
        let argsStart = i
        var quote: unichar = 0, index = 0, contentStart = 0, argStart = i
        while i < ns.length {
            let c = ns.character(at: i)
            if quote != 0 {
                if c == quote { quote = 0 }
            } else if c == 0x27 || c == 0x22 {
                quote = c; contentStart = i + 1
            } else if c == 0x2C {
                index += 1; argStart = i + 1
            }
            i += 1
        }
        guard quote != 0 else { return nil }
        let earlier = Renderer.parseArgs(ns.substring(with: NSRange(location: argsStart, length: argStart - argsStart)))
        return ArgumentSpot(index: index, contentStart: contentStart, quote: quote, earlier: earlier)
    }

    /// What the quoted argument under the caret is, shown above its choices. `request`: "POST Login", when known.
    static func argumentHint(_ index: Int, field: String, request: String?, _ tr: (String) -> String = L) -> String? {
        switch index {
        case 0: return tr("Qué parte de la respuesta usar")
        case 1: return tr("De qué petición: se usa su última respuesta guardada")
        case 2:
            guard let r = request else { return nil }
            return String(format: field == "header" ? tr("Qué cabecera de la respuesta de «%@»") : tr("Qué valor del cuerpo de la respuesta de «%@»"), r)
        case 3: return String(format: tr("Cuándo volver a enviar «%@» antes de leer su respuesta"), request ?? tr("la petición elegida"))
        default: return nil
        }
    }

    /// In the filter argument when the chosen request has no stored response: there is nothing to list yet.
    static func noResponseHint(_ request: String, _ tr: (String) -> String = L) -> String {
        String(format: tr("Envía «%@» una vez para elegir un campo de su respuesta"), request)
    }

    static var fieldItems: [TemplateCompletionItem] {
        [("body", L("Cuerpo, filtrado con JSONPath ($.campo) o jq (.campo)")), ("header", L("Una cabecera de la respuesta")),
         ("raw", L("Cuerpo completo, sin filtrar")), ("url", L("URL final de la respuesta"))]
            .map { TemplateCompletionItem(kind: .link, label: $0.0, detail: $0.1, body: $0.0, next: .advance) }
    }

    static var triggerItems: [TemplateCompletionItem] {
        [("never", L("Usa la última respuesta guardada")), ("no-history", L("Envía la petición si aún no tiene respuesta")),
         ("when-expired", L("La reenvía si la respuesta supera los segundos del último argumento")), ("always", L("La envía cada vez"))]
            .map { TemplateCompletionItem(kind: .link, label: $0.0, detail: $0.1, body: $0.0) }
    }

    static func requestItems(_ requests: [LinkedRequest]) -> [TemplateCompletionItem] {
        requests.map {
            TemplateCompletionItem(kind: .link, label: "\($0.method) \($0.name)", detail: $0.path.isEmpty ? $0.id : $0.path, body: $0.id,
                                   next: .advance, keywords: $0.path + " " + $0.id)
        }
    }

    static func headerItems(_ headers: [HeaderPair]) -> [TemplateCompletionItem] {
        var seen = Set<String>()
        return headers.compactMap { h in
            guard seen.insert(h.name.lowercased()).inserted else { return nil }
            let secret = looksSecret(h.name) || ["cookie", "authorization"].contains { h.name.lowercased().contains($0) }
            return TemplateCompletionItem(kind: .link, label: h.name, detail: secret ? "••••••" : preview(h.value), body: h.name)
        }
    }

    private static func preview(_ s: String) -> String {
        let one = s.replacingOccurrences(of: "\n", with: " ")
        return one.count > 80 ? String(one.prefix(80)) + "…" : one
    }

    /// Every path of a JSON body as a ready filter: JSONPath (`$.data.items[0].id`) or, with `jq`, `.data.items[0].id`.
    /// Arrays are followed through their first element; values that look like credentials are never shown.
    static func pathItems(_ root: JSONValue, jq: Bool) -> [TemplateCompletionItem] {
        var out: [TemplateCompletionItem] = []
        func isIdentifier(_ k: String) -> Bool {
            guard let f = k.unicodeScalars.first, f.isASCII, f.properties.isAlphabetic || f == "_" else { return false }
            return k.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || $0 == "_") }
        }
        func add(_ path: String, _ v: JSONValue, secret: Bool, depth: Int) {
            guard out.count < 600 else { return }
            let shown: String
            switch v {
            case .object(let o): shown = "{ \(o.count) }"
            case .array(let a): shown = "[ \(a.count) ]"
            case .string(let s): shown = secret ? "••••••" : preview(s)
            case .null: shown = "null"
            default: shown = secret ? "••••••" : (v.string ?? "")
            }
            if !path.isEmpty { out.append(TemplateCompletionItem(kind: .link, label: (jq ? "" : "$") + path, detail: shown, body: (jq ? "" : "$") + path)) }
            guard depth < 6 else { return }
            switch v {
            case .object(let o):
                for kv in o {
                    let step = isIdentifier(kv.key) ? "." + kv.key
                        : jq ? ".[\"" + kv.key + "\"]" : "['" + kv.key + "']"
                    // A key with the other quote in it cannot be written inside the quoted argument.
                    guard !kv.key.contains("'"), !kv.key.contains("\"") else { continue }
                    add(path + step, kv.value, secret: secret || looksSecret(kv.key), depth: depth + 1)
                }
            case .array(let a):
                if let first = a.first { add((path.isEmpty && jq ? "." : path) + "[0]", first, secret: secret, depth: depth + 1) }
            default: break
            }
        }
        add("", root, secret: false, depth: 0)
        return out
    }

    // MARK: response filter

    private static let jqFunctions = ["select", "map", "keys", "length", "sort_by", "group_by", "unique_by", "to_entries", "from_entries",
                                      "has", "contains", "test", "first", "last", "limit", "add", "min_by", "max_by", "tostring", "tonumber"]
    private static let jqPlain: Set<String> = ["keys", "length", "to_entries", "from_entries", "first", "last", "add", "tostring", "tonumber"]

    /// What a jq filter over this body can name: each field once as a step (`.name`, what follows a `|`), every path
    /// from the root with arrays iterated (`.data[].name`), and the functions used most. Values that look like
    /// credentials are never shown.
    static func jqItems(_ root: JSONValue, _ tr: (String) -> String = L) -> [TemplateCompletionItem] {
        let fieldsGroup = tr("Campos"), pathsGroup = tr("Rutas"), functionsGroup = tr("Funciones")
        var fields: [TemplateCompletionItem] = [], paths: [TemplateCompletionItem] = [], seen = Set<String>()
        func isIdentifier(_ k: String) -> Bool {
            guard let f = k.unicodeScalars.first, f.isASCII, f.properties.isAlphabetic || f == "_" else { return false }
            return k.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || $0 == "_") }
        }
        func shown(_ v: JSONValue, secret: Bool) -> String {
            switch v {
            case .object(let o): return "{ \(o.count) }"
            case .array(let a): return "[ \(a.count) ]"
            case .string(let s): return secret ? "••••••" : preview(s)
            case .null: return "null"
            default: return secret ? "••••••" : (v.string ?? "")
            }
        }
        func add(_ path: String, _ v: JSONValue, secret: Bool, depth: Int) {
            guard paths.count < 600, depth < 6 else { return }
            switch v {
            case .object(let o):
                for kv in o where !kv.key.contains("\"") {
                    let step = isIdentifier(kv.key) ? "." + kv.key : ".[\"" + kv.key + "\"]"
                    let hidden = secret || looksSecret(kv.key)
                    if seen.insert(step).inserted {
                        fields.append(TemplateCompletionItem(mark: .field, kind: .link, label: step, detail: shown(kv.value, secret: hidden), body: step, group: fieldsGroup))
                    }
                    let full = path + step
                    if !path.isEmpty {
                        paths.append(TemplateCompletionItem(mark: .path, kind: .link, label: full, detail: shown(kv.value, secret: hidden), body: full, group: pathsGroup))
                    }
                    add(full, kv.value, secret: hidden, depth: depth + 1)
                }
            case .array(let a):
                let each = (path.isEmpty ? "." : path) + "[]"
                paths.append(TemplateCompletionItem(mark: .path, kind: .link, label: each, detail: "[ \(a.count) ]", body: each, group: pathsGroup))
                if let first = a.first { add(each, first, secret: secret, depth: depth + 1) }
            default: break
            }
        }
        add("", root, secret: false, depth: 0)
        let functions = jqFunctions.map { f in
            TemplateCompletionItem(mark: .function, kind: .link, label: f, detail: jqPlain.contains(f) ? "" : f + "(…)",
                                   body: jqPlain.contains(f) ? f : f + "(\(TemplateCompletionItem.selStart))", group: functionsGroup)
        }
        return fields + paths + functions
    }

    /// Every path of a JSON body as a JSONPath filter over all the elements of its arrays (`$.data[*].id`). Arrays are
    /// described by their first element; values that look like credentials are never shown.
    static func jsonPathItems(_ root: JSONValue) -> [TemplateCompletionItem] {
        var out: [TemplateCompletionItem] = []
        func add(_ path: String, _ v: JSONValue, secret: Bool, depth: Int) {
            guard out.count < 600 else { return }
            let shown: String
            switch v {
            case .object(let o): shown = "{ \(o.count) }"
            case .array(let a): shown = "[ \(a.count) ]"
            case .string(let s): shown = secret ? "••••••" : preview(s)
            case .null: shown = "null"
            default: shown = secret ? "••••••" : (v.string ?? "")
            }
            if path != "$" { out.append(TemplateCompletionItem(mark: .path, kind: .link, label: path, detail: shown, body: path)) }
            guard depth < 6 else { return }
            switch v {
            case .object(let o):
                for kv in o where !kv.key.contains("'") {
                    let plain = kv.key.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || $0 == "_") }
                        && kv.key.unicodeScalars.first.map { !("0"..."9").contains($0) } == true
                    add(path + (plain ? "." + kv.key : "['" + kv.key + "']"), kv.value, secret: secret || looksSecret(kv.key), depth: depth + 1)
                }
            case .array(let a):
                if let first = a.first { add(path + "[*]", first, secret: secret, depth: depth + 1) }
            default: break
            }
        }
        add("$", root, secret: false, depth: 0)
        return out
    }

    /// The items with their array steps written the way the token already writes them: the paths are made for every
    /// element (`marker`: `[*]` or `[]`), and whoever typed `[0]` or `[3]` is offered the same fields under it.
    static func following(_ items: [TemplateCompletionItem], token: String, marker: String) -> [TemplateCompletionItem] {
        guard let re = try? NSRegularExpression(pattern: #"\[(\d+|\*|)\]"#) else { return items }
        let ns = token as NSString
        let typed = re.matches(in: token, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
        guard typed.contains(where: { $0 != marker }) else { return items }
        return items.map { item in
            let parts = item.label.components(separatedBy: marker)
            guard parts.count > 1 else { return item }
            var label = parts[0]
            for (k, part) in parts.dropFirst().enumerated() { label += (k < typed.count ? typed[k] : marker) + part }
            var copy = item
            copy.label = label
            copy.body = label
            return copy
        }
    }

    /// What the response filter can take at the caret: with a JSONPath (the text starts with `$`) its paths, replacing
    /// the whole text; else the jq names for the token before the caret. nil inside a jq string.
    static func filterSuggestions(text: String, caret: Int, jq: [TemplateCompletionItem], jsonPath: [TemplateCompletionItem])
        -> (range: NSRange, items: [TemplateCompletionItem])? {
        let ns = text as NSString
        guard caret >= 0, caret <= ns.length else { return nil }
        if text.trimmingCharacters(in: .whitespaces).hasPrefix("$") {
            guard !jsonPath.isEmpty else { return nil }
            var first = 0
            while first < ns.length, ns.character(at: first) == 0x20 { first += 1 }
            guard caret >= first else { return nil }
            let range = NSRange(location: first, length: caret - first)
            return (range, following(jsonPath, token: ns.substring(with: range), marker: "[*]"))
        }
        var quotes = 0
        for i in 0..<caret where ns.character(at: i) == 0x22 { quotes += 1 }
        guard quotes % 2 == 0, !jq.isEmpty else { return nil }
        var start = caret
        while start > 0 {
            let c = ns.character(at: start - 1)
            let word = (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F
            guard word || c == 0x2E || c == 0x5B || c == 0x5D else { break }
            start -= 1
        }
        let range = NSRange(location: start, length: caret - start)
        return (range, following(jq, token: ns.substring(with: range), marker: "[]"))
    }
}

/// The names a response's filter can use, made once for each response (its body is read on the first key).
@MainActor
final class ResponseFilterWords {
    private var id = ""
    private var jq: [TemplateCompletionItem] = []
    private var jsonPath: [TemplateCompletionItem] = []

    nonisolated private static func items(_ response: StoredResponse) -> (jq: [TemplateCompletionItem], jsonPath: [TemplateCompletionItem]) {
        guard let json = try? OrderedJSON.parse(response.bodyText) else { return ([], []) }
        return (TemplateCompletionCatalog.jqItems(json), TemplateCompletionCatalog.jsonPathItems(json))
    }

    func words(for response: StoredResponse) -> TemplateWords {
        var words = TemplateWords { [weak self] text, caret in
            MainActor.assumeIsolated {
                guard let self else { return nil }
                if self.id != response.id {
                    self.id = response.id
                    (self.jq, self.jsonPath) = ([], [])
                    // A big body is read off the main actor: until then the list has only jq's functions.
                    if response.body.count > 1_000_000 {
                        self.jq = TemplateCompletionCatalog.jqItems(.null)
                        Task {
                            let found = await Task.detached(priority: .userInitiated) { Self.items(response) }.value
                            guard self.id == response.id else { return }
                            (self.jq, self.jsonPath) = found
                        }
                    } else {
                        (self.jq, self.jsonPath) = Self.items(response)
                    }
                }
                return TemplateCompletionCatalog.filterSuggestions(text: text, caret: caret, jq: self.jq, jsonPath: self.jsonPath)
            }
        }
        words.colors = FilterSyntax.jq
        return words
    }
}

extension Notification.Name {
    /// What a field's language can offer changed (its data arrived or failed): a list waiting on it looks again.
    static let templateWordsChanged = Notification.Name("VolaTemplateWordsChanged")
}

// MARK: - Controller

@MainActor
final class TemplateCompletionController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private weak var textView: NSTextView?
    /// Variables visible to the edited request (read when the list opens or is filtered).
    var variablesProvider: () -> TemplateVariables? = { nil }
    /// Language of the edited text, asked on a manual opening outside template delimiters: what can be written at
    /// the caret (text, caret in UTF-16). nil or no items: the template list is shown as usual.
    var wordProvider: ((String, Int) -> (range: NSRange, items: [TemplateCompletionItem])?)?
    /// Why the language offers nothing right now (its data is still loading, or failed): shown when the list is asked
    /// for, in place of the variables.
    var wordStatus: (() -> String?)?
    /// The language's list also opens by itself while a word is typed, and goes when nothing matches or the word is
    /// already one of its choices (so Return and Tab keep their own meaning once a name is complete).
    var wordsWhileTyping = false

    private enum Opener { case variable, tag }
    private struct Context {
        var range: NSRange       // text the insertion replaces (opener or word … caret)
        var query: String
        var opener: Opener?      // nil: plain word (manual opening)
        var pool: [TemplateCompletionItem]? = nil   // from `wordProvider` or an argument of `{% response %}`
        var isArgument = false   // inside a quoted argument of `{% response %}`: the list hides when nothing matches
        var hint: String? = nil  // what that argument is, above its choices
        var keepOpenWhenEmpty = false   // the hint explains why there is nothing to choose (no stored response yet…)
        var isStatus = false     // only says why the language offers nothing yet (`wordStatus`)
        var withTemplates = false   // a language's choices: asked for by hand, the variables and tags follow them
        var typed = false        // opened by typing a word (`wordsWhileTyping`): hides instead of saying nothing matches
    }

    /// A line of the table: a caption (section name, argument hint) or an item.
    private enum Row {
        case caption(String, CaptionCell.Style)
        case item(Int)
    }

    private var panel: CompletionPanel?
    private var table: CompletionTableView?
    private var scroll: NSScrollView?
    private var footer: CompletionFooter?
    private var items: [TemplateCompletionItem] = []
    private var rows: [Row] = []
    private var context: Context?
    private var inserting = false
    private weak var observedWindow: NSWindow?
    private weak var observedClip: NSClipView?

    static let rowHeight: CGFloat = 22
    static let tagRowHeight: CGFloat = 36       // name and, under it, what the tag does
    static let sectionHeight: CGFloat = 22
    static let footerHeight: CGFloat = 28
    static let maxRows = 10
    static let width: CGFloat = 520
    /// Test aid (`--ui-demo`): keep the list while the app is not active, so a picture of it can be taken.
    static var keepsListWhenInactive = false

    init(textView: NSTextView) {
        self.textView = textView
        super.init()
        // Selector-based observers: unregistered automatically when the controller goes away.
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(textChanged), name: NSText.didChangeNotification, object: textView)
        nc.addObserver(self, selector: #selector(selectionChanged), name: NSTextView.didChangeSelectionNotification, object: textView)
        nc.addObserver(self, selector: #selector(wordsChanged), name: .templateWordsChanged, object: nil)
    }

    var isVisible: Bool { panel?.isVisible == true }

    /// What the list offers right now (empty when closed) and a way to choose one: for the self-test, which drives
    /// the controller on a text view whose window is never shown.
    var openLabels: [String] { context == nil ? [] : items.map { $0.label } }
    /// The captions above the items (argument hint, section names), for the self-test.
    var openCaptions: [String] {
        guard context != nil else { return [] }
        return rows.compactMap { if case .caption(let t, _) = $0 { return t } else { return nil } }
    }
    @discardableResult
    func pick(label: String) -> Bool {
        guard context != nil, let i = items.firstIndex(where: { $0.label == label }) else { return false }
        accept(item: i)
        return true
    }

    /// Context menu "Insert Response of Another Request…": the tag at the caret, then the guided list of requests.
    func insertResponseTag() {
        guard let tv = textView, let tag = TemplateCompletionCatalog.tagItems.first(where: { $0.chaining }) else { return }
        close()
        insert(tag, replacing: Context(range: tv.selectedRange(), query: "", opener: nil))
        open(manual: false)
    }

    /// The help on response chaining, in a popover at the place being edited (the list closes first).
    func showHelp() {
        guard let tv = textView else { return }
        let at = context?.range.location ?? tv.selectedRange().location
        close()
        ChainingHelp.show(in: tv, at: at)
    }

    // MARK: triggers

    @objc private func textChanged() {
        guard !inserting, let tv = textView, !tv.hasMarkedText() else { return }
        if context != nil { update(); return }
        let sel = tv.selectedRange()
        guard sel.length == 0, sel.location >= 2 else { return }
        let last2 = (tv.string as NSString).substring(with: NSRange(location: sel.location - 2, length: 2))
        if last2 == "{{" || last2 == "{%" { open(manual: false); return }
        // A quote that opens an argument of `{% response %}`.
        if last2.hasSuffix("'") || last2.hasSuffix("\""), currentContext(allowWord: false)?.isArgument == true { open(manual: false); return }
        if wordsWhileTyping { openTyped() }
    }

    /// A word of the language was just typed outside any template: its choices, when some match.
    private func openTyped() {
        guard let tv = textView, tv.window != nil, currentContext(allowWord: false) == nil else { return }
        let caret = tv.selectedRange().location
        guard let found = wordProvider?(tv.string, caret), found.range.length > 0, !found.items.isEmpty else { return }
        context = Context(range: found.range, query: (tv.string as NSString).substring(with: found.range), opener: nil, pool: found.items, typed: true)
        reload()
        if hidesTyped() { close(); return }
        show()
    }

    /// A list opened by typing has nothing to add: no match, or the word is already one of the choices.
    private func hidesTyped() -> Bool {
        guard let ctx = context, ctx.typed else { return false }
        return items.isEmpty || items.contains { $0.label == ctx.query }
    }

    /// The data a waiting list was told about arrived (or failed): the list shows the choices (or the reason) now.
    @objc private func wordsChanged() {
        guard context?.isStatus == true, let tv = textView, !tv.hasMarkedText() else { return }
        close()
        open(manual: true)
    }

    @objc private func selectionChanged() {
        guard !inserting, context != nil, let tv = textView, !tv.hasMarkedText() else { return }
        update()
    }

    /// Control+Space / `complete:`.
    func openManually() {
        guard let tv = textView, !tv.hasMarkedText() else { return }
        open(manual: true)
    }

    private func open(manual: Bool) {
        guard let tv = textView, let ctx = currentContext(allowWord: manual) else { return }
        guard tv.window != nil else { return }
        context = ctx
        reload()
        if ctx.isArgument && items.isEmpty && !ctx.keepOpenWhenEmpty { close(); return }
        show()
    }

    /// Re-reads the context after an edit or caret move; closes when the caret left it.
    private func update() {
        guard let old = context, var ctx = currentContext(allowWord: old.opener == nil),
              ctx.isArgument || (ctx.range.location == old.range.location && ctx.opener == old.opener) else { close(); return }
        // The language has nothing to say here any more: a list it opened by itself does not turn into the variables'.
        if old.typed, ctx.pool == nil || ctx.range.length == 0 { close(); return }
        ctx.typed = old.typed
        context = ctx
        reload()
        if ctx.isArgument && items.isEmpty && !ctx.keepOpenWhenEmpty { close(); return }
        if hidesTyped() { close(); return }
        show()
    }

    private func currentContext(allowWord: Bool) -> Context? {
        guard let tv = textView else { return nil }
        let sel = tv.selectedRange()
        guard sel.location != NSNotFound, sel.length == 0 else { return nil }
        let ns = tv.string as NSString
        let caret = sel.location
        // Inside an unclosed `{{ …` / `{% …` on the same line, at most 120 characters back.
        let start = max(0, caret - 120)
        let window = NSRange(location: start, length: caret - start)
        let v = ns.range(of: "{{", options: [.backwards, .literal], range: window)
        let t = ns.range(of: "{%", options: [.backwards, .literal], range: window)
        let pick = [v, t].filter { $0.location != NSNotFound }.max { $0.location < $1.location }
        if let o = pick {
            let isTag = o.location == t.location && t.location != NSNotFound
            let innerStart = o.location + 2
            let inner = ns.substring(with: NSRange(location: innerStart, length: caret - innerStart))
            if !inner.contains("}}") && !inner.contains("%}") && !inner.contains(where: { $0.isNewline }) && !inner.contains("{") {
                if isTag, let spot = TemplateCompletionCatalog.responseArgument(inner) {
                    return argumentContext(spot, innerStart: innerStart, caret: caret, in: ns)
                }
                var q = inner.trimmingCharacters(in: .whitespaces)
                if !isTag {
                    if q.hasPrefix("_.") { q.removeFirst(2) } else if q == "_" { q = "" }
                }
                return Context(range: NSRange(location: o.location, length: caret - o.location), query: q, opener: isTag ? .tag : .variable)
            }
        }
        guard allowWord else { return nil }
        if let found = wordProvider?(tv.string, caret), !found.items.isEmpty {
            return Context(range: found.range, query: ns.substring(with: found.range), opener: nil, pool: found.items, withTemplates: true)
        }
        if let note = wordStatus?() {
            return Context(range: NSRange(location: caret, length: 0), query: "", opener: nil, pool: [], hint: note, keepOpenWhenEmpty: true, isStatus: true)
        }
        // A plain word before the caret (letters, digits, `_ . $ -`).
        var i = caret
        while i > 0 {
            let c = ns.character(at: i - 1)
            guard let u = Unicode.Scalar(c), CharacterSet.alphanumerics.contains(u) || "_.$-".unicodeScalars.contains(u) else { break }
            i -= 1
        }
        var q = ns.substring(with: NSRange(location: i, length: caret - i))
        if q.hasPrefix("_.") { q.removeFirst(2) }
        return Context(range: NSRange(location: i, length: caret - i), query: q, opener: nil)
    }

    /// Inside a quoted argument of `{% response %}`: the choices for that argument, replacing its whole content.
    private func argumentContext(_ spot: TemplateCompletionCatalog.ArgumentSpot, innerStart: Int, caret: Int, in ns: NSString) -> Context? {
        let start = innerStart + spot.contentStart
        var end = caret
        while end < ns.length, ns.character(at: end) != spot.quote, ns.character(at: end) != 0x0A { end += 1 }
        if end >= ns.length || ns.character(at: end) != spot.quote { end = caret }   // no closing quote on this line
        var query = ns.substring(with: NSRange(location: start, length: caret - start))
        let links = variablesProvider()?.links
        let field = spot.earlier.first ?? ""
        // "POST Login" for the request chosen in the second argument.
        let linked: String? = spot.earlier.count >= 2
            ? links?.requests.first(where: { $0.id == spot.earlier[1] }).map { "\($0.method) \($0.name)" } : nil
        var hint = TemplateCompletionCatalog.argumentHint(spot.index, field: field, request: linked)
        var keepOpen = false
        var pool: [TemplateCompletionItem] = []
        switch spot.index {
        case 0:
            pool = TemplateCompletionCatalog.fieldItems
        case 1:
            let requests = links?.requests ?? []
            pool = TemplateCompletionCatalog.requestItems(requests)
            let whole = ns.substring(with: NSRange(location: start, length: end - start))
            if requests.contains(where: { $0.id == whole }) { query = "" }   // already linked: show them all to change it
            if requests.isEmpty, links != nil { hint = L("No hay otras peticiones en esta colección"); keepOpen = true }
        case 2:
            guard let links, let linked, field == "header" || field == "body" else { return nil }
            if let r = links.lastResponse(spot.earlier[1]) {
                if field == "header" {
                    pool = TemplateCompletionCatalog.headerItems(r.headers)
                } else if let json = try? OrderedJSON.parse(r.bodyText) {
                    pool = TemplateCompletionCatalog.pathItems(json, jq: query.hasPrefix("."))
                } else {
                    hint = String(format: L("La última respuesta de «%@» no es JSON: cambia 'body' por 'raw' para usar el cuerpo entero"), linked)
                    keepOpen = true
                }
            } else {
                hint = TemplateCompletionCatalog.noResponseHint(linked)
                keepOpen = true
            }
        case 3:
            pool = TemplateCompletionCatalog.triggerItems
        default:
            return nil
        }
        guard !pool.isEmpty || keepOpen else { return nil }
        return Context(range: NSRange(location: start, length: end - start), query: query, opener: nil, pool: pool, isArgument: true,
                       hint: hint, keepOpenWhenEmpty: keepOpen)
    }

    /// After choosing the field or the request: caret into the next quoted argument. False when there is none.
    private func advanceToNextArgument() -> Bool {
        guard let tv = textView else { return false }
        let ns = tv.string as NSString
        var i = tv.selectedRange().location
        func isQuote(_ at: Int) -> Bool { at < ns.length && (ns.character(at: at) == 0x27 || ns.character(at: at) == 0x22) }
        guard isQuote(i) else { return false }
        i += 1
        while i < ns.length, ns.character(at: i) == 0x20 || ns.character(at: i) == 0x2C { i += 1 }
        guard isQuote(i) else { return false }
        tv.setSelectedRange(NSRange(location: i + 1, length: 0))
        return true
    }

    private func reload() {
        guard let ctx = context else { return }
        let pool: [TemplateCompletionItem]
        if let own = ctx.pool {
            // Typed, the list is the language's alone; asked for, what any field offers comes after it.
            pool = own + (ctx.withTemplates && !ctx.typed ? TemplateCompletionCatalog.variableItems(variablesProvider()) + TemplateCompletionCatalog.tagItems : [])
        } else if ctx.opener == .tag {
            pool = TemplateCompletionCatalog.tagItems
        } else {
            pool = TemplateCompletionCatalog.variableItems(variablesProvider()) + TemplateCompletionCatalog.tagItems
        }
        items = TemplateCompletionCatalog.filter(pool, query: ctx.query)
        if ctx.pool == nil || items.contains(where: { !$0.group.isEmpty }) { items = TemplateCompletionCatalog.grouped(items) }
        rows = []
        if let h = ctx.hint { rows.append(.caption(h, items.isEmpty ? .note : .hint)) }
        var section: String?
        for (i, it) in items.enumerated() {
            if !it.group.isEmpty, it.group != section { rows.append(.caption(it.group, .section)) }
            section = it.group
            rows.append(.item(i))
        }
        guard let table = table else { return }
        table.reloadData()
        selectFirstItem()
    }

    private func selectFirstItem() {
        guard let table = table, let first = itemRows.first else { return }
        table.selectRowIndexes(IndexSet(integer: first), byExtendingSelection: false)
        table.scrollRowToVisible(first)
        if first > 0 { table.scrollRowToVisible(0) }   // keep the caption above it in view
    }

    /// Table rows that hold an item (captions cannot be selected).
    private var itemRows: [Int] { rows.indices.filter { if case .item = rows[$0] { return true } else { return false } } }

    private func itemIndex(atRow row: Int) -> Int? {
        guard row >= 0, row < rows.count, case .item(let i) = rows[row] else { return nil }
        return i
    }

    // MARK: keys

    /// Navigation while the list is shown. Returns false for commands the text view must handle itself.
    func handle(_ sel: Selector) -> Bool {
        guard isVisible, let table = table else { return false }
        switch sel {
        case #selector(NSResponder.moveUp(_:)): move(by: -1); return true
        case #selector(NSResponder.moveDown(_:)): move(by: 1); return true
        case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)): move(by: -(Self.maxRows - 1)); return true
        case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)): move(by: Self.maxRows - 1); return true
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)),
             #selector(NSResponder.insertLineBreak(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            guard !items.isEmpty else { close(); return false }
            accept(item: itemIndex(atRow: table.selectedRow) ?? 0)
            return true
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSTextView.complete(_:)):
            close()
            return true
        default:
            return false
        }
    }

    private func move(by delta: Int) {
        let selectable = itemRows
        guard !selectable.isEmpty, let table = table else { return }
        let cur = selectable.firstIndex(of: table.selectedRow) ?? 0
        let next = selectable[min(selectable.count - 1, max(0, cur + delta))]
        table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        table.scrollRowToVisible(next)
        // A section caption right above the first item of its section comes into view with it.
        if delta < 0, next > 0, case .caption = rows[next - 1] { table.scrollRowToVisible(next - 1) }
    }

    // MARK: insertion

    private func accept(row: Int) {
        guard let i = itemIndex(atRow: row) else { return }
        accept(item: i)
    }

    private func accept(item index: Int) {
        guard index >= 0, index < items.count, let ctx = context else { close(); return }
        var item = items[index]
        close()
        if item.pickFile, let path = chooseFile() {
            item.body = "file '" + path.replacingOccurrences(of: "'", with: "\\'") + "'"
        }
        insert(item, replacing: ctx)
        switch item.next {
        case .none: break
        case .reopen: open(manual: false)
        case .advance: if advanceToNextArgument() { open(manual: false) }
        }
    }

    private func chooseFile() -> String? {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = false
        p.allowsMultipleSelection = false
        let ok = p.runModal() == .OK
        textView?.window?.makeFirstResponder(textView)
        if ok, let path = p.url?.path { FileTrust.picked(path) }
        return ok ? p.url?.path : nil
    }

    private func insert(_ item: TemplateCompletionItem, replacing ctx: Context) {
        guard let tv = textView, let storage = tv.textStorage else { return }
        let ns = tv.string as NSString
        var range = ctx.range
        guard NSMaxRange(range) <= ns.length else { return }
        // Swallow a closing `}}` / `%}` already after the caret (e.g. `{{ | }}`), so it is not doubled.
        var j = NSMaxRange(range)
        while j < ns.length && ns.character(at: j) == 0x20 { j += 1 }
        if j + 1 < ns.length, ctx.opener != nil {
            let next = ns.substring(with: NSRange(location: j, length: 2))
            if next == (ctx.opener == .tag ? "%}" : "}}") { range.length = j + 2 - range.location }
        }
        let (text, sel) = item.insertion
        inserting = true
        defer { inserting = false }
        tv.breakUndoCoalescing()
        guard tv.shouldChangeText(in: range, replacementString: text) else { return }
        storage.replaceCharacters(in: range, with: NSAttributedString(string: text, attributes: tv.typingAttributes))
        tv.didChangeText()
        tv.breakUndoCoalescing()
        tv.setSelectedRange(NSRange(location: range.location + sel.location, length: sel.length))
        tv.scrollRangeToVisible(tv.selectedRange())
    }

    // MARK: panel

    private func show() {
        guard let tv = textView, let parent = tv.window, let ctx = context else { close(); return }
        guard parent.isVisible else { return }        // nothing to attach the list to
        let panel = self.panel ?? makePanel()
        // The help footer goes with response chaining: inside its arguments, or when the list offers the tag.
        let helpFooter = ctx.isArgument || items.contains { $0.chaining }
        let shown = rows.isEmpty ? Self.rowHeight : (0..<min(rows.count, Self.maxRows)).reduce(CGFloat(0)) { $0 + rowHeight($1) }
        let listHeight = shown + 8
        let height = listHeight + (helpFooter ? Self.footerHeight : 0)
        panel.hidesOnDeactivate = !Self.keepsListWhenInactive
        // Caret line in screen coordinates (NSTextInputClient: `firstRect` returns screen coordinates).
        let line = tv.firstRect(forCharacterRange: NSRange(location: ctx.range.location, length: 0), actualRange: nil)
        let screen = (parent.screen ?? NSScreen.main)?.visibleFrame ?? .infinite
        var origin = NSPoint(x: line.minX - 6, y: line.minY - 3 - height)
        if origin.y < screen.minY { origin.y = line.maxY + 3 }                       // no room below: above the line
        origin.x = min(max(origin.x, screen.minX), screen.maxX - Self.width)
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: Self.width, height: height)), display: true)
        placedLine = line
        followLine(3)
        if let footer = footer, let scroll = scroll {
            footer.isHidden = !helpFooter
            footer.frame = NSRect(x: 0, y: 0, width: Self.width, height: Self.footerHeight)
            scroll.frame = NSRect(x: 0, y: helpFooter ? Self.footerHeight : 0, width: Self.width, height: listHeight)
        }
        if panel.parent == nil { parent.addChildWindow(panel, ordered: .above) }
        if !panel.isVisible { panel.orderFront(nil) }
        table?.reloadData()
        if let table = table, itemIndex(atRow: table.selectedRow) == nil { selectFirstItem() }
        observeWindow(parent)
    }

    func close() {
        context = nil
        stopObservingWindow()
        guard let p = panel else { return }
        p.parent?.removeChildWindow(p)
        p.orderOut(nil)
    }

    private func observeWindow(_ w: NSWindow) {
        guard observedWindow !== w else { return }
        stopObservingWindow()
        observedWindow = w
        let nc = NotificationCenter.default
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification, NSWindow.didResizeNotification] {
            nc.addObserver(self, selector: #selector(windowChanged), name: name, object: w)
        }
        if let clip = textView?.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            observedClip = clip
            nc.addObserver(self, selector: #selector(textScrolled), name: NSView.boundsDidChangeNotification, object: clip)
        }
    }

    private func stopObservingWindow() {
        let nc = NotificationCenter.default
        if let w = observedWindow {
            for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification, NSWindow.didResizeNotification] {
                nc.removeObserver(self, name: name, object: w)
            }
        }
        if let c = observedClip { nc.removeObserver(self, name: NSView.boundsDidChangeNotification, object: c) }
        observedWindow = nil
        observedClip = nil
    }

    @objc private func windowChanged() { close() }

    /// The line the list was placed under. A field that grows by a line moves its text after the list is placed
    /// (the field is resized later, by the layout around it), with no scroll to tell: looked at again a few times.
    private var placedLine = NSRect.zero
    private var following = 0

    private func followLine(_ tries: Int) {
        following += 1
        let id = following
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, id == self.following, self.isVisible, !self.inserting, let tv = self.textView, let ctx = self.context else { return }
                let line = tv.firstRect(forCharacterRange: NSRange(location: ctx.range.location, length: 0), actualRange: nil)
                if line != self.placedLine { self.show() } else if tries > 1 { self.followLine(tries - 1) }
            }
        }
    }

    /// Follow the caret when the text scrolls (the single-line field scrolls sideways while typing).
    @objc private func textScrolled() {
        guard isVisible, !inserting else { return }
        show()
    }

    private func makePanel() -> CompletionPanel {
        let panel = CompletionPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 100),
                                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none

        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = Self.roundedMask(radius: 8)

        let table = CompletionTableView()
        table.headerView = nil
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.style = .plain
        table.focusRingType = .none
        table.refusesFirstResponder = true
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.onPick = { [weak self] row in self?.accept(row: row) }

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = table
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        scroll.frame = effect.bounds
        scroll.autoresizingMask = []          // laid out by `show()`, with or without the footer
        effect.addSubview(scroll)

        let footer = CompletionFooter(title: L("Cómo usar la respuesta de otra petición"))
        footer.onHelp = { [weak self] in self?.showHelp() }
        footer.isHidden = true
        effect.addSubview(footer)
        panel.contentView = effect

        self.panel = panel
        self.table = table
        self.scroll = scroll
        self.footer = footer
        return panel
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = 2 * radius + 1
        let img = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        img.resizingMode = .stretch
        return img
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { max(rows.count, 1) }

    private func rowHeight(_ row: Int) -> CGFloat {
        guard row < rows.count else { return Self.rowHeight }
        switch rows[row] {
        case .caption(let text, let style): return CaptionCell.height(text, style: style, width: Self.width)
        case .item(let i): return items[i].info.isEmpty ? Self.rowHeight : Self.tagRowHeight
        }
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { rowHeight(row) }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { CompletionRowView() }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { itemIndex(atRow: row) != nil }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if row < rows.count, case .caption(let text, let style) = rows[row] {
            let cell = (tableView.makeView(withIdentifier: CaptionCell.id, owner: nil) as? CaptionCell) ?? CaptionCell()
            cell.set(text, style: style)
            return cell
        }
        let cell = (tableView.makeView(withIdentifier: CompletionCell.id, owner: nil) as? CompletionCell) ?? CompletionCell()
        guard let i = itemIndex(atRow: row) else {
            cell.set(badge: "", badgeColor: .clear, name: L("Sin coincidencias"), detail: "", info: "", dimmed: true, plainName: false)
            return cell
        }
        let it = items[i]
        let badge: (String, NSColor)
        switch it.kind {
        case _ where it.mark == .field: badge = ("◆", CodeTheme.key)
        case _ where it.mark == .path: badge = ("→", CodeTheme.key)
        case _ where it.mark == .word: badge = (it.sign.isEmpty ? "=" : it.sign, CodeTheme.keyword)
        case _ where it.mark == .function: badge = ("ƒ", CodeTheme.attribute)
        case _ where it.mark == .date: badge = ("#", CodeTheme.number)
        case _ where it.mark == .value: badge = (it.sign, CodeTheme.keyword)
        case .variable: badge = ("𝑥", ValueColors.variable)
        case .tag: badge = (it.chaining ? "↩" : "ƒ", .systemPurple)
        case .plain: badge = ("◆", .systemTeal)
        case .plainVariable: badge = ("$", .systemOrange)
        case .link: badge = ("↩", .systemPurple)
        }
        // Tags are named in words (system font) with their syntax on the right; names of variables, paths, requests
        // and headers are code (monospaced).
        cell.set(badge: badge.0, badgeColor: badge.1, name: it.label, detail: it.detail, info: it.info, dimmed: false,
                 plainName: it.kind == .tag)
        return cell
    }
}

/// Never key, never main: the text view in the main window keeps the keyboard.
final class CompletionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Picks on mouse down (the panel is never key, so the table's own click tracking is not relied on).
final class CompletionTableView: NSTableView {
    var onPick: ((Int) -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        let r = row(at: convert(event.locationInWindow, from: nil))
        if r >= 0 { selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false); onPick?(r) }
    }
}

/// The highlighted row as a rounded grey band inside the list's margins (`Palette.selection`). Never emphasised, so the
/// badge keeps its colour and the text stays the primary one.
final class CompletionRowView: NSTableRowView {
    override var isEmphasized: Bool { get { false } set {} }
    override func drawSelection(in dirtyRect: NSRect) {
        Palette.selection.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 1), xRadius: 5, yRadius: 5).fill()
    }
}

final class CompletionCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("TemplateCompletionCell")
    private let badge = NSTextField(labelWithString: "")
    private let name = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let info = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = CompletionCell.id
        badge.font = .systemFont(ofSize: 12, weight: .semibold)
        badge.alignment = .center
        name.lineBreakMode = .byTruncatingTail
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        detail.alignment = .right
        info.font = .systemFont(ofSize: 11)
        info.lineBreakMode = .byTruncatingTail
        for v in [badge, name, detail, info] { addSubview(v) }
        textField = name
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var badgeColor: NSColor = .labelColor
    private var dimmed = false

    /// `info`: one line under the name (tags). `plainName`: the name is words, not code.
    func set(badge b: String, badgeColor: NSColor, name n: String, detail d: String, info i: String, dimmed: Bool, plainName: Bool) {
        badge.stringValue = b
        self.badgeColor = badgeColor
        self.dimmed = dimmed
        name.font = plainName ? .systemFont(ofSize: 12.5, weight: .medium) : MonoFont.fixed(12)
        detail.font = MonoFont.fixed(plainName ? 10.5 : 11)
        name.stringValue = n
        detail.stringValue = d
        info.stringValue = i
        info.isHidden = i.isEmpty
        toolTip = i.isEmpty ? nil : d
        applyColors()
        needsLayout = true
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyColors() }
    }

    /// White text on the emphasized selection; normal colours otherwise.
    private func applyColors() {
        let selected = backgroundStyle == .emphasized
        badge.textColor = selected ? .alternateSelectedControlTextColor : badgeColor
        name.textColor = selected ? .alternateSelectedControlTextColor : (dimmed ? .tertiaryLabelColor : .labelColor)
        detail.textColor = selected ? .alternateSelectedControlTextColor.withAlphaComponent(0.8) : (info.isHidden ? .secondaryLabelColor : .tertiaryLabelColor)
        info.textColor = selected ? .alternateSelectedControlTextColor : .secondaryLabelColor
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let lineH: CGFloat = 16
        // Two lines (name over description) or one, centred.
        let y = info.isHidden ? floor((h - lineH) / 2) : floor(h / 2)
        badge.frame = NSRect(x: 8, y: y, width: 16, height: lineH)
        let nameWidth = min(ceil(name.attributedStringValue.size().width) + 6, bounds.width * (info.isHidden ? 0.62 : 0.7))
        name.frame = NSRect(x: 28, y: y, width: nameWidth, height: lineH)
        let dx = name.frame.maxX + 12
        detail.frame = NSRect(x: dx, y: y, width: max(0, bounds.width - dx - 10), height: lineH)
        info.frame = NSRect(x: 28, y: y - lineH + 1, width: max(0, bounds.width - 38), height: lineH - 1)
    }
}

/// A line of the list that is not a choice: a section name, or what the argument under the caret is.
final class CaptionCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("TemplateCompletionCaption")
    /// `section`: small heading over a group of items. `hint`: what the argument is, above its choices.
    /// `note`: the only line, saying why there is nothing to choose.
    enum Style { case section, hint, note }
    private let label = NSTextField(wrappingLabelWithString: "")
    private static let inset: CGFloat = 10

    init() {
        super.init(frame: .zero)
        identifier = CaptionCell.id
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byTruncatingTail
        label.cell?.truncatesLastVisibleLine = true
        label.isSelectable = false
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private static func font(_ style: Style) -> NSFont {
        switch style {
        case .section: return .systemFont(ofSize: 11, weight: .semibold)
        case .hint: return .systemFont(ofSize: 11.5)
        case .note: return .systemFont(ofSize: 12)
        }
    }

    func set(_ text: String, style: Style) {
        label.stringValue = text
        label.font = Self.font(style)
        label.textColor = style == .note ? .labelColor : .secondaryLabelColor
        label.toolTip = text
        needsLayout = true
    }

    /// One line, or two when the text does not fit the list's width.
    static func height(_ text: String, style: Style, width: CGFloat) -> CGFloat {
        let one: CGFloat = style == .section ? 22 : 24
        let w = (text as NSString).size(withAttributes: [.font: font(style)]).width
        return w <= width - 2 * inset - 16 ? one : one + 15
    }

    override func layout() {
        super.layout()
        let w = bounds.width - 2 * Self.inset
        let h = min(bounds.height, label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: w, height: 40)).height ?? 16)
        label.frame = NSRect(x: Self.inset, y: floor((bounds.height - h) / 2), width: w, height: h)
    }
}

/// Bottom bar of the list: the way to the help on response chaining. A plain view with its own click handling: the
/// panel is never key, so the first click must count.
final class CompletionFooter: NSView {
    var onHelp: (() -> Void)?
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")

    init(title: String) {
        super.init(frame: .zero)
        icon.image = NSImage(systemSymbolName: "questionmark.circle", accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.symbolConfiguration = .init(pointSize: 12, weight: .regular)
        label.stringValue = title
        label.font = .systemFont(ofSize: 11.5)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        for v in [icon, label] { addSubview(v) }
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onHelp?() }
    override func accessibilityPerformPress() -> Bool { onHelp?(); return true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 10, y: floor((bounds.height - 16) / 2), width: 16, height: 16)
        label.frame = NSRect(x: 30, y: floor((bounds.height - 16) / 2), width: bounds.width - 40, height: 16)
    }
}
