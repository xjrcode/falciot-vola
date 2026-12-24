import Foundation
import UniformTypeIdentifiers
import CryptoKit

struct HeaderPair: Codable, Equatable, Hashable {
    var name: String
    var value: String
}

/// A response as kept in the history (and on disk for `{% response %}` chaining).
struct StoredResponse: Codable, Identifiable, Equatable {
    var id: String = newID("res")
    var requestID: String
    var date: Date = Date()
    var url: String = ""
    var method: String = "GET"
    var statusCode: Int = 0
    var statusMessage: String = ""
    var httpVersion: String = ""
    var headers: [HeaderPair] = []
    var body: Data = Data()
    var elapsedMs: Double = 0
    var bytesRead: Int = 0
    var error: String?
    var timeline: [String] = []
    var environmentName: String?

    /// Body as text in the charset the server declared (see ResponseBody.swift).
    var bodyText: String { decodedText() }
    /// When it had arrived whole: `date` is when it was sent. (That of several pages in one is when they were put together.)
    var arrived: Date { date.addingTimeInterval(elapsedMs / 1000) }
    var contentType: String { headers.first { $0.name.lowercased() == "content-type" }?.value ?? "" }
}

/// Header rule: these never get joined with ", ", the closest definition wins.
let singleValueHeaders: Set<String> = ["proxy-authorization", "content-length", "content-type", "content-encoding",
                                       "content-location", "connection", "host", "upgrade", "range", "trailer", "authorization"]
let multipartBoundary = "X-VOLA-BOUNDARY"

struct PreparedRequest: Sendable {
    var urlRequest: URLRequest
    var credential: URLCredential?      // digest / NTLM
    var followRedirects: Bool
    var maxRedirects: Int
    var validateSSL: Bool
    var storeCookies: Bool
    var timeline: [String]
    var bodyPreview: String
    /// Lower-cased names of headers that carry a credential (authentication, cookies). They are not forwarded
    /// when a redirect leads to another host: URLSession itself only drops `Authorization`.
    var credentialHeaders: Set<String> = []
    var graphQL = false

    /// A GraphQL query and a mutation can both use POST. Inspect the rendered operation
    /// only on a failed transfer, when the caller needs to know whether a retry is safe.
    var mayWrite: Bool {
        if graphQL, let body = urlRequest.httpBody {
            let operation = GraphQL.queryAndName(String(decoding: body, as: UTF8.self))
            if let kind = GraphQL.operationKind(query: operation.query, operationName: operation.name) {
                return kind == .mutation
            }
        }
        return !["GET", "HEAD", "OPTIONS", "TRACE", "QUERY"].contains(urlRequest.httpMethod ?? "GET")
    }

    /// Scheme, host and port: the only server Digest or NTLM credentials are given to.
    struct Origin: Equatable, Sendable {
        let scheme: String, host: String, port: Int
        init?(_ url: URL?) {
            guard let u = url, let s = u.scheme?.lowercased(), let h = u.host?.lowercased() else { return nil }
            scheme = s; host = h; port = u.port ?? (s == "https" ? 443 : s == "http" ? 80 : -1)
        }
        init(scheme: String, host: String, port: Int) { self.scheme = scheme.lowercased(); self.host = host.lowercased(); self.port = port }
    }
    /// The origin of the request as built (before any redirect).
    var origin: Origin? { Origin(urlRequest.url) }
}

/// A send needs to read a local file that has not been allowed yet (`AppModel.fileGate`).
struct FileApprovalNeeded: LocalizedError {
    let path: String
    var errorDescription: String? { String(format: L("Esta petición lee el archivo %@ y envía su contenido. Hay que permitirlo antes de enviarla."), path) }
}

enum AuthKind: String, CaseIterable, Identifiable {
    case inherit, none, basic, bearer, apikey, digest, ntlm, oauth2
    var id: String { rawValue }
    var label: String {
        switch self {
        case .inherit: return "Heredar de la carpeta"
        case .none: return "Sin autenticación"
        case .basic: return "Basic"
        case .bearer: return "Bearer token"
        case .apikey: return "API Key"
        case .digest: return "Digest"
        case .ntlm: return "NTLM"
        case .oauth2: return "OAuth 2.0"
        }
    }
}

/// Builds the final request (rules in MECHANICS.md).
struct RequestBuilder: Sendable {
    let file: CollectionFile
    let request: Request
    let ancestors: [Folder]          // root → parent
    let subEnvironment: SubEnvironment?
    let settings: AppSettings
    weak var provider: ResponseProvider?
    /// Called with the absolute path of every local file a send would read (`{% file %}`, file body, multipart
    /// file parts); throws to refuse. nil = no restriction (previews and cURL export, where nothing leaves the Mac).
    var fileGate: (@Sendable (String) throws -> Void)? = nil
    /// Who started the send: passed to the linked requests `{% response %}` sends (`Renderer.origin`).
    var origin: SendOrigin = .user

    /// Base env → active sub env → folders (outermost first). Later layers win.
    func renderContext() -> JSONValue {
        var layers: [JSONValue] = []
        if let d = file.environments?.data { layers.append(d) }
        if let d = subEnvironment?.data { layers.append(d) }
        for f in ancestors { if let e = f.environment, case .object = e { layers.append(e) } }
        return Renderer.merge(layers)
    }

    static func effectiveAuth(request: Request, ancestors: [Folder], workspace: JSONValue?) -> JSONValue? {
        func valid(_ a: JSONValue?) -> JSONValue? {
            guard let a = a, a["type"] != nil, !a.isEmptyObject else { return nil }
            if a["disabled"]?.bool == true { return nil }
            return a
        }
        if let a = valid(request.authentication) { return a }
        for f in ancestors.reversed() { if let a = valid(f.authentication) { return a } }
        return valid(workspace)
    }

