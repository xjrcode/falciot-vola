import Foundation

/// One record of a Core Data binary store, as the keyed archive holds it.
@objc(VolaPawNode)
final class PawNode: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }
    static let valueClasses: [AnyClass] = [NSDictionary.self, NSArray.self, NSString.self, NSNumber.self, NSNull.self, NSData.self, NSDate.self, PawNode.self]

    let entity: String
    /// Positional: the store does not keep attribute names.
    let attributes: [Any]
    /// By relationship name; the values are keys of the store's node map.
    let relations: [String: Any]
    let key: Int

    init?(coder c: NSCoder) {
        entity = (c.decodeObject(of: NSString.self, forKey: "NSEntityName") as String?) ?? ""
        attributes = (c.decodeObject(of: PawNode.valueClasses, forKey: "NSAttributeValues") as? [Any]) ?? []
        relations = (c.decodeObject(of: PawNode.valueClasses, forKey: "NSRelatedNodes") as? [String: Any]) ?? [:]
        key = Int(c.decodeInt64(forKey: "NSPrimaryKey64"))
    }
    func encode(with coder: NSCoder) {}
}

/// Reads RapidAPI for Mac documents (`.paw`; the app was called Paw).
///
/// The file is a Core Data binary store: a 64-byte header and a keyed archive of records. Relationships carry
/// their names, attributes only their position, and the app's data model is not available here, so attributes are
/// recognised by what they hold (a method, a URL, a UUID) with the positions seen in real documents as the first guess.
/// Text is a "dynamic string": JSON with plain pieces and dynamic values (environment variables, bodies, auth).
enum Paw {
    static func isPaw(_ data: Data) -> Bool { data.starts(with: Array("CoreData".utf8)) && data.count > 72 }

    // MARK: store

    private static func nodes(_ data: Data) throws -> [Int: PawNode] {
        // Header: big-endian length of the archive at 0x28; the archive starts at 64.
        let length = data.subdata(in: 0x28..<0x30).reduce(0) { ($0 << 8) | Int($1) }
        var archive = data.subdata(in: 64..<data.count)
        if length > 0, 64 + length <= data.count { archive = data.subdata(in: 64..<64 + length) }
        else if let second = data.range(of: Data("bplist00".utf8), in: 72..<data.count) { archive = data.subdata(in: 64..<second.lowerBound) }
        let u = try NSKeyedUnarchiver(forReadingFrom: archive)
        u.requiresSecureCoding = true
        u.setClass(PawNode.self, forClassName: "NSDictionaryMapNode")
        guard let map = u.decodeObject(of: PawNode.valueClasses, forKey: "mapData") as? [AnyHashable: Any] else {
            throw RenderError(message: L("El documento de RapidAPI no se puede leer (no contiene registros)."))
        }
        var out: [Int: PawNode] = [:]
        for (k, v) in map { if let n = v as? PawNode { out[(k as? NSNumber)?.intValue ?? n.key] = n } }
        return out
    }

    // MARK: attributes by content

    private static func isUUID(_ s: String) -> Bool { s.count == 36 && UUID(uuidString: s) != nil }

    private static func dynamic(_ any: Any) -> JSONValue? {
        guard let s = any as? String, s.hasPrefix("{"), let j = try? OrderedJSON.parse(s), j["_type"]?.string == "dynamicString" else { return nil }
        return j
    }

    private struct Fields {
        var plain: [(Int, String)] = []          // names, notes
        var dynamics: [(Int, JSONValue)] = []
        var numbers: [(Int, Int)] = []
        var uuid: String?
        init(_ n: PawNode) {
            for (i, a) in n.attributes.enumerated() {
                if let d = Paw.dynamic(a) { dynamics.append((i, d)) }
                else if let s = a as? String { if Paw.isUUID(s) { uuid = uuid ?? s } else { plain.append((i, s)) } }
                else if let num = a as? NSNumber { numbers.append((i, num.intValue)) }
            }
        }
        func number(_ i: Int) -> Int? { numbers.first { $0.0 == i }?.1 }
        var name: String? { plain.first?.1 }
    }

    // MARK: conversion

    private struct Context {
        var nodes: [Int: PawNode]
        var variableNames: [String: String] = [:]      // uuid → name
        var unsupported: [String: Int] = [:]

        func related(_ n: PawNode, _ relation: String) -> [PawNode] {
            switch n.relations[relation] {
            case let list as [Any]: return list.compactMap { ($0 as? PawNode) ?? ($0 as? NSNumber).flatMap { nodes[$0.intValue] } }
            case let one as NSNumber: return nodes[one.intValue].map { [$0] } ?? []
            case let one as PawNode: return [one]
            default: return []
            }
        }

        private static func short(_ identifier: String) -> String {
            String(identifier.split(separator: ".").last ?? "?").replacingOccurrences(of: "DynamicValue", with: "")
        }

