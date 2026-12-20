import Foundation

/// "Import from a URL" (OpenAPI · Swagger): what counts as an address, the servers of a document resolved against
/// the address it came from, and a real download from a loopback server started here (one document without servers,
/// one answer 404). Invented data; nothing leaves this Mac.
enum SelfTestImportURL {
    struct Result: Sendable { let ok: Bool; let what: String }

    static func run() async -> [Result] {
        var results: [Result] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: what)) }

        check(Importer.documentURL("https://api.example.test/openapi.json")?.host == "api.example.test"
              && Importer.documentURL("  api.example.test/v3/api-docs ")?.absoluteString == "https://api.example.test/v3/api-docs"
              && Importer.documentURL("http://127.0.0.1:8080/docs-json")?.port == 8080,
              "import URL: http and https addresses, https when no scheme is typed")
        check(Importer.documentURL("") == nil && Importer.documentURL("ftp://example.test/a") == nil
              && Importer.documentURL("file:///etc/hosts") == nil && Importer.documentURL("https://") == nil
              && Importer.documentURL("two words") == nil,
              "import URL: nothing that is not http or https with a host")

        let from = URL(string: "https://api.example.test/shop/docs/openapi.json")!
        func baseURL(_ json: String, _ url: URL?) -> String {
            guard let rep = try? Importer.fromText(json, name: "t", documentURL: url) else { return "<not imported>" }
            return rep.collections.first?.environments?.data?["base_url"]?.string ?? "<none>"
        }
        let paths = #""paths":{"/items":{"get":{"responses":{"200":{"description":"ok"}}}}}"#
        let head = #"{"openapi":"3.0.3","info":{"title":"Shop","version":"1"},"#
        check(baseURL(head + #""servers":[{"url":"/shop/api"}],"# + paths + "}", from) == "https://api.example.test/shop/api",
              "import URL: a server written as a path is the address's (\(baseURL(head + #""servers":[{"url":"/shop/api"}],"# + paths + "}", from)))")
        check(baseURL(head + paths + "}", from) == "https://api.example.test",
              "import URL: a document without servers uses the address's (\(baseURL(head + paths + "}", from)))")
        check(baseURL(head + #""servers":[{"url":"https://other.example.test/v2/"}],"# + paths + "}", from) == "https://other.example.test/v2",
              "import URL: a server with its own host is kept")
        check(baseURL(head + #""servers":[{"url":"/shop/api"}],"# + paths + "}", nil) == "/shop/api",
              "import URL: from a file a relative server stays as written")
        let nest = URL(string: "https://api.example.test/shop/api/docs-json")!
        check(baseURL(head + #""servers":[],"# + paths.replacingOccurrences(of: "/items", with: "/api/v1/items") + "}", nest)
              == "https://api.example.test/shop", "import URL: NestJS keeps the gateway prefix once")
        let mixed = head + #""servers":[],"paths":{"/health":{"get":{"responses":{"200":{"description":"ok"}}}},"/api/v1/items":{"get":{"responses":{"200":{"description":"ok"}}}}}}"#
        check(baseURL(mixed, nest) == "https://api.example.test/shop",
              "import URL: NestJS keeps the gateway prefix with a route outside /api too (\(baseURL(mixed, nest)))")
        check(baseURL(head + #""servers":[],"# + paths + "}", from) == "https://api.example.test",
              "import URL: an empty server list uses the address's root (\(baseURL(head + #""servers":[],"# + paths + "}", from)))")
        let swagger = #"{"swagger":"2.0","info":{"title":"Shop","version":"1"},"basePath":"/v1","# + paths + "}"
        check(baseURL(swagger, from) == "https://api.example.test/v1", "import URL: Swagger 2 without a host uses the address's (\(baseURL(swagger, from)))")

        // A real download, from a loopback server.
        let spec = head + paths + "}"
        guard let server = LoopbackHTTP.start(document: spec) else {
            check(false, "import URL: start a loopback server")
            return results
        }
        defer { server.stop() }
        let good = URL(string: "http://127.0.0.1:\(server.port)/docs/openapi.json")!
        do {
            let text = try await Importer.download(good)
            let rep = try Importer.fromText(text, name: good.host, documentURL: good)
            let base = rep.collections.first?.environments?.data?["base_url"]?.string ?? ""
            check(rep.requests == 1 && rep.collections.first?.name == "Shop" && base == "http://127.0.0.1:\(server.port)",
                  "import URL: a downloaded document imports, its server the one it came from (\(rep.requests) requests, \(base))")
        } catch {
            check(false, "import URL: download from the loopback server (\(error.localizedDescription))")
        }
        do {
            _ = try await Importer.download(URL(string: "http://127.0.0.1:\(server.port)/missing")!)
            check(false, "import URL: a 404 is an error")
        } catch {
            check(error.localizedDescription.contains("404"), "import URL: a 404 is an error that says so (\(error.localizedDescription))")
        }
        return results
    }
}

/// A one-document HTTP server on 127.0.0.1 for the tests of "Import from a URL": any path but `/missing` answers the
/// document, which a test can change (`serve`); it counts the requests it answered.
final class LoopbackHTTP: @unchecked Sendable {   // the document and the count behind `lock`
    let fd: Int32
    let port: Int
    private let lock = NSLock()
    private var body: [UInt8] = []
    private var answered = 0
    private init(fd: Int32, port: Int) { self.fd = fd; self.port = port }

    /// The document the next requests get.
    func serve(_ document: String) { lock.withLock { body = Array(document.utf8) } }
    /// Requests answered so far.
    var requests: Int { lock.withLock { answered } }

    static func start(document: String) -> LoopbackHTTP? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        guard bound == 0, named == 0, listen(fd, 8) == 0 else { close(fd); return nil }
        let server = LoopbackHTTP(fd: fd, port: Int(UInt16(bigEndian: addr.sin_port)))
        server.serve(document)
        Thread.detachNewThread {
            while true {
                let client = accept(fd, nil, nil)
                guard client >= 0 else { return }
                var buf = [UInt8](repeating: 0, count: 8192)
                let n = read(client, &buf, buf.count)
                let request = n > 0 ? String(decoding: buf[0..<n], as: UTF8.self) : ""
                let missing = request.hasPrefix("GET /missing")
                let body = server.lock.withLock { server.answered += 1; return server.body }
                let payload = missing ? Array("not found".utf8) : body
                let status = missing ? "404 Not Found" : "200 OK"
                let type = missing ? "text/plain" : "application/json"
                let headers = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
                let out = Array(headers.utf8) + payload
                _ = out.withUnsafeBytes { write(client, $0.baseAddress, out.count) }
                close(client)
            }
        }
        return server
    }

    func stop() { close(fd) }
}