    /// A query parameter a folder above the request gives it, and whether the request sends it.
    struct InheritedParameter: Equatable, Sendable {
        var parameter: KV
        /// The folder it comes from.
        var folder: String
        /// The request names a parameter of its own with the same name (ticked or not): that one counts, not this.
        var replaced: Bool
    }

    /// The parameters the folders above give the request, outermost folder first. One name is given once: a folder
    /// further in replaces what a folder further out says. A parameter of the request's own with the same name
    /// replaces the inherited one, also when it is unticked (which is how one request leaves it out).
    static func inheritedParameters(request: Request, ancestors: [Folder]) -> [InheritedParameter] {
        func key(_ k: KV) -> String { k.name.trimmingCharacters(in: .whitespaces) }
        let own = Set((request.parameters ?? []).map(key))
        var out: [InheritedParameter] = []
        for f in ancestors {
            for p in f.parameters ?? [] where p.enabled && !key(p).isEmpty {
                out.removeAll { key($0.parameter) == key(p) }
                out.append(InheritedParameter(parameter: p, folder: f.name, replaced: own.contains(key(p))))
            }
        }
        return out
    }

    /// The parameters sent, in order: the inherited ones the request does not replace, then its own ticked ones.
    func sentParameters() -> [KV] {
        Self.inheritedParameters(request: request, ancestors: ancestors).filter { !$0.replaced }.map(\.parameter)
            + (request.parameters ?? []).filter { $0.enabled }
    }

    func mergedHeaders() -> [HeaderPair] {
        var values: [String: String] = [:]
        var original: [String: String] = [:]
        let lists = [file.headers ?? []] + ancestors.map { $0.headers ?? [] } + [request.headers ?? []]
        for h in lists.flatMap({ $0 }) where h.enabled && !h.name.trimmingCharacters(in: .whitespaces).isEmpty {
            let k = h.name.lowercased()
            original[k] = h.name
            // Line breaks in the editor are layout only (and not valid in a header).
            let v = QueryFormat.compact(h.value)
            if singleValueHeaders.contains(k) || values[k] == nil { values[k] = v }
            else { values[k] = values[k]! + ", " + v }
        }
        return values.keys.sorted().map { HeaderPair(name: original[$0]!, value: values[$0]!) }
    }

    /// Renderer for this request. `sideEffects: false` never sends linked requests from `{% response %}` tags (previews).
    func makeRenderer(sideEffects: Bool = true) -> Renderer {
        let r = Renderer(context: renderContext(), provider: provider)
        r.allowsSideEffects = sideEffects
        r.origin = origin
        let me = self
        r.request = RequestTagContext(
            name: request.name,
            parents: ancestors.reversed().map { $0.name } + [file.displayName],
            parameters: sentParameters(),
            headers: (request.headers ?? []).filter { $0.enabled },
            cookies: file.cookieJar?.cookies ?? [],
            url: { renderer in
                let u = try await me.renderURLAndQuery(renderer)
                return try RequestBuilder.assembleURL(u.url, query: u.query, encode: (me.request.settings ?? RequestSettings()).encodeUrl).absoluteString
            })
        return r
    }

    /// Rendered URL with path parameters substituted and a default scheme (no query string yet),
    /// plus the enabled query parameters, rendered.
    func renderURLAndQuery(_ r: Renderer) async throws -> (url: String, query: [(String, String)]) {
        var url = try await r.render(request.url.trimmingCharacters(in: .whitespaces))
        if url.isEmpty { throw RenderError(message: L("La URL está vacía")) }
        for p in request.pathParameters ?? [] where !p.name.isEmpty {
            let v = try await r.render(p.value)
            if !v.isEmpty {
                url = url.replacingOccurrences(of: "/:" + p.name, with: "/" + (v.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? v))
            }
        }
        if !url.contains("://") { url = "http://" + url }

        var query: [(String, String)] = []
        for p in sentParameters() where !p.name.isEmpty {
            // Line breaks and indentation in a value are layout only: they never reach the URL.
            query.append((try await r.render(p.name), try await r.render(QueryFormat.compact(p.value))))
        }
        return (url, query)
    }

    /// API key auth, rendered: nil when the key or the value is empty (then nothing is sent).
    static func apiKey(_ auth: JSONValue, _ r: Renderer) async throws -> (key: String, value: String, addTo: String)? {
        let key = try await r.render(auth["key"]?.string ?? ""), value = try await r.render(auth["value"]?.string ?? "")
        guard !key.isEmpty && !value.isEmpty else { return nil }
        return (key, value, auth["addTo"]?.string ?? "header")
    }

    /// Text the request would carry that still holds a value sealed with another key (see `EncryptedValue`): the
    /// request is refused, naming the place, never the value. File contents (uploads) are not text of the request.
    static func refuseLocked(_ text: String, place: @autoclosure () -> String) throws {
        guard text.contains(SecretStore.inlinePrefix) else { return }
        throw RenderError(message: String(format: L("%@ lleva un valor cifrado con otra clave y no se puede enviar. Pon la clave correcta en Configuración › General."), place()))
    }

    /// `format` with the name (already localised), or `generic` when the name itself is the sealed text.
    static func placeName(_ format: String, _ name: String, otherwise generic: String) -> String {
        name.contains(SecretStore.inlinePrefix) ? generic : String(format: format, name)
    }