        /// A dynamic string (or a plain one) as Vola template text. `count: false` only looks.
        mutating func text(_ v: JSONValue?, count: Bool = true) -> String {
            guard let v = v else { return "" }
            if case .string(let s) = v { return s }
            guard case .array(let parts)? = v["strings"] else { return "" }
            var out = ""
            for p in parts {
                if case .string(let s) = p { out += s; continue }
                let id = p["identifier"]?.string ?? ""
                switch id {
                case "com.luckymarmot.EnvironmentVariableDynamicValue":
                    if let name = p["environmentVariable"]?.string.flatMap({ variableNames[$0] }), !name.isEmpty {
                        out += Postman.toVola("{{\(name)}}")
                    } else if count { unsupported[Context.short(id), default: 0] += 1 }
                case "com.luckymarmot.CertificateDynamicValue": break       // "no client certificate"
                default: if count { unsupported[Context.short(id), default: 0] += 1 }
                }
            }
            return out
        }

        /// The only piece of a dynamic string, when it is a dynamic value of its own.
        func single(_ v: JSONValue?) -> JSONValue? {
            guard case .array(let parts)? = v?["strings"], parts.count == 1, case .object = parts[0] else { return nil }
            return parts[0]
        }

        mutating func pairs(_ list: [PawNode]) -> [KV]? {
            var rows: [(Int, KV)] = []
            for n in list {
                let f = Fields(n)
                guard let nameField = f.dynamics.first else { continue }
                let name = text(nameField.1)
                var value = ""
                if f.dynamics.count > 1 {
                    // Basic auth lives inside the Authorization header and is lifted out by `request`.
                    let isBasic = single(f.dynamics[1].1)?["identifier"]?.string == "com.luckymarmot.BasicAuthDynamicValue"
                    value = text(f.dynamics[1].1, count: !isBasic)
                }
                // Seen layout: 0 enabled, 3 order.
                let kv = KV(name: name, value: value, disabled: (f.number(0) ?? 1) == 0 ? true : nil)
                if !(name.isEmpty && value.isEmpty) { rows.append((f.number(3) ?? rows.count, kv)) }
            }
            let out = rows.sorted { $0.0 < $1.0 }.map { $0.1 }
            return out.isEmpty ? nil : out
        }

        /// `[[name, value, enabled], …]` of form bodies.
        mutating func formRows(_ v: JSONValue?) -> [KV] {
            guard case .array(let rows)? = v else { return [] }
            var out: [KV] = []
            for row in rows {
                guard case .array(let cells) = row, cells.count >= 2 else { continue }
                out.append(KV(name: text(cells[0]), value: text(cells[1]), disabled: cells.count > 2 && cells[2].bool == false ? true : nil))
            }
            return out
        }

        mutating func request(_ n: PawNode) -> (order: Int, request: Request) {
            let f = Fields(n)
            var r = Request()
            r.name = f.name ?? L("Petición")
            r.meta = Meta.new("req")
            r.authentication = .object([])
            var rest = f.dynamics.filter { single($0.1)?["identifier"]?.string != "com.luckymarmot.CertificateDynamicValue" }
            var probe = self
            func index(_ preferred: Int, _ fits: (String) -> Bool) -> Int? {
                rest.firstIndex { $0.0 == preferred && fits(probe.text($0.1, count: false)) } ?? rest.firstIndex { fits(probe.text($0.1, count: false)) }
            }
            // Seen layout: 8 method, 18 URL.
            if let i = index(8, { !$0.isEmpty && $0.count <= 10 && $0.allSatisfy { $0.isLetter && $0.isUppercase } }) { r.method = text(rest.remove(at: i).1) }
            if let i = index(18, { $0.contains("://") || $0.hasPrefix("{{") || $0.hasPrefix("/") }) { r.url = text(rest.remove(at: i).1) }
            r.headers = pairs(related(n, "headers"))
            r.parameters = pairs(related(n, "urlParameters"))

            // Basic auth: a dynamic value inside the Authorization header.
            for h in related(n, "headers") {
                let hf = Fields(h)
                guard hf.dynamics.count > 1, probe.text(hf.dynamics[0].1, count: false).lowercased() == "authorization",
                      let v = single(hf.dynamics[1].1), v["identifier"]?.string == "com.luckymarmot.BasicAuthDynamicValue" else { continue }
                var a = JSONValue.object([KeyVal(key: "type", value: .string("basic"))])
                a["username"] = .string(text(v["username"])); a["password"] = .string(text(v["password"]))
                r.authentication = a
                r.headers?.removeAll { $0.name.lowercased() == "authorization" && $0.value.isEmpty }
                if r.headers?.isEmpty == true { r.headers = nil }
            }

            // Whatever dynamic string is left is the body.
            if let b = rest.first?.1 {
                let value = single(b)
                switch value?["identifier"]?.string ?? "" {
                case "com.luckymarmot.JSONDynamicValue":
                    r.body = RequestBody(mimeType: "application/json", text: value?["json"]?.string ?? "")
                case "com.luckymarmot.BodyFormKeyValueDynamicValue":
                    r.body = RequestBody(mimeType: "application/x-www-form-urlencoded", params: formRows(value?["keyValues"]))
                case "com.luckymarmot.BodyMultipartFormDataDynamicValue":
                    r.body = RequestBody(mimeType: "multipart/form-data", params: formRows(value?["keyValues"]))
                default:
                    let t = text(b)
                    if !t.isEmpty {
                        let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
                        let declared = (r.headers ?? []).first { $0.name.lowercased() == "content-type" && $0.enabled }?.value
                            .split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                        r.body = RequestBody(mimeType: declared ?? ((s.hasPrefix("{") || s.hasPrefix("[")) ? "application/json" : "text/plain"), text: t)
                    }
                }
            }
            if f.plain.count > 1, !f.plain[1].1.isEmpty { r.meta.description = f.plain[1].1 }
            return (f.number(2) ?? 0, r)           // seen layout: 2 order
        }
    }

