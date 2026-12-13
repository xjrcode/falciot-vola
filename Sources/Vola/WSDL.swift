import Foundation

/// WSDL 1.1 service descriptions (SOAP 1.1 and 1.2 bindings) as one collection: one POST per operation of each SOAP
/// port, to the port's address, with a skeleton envelope built from the XML Schema in `types` (`?` where a value goes)
/// and the Content-Type / SOAPAction its SOAP version needs. With more than one SOAP port each port is a folder.
///
/// The text is untrusted: a document with a DTD (`<!DOCTYPE`, `<!ENTITY`) is refused before it is parsed, and it is
/// parsed with external entities never loaded, as response XML is (MECHANICS.md › Safety rules). Imported schemas
/// and WSDL imports (`schemaLocation`, `location`) are never fetched; they are counted in the report.
enum WSDL {
    static let wsdlNS = "http://schemas.xmlsoap.org/wsdl/"
    static let wsdl2NS = "http://www.w3.org/ns/wsdl"
    static let soap11NS = "http://schemas.xmlsoap.org/wsdl/soap/"
    static let soap12NS = "http://schemas.xmlsoap.org/wsdl/soap12/"
    static let xsdNS = "http://www.w3.org/2001/XMLSchema"
    static let envelope11 = "http://schemas.xmlsoap.org/soap/envelope/"
    static let envelope12 = "http://www.w3.org/2003/05/soap-envelope"
    /// Elements one envelope holds at most, and how deep the schema is followed.
    static let elementBudget = 2000
    static let maxDepth = 12

    private struct QName: Hashable { var ns: String; var local: String }

    private static func elements(_ e: XMLElement, _ local: String? = nil, _ ns: String? = nil) -> [XMLElement] {
        (e.children ?? []).compactMap { $0 as? XMLElement }.filter { c in
            (local == nil || c.localName == local) && (ns == nil || c.uri == ns)
        }
    }

    private static func attr(_ e: XMLElement, _ name: String) -> String? { e.attribute(forName: name)?.stringValue }

    /// The namespace a prefix stands for where `e` is, looking up through its ancestors.
    private static func namespace(prefix: String, at e: XMLElement) -> String {
        var cur: XMLNode? = e
        while let node = cur {
            if let el = node as? XMLElement {
                for n in el.namespaces ?? [] where (n.name ?? "") == prefix { return n.stringValue ?? "" }
            }
            cur = node.parent
        }
        return prefix == "xml" ? "http://www.w3.org/XML/1998/namespace" : ""
    }

    private static func qname(_ value: String?, at e: XMLElement) -> QName? {
        guard let v = value?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { return nil }
        if let colon = v.firstIndex(of: ":") {
            return QName(ns: namespace(prefix: String(v[..<colon]), at: e), local: String(v[v.index(after: colon)...]))
        }
        return QName(ns: namespace(prefix: "", at: e), local: v)
    }

    private static func schema(of e: XMLElement) -> XMLElement? {
        var cur = e.parent
        while let node = cur {
            if let el = node as? XMLElement, el.localName == "schema", el.uri == xsdNS { return el }
            cur = node.parent
        }
        return nil
    }

    /// Refuses a DTD: WSDL never needs one, and a DTD is where external entities and entity expansion live.
    static func checkNoDTD(_ text: String) throws {
        let upper = text.uppercased()
        if upper.contains("<!DOCTYPE") || upper.contains("<!ENTITY") {
            throw RenderError(message: L("El XML declara un DTD (<!DOCTYPE> o <!ENTITY>) y no se importa: un WSDL no lo necesita."))
        }
    }

    // MARK: schema

    private struct Schemas {
        var elements: [QName: XMLElement] = [:]
        var complexTypes: [QName: XMLElement] = [:]
        var simpleTypes: Set<QName> = []
    }

    /// Builds the skeleton XML of elements; collects the namespaces it uses (namespace → prefix).
    private struct Writer {
        let schemas: Schemas
        var prefixes: [String: String] = [:]
        var budget = WSDL.elementBudget

        mutating func prefix(_ ns: String) -> String {
            if ns.isEmpty { return "" }
            if let p = prefixes[ns] { return p + ":" }
            let p = "ns\(prefixes.count + 1)"
            prefixes[ns] = p
            return p + ":"
        }

