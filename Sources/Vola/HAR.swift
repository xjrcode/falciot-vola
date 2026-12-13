import Foundation

/// HTTP Archive 1.2 (the `.har` files browsers export) as one collection.
///
/// One request per entry, in entry order, in one folder per host (host:port when the port is not the scheme's
/// default); pages are not used, because the entries of one page usually reach several hosts and a request is found
/// by where it goes. Method, URL (its query as parameters), headers and the request body (text, form parameters or
/// multipart parts) are kept; responses are not imported. HTTP/2 pseudo-headers, hop-by-hop headers, `Host`,
/// `Content-Length` and `Accept-Encoding` are left out (the sender sets them). The credentials a recording carries
/// (cookies, `Authorization`, credential-looking headers and parameters) go to the secret places (`CredentialSink`).
enum HAR {
    static func isArchive(_ j: JSONValue) -> Bool {
        guard case .object? = j["log"], case .array? = j["log"]?["entries"] else { return false }
        return true
    }

    static let droppedHeaders: Set<String> = ["host", "connection", "keep-alive", "proxy-connection", "transfer-encoding", "upgrade",
                                              "te", "trailer", "content-length", "accept-encoding"]

    private static func pairs(_ v: JSONValue?) -> [KV] {
        v?.arrayValue.compactMap { x -> KV? in
            guard let n = x["name"]?.string, !n.isEmpty else { return nil }
            return KV(name: n, value: x["value"]?.string ?? "")
        } ?? []
    }

    static func importArchive(_ j: JSONValue, name: String?) -> Importer.Report {
        var rep = Importer.Report()
        var sink = CredentialSink()
        var c = CollectionFile()
        c.name = (name?.isEmpty == false ? name! : "HAR")
        c.meta = Meta.new("wrk")
        if let creator = j["log"]?["creator"]?["name"]?.string, !creator.isEmpty {
            c.meta?.description = creator + (j["log"]?["creator"]?["version"]?.string.map { " " + $0 } ?? "")
        }
        var folders: [Folder] = []
        var order = 0
        for entry in j["log"]?["entries"]?.arrayValue ?? [] {
            guard let q = entry["request"], let rawURL = q["url"]?.string, !rawURL.isEmpty, rep.requests < ImportLimits.maxRequests else {
                rep.skippedEntries += 1; continue
            }
            let (host, label) = ImportText.host(rawURL)
            var r = Request()
            r.method = (q["method"]?.string ?? "GET").uppercased()
            r.meta = Meta.new("req"); r.meta.sortKey = Num(Double(order)); order += 1
            r.name = r.method + " " + ImportText.path(rawURL)

            // URL and query: the archive's queryString when it has one (already decoded), else the URL's own.
            let (base, fromURL) = ImportText.splitURL(rawURL)
            let listed = pairs(q["queryString"])
            let query = sink.take(params: listed.isEmpty ? fromURL : listed)
            r.url = ImportText.literal(base)
            r.parameters = query.isEmpty ? nil : query

            // Body
            var multipart = false
            if let post = q["postData"], case .object = post {
                let mime = (post["mimeType"]?.string ?? "").split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
                let params = post["params"]?.arrayValue ?? []
                if mime == "multipart/form-data" || (mime == "application/x-www-form-urlencoded" && !params.isEmpty) {
                    multipart = mime == "multipart/form-data"
                    var list: [KV] = params.compactMap { p in
                        guard let n = p["name"]?.string else { return nil }
                        var kv = KV(name: n, value: p["value"]?.string ?? "")
                        if multipart, let f = p["fileName"]?.string, !f.isEmpty { kv.type = "file"; kv.fileName = f; kv.value = "" }
                        return kv
                    }
                    if list.isEmpty, mime == "application/x-www-form-urlencoded" { list = ImportText.formPairs(post["text"]?.string ?? "") }
                    list = sink.take(params: list)
                    r.body = RequestBody(mimeType: mime, params: list)
                } else if mime == "application/x-www-form-urlencoded", let t = post["text"]?.string, !t.isEmpty {
                    let list = sink.take(params: ImportText.formPairs(t))
                    r.body = RequestBody(mimeType: mime, params: list)
                } else if let t = post["text"]?.string, !t.isEmpty {
                    r.body = RequestBody(mimeType: mime.isEmpty ? "text/plain" : mime, text: ImportText.literal(t))
                }
            }

            // Headers: credentials out, transport headers out; a multipart body gets the sender's own boundary.
            var headers = pairs(q["headers"]).filter { h in
                let n = h.name.lowercased()
                if n.hasPrefix(":") || droppedHeaders.contains(n) { return false }
                if multipart && n == "content-type" { return false }
                return true
            }
            for ck in q["cookies"]?.arrayValue ?? [] {
                if let k = ck["name"]?.string, !k.isEmpty { sink.addCookie(k, ck["value"]?.string ?? "", host: host) }
            }
            let taken = sink.take(headers: headers, host: host)
            headers = taken.headers
            r.headers = headers.isEmpty ? nil : headers
            r.authentication = taken.auth ?? .object([])

            rep.requests += 1
            let folderName = label.isEmpty ? L("Otros") : label
            if let i = folders.firstIndex(where: { $0.name == folderName }) {
                folders[i].children = (folders[i].children ?? []) + [.request(r)]
            } else {
                var f = Folder(); f.name = folderName; f.meta = Meta.new("fld"); f.meta.sortKey = Num(Double(folders.count)); f.children = [.request(r)]
                folders.append(f)
            }
        }
        sink.apply(to: &c)
        c.collection = folders.map { .folder($0) }
        rep.folders = folders.count
        rep.credentialsMoved = sink.moved
        rep.credentialsDropped = sink.dropped
        rep.collections = [c]
        return rep
    }
}