    static func importDocument(_ data: Data, name: String) throws -> Importer.Report {
        var ctx = Context(nodes: try nodes(data))
        let all = Array(ctx.nodes.values)
        guard all.contains(where: { $0.entity.hasPrefix("LM") }) else {
            throw RenderError(message: L("El archivo es un almacén Core Data, pero no un documento de RapidAPI."))
        }
        for v in all where v.entity == "LMEnvironmentVariable" {
            let f = Fields(v)
            if let id = f.uuid, let n = f.name { ctx.variableNames[id] = n }
        }

        var rep = Importer.Report()
        var c = CollectionFile()
        c.name = name
        c.meta = Meta.new("wrk")

        // Tree: a child names its parent, or a group lists its children.
        let groups = all.filter { $0.entity == "LMRequestGroup" }
        var owner: [ObjectIdentifier: PawNode] = [:]
        for g in groups { for child in ctx.related(g, "children") { owner[ObjectIdentifier(child)] = g } }
        for n in all where n.entity == "LMRequest" || n.entity == "LMRequestGroup" {
            if let p = ctx.related(n, "parent").first { owner[ObjectIdentifier(n)] = p }
        }
        func children(of group: PawNode?, depth: Int) -> [Item] {
            guard depth < 32 else { return [] }
            var rows: [(Int, Item)] = []
            for n in all where (n.entity == "LMRequest" || n.entity == "LMRequestGroup") && owner[ObjectIdentifier(n)] === group {
                if n.entity == "LMRequestGroup" {
                    let f = Fields(n)
                    var folder = Folder()
                    folder.name = f.name ?? L("Carpeta")
                    folder.meta = Meta.new("fld")
                    folder.children = children(of: n, depth: depth + 1)
                    rep.folders += 1
                    rows.append((f.number(2) ?? rows.count, .folder(folder)))
                } else {
                    let (order, r) = ctx.request(n)
                    rep.requests += 1
                    rows.append((order, .request(r)))
                }
            }
            return rows.sorted { $0.0 < $1.0 }.enumerated().map { i, row in
                switch row.1 {
                case .request(var r): r.meta.sortKey = Num(Double(i)); return .request(r)
                case .folder(var f): f.meta.sortKey = Num(Double(i)); return .folder(f)
                case .other: return row.1
                }
            }
        }
        c.collection = children(of: nil, depth: 0)

        // Environments: each one becomes a sub-environment (prefixed by its domain when there are several).
        let domains = all.filter { $0.entity == "LMEnvironmentDomain" }
        var subs: [SubEnvironment] = []
        for e in all where e.entity == "LMEnvironment" {
            var data = JSONValue.object([])
            for v in all where v.entity == "LMEnvironmentVariableValue" && ctx.related(v, "environment").first === e {
                guard let variable = ctx.related(v, "variable").first, let n = Fields(variable).name, !n.isEmpty else { continue }
                data[n] = .string(ctx.text(Fields(v).dynamics.first?.1))
            }
            guard !data.isEmptyObject else { continue }
            var label = Fields(e).name ?? L("Entorno")
            if domains.count > 1, let d = ctx.related(e, "domain").first.flatMap({ Fields($0).name }) { label = d + " · " + label }
            subs.append(SubEnvironment(name: label, meta: Meta.new("env"), data: data))
        }
        var env = Environments()
        env.subEnvironments = subs.isEmpty ? nil : subs.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        c.environments = env

        rep.collections = [c]
        rep.unsupportedValues = ctx.unsupported
        return rep
    }
}
