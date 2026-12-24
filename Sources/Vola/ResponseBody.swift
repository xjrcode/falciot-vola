import Foundation
import SwiftUI
import AppKit
import WebKit
import PDFKit
import UniformTypeIdentifiers

// MARK: - Body decoding and classification

/// What kind of payload a response carries, from Content-Type first and the bytes second.
enum BodyKind: Equatable {
    case json, xml, html, yaml, image, pdf, text, binary

    var label: String {
        switch self {
        case .json: return "JSON"
        case .xml: return "XML"
        case .html: return "HTML"
        case .yaml: return "YAML"
        case .image: return L("Imagen")
        case .pdf: return "PDF"
        case .text: return L("Texto")
        case .binary: return L("Binario")
        }
    }

    /// Whether this kind can be filtered, and with what.
    var filterHint: String? {
        switch self {
        case .json: return L("Filtro jq, p. ej. .data[0].id  ·  o JSONPath: $.data[0].id")
        case .xml, .html: return L("Filtro XPath, p. ej. //item/title")
        default: return nil
        }
    }
}

extension StoredResponse {
    /// Media type without parameters, lowercased ("application/json").
    var mimeType: String {
        contentType.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
    }

    var kind: BodyKind {
        let m = mimeType
        if m.hasPrefix("image/") && !m.contains("svg") { return .image }
        if m == "application/pdf" { return .pdf }
        if m.contains("json") { return .json }
        if m.contains("html") { return .html }
        if m.contains("yaml") || m.contains("yml") { return .yaml }
        if m.contains("xml") { return .xml }
        // Sniff the first bytes when the server sends no or a generic type.
        let head = String(decoding: body.prefix(512), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = head.lowercased()
        if head.hasPrefix("{") || head.hasPrefix("[") { return .json }
        if lower.hasPrefix("<!doctype html") || lower.hasPrefix("<html") { return .html }
        if head.hasPrefix("<") { return .xml }
        if body.prefix(4) == Data("%PDF".utf8) { return .pdf }
        if NSImage(data: body.prefix(64 * 1024)) != nil && !m.hasPrefix("text/") { return .image }
        if m.hasPrefix("text/") || m.isEmpty || isMostlyText { return .text }
        return .binary
    }

    private var isMostlyText: Bool {
        let sample = body.prefix(4096)
        guard !sample.isEmpty else { return true }
        let control = sample.filter { $0 < 0x09 || ($0 > 0x0D && $0 < 0x20) }.count
        return control * 100 / sample.count < 2
    }

    /// The charset the server declared (header first, then an HTML/XML declaration in the first bytes).
    var declaredEncoding: String.Encoding? {
        func encoding(named name: String) -> String.Encoding? {
            let cf = CFStringConvertIANACharSetNameToEncoding(name.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")) as CFString)
            guard cf != kCFStringEncodingInvalidId else { return nil }
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        }
        if let r = contentType.range(of: "charset=", options: .caseInsensitive) {
            let name = contentType[r.upperBound...].split(separator: ";").first.map(String.init) ?? ""
            if let e = encoding(named: name) { return e }
        }
        let head = String(decoding: body.prefix(2048), as: UTF8.self)
        for pattern in [#"<meta[^>]+charset=["']?([A-Za-z0-9_\-:]+)"#, #"<\?xml[^>]+encoding=["']([A-Za-z0-9_\-:]+)"#] {
            if let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
               let m = re.firstMatch(in: head, range: NSRange(head.startIndex..., in: head)),
               let r = Range(m.range(at: 1), in: head), let e = encoding(named: String(head[r])) { return e }
        }
        return nil
    }

    /// The body as text in its real charset. Falls back to UTF-8, then Windows-1252, so a page served as
    /// ISO-8859-1 shows "catalán" instead of "catal�n".
    func decodedText(limit: Int = .max) -> String {
        let data = body.count > limit ? body.prefix(limit) : body
        if let e = declaredEncoding, let s = String(data: data, encoding: e) { return s }
        if let s = String(data: data, encoding: .utf8) { return s }
        if let s = String(data: data, encoding: .windowsCP1252) { return s }
        return String(decoding: data, as: UTF8.self)
    }

    /// Request headers as they were sent, recovered from the timeline ("> Name: value").
    var sentHeaders: [HeaderPair] {
        timeline.compactMap { line -> HeaderPair? in
            guard line.hasPrefix("> "), let c = line.dropFirst(2).firstIndex(of: ":") else { return nil }
            let rest = line.dropFirst(2)
            let name = String(rest[..<c])
            guard !name.contains(" ") else { return nil }      // the request line ("GET /path")
            return HeaderPair(name: name, value: String(rest[rest.index(after: c)...]).trimmingCharacters(in: .whitespaces))
        }
    }
}

// MARK: - Formatting

enum BodyFormatter {
    /// The most shown of a body that is not JSON nor plain text (`limit`).
    static let displayLimit = 2_000_000

    /// How much of a body of `kind` is shown: JSON and plain text whole, whatever their size (CodeBodyView.swift says
    /// how); markup and YAML, which go through a parser of the system or a page, and binary read as text, cut.
    static func limit(_ kind: BodyKind) -> Int { kind == .json || kind == .text ? .max : displayLimit }

    /// Whether what is shown of the body is cut.
    static func isCut(_ r: StoredResponse) -> Bool { r.body.count > displayLimit && r.body.count > limit(r.kind) }

    /// Whether the body is a copy an older version kept in the history (before 1.6.6), which wrote only its first 5 MB.
    /// The count alone would not tell: every page of an OData answer joined in one is smaller than what was received.
    static func isPartialCopy(_ r: StoredResponse) -> Bool { r.body.count == HistoryFiles.oldBodyLimit && r.bytesRead > r.body.count }

    /// "Source code": the body made readable for its type.
    static func source(_ r: StoredResponse) -> String {
        let text = shownText(r)
        switch r.kind {
        case .json:
            // Re-indented without parsing: numbers and escapes stay as the server sent them, and a body that is not
            // valid JSON (one that an older version kept only in part) still shows its structure.
            return indentJSON(text)
        case .xml:
            return prettyXML(text) ?? text
        default:
            return text
        }
    }

    /// The body as text, as much of it as is shown.
    static func shownText(_ r: StoredResponse) -> String { r.decodedText(limit: limit(r.kind)) }

    /// One value per line, two spaces per level, as `JSONValue.prettyJSON` writes it, but straight from the text:
    /// numbers and escapes stay as the server sent them, and text that stops half-way is indented up to there.
    static func indentJSON(_ text: String) -> String {
        let src = Array(text.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(src.count * 2)
        var depth = 0
        var i = 0
        func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 }
        func newline() {
            out.append(0x0A)
            for _ in 0..<depth { out.append(0x20); out.append(0x20) }
        }
        while i < src.count {
            let b = src[i]
            switch b {
            case 0x22:                                           // "string": copied whole
                let start = i
                i += 1
                while i < src.count, src[i] != 0x22 { i += src[i] == 0x5C ? 2 : 1 }
                i = min(src.count, i + 1)
                out.append(contentsOf: src[start..<i])
                continue
            case 0x7B, 0x5B:                                     // { [
                out.append(b)
                var j = i + 1
                while j < src.count, isSpace(src[j]) { j += 1 }
                if j < src.count, src[j] == b + 2 { out.append(src[j]); i = j + 1; continue }   // {} []
                depth += 1
                newline()
            case 0x7D, 0x5D:                                     // } ]
                depth = max(0, depth - 1)
                newline()
                out.append(b)
            case 0x2C: out.append(b); newline()                  // ,
            case 0x3A: out.append(b); out.append(0x20)           // :
            default: if !isSpace(b) { out.append(b) }
            }
            i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func prettyXML(_ text: String) -> String? {
        guard let doc = try? XMLDocument(xmlString: text, options: [.nodePreserveCDATA, .nodeLoadExternalEntitiesNever]) else { return nil }
        return doc.xmlString(options: [.nodePrettyPrint])
    }

    static func truncationNote(_ r: StoredResponse) -> String {
        isCut(r)
            ? String(format: L("\n\n… respuesta recortada (%@). Usa Guardar para verla entera."), formatBytes(max(r.bytesRead, r.body.count)))
            : ""
    }
}

// MARK: - Filters (jq, JSONPath, XPath)

enum ResponseFilter {
    /// jq shipped with macOS 15+ in /usr/bin, or installed with Homebrew.
    static let jqPath: String? = ["/usr/bin/jq", "/opt/homebrew/bin/jq", "/usr/local/bin/jq"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    enum Outcome: Equatable { case text(String), error(String) }

    static func apply(_ query: String, to r: StoredResponse) async -> Outcome {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        switch r.kind {
        case .json:
            if q.hasPrefix("$") {
                guard let json = try? OrderedJSON.parse(r.decodedText()) else { return .error(L("El cuerpo no es JSON válido")) }
                let found = JSONPath.query(json, q)
                return .text(found.count == 1 ? found[0].prettyJSON() : JSONValue.array(found).prettyJSON())
            }
            return await jq(q, input: r.body)
        case .xml, .html:
            return xpath(q, text: r.decodedText(), html: r.kind == .html)
        default:
            return .error(L("Este tipo de respuesta no se puede filtrar"))
        }
    }

    static func xpath(_ q: String, text: String, html: Bool) -> Outcome {
        // A response is somebody else's text: an external entity (`<!ENTITY e SYSTEM "file:///…">`) would put a local
        // file in what is shown and in what a filter returns. Measured: without this option a file entity is read.
        let opts: XMLNode.Options = html ? [.documentTidyHTML, .nodeLoadExternalEntitiesNever] : [.nodeLoadExternalEntitiesNever]
        do {
            let doc = try XMLDocument(xmlString: text, options: opts)
            let nodes = try doc.nodes(forXPath: q)
            if nodes.isEmpty { return .text(L("(sin resultados)")) }
            return .text(nodes.map { $0.kind == .element ? $0.xmlString(options: .nodePrettyPrint) : ($0.stringValue ?? "") }.joined(separator: "\n"))
        } catch {
            return .error(error.localizedDescription)
        }
    }

    /// Runs the system jq on the body. Input and output go through temporary files, so a large body
    /// can't deadlock on a full pipe. No thread waits for jq: the run ends when the process does
    /// (`terminationHandler`). jq is stopped after `timeout`, and at once when the task asking for it is
    /// cancelled (the filter field's next keystroke, a closed tab, a cancelled send), so no run outlives its use.
    /// The whole environment jq runs with.
    static func jqEnvironment(home: String) -> [String: String] {
        ["PATH": "/usr/bin:/bin", "HOME": home, "LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8"]
    }

    static func jq(_ program: String, input: Data, raw: Bool = false, timeout: Duration = .seconds(10)) async -> Outcome {
        guard let path = jqPath else {
            return .error(L("No se encuentra jq. Instálalo con «brew install jq» o usa JSONPath empezando por $."))
        }
        if Task.isCancelled { return .error(L("Cancelado")) }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("vola-jq-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        let p = Process()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let inURL = dir.appendingPathComponent("in.json"), outURL = dir.appendingPathComponent("out"), errURL = dir.appendingPathComponent("err")
            try input.write(to: inURL)
            fm.createFile(atPath: outURL.path, contents: nil); fm.createFile(atPath: errURL.path, contents: nil)
            p.executableURL = URL(fileURLWithPath: path)
            // A leading space keeps a program that starts with "-" from being read as an option.
            // `raw` (-r): strings without quotes, what a value pasted into another request needs.
            p.arguments = (raw ? ["-r"] : []) + [program.hasPrefix("-") ? " " + program : program, inURL.path]
            p.standardOutput = try FileHandle(forWritingTo: outURL)
            p.standardError = try FileHandle(forWritingTo: errURL)
            p.standardInput = FileHandle.nullDevice
            // Not the app's environment: a filter pasted from elsewhere could print it (`env`, `$ENV`). HOME is
            // the run's own folder, so no `~/.jq` module or startup file is read either.
            p.environment = jqEnvironment(home: dir.path)
            let (exited, ended) = AsyncStream<Void>.makeStream()
            p.terminationHandler = { _ in ended.finish() }
            try p.run()
            let timer = Task { try? await Task.sleep(for: timeout); if !Task.isCancelled { p.terminate() } }
            await withTaskCancellationHandler {
                for await _ in exited {}
            } onCancel: {
                p.terminate()
            }
            timer.cancel()
            if Task.isCancelled { return .error(L("Cancelado")) }
            let out = (try? String(contentsOf: outURL, encoding: .utf8)) ?? ""
            let err = (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
            if p.terminationReason == .uncaughtSignal { return .error(L("jq tardó demasiado y se ha detenido")) }
            if p.terminationStatus != 0 { return .error(err.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return .text(out.trimmingCharacters(in: .newlines))
        } catch {
            return .error(error.localizedDescription)
        }
    }
}

// MARK: - Export

/// Called from buttons and menus: the save panel and the pasteboard belong to the main thread.
@MainActor
enum ResponseExport {
    /// Body bytes exactly as received.
    static func saveBody(_ r: StoredResponse) {
        let ext = UTType(mimeType: r.mimeType)?.preferredFilenameExtension ?? "txt"
        save(r.body, name: L("respuesta"), ext: ext)
    }

    /// Body formatted for reading (pretty JSON / XML).
    static func saveFormatted(_ r: StoredResponse) {
        let ext = UTType(mimeType: r.mimeType)?.preferredFilenameExtension ?? "txt"
        save(Data(BodyFormatter.source(r).utf8), name: L("respuesta"), ext: ext)
    }

    /// "Export HTTP debug": the whole exchange as text.
    static func httpDebug(_ r: StoredResponse) -> String {
        var s = r.timeline.joined(separator: "\n")
        if !r.body.isEmpty { s += "\n\n" + BodyFormatter.shownText(r) + BodyFormatter.truncationNote(r) }
        return s
    }

    static func saveHTTPDebug(_ r: StoredResponse) {
        save(Data(httpDebug(r).utf8), name: "http-debug", ext: "txt")
    }

    /// One HAR 1.2 entry with the request and the response.
    static func har(_ r: StoredResponse) -> Data {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let started = r.date.addingTimeInterval(-r.elapsedMs / 1000)
        let comps = URLComponents(string: r.url)
        let isText = ([.json, .xml, .html, .yaml, .text] as [BodyKind]).contains(r.kind)
        var content: [String: Any] = ["size": r.body.count, "mimeType": r.contentType]
        if isText { content["text"] = r.decodedText() } else { content["text"] = r.body.base64EncodedString(); content["encoding"] = "base64" }
        let headers: ([HeaderPair]) -> [[String: String]] = { $0.map { ["name": $0.name, "value": $0.value] } }
        let version = AppInfo.httpVersionLabel(r.httpVersion)
        let entry: [String: Any] = [
            "startedDateTime": iso.string(from: started),
            "time": r.elapsedMs,
            "request": [
                "method": r.method, "url": r.url, "httpVersion": version,
                "headers": headers(r.sentHeaders),
                "queryString": (comps?.queryItems ?? []).map { ["name": $0.name, "value": $0.value ?? ""] },
                "cookies": [], "headersSize": -1, "bodySize": -1,
            ] as [String: Any],
            "response": [
                "status": r.statusCode, "statusText": r.statusMessage, "httpVersion": version,
                "headers": headers(r.headers), "cookies": [], "content": content,
                "redirectURL": r.headers.first { $0.name.lowercased() == "location" }?.value ?? "",
                "headersSize": -1, "bodySize": r.body.count,
            ] as [String: Any],
            "cache": [:] as [String: Any],
            "timings": ["send": 0, "wait": r.elapsedMs, "receive": 0],
        ]
        let har: [String: Any] = ["log": ["version": "1.2", "creator": ["name": "Vola", "version": AppInfo.version], "entries": [entry]]]
        return (try? JSONSerialization.data(withJSONObject: har, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    static func saveHAR(_ r: StoredResponse) { save(har(r), name: L("respuesta"), ext: "har") }

    /// Response headers as text: the status line (when there is one), then "Name: value" per line.
    static func rawHeaders(_ r: StoredResponse) -> String {
        var lines: [String] = []
        if r.statusCode > 0 {
            lines.append("\(AppInfo.httpVersionLabel(r.httpVersion)) \(r.statusCode) \(r.statusMessage)".trimmingCharacters(in: .whitespaces))
        }
        lines += r.headers.map { "\($0.name): \($0.value)" }
        return lines.joined(separator: "\n")
    }

    static func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    /// Bytes the Utilities window decoded.
    static func saveBytes(_ d: Data, ext: String) { save(d, name: L("resultado"), ext: ext) }

    private static func save(_ data: Data, name: String, ext: String) {
        let p = NSSavePanel()
        p.nameFieldStringValue = name + "." + ext
        // Without a content type the panel drops extensions it does not know (".har") when the name is retyped.
        if let t = UTType(filenameExtension: ext) { p.allowedContentTypes = [t] }
        p.allowsOtherFileTypes = true
        p.isExtensionHidden = false
        p.canCreateDirectories = true
        if p.runModal() == .OK, let u = p.url {
            do { try data.write(to: u) } catch { NSAlert(error: error).runModal() }
        }
    }
}

// MARK: - Visual preview views

/// Renders HTML like a browser would, relative links resolved against the response URL.
/// JavaScript is off and clicks open in the default browser, so a preview never runs code or navigates away.
struct HTMLPreview: NSViewRepresentable {
    let html: String
    let baseURL: URL?
    /// The find bar's hold on the page (ResponseFindPanes.swift): told when a load ends.
    var finder: PageFindController? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        context.coordinator.finder = finder
        context.coordinator.loaded = html
        context.coordinator.expectsLoad = true
        finder?.began(web)
        web.loadHTMLString(html, baseURL: baseURL)
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        context.coordinator.finder = finder
        guard context.coordinator.loaded != html else { return }
        context.coordinator.loaded = html
        context.coordinator.expectsLoad = true
        finder?.began(web)
        web.loadHTMLString(html, baseURL: baseURL)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded = ""
        /// Set right before the response is loaded: that one navigation is the only one the preview performs.
        var expectsLoad = false
        var finder: PageFindController?

        // The find bar reads the page once its document is parsed, without waiting for its images; a load that
        // ends or fails is told too.
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { finder?.committed(webView) }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finder?.finished(webView) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finder?.failed(webView) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finder?.failed(webView) }

        /// The response is content from a server, so the preview only shows it: a clicked link opens in the
        /// browser if it is a web or mail address (never `file:` or another app's scheme), and the page cannot
        /// take the view anywhere else by itself (`meta refresh`, frames).
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            if navigationAction.navigationType == .linkActivated {
                if let u = navigationAction.request.url, ["http", "https", "mailto"].contains(u.scheme?.lowercased() ?? "") {
                    NSWorkspace.shared.open(u)
                }
                return .cancel
            }
            if expectsLoad, navigationAction.targetFrame?.isMainFrame == true {
                expectsLoad = false
                return .allow
            }
            return .cancel
        }
    }
}

struct PDFPreview: NSViewRepresentable {
    let data: Data
    /// The find bar's hold on the view (ResponseFindPanes.swift): told when a document is shown.
    var finder: PDFFindController? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PDFView {
        let v = PDFView(); v.autoScales = true
        show(data, in: v, context.coordinator)
        return v
    }

    func updateNSView(_ v: PDFView, context: Context) {
        if context.coordinator.shown != data { show(data, in: v, context.coordinator) }
    }

    private func show(_ data: Data, in v: PDFView, _ coordinator: Coordinator) {
        coordinator.shown = data
        v.document = PDFDocument(data: data)
        // After this update pass: the find bar's state is read by the view being updated.
        DispatchQueue.main.async { [finder, weak v] in
            if let v { finder?.attached(v) }
        }
    }

    /// The bytes on screen, so an update with the same ones costs a comparison and not the document written out again.
    @MainActor final class Coordinator { var shown: Data? }
}