    /// Appends the query string (encoded when `encode`) before any `#fragment` and validates the URL.
    static func assembleURL(_ urlIn: String, query: [(String, String)], encode: Bool) throws -> URL {
        try refuseLocked(urlIn, place: L("La URL"))
        for (n, v) in query { try refuseLocked(n + v, place: placeName(L("El parámetro «%@»"), n, otherwise: L("Un parámetro"))) }
        var url = urlIn
        if !query.isEmpty {
            let qs = query.map { encode ? "\(encodeComponent($0.0))=\(encodeComponent($0.1))" : "\($0.0)=\($0.1)" }.joined(separator: "&")
            let parts = url.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            let base = String(parts[0])
            url = base + (base.contains("?") ? "&" : "?") + qs + (parts.count > 1 ? "#" + parts[1] : "")
        }
        guard let finalURL = URL(string: url) ?? URL(string: url.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed.union(CharacterSet(charactersIn: "#%"))) ?? "") else {
            throw RenderError(message: String(format: L("URL no válida: %@"), url))
        }
        return finalURL
    }

    /// The URL `build` sends to, computed the same way but without network calls (no OAuth, no headers, no body)
    /// and without side-effect tags: a `{% response %}` whose trigger would send the linked request uses the stored response.
    func resolvedURL() async throws -> URL {
        let r = makeRenderer(sideEffects: false)
        let rendered = try await renderURLAndQuery(r)
        var query = rendered.query
        if let auth = RequestBuilder.effectiveAuth(request: request, ancestors: ancestors, workspace: file.authentication),
           auth["type"]?.string == "apikey", let k = try await RequestBuilder.apiKey(auth, r), k.addTo == "queryParams" {
            query.append((k.key, k.value))
        }
        return try RequestBuilder.assembleURL(rendered.url, query: query, encode: (request.settings ?? RequestSettings()).encodeUrl)
    }

    func build(oauth: OAuth2Client) async throws -> PreparedRequest {
        let r = makeRenderer()
        r.fileGate = fileGate
        var credentialHeaders: Set<String> = ["authorization", "proxy-authorization", "cookie"]
        var timeline: [String] = []
        let rs = request.settings ?? RequestSettings()
        // The request's own timeout, when it has one, instead of the general one (0: no limit, either way). The
        // token request of its OAuth 2.0 waits as long.
        let timeoutMs = rs.timeoutMs.flatMap { $0 >= 0 ? $0 : nil } ?? settings.timeoutMs
        let timeout = timeoutMs > 0 ? Double(timeoutMs) / 1000 : 60 * 60 * 24
        let validate: Bool
        switch rs.validateSSL { case "on": validate = true; case "off": validate = false; default: validate = settings.validateSSL }

        // URL + path parameters + query parameters (the query string is appended after authentication)
        let rendered = try await renderURLAndQuery(r)
        let url = rendered.url
        var query = rendered.query

        var headers = mergedHeaders()
        for i in headers.indices {
            headers[i].name = try await r.render(headers[i].name)
            headers[i].value = try await r.render(headers[i].value)
        }

        // Authentication
        var credential: URLCredential?
        if let auth = RequestBuilder.effectiveAuth(request: request, ancestors: ancestors, workspace: file.authentication) {
            let type = auth["type"]?.string ?? "none"
            // A value that is still ciphertext (see `EncryptedValue`) would only produce a confusing 401:
            // stop here with the field name.
            for kv in auth.objectPairs {
                guard case .string(let raw) = kv.value else { continue }
                let shown = (try? await r.render(raw)) ?? raw
                if EncryptedValue.isLocked(raw) || EncryptedValue.isLocked(shown) {
                    throw RenderError(message: String(format: L("El campo «%@» de la autenticación está cifrado con otra clave y no se puede enviar. Pon la clave correcta en Configuración › General."), kv.key))
                }
                if EncryptedValue.isEncrypted(raw) || EncryptedValue.isEncrypted(shown) {
                    throw RenderError(message: String(format: L("El campo «%@» de la autenticación vino cifrado en el archivo importado y no se puede enviar. Escríbelo de nuevo o usa una variable de entorno."), kv.key))
                }
            }
            func field(_ k: String) async throws -> String { try await r.render(auth[k]?.string ?? "") }
            var authHeader: HeaderPair?
            switch type {
            case "none": break
            case "basic":
                let user = try await field("username"), pass = try await field("password")
                let enc: String.Encoding = auth["useISO88591"]?.bool == true ? .isoLatin1 : .utf8
                let raw = "\(user):\(pass)".data(using: enc) ?? Data()
                authHeader = HeaderPair(name: "Authorization", value: "Basic " + raw.base64EncodedString())
            case "bearer":
                let token = try await field("token")
                if !token.isEmpty {
                    let prefix = try await field("prefix").trimmingCharacters(in: .whitespaces)
                    authHeader = HeaderPair(name: "Authorization", value: "\(prefix.isEmpty ? "Bearer" : prefix) \(token.trimmingCharacters(in: .whitespaces))")
                }
            case "apikey":
                if let k = try await RequestBuilder.apiKey(auth, r) {
                    switch k.addTo {
                    case "queryParams": query.append((k.key, k.value))
                    case "cookie": headers.append(HeaderPair(name: "Cookie", value: "\(k.key)=\(k.value)"))
                    default: headers.append(HeaderPair(name: k.key, value: k.value)); credentialHeaders.insert(k.key.lowercased())
                    }
                }
            case "digest", "ntlm":
                credential = URLCredential(user: try await field("username"), password: try await field("password"), persistence: .forSession)
                timeline.append(String(format: L("* Autenticación %@ preparada (se responde al desafío del servidor)"), type.uppercased()))
            case "oauth2":
                var rendered = auth
                for kv in auth.objectPairs { if case .string(let s) = kv.value { rendered[kv.key] = .string(try await r.render(s)) } }
                let (token, notes) = try await oauth.token(for: rendered, requestID: request.id, validateSSL: validate, timeout: timeout)
                timeline += notes
                if let token = token, !token.isEmpty {
                    let prefix = rendered["tokenPrefix"]?.string ?? ""
                    authHeader = HeaderPair(name: "Authorization", value: prefix == "NO_PREFIX" ? token : "\(prefix.isEmpty ? "Bearer" : prefix) \(token)")
                }
            default:
                throw RenderError(message: String(format: L("La autenticación «%@» se conserva en el archivo pero esta versión no la envía. Usa Basic, Bearer, API Key, Digest, NTLM u OAuth 2.0."), type))
            }
            if let h = authHeader, !headers.contains(where: { $0.name.lowercased() == "authorization" }) {
                headers.append(h)
            }
        }

        // Query string (shared with `resolvedURL`, so the editor preview cannot drift from what is sent)
        let finalURL = try RequestBuilder.assembleURL(url, query: query, encode: rs.encodeUrl)

        var ur = URLRequest(url: finalURL)
        ur.httpMethod = request.method.uppercased()
        ur.timeoutInterval = timeout
        ur.httpShouldHandleCookies = false
        ur.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

        // Body
        var bodyPreview = ""
        let body = request.body
        let mime = (body?.mimeType ?? "")
        var bodyData: Data?
        var autoContentType: String?
        if !mime.isEmpty {
            switch mime {
            case "application/x-www-form-urlencoded":
                var pairs: [String] = []
                for p in body?.params ?? [] where p.enabled && !p.name.isEmpty {
                    let n = rs.renderRequestBody ? try await r.render(p.name) : p.name
                    let v = rs.renderRequestBody ? try await r.render(p.value) : p.value
                    try RequestBuilder.refuseLocked(n + v, place: L("El cuerpo"))
                    pairs.append("\(RequestBuilder.encodeComponent(n))=\(RequestBuilder.encodeComponent(v))")
                }
                bodyData = Data(pairs.joined(separator: "&").utf8)
                autoContentType = "application/x-www-form-urlencoded"
            case "multipart/form-data":
                var d = Data()
                for p in body?.params ?? [] where p.enabled && !p.name.isEmpty {
                    let n = rs.renderRequestBody ? try await r.render(p.name) : p.name
                    try RequestBuilder.refuseLocked(n, place: L("El cuerpo"))
                    d.append(Data("--\(multipartBoundary)\r\n".utf8))
                    if p.type == "file" {
                        let path = (p.fileName ?? "")
                        let fileURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
                        try fileGate?(fileURL.standardizedFileURL.path)
                        guard let content = try? Data(contentsOf: fileURL) else { throw RenderError(message: String(format: L("No se puede leer el archivo %@"), path)) }
                        let ct = UTType(filenameExtension: fileURL.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                        d.append(Data("Content-Disposition: form-data; name=\"\(n)\"; filename=\"\(fileURL.lastPathComponent)\"\r\nContent-Type: \(ct)\r\n\r\n".utf8))
                        d.append(content)
                    } else {
                        let v = rs.renderRequestBody ? try await r.render(p.value) : p.value
                        try RequestBuilder.refuseLocked(v, place: L("El cuerpo"))
                        d.append(Data("Content-Disposition: form-data; name=\"\(n)\"\r\n\r\n".utf8))
                        d.append(Data(v.utf8))
                    }
                    d.append(Data("\r\n".utf8))
                }
                d.append(Data("--\(multipartBoundary)--\r\n".utf8))
                bodyData = d
                // A stored or inherited boundary cannot describe the body we just generated.
                let contentType = "multipart/form-data; boundary=\(multipartBoundary)"
                autoContentType = contentType
                if let i = headers.firstIndex(where: { $0.name.lowercased() == "content-type" }) {
                    headers[i].value = contentType
                }
            case "application/octet-stream":
                if let path = body?.fileName, !path.isEmpty {
                    let fileURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
                    try fileGate?(fileURL.standardizedFileURL.path)
                    guard let content = try? Data(contentsOf: fileURL) else { throw RenderError(message: String(format: L("No se puede leer el archivo %@"), path)) }
                    bodyData = content
                }
                autoContentType = "application/octet-stream"
            case "application/graphql":
                let t = body?.text ?? ""
                let text = rs.renderRequestBody ? try await r.render(t) : t
                try RequestBuilder.refuseLocked(text, place: L("El cuerpo"))
                bodyData = Data(text.utf8)
                autoContentType = "application/json"
            default:
                let t = body?.text ?? ""
                let text = rs.renderRequestBody ? try await r.render(t) : t
                try RequestBuilder.refuseLocked(text, place: L("El cuerpo"))
                bodyData = Data(text.utf8)
                autoContentType = mime
            }
        }
        if let ct = autoContentType, bodyData != nil, !headers.contains(where: { $0.name.lowercased() == "content-type" }) {
            headers.append(HeaderPair(name: "Content-Type", value: ct))
        }
        if let d = bodyData {
            let m = ur.httpMethod ?? "GET"
            if m == "GET" || m == "HEAD" {
                timeline.append(String(format: L("* Aviso: macOS no permite cuerpo en %@; se envía sin cuerpo"), m))
            } else {
                ur.httpBody = d
                bodyPreview = d.count > 4096 ? String(decoding: d.prefix(4096), as: UTF8.self) + "… (\(d.count) bytes)" : String(decoding: d, as: UTF8.self)
            }
        }

        // Cookies from the collection jar
        if rs.cookies.send {
            let matching = CookieMatcher.matching(file.cookieJar?.cookies ?? [], url: finalURL)
            let jarCookies = matching.filter { !EncryptedValue.isEncrypted($0.value) }
            if jarCookies.count < matching.count {
                timeline.append(String(format: L("* %d cookie(s) cifradas no se envían"), matching.count - jarCookies.count))
            }
            if !jarCookies.isEmpty {
                let c = jarCookies.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
                if let i = headers.firstIndex(where: { $0.name.lowercased() == "cookie" }) { headers[i].value += "; " + c }
                else { headers.append(HeaderPair(name: "Cookie", value: c)) }
            }
        } else {
            timeline.append(L("* Envío de cookies desactivado en esta petición"))
        }

        if settings.sendUserAgent && !headers.contains(where: { $0.name.lowercased() == "user-agent" }) {
            headers.append(HeaderPair(name: "User-Agent", value: "vola/\(AppInfo.version)"))
        }
        for h in headers {
            try RequestBuilder.refuseLocked(h.name + h.value, place: RequestBuilder.placeName(L("La cabecera «%@»"), h.name, otherwise: L("Una cabecera")))
            ur.addValue(h.value, forHTTPHeaderField: h.name)
        }

        let follow: Bool
        switch rs.followRedirects { case "on": follow = true; case "off": follow = false; default: follow = settings.followRedirects }

        return PreparedRequest(urlRequest: ur, credential: credential, followRedirects: follow, maxRedirects: settings.maxRedirects,
                               validateSSL: validate, storeCookies: rs.cookies.store, timeline: timeline, bodyPreview: bodyPreview,
                               credentialHeaders: credentialHeaders, graphQL: GraphQL.isGraphQL(request))
    }

    /// encodeURIComponent equivalent.
    static func encodeComponent(_ s: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}

enum CookieMatcher {
    static func matching(_ cookies: [Cookie], url: URL) -> [Cookie] {
        let host = (url.host ?? "").lowercased()
        let path = url.path.isEmpty ? "/" : url.path
        let secure = url.scheme == "https"
        let now = Date()
        return cookies.filter { c in
            if let exp = c.expiryDate, exp < now { return false }
            if c.secure == true && !secure { return false }
            var domain = (c.domain ?? host).lowercased()
            if domain.hasPrefix(".") { domain.removeFirst() }
            let domainOK = c.hostOnly == true ? host == domain : (host == domain || host.hasSuffix("." + domain))
            let cp = c.path ?? "/"
            let pathOK = path == cp || path.hasPrefix(cp.hasSuffix("/") ? cp : cp + "/") || cp == "/"
            return domainOK && pathOK
        }
    }

    static func cookies(from response: HTTPURLResponse, url: URL) -> [Cookie] {
        var fields: [String: String] = [:]
        for (k, v) in response.allHeaderFields { if let ks = k as? String, let vs = v as? String { fields[ks] = vs } }
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let host = (url.host ?? "").lowercased()
        // Foundation keeps a `Domain` the response's host has no say over (measured: 127.0.0.1 could set a cookie
        // for localhost). Kept only: the host itself, or a parent domain of a host name that has a dot of its own.
        return HTTPCookie.cookies(withResponseHeaderFields: fields, for: url).filter { hc in
            var d = hc.domain.lowercased()
            if d.hasPrefix(".") { d.removeFirst() }
            return d == host || (host.hasSuffix("." + d) && d.contains(".") && !isIPAddress(host))
        }.map { hc in
            var c = Cookie(key: hc.name, value: hc.value)
            c.domain = hc.domain.hasPrefix(".") ? String(hc.domain.dropFirst()) : hc.domain
            c.path = hc.path
            c.secure = hc.isSecure
            c.httpOnly = hc.isHTTPOnly
            c.hostOnly = !hc.domain.hasPrefix(".")
            c.expires = hc.expiresDate.map { .string(iso.string(from: $0)) } ?? .string("Infinity")
            return c
        }
    }

    static func isIPAddress(_ host: String) -> Bool {
        host.contains(":") || (!host.isEmpty && host.allSatisfy { $0.isNumber || $0 == "." })
    }

    static func merge(_ jar: [Cookie], with new: [Cookie]) -> [Cookie] {
        var out = jar
        for c in new {
            out.removeAll { $0.key == c.key && ($0.domain ?? "") == (c.domain ?? "") && ($0.path ?? "/") == (c.path ?? "/") }
            if let e = c.expiryDate, e < Date() { continue }   // deletion cookie
            out.append(c)
        }
        return out
    }
}

/// One URLSession per send, so redirect/SSL/credential rules apply only to that request.
/// URLSession calls it on the session's delegate queue while `HTTPClient.send` waits on another thread, so what it
/// collects is kept under a lock and read as one `collected` value.
final class SendDelegate: NSObject, URLSessionTaskDelegate, URLSessionDataDelegate, @unchecked Sendable {
    struct Collected {
        var redirects = 0
        var redirectError: String?
        var metrics: URLSessionTaskMetrics?
        var notes: [String] = []
        /// A redirect led to another origin: from then on Digest/NTLM challenges are not answered.
        var leftOrigin = false
    }
    let prepared: PreparedRequest
    private let lock = NSLock()
    private var state = Collected()
    init(_ p: PreparedRequest) { prepared = p }

    var collected: Collected { lock.withLock { state } }
    private func update<T>(_ body: (inout Collected) -> T) -> T { lock.withLock { body(&state) } }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard prepared.followRedirects else { completionHandler(nil); return }
        let max = prepared.maxRedirects
        let leaves = PreparedRequest.Origin(request.url) != prepared.origin
        let tooMany = update { s -> Bool in
            if leaves { s.leftOrigin = true }
            s.redirects += 1
            if s.redirects > max { s.redirectError = String(format: L("Se alcanzó el máximo de %d redirecciones"), max); return true }
            s.notes.append(String(format: L("* Redirección %d → %@"), response.statusCode, request.url?.absoluteString ?? ""))
            return false
        }
        if tooMany { completionHandler(nil); return }
        completionHandler(SendDelegate.redirected(request, from: response.url, credentialHeaders: prepared.credentialHeaders) { note in
            self.update { $0.notes.append(note) }
        })
    }

    /// The request to follow a redirect with. When it leads to another host (or from https to http) the headers
    /// that carry a credential are removed: the authentication and cookies were meant for the first host only.
    /// Besides the known ones, any header whose name looks like a secret (`X-Api-Key`, `X-Auth-Token`…) goes too.
    static func redirected(_ request: URLRequest, from origin: URL?, credentialHeaders: Set<String>, note: (String) -> Void) -> URLRequest {
        guard let from = origin, let to = request.url else { return request }
        let sameHost = from.host?.lowercased() == to.host?.lowercased() && (from.port ?? -1) == (to.port ?? -1)
        let downgrade = from.scheme?.lowercased() == "https" && to.scheme?.lowercased() != "https"
        guard !sameHost || downgrade else { return request }
        var out = request
        var removed: [String] = []
        for name in (request.allHTTPHeaderFields ?? [:]).keys {
            let n = name.lowercased()
            let looksSecret = ["auth", "token", "key", "secret", "cookie", "session", "signature", "password"].contains { n.contains($0) }
            if credentialHeaders.contains(n) || looksSecret { out.setValue(nil, forHTTPHeaderField: name); removed.append(name) }
        }
        if !removed.isEmpty {
            note(String(format: L("* Otro servidor: no se reenvían %@"), removed.sorted().joined(separator: ", ")))
        }
        return out
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let method = challenge.protectionSpace.authenticationMethod
        if method == NSURLAuthenticationMethodServerTrust {
            if !prepared.validateSSL, let trust = challenge.protectionSpace.serverTrust {
                update { $0.notes.append(L("* Validación SSL desactivada: se acepta el certificado")) }
                completionHandler(.useCredential, URLCredential(trust: trust)); return
            }
            completionHandler(.performDefaultHandling, nil); return
        }
        if (method == NSURLAuthenticationMethodHTTPDigest || method == NSURLAuthenticationMethodNTLM), let c = prepared.credential,
           challenge.previousFailureCount == 0 {
            // Only the server the request was written for gets them, and not once a redirect has left it (even if
            // a later redirect comes back): a server on the way could otherwise ask for them.
            let space = challenge.protectionSpace
            let asking = PreparedRequest.Origin(scheme: space.protocol ?? "", host: space.host, port: space.port)
            if asking == prepared.origin && !collected.leftOrigin {
                completionHandler(.useCredential, c); return
            }
            update { $0.notes.append(String(format: L("* %@ pedido por %@: las credenciales son de otro servidor y no se envían"), space.authenticationMethod == NSURLAuthenticationMethodNTLM ? "NTLM" : "Digest", "\(asking.scheme)://\(asking.host):\(asking.port)")) }
        }
        completionHandler(.performDefaultHandling, nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        update { $0.metrics = metrics }
    }
}

/// A value that is still ciphertext, recognised so that it is never sent as if it were the secret:
/// - one an imported file brought already encrypted by the app it came from ("enc:insomnia:v1:…", AES-GCM with a
///   key only that app has): Vola cannot open it, it has to be typed again;
/// - one of Vola's own that this Mac's key does not open (see `SecretStore`): it opens when the right key is set.
enum EncryptedValue {
    static let importedPrefix = "enc:insomnia:v1:"
    static func isLocked(_ s: String) -> Bool { SecretStore.hasSealedPrefix(s) }
    static func isEncrypted(_ s: String) -> Bool { s.hasPrefix(importedPrefix) || isLocked(s) }
}

enum AppInfo {
    static let version = "1.2.1"

    /// "h2" / "http/1.1" (URLSession's protocol names) as the HTTP version token: "HTTP/2", "HTTP/1.1".
    static func httpVersionLabel(_ proto: String) -> String {
        let p = proto.lowercased()
        if p.isEmpty { return "HTTP/1.1" }
        if p.hasPrefix("http/") { return "HTTP/" + p.dropFirst(5) }
        if p.hasPrefix("h"), let n = Int(p.dropFirst()) { return "HTTP/\(n)" }
        return proto.uppercased()
    }

    /// Standard reason phrases. HTTP/2 and 3 carry none, and Foundation's own text for 200 is "no error".
    static func reasonPhrase(_ code: Int) -> String {
        let known: [Int: String] = [
            100: "Continue", 101: "Switching Protocols", 200: "OK", 201: "Created", 202: "Accepted", 204: "No Content",
            206: "Partial Content", 301: "Moved Permanently", 302: "Found", 303: "See Other", 304: "Not Modified",
            307: "Temporary Redirect", 308: "Permanent Redirect", 400: "Bad Request", 401: "Unauthorized",
            403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 406: "Not Acceptable", 408: "Request Timeout",
            409: "Conflict", 410: "Gone", 412: "Precondition Failed", 413: "Content Too Large",
            415: "Unsupported Media Type", 418: "I'm a teapot", 422: "Unprocessable Content", 429: "Too Many Requests",
            500: "Internal Server Error", 501: "Not Implemented", 502: "Bad Gateway", 503: "Service Unavailable",
            504: "Gateway Timeout",
        ]
        return known[code] ?? HTTPURLResponse.localizedString(forStatusCode: code).capitalized
    }
}

enum HTTPClient {
    /// What the delegate collected, read after the callbacks still waiting on the session's delegate queue (a
    /// serial queue) have run: the completion of the task and its metrics arrive there separately.
    private static func collected(_ delegate: SendDelegate, _ session: URLSession) async -> SendDelegate.Collected {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in session.delegateQueue.addOperation { c.resume() } }
        return delegate.collected
    }

    static func send(_ p: PreparedRequest, requestID: String, onTask: @escaping @Sendable (URLSessionTask) -> Void) async -> (StoredResponse, [Cookie]) {
        var res = StoredResponse(requestID: requestID)
        res.url = p.urlRequest.url?.absoluteString ?? ""
        res.method = p.urlRequest.httpMethod ?? "GET"
        var tl = p.timeline
        tl.append(String(format: L("* Preparando petición a %@"), res.url))
        tl.append(String(format: L("* Hora: %@"), Date().formatted(date: .abbreviated, time: .standard)))
        let pathQ = (p.urlRequest.url.map { $0.path.isEmpty ? "/" : $0.path } ?? "/") + (p.urlRequest.url?.query.map { "?" + $0 } ?? "")
        tl.append("> \(res.method) \(pathQ)")
        tl.append("> Host: \(p.urlRequest.url?.host ?? "")")
        for (k, v) in (p.urlRequest.allHTTPHeaderFields ?? [:]).sorted(by: { $0.key < $1.key }) { tl.append("> \(k): \(v)") }
        if !p.bodyPreview.isEmpty { tl.append("| " + p.bodyPreview.replacingOccurrences(of: "\n", with: "\n| ")) }

        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = p.urlRequest.timeoutInterval
        config.timeoutIntervalForResource = p.urlRequest.timeoutInterval
        let delegate = SendDelegate(p)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let start = Date()
        var newCookies: [Cookie] = []
        do {
            if Task.isCancelled { throw URLError(.cancelled) }
            let (data, response) = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(Data, URLResponse), Error>) in
                    let task = session.dataTask(with: p.urlRequest) { d, r, e in
                        if let e = e { cont.resume(throwing: e) }
                        else if let r = r { cont.resume(returning: (d ?? Data(), r)) }
                        else { cont.resume(throwing: URLError(.badServerResponse)) }
                    }
                    onTask(task)
                    if Task.isCancelled { task.cancel() } else { task.resume() }
                }
            } onCancel: {
                // Invalidation can otherwise race dataTask creation when a send is already cancelled.
                session.getAllTasks { tasks in tasks.forEach { $0.cancel() } }
            }
            res.elapsedMs = Date().timeIntervalSince(start) * 1000
            let seen = await collected(delegate, session)
            if let m = seen.metrics {
                res.elapsedMs = m.taskInterval.duration * 1000
                if let t = m.transactionMetrics.last {
                    res.httpVersion = t.networkProtocolName ?? ""
                    if let addr = t.remoteAddress { tl.append(String(format: L("* Conectado a %@ puerto %d"), addr, t.remotePort ?? 0)) }
                    if let tls = t.negotiatedTLSProtocolVersion { tl.append("* TLS \(tlsName(tls))") }
                }
            }
            tl += seen.notes
            if let http = response as? HTTPURLResponse {
                res.statusCode = http.statusCode
                res.statusMessage = AppInfo.reasonPhrase(http.statusCode)
                res.headers = http.allHeaderFields.compactMap { k, v in
                    guard let ks = k as? String else { return nil }
                    return HeaderPair(name: ks, value: "\(v)")
                }.sorted { $0.name.lowercased() < $1.name.lowercased() }
                res.url = http.url?.absoluteString ?? res.url
                tl.append("< \(AppInfo.httpVersionLabel(res.httpVersion)) \(http.statusCode) \(res.statusMessage)")
                for h in res.headers { tl.append("< \(h.name): \(h.value)") }
                if p.storeCookies, let u = http.url { newCookies = CookieMatcher.cookies(from: http, url: u) }
                if !newCookies.isEmpty { tl.append(String(format: L("* Guardadas %d cookie(s) en el bote de la colección"), newCookies.count)) }
            }
            if let e = seen.redirectError { res.error = e }
            res.body = data
            res.bytesRead = data.count
            tl.append(String(format: L("* Recibidos %@ en %@"), formatBytes(data.count), formatMs(res.elapsedMs)))
        } catch {
            res.elapsedMs = Date().timeIntervalSince(start) * 1000
            let seen = await collected(delegate, session)
            tl += seen.notes
            let ns = error as NSError
            if ns.code == NSURLErrorCancelled { res.error = seen.redirectError ?? L("Petición cancelada") }
            else if ns.code == NSURLErrorTimedOut { res.error = String(format: L("Tiempo de espera agotado (%d ms)"), Int(p.urlRequest.timeoutInterval * 1000)) }
            else { res.error = error.localizedDescription }
            // A closed connection cannot tell us whether the server committed a submitted operation.
            // Use the actual transfer metrics so a DNS or connect failure stays a plain error.
            if seen.redirectError == nil, p.mayWrite, seen.metrics?.transactionMetrics.contains(where: {
                $0.countOfRequestHeaderBytesSent > 0 || $0.countOfRequestBodyBytesSent > 0
            }) == true {
                res.error = L("Es posible que el servidor haya aplicado la operación. Comprueba el resultado antes de repetirla.")
                    + " " + (res.error ?? "")
            }
            tl.append(String(format: L("* Error: %@"), res.error ?? ""))
        }
        res.timeline = tl
        return (res, newCookies)
    }

    static func tlsName(_ v: tls_protocol_version_t) -> String {
        switch v {
        case .TLSv13: return "1.3"
        case .TLSv12: return "1.2"
        case .TLSv11: return "1.1"
        case .TLSv10: return "1.0"
        default: return "\(v.rawValue)"
        }
    }
}