        /// One element declaration (global or local) with its content.
        mutating func element(_ decl: XMLElement, indent: String, depth: Int, stack: [QName]) -> String {
            budget -= 1
            guard budget > 0, depth <= WSDL.maxDepth else { return "" }
            if let ref = WSDL.qname(WSDL.attr(decl, "ref"), at: decl) {
                guard let global = schemas.elements[ref] else { return "" }
                return element(global, indent: indent, depth: depth + 1, stack: stack)
            }
            guard let name = WSDL.attr(decl, "name") else { return "" }
            let sch = WSDL.schema(of: decl)
            let target = sch.flatMap { WSDL.attr($0, "targetNamespace") } ?? ""
            let isGlobal = (decl.parent as? XMLElement)?.localName == "schema"
            let qualified = isGlobal || WSDL.attr(decl, "form") == "qualified"
                || (WSDL.attr(decl, "form") == nil && sch.flatMap { WSDL.attr($0, "elementFormDefault") } == "qualified")
            let tag = (qualified ? prefix(target) : "") + name
            var inner: String?
            if let inline = WSDL.elements(decl, "complexType", WSDL.xsdNS).first {
                inner = content(inline, indent: indent + "   ", depth: depth + 1, stack: stack)
            } else if let type = WSDL.qname(WSDL.attr(decl, "type"), at: decl), let ct = schemas.complexTypes[type] {
                inner = stack.contains(type) ? "" : content(ct, indent: indent + "   ", depth: depth + 1, stack: stack + [type])
            }
            guard let body = inner else { return "\(indent)<\(tag)>?</\(tag)>" }
            return body.isEmpty ? "\(indent)<\(tag)/>" : "\(indent)<\(tag)>\n\(body)\n\(indent)</\(tag)>"
        }

        /// The child elements of a complex type: its model group, and for an extension the base type's first.
        mutating func content(_ type: XMLElement, indent: String, depth: Int, stack: [QName]) -> String {
            guard budget > 0, depth <= WSDL.maxDepth else { return "" }
            var parts: [String] = []
            for child in WSDL.elements(type) where child.uri == WSDL.xsdNS {
                switch child.localName ?? "" {
                case "sequence", "all", "choice":
                    parts.append(group(child, indent: indent, depth: depth, stack: stack))
                case "complexContent":
                    for ext in WSDL.elements(child) where ext.uri == WSDL.xsdNS && (ext.localName == "extension" || ext.localName == "restriction") {
                        if ext.localName == "extension", let base = WSDL.qname(WSDL.attr(ext, "base"), at: ext), let bt = schemas.complexTypes[base], !stack.contains(base) {
                            parts.append(content(bt, indent: indent, depth: depth + 1, stack: stack + [base]))
                        }
                        parts.append(content(ext, indent: indent, depth: depth + 1, stack: stack))
                    }
                default: break
                }
            }
            return parts.filter { !$0.isEmpty }.joined(separator: "\n")
        }

        /// A sequence or `all` (every particle) or a choice (its first particle); nested groups are followed.
        mutating func group(_ g: XMLElement, indent: String, depth: Int, stack: [QName]) -> String {
            guard budget > 0, depth <= WSDL.maxDepth else { return "" }
            let particles = WSDL.elements(g).filter { $0.uri == WSDL.xsdNS && ["element", "sequence", "choice", "all"].contains($0.localName ?? "") }
            var parts: [String] = []
            for p in g.localName == "choice" ? Array(particles.prefix(1)) : particles {
                if p.localName == "element" { parts.append(element(p, indent: indent, depth: depth, stack: stack)) }
                else { parts.append(group(p, indent: indent, depth: depth + 1, stack: stack)) }
            }
            return parts.filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }

    // MARK: import