func formatBytes(_ n: Int) -> String {
    if n < 1024 { return "\(n) B" }
    if n < 1024 * 1024 { return String(format: "%.1f KB", Double(n) / 1024) }
    return String(format: "%.1f MB", Double(n) / 1024 / 1024)
}

func formatMs(_ ms: Double) -> String {
    if ms < 1000 { return String(format: "%.0f ms", ms) }
    return String(format: "%.2f s", ms / 1000)
}

/// OAuth 2.0: client_credentials, password and refresh_token grants, or a pasted access token.
/// Shared by every send; the token cache is only touched under `lock`.
final class OAuth2Client: @unchecked Sendable {
    private var cache: [String: (token: String, refresh: String?, expires: Date?)] = [:]
    private let lock = NSLock()

    func clear(_ requestID: String) {
        lock.lock(); defer { lock.unlock() }
        for k in cache.keys where k == requestID || k.hasPrefix(requestID + "\u{1}") { cache[k] = nil }
    }

    /// The key a token is kept under: the request, and what the token was asked with (a digest, in memory only).
    /// Other credentials, another tenant in the token's URL or another scope is another token: the one kept for
    /// the request's earlier settings is never sent with the new ones, nor to another server.
    static func cacheKey(_ requestID: String, _ auth: JSONValue) -> String {
        let fields = ["grantType", "accessTokenUrl", "clientId", "clientSecret", "scope", "audience", "resource", "username", "password",
                      "refreshToken", "credentialsInBody"]
        let text = fields.map { k in auth[k]?.string ?? auth[k]?.bool.map(String.init) ?? "" }.joined(separator: "\u{0}")
        let digest = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        return requestID + "\u{1}" + digest
    }