    static func importDocument(_ text: String, name: String?) throws -> Importer.Report {
        try checkNoDTD(text)
        let doc: XMLDocument
        do { doc = try XMLDocument(xmlString: text, options: [.nodeLoadExternalEntitiesNever]) }
        catch { throw RenderError(message: L("El XML no se puede leer: ") + error.localizedDescription) }
        guard let root = doc.rootElement() else { throw RenderError(message: L("El XML no es una descripción WSDL 1.1.")) }
        if root.uri == wsdl2NS { throw RenderError(message: L("WSDL 2.0 no se puede importar; solo WSDL 1.1.")) }
        guard root.localName == "definitions", root.uri == wsdlNS else {
            throw RenderError(message: L("El XML no es una descripción WSDL 1.1."))
        }
        var rep = Importer.Report()
        let targetNS = attr(root, "targetNamespace") ?? ""

        // Imports are never fetched: counted.
        rep.skippedRefs += elements(root, "import", wsdlNS).count
        var schemas = Schemas()
        for types in elements(root, "types", wsdlNS) {
            for sch in elements(types, "schema", xsdNS) {
                let tns = attr(sch, "targetNamespace") ?? ""
                for imp in elements(sch).filter({ $0.uri == xsdNS && ($0.localName == "import" || $0.localName == "include" || $0.localName == "redefine") }) {
                    if attr(imp, "schemaLocation") != nil { rep.skippedRefs += 1 }
                }
                for e in elements(sch, "element", xsdNS) { if let n = attr(e, "name") { schemas.elements[QName(ns: tns, local: n)] = e } }
                for e in elements(sch, "complexType", xsdNS) { if let n = attr(e, "name") { schemas.complexTypes[QName(ns: tns, local: n)] = e } }
                for e in elements(sch, "simpleType", xsdNS) { if let n = attr(e, "name") { schemas.simpleTypes.insert(QName(ns: tns, local: n)) } }
            }
        }

        // Messages and port types, by local name (one WSDL file has one target namespace).
        var messages: [String: [XMLElement]] = [:]
        for m in elements(root, "message", wsdlNS) { if let n = attr(m, "name") { messages[n] = elements(m, "part", wsdlNS) } }
        var operationsOf: [String: [XMLElement]] = [:]
        for pt in elements(root, "portType", wsdlNS) { if let n = attr(pt, "name") { operationsOf[n] = elements(pt, "operation", wsdlNS) } }
        var bindings: [String: XMLElement] = [:]
        for b in elements(root, "binding", wsdlNS) { if let n = attr(b, "name") { bindings[n] = b } }

        struct Port { var label: String; var address: String; var binding: XMLElement; var soap12: Bool }
        var ports: [Port] = []
        for service in elements(root, "service", wsdlNS) {
            for port in elements(service, "port", wsdlNS) {
                guard let bq = qname(attr(port, "binding"), at: port), let binding = bindings[bq.local] else { continue }
                let address11 = elements(port, "address", soap11NS).first, address12 = elements(port, "address", soap12NS).first
                let soap12 = elements(binding, "binding", soap12NS).first != nil
                guard soap12 || elements(binding, "binding", soap11NS).first != nil else { continue }     // HTTP bindings are not SOAP
                let address = (address12 ?? address11).flatMap { attr($0, "location") } ?? ""
                ports.append(Port(label: "\(attr(service, "name") ?? "") · \(attr(port, "name") ?? "")", address: address, binding: binding, soap12: soap12))
            }
        }
        guard !ports.isEmpty else { throw RenderError(message: L("El WSDL no tiene ningún puerto SOAP 1.1 ni 1.2.")) }

        var c = CollectionFile()
        let docName = attr(root, "name") ?? elements(root, "service", wsdlNS).first.flatMap { attr($0, "name") } ?? ""
        c.name = !docName.isEmpty ? docName : (name?.isEmpty == false ? name! : "WSDL")
        c.meta = Meta.new("wrk")

        var items: [Item] = []
        for (pi, port) in ports.enumerated() {
            let soapNS = port.soap12 ? soap12NS : soap11NS
            let bindingStyle = elements(port.binding, "binding", soapNS).first.flatMap { attr($0, "style") } ?? "document"
            let portType = qname(attr(port.binding, "type"), at: port.binding)?.local ?? ""
            var requests: [Item] = []
            for (oi, bop) in elements(port.binding, "operation", wsdlNS).enumerated() where rep.requests < ImportLimits.maxRequests {
                guard let opName = attr(bop, "name") else { continue }
                let soapOp = elements(bop, "operation", soapNS).first
                let action = soapOp.flatMap { attr($0, "soapAction") } ?? ""
                let style = soapOp.flatMap { attr($0, "style") } ?? bindingStyle
                let soapBody = elements(bop, "input", wsdlNS).first.flatMap { elements($0, "body", soapNS).first }
                let abstract = operationsOf[portType]?.first { attr($0, "name") == opName }
                let inputMessage = abstract.flatMap { elements($0, "input", wsdlNS).first }.flatMap { qname(attr($0, "message"), at: $0)?.local }
                var parts = inputMessage.flatMap { messages[$0] } ?? []
                if let only = soapBody.flatMap({ attr($0, "parts") }) {
                    let names = Set(only.split(separator: " ").map(String.init))
                    parts = parts.filter { names.contains(attr($0, "name") ?? "") }
                }

                var w = Writer(schemas: schemas)
                let envPrefix = "soapenv"
                var body: [String] = []
                if style == "rpc" {
                    let ns = soapBody.flatMap { attr($0, "namespace") } ?? targetNS
                    let wrapper = w.prefix(ns) + opName
                    var inner: [String] = []
                    for part in parts {
                        let pn = attr(part, "name") ?? "part"
                        if let eq = qname(attr(part, "element"), at: part), let decl = schemas.elements[eq] {
                            inner.append(w.element(decl, indent: "            ", depth: 0, stack: []))
                        } else if let tq = qname(attr(part, "type"), at: part), let ct = schemas.complexTypes[tq] {
                            let content = w.content(ct, indent: "               ", depth: 0, stack: [tq])
                            inner.append(content.isEmpty ? "            <\(pn)/>" : "            <\(pn)>\n\(content)\n            </\(pn)>")
                        } else {
                            inner.append("            <\(pn)>?</\(pn)>")
                        }
                    }
                    body.append(inner.isEmpty ? "         <\(wrapper)/>" : "         <\(wrapper)>\n" + inner.joined(separator: "\n") + "\n         </\(wrapper)>")
                } else {
                    for part in parts {
                        if let eq = qname(attr(part, "element"), at: part), let decl = schemas.elements[eq] {
                            body.append(w.element(decl, indent: "         ", depth: 0, stack: []))
                        } else if let pn = attr(part, "name") {
                            body.append("         <\(pn)>?</\(pn)>")
                        }
                    }
                }
                let declarations = w.prefixes.sorted { $0.value < $1.value }.map { " xmlns:\($0.value)=\"\(xmlEscape($0.key))\"" }.joined()
                let envelope = """
                <\(envPrefix):Envelope xmlns:\(envPrefix)="\(port.soap12 ? envelope12 : envelope11)"\(declarations)>
                   <\(envPrefix):Header/>
                   <\(envPrefix):Body>
                \(body.filter { !$0.isEmpty }.joined(separator: "\n"))
                   </\(envPrefix):Body>
                </\(envPrefix):Envelope>
                """

                var r = Request()
                r.name = opName
                r.meta = Meta.new("req"); r.meta.sortKey = Num(Double(oi))
                let docText = abstract.flatMap { elements($0, "documentation", wsdlNS).first?.stringValue }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !docText.isEmpty { r.meta.description = docText }
                r.method = "POST"
                r.url = ImportText.literal(port.address)
                if port.soap12 {
                    let ct = "application/soap+xml; charset=utf-8" + (action.isEmpty ? "" : "; action=\"\(action)\"")
                    r.headers = [KV(name: "Content-Type", value: ImportText.literal(ct))]
                    r.body = RequestBody(mimeType: "application/soap+xml", text: ImportText.literal(envelope))
                } else {
                    r.headers = [KV(name: "Content-Type", value: "text/xml; charset=utf-8"), KV(name: "SOAPAction", value: ImportText.literal("\"\(action)\""))]
                    r.body = RequestBody(mimeType: "text/xml", text: ImportText.literal(envelope))
                }
                r.authentication = .object([])
                requests.append(.request(r))
                rep.requests += 1
            }
            if ports.count == 1 {
                items = requests
            } else {
                var f = Folder(); f.name = port.label; f.meta = Meta.new("fld"); f.meta.sortKey = Num(Double(pi)); f.children = requests
                items.append(.folder(f)); rep.folders += 1
            }
        }
        c.collection = items
        rep.collections = [c]
        return rep
    }

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
    }
}