    // Synchronous helpers: NSLock must not be locked directly from an async function.
    private func cached(_ requestID: String) -> (token: String, refresh: String?, expires: Date?)? {
        lock.lock(); defer { lock.unlock() }
        return cache[requestID]
    }
    private func store(_ requestID: String, _ entry: (token: String, refresh: String?, expires: Date?)) {
        lock.lock(); defer { lock.unlock() }
        cache[requestID] = entry
    }

    func token(for auth: JSONValue, requestID: String, validateSSL: Bool, timeout: TimeInterval) async throws -> (String?, [String]) {
        var notes: [String] = []
        let requestID = Self.cacheKey(requestID, auth)
        let cached = cached(requestID)
        if let c = cached, c.expires.map({ $0 > Date() }) ?? true {
            return (c.token, [L("* OAuth 2.0: token en memoria reutilizado")])
        }
        let grant = auth["grantType"]?.string ?? "client_credentials"
        let pasted = auth["accessToken"]?.string ?? ""
        let tokenURL = auth["accessTokenUrl"]?.string ?? ""
        var form: [(String, String)] = []
        let clientId = auth["clientId"]?.string ?? ""
        let secret = auth["clientSecret"]?.string ?? ""
        let inBody = auth["credentialsInBody"]?.bool ?? false

        if let c = cached, let refresh = c.refresh, !tokenURL.isEmpty {
            form = [("grant_type", "refresh_token"), ("refresh_token", refresh)]
        } else {
            switch grant {
            case "client_credentials": form = [("grant_type", "client_credentials")]
            case "password":
                form = [("grant_type", "password"), ("username", auth["username"]?.string ?? ""), ("password", auth["password"]?.string ?? "")]
            case "refresh_token":
                form = [("grant_type", "refresh_token"), ("refresh_token", auth["refreshToken"]?.string ?? "")]
            default:
                if !pasted.isEmpty { return (pasted, [String(format: L("* OAuth 2.0 (%@): se usa el token guardado en la petición"), grant)]) }
                throw RenderError(message: String(format: L("OAuth 2.0 «%@» necesita el navegador: pega el access token en la pestaña Autenticación."), grant))
            }
        }
        guard !tokenURL.isEmpty, let u = URL(string: tokenURL) else {
            if !pasted.isEmpty { return (pasted, [L("* OAuth 2.0: se usa el token guardado en la petición")]) }
            throw RenderError(message: L("OAuth 2.0: falta la URL del token"))
        }
        if let s = auth["scope"]?.string, !s.isEmpty { form.append(("scope", s)) }
        if let a = auth["audience"]?.string, !a.isEmpty { form.append(("audience", a)) }
        if let r = auth["resource"]?.string, !r.isEmpty { form.append(("resource", r)) }
        var req = URLRequest(url: u, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if inBody || secret.isEmpty {
            form.append(("client_id", clientId))
            if !secret.isEmpty { form.append(("client_secret", secret)) }
        } else {
            let basic = Data("\(RequestBuilder.encodeComponent(clientId)):\(RequestBuilder.encodeComponent(secret))".utf8).base64EncodedString()
            req.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = Data(form.map { "\(RequestBuilder.encodeComponent($0.0))=\(RequestBuilder.encodeComponent($0.1))" }.joined(separator: "&").utf8)
        notes.append(String(format: L("* OAuth 2.0: pidiendo token (%@) a %@"), form.first?.1 ?? grant, tokenURL))
        let prepared = PreparedRequest(urlRequest: req, credential: nil, followRedirects: true, maxRedirects: 10, validateSSL: validateSSL,
                                       storeCookies: false, timeline: [], bodyPreview: "",
                                       credentialHeaders: ["authorization"])
        let (resp, _) = await HTTPClient.send(prepared, requestID: requestID + "-oauth") { _ in }
        if let e = resp.error { throw RenderError(message: "OAuth 2.0: \(e)") }
        // A failed exchange must never populate the cache or allow the operation to proceed.
        guard (200..<300).contains(resp.statusCode), let json = try? OrderedJSON.parse(resp.bodyText),
              case .string(let token)? = json["access_token"], !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            // What the server says went wrong (RFC 6749 `error` and `error_description`), never the rest of the body,
            // which on a malformed success could hold a token.
            let said = (try? OrderedJSON.parse(resp.bodyText)).map { j in
                [j["error"]?.string, j["error_description"]?.string].compactMap { $0 }.joined(separator: ": ")
            } ?? ""
            throw RenderError(message: String(format: L("OAuth 2.0: la respuesta no contiene un token válido (HTTP %d)."), resp.statusCode)
                              + (said.isEmpty ? "" : " " + String(said.prefix(300))))
        }
        let expires = json["expires_in"].flatMap { $0.string }.flatMap { Double($0) }.map { Date().addingTimeInterval($0 - 5) }
        store(requestID, (token, json["refresh_token"]?.string ?? cached?.refresh, expires))
        notes.append(L("* OAuth 2.0: token recibido") + (expires.map { String(format: L(", caduca %@"), $0.formatted(date: .omitted, time: .standard)) } ?? ""))
        return (token, notes)
    }
}

/// "Copy as cURL"
enum CurlExport {
    static func command(_ p: PreparedRequest) -> String {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        var parts = ["curl", "--request", p.urlRequest.httpMethod ?? "GET", "--url", q(p.urlRequest.url?.absoluteString ?? "")]
        for (k, v) in (p.urlRequest.allHTTPHeaderFields ?? [:]).sorted(by: { $0.key < $1.key }) {
            parts += ["--header", q("\(k): \(v)")]
        }
        if let b = p.urlRequest.httpBody, !b.isEmpty {
            parts += ["--data", q(String(decoding: b, as: UTF8.self))]
        }
        if !p.validateSSL { parts.append("--insecure") }
        if p.followRedirects { parts.append("--location") }
        return parts.enumerated().map { i, s in (i > 0 && s.hasPrefix("--")) ? " \\\n  " + s : (i > 0 ? " " + s : s) }.joined()
    }
}
