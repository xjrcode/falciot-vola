import Foundation

/// cURL commands (pasted, or in a text file) as requests. The text is only read: it is split into words the way a
/// POSIX shell would quote them (`'…'`, `"…"`, `$'…'`, backslashes, backslash-newline continuations), and nothing in
/// it is ever run, expanded or opened. `$(…)`, backticks and `$VAR` stay as the plain text they are (and are
/// counted); `;`, `&&`, `||`, `|` and line ends separate commands, and only commands whose first word is `curl` are
/// read; redirections (`> file`) are dropped. `@file` arguments are never read: they become a file body or a file
/// part, which a send reads only once the file is allowed (MECHANICS.md › Safety rules for sends).
enum Curl {
    /// The first word of the text (after an optional `$ ` prompt and comment lines) is `curl`.
    static func looksLikeCurl(_ text: String) -> Bool {
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            var l = line.trimmingCharacters(in: .whitespaces)
            if l.isEmpty || l.hasPrefix("#") { continue }
            if l.hasPrefix("$ ") { l = String(l.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
            let first = l.prefix { !$0.isWhitespace }
            return first == "curl" || first.hasSuffix("/curl") || first == "curl.exe"
        }
        return false
    }

    // MARK: words

    struct Parsed {
        var commands: [[String]] = []
        var expansions = 0
    }

    /// Splits the text into commands of words. Never runs anything: quoting is undone and everything else is text.
    static func words(_ input: String) -> Parsed {
        let s = Array(input.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        var out = Parsed()
        var command: [String] = []
        var word = "", inWord = false, skipNext = false
        var i = 0

        func endWord() {
            if inWord {
                if skipNext { skipNext = false } else { command.append(word) }
            }
            word = ""; inWord = false
        }
        func endCommand() {
            endWord()
            if !command.isEmpty { out.commands.append(command) }
            command = []; skipNext = false
        }
        func at(_ k: Int) -> Character? { k < s.count ? s[k] : nil }

        while i < s.count {
            let c = s[i]
            switch c {
            case " ", "\t":
                endWord(); i += 1
            case "\n":
                endCommand(); i += 1
            case "\\":
                if at(i + 1) == "\n" { i += 2; continue }                // continuation
                if let n = at(i + 1) { word.append(n); inWord = true; i += 2 } else { i += 1 }
            case "'":
                inWord = true; i += 1
                while i < s.count, s[i] != "'" { word.append(s[i]); i += 1 }
                i += 1
            case "\"":
                inWord = true; i += 1
                while i < s.count, s[i] != "\"" {
                    if s[i] == "\\", let n = at(i + 1) {
                        if n == "\n" { i += 2; continue }
                        if "\"\\$`".contains(n) { word.append(n); i += 2; continue }
                    }
                    if s[i] == "`" || (s[i] == "$" && (at(i + 1) == "(" || at(i + 1) == "{" || at(i + 1)?.isLetter == true)) { out.expansions += 1 }
                    word.append(s[i]); i += 1
                }
                i += 1
            case "$" where at(i + 1) == "'":
                inWord = true; i += 2
                while i < s.count, s[i] != "'" {
                    if s[i] == "\\", let n = at(i + 1) {
                        i += 2
                        switch n {
                        case "n": word.append("\n")
                        case "t": word.append("\t")
                        case "r": word.append("\r")
                        case "0": word.append("\0")
                        case "a": word.append("\u{07}")
                        case "b": word.append("\u{08}")
                        case "e", "E": word.append("\u{1B}")
                        case "f": word.append("\u{0C}")
                        case "v": word.append("\u{0B}")
                        case "x", "u", "U":
                            let maxLen = n == "x" ? 2 : (n == "u" ? 4 : 8)
                            var hex = ""
                            while hex.count < maxLen, i < s.count, s[i].isHexDigit { hex.append(s[i]); i += 1 }
                            if let v = UInt32(hex, radix: 16), let u = Unicode.Scalar(v) { word.unicodeScalars.append(u) }
                        default: word.append(n)
                        }
                        continue
                    }
                    word.append(s[i]); i += 1
                }
                i += 1
            case "$" where at(i + 1) == "(" || at(i + 1) == "{":
                // Command or parameter substitution: copied as text up to its matching bracket, never run.
                out.expansions += 1; inWord = true
                let open = at(i + 1)!, close: Character = open == "(" ? ")" : "}"
                var depth = 0
                while i < s.count {
                    let ch = s[i]
                    word.append(ch); i += 1
                    if ch == open { depth += 1 } else if ch == close { depth -= 1; if depth == 0 { break } }
                }
            case "$" where at(i + 1)?.isLetter == true || at(i + 1) == "_":
                out.expansions += 1; inWord = true
                word.append(c); i += 1
            case "`":
                out.expansions += 1; inWord = true
                word.append(c); i += 1
                while i < s.count, s[i] != "`" { word.append(s[i]); i += 1 }
                if i < s.count { word.append("`"); i += 1 }
            case ";", "|":
                endCommand(); i += 1
                if at(i) == "|" { i += 1 }
            case "&":
                endCommand(); i += 1
                if at(i) == "&" { i += 1 }
            case ">", "<":
                // A redirection: its target is not an argument of the command (`2>` drops the descriptor too).
                if inWord, word.allSatisfy(\.isNumber) { word = ""; inWord = false } else { endWord() }
                i += 1
                while i < s.count, s[i] == ">" || s[i] == "&" || s[i] == "<" { i += 1 }
                skipNext = true
            case "#" where !inWord:
                while i < s.count, s[i] != "\n" { i += 1 }
            default:
                word.append(c); inWord = true; i += 1
            }
        }
        endCommand()
        return out
    }

    // MARK: options

    /// Options that take an argument (the next word, or the rest of a short option's word).
    static let withArgument: Set<String> = [
        "-X", "--request", "-H", "--header", "-d", "--data", "--data-ascii", "--data-binary", "--data-raw", "--data-urlencode",
        "--json", "-F", "--form", "--form-string", "-u", "--user", "-b", "--cookie", "-A", "--user-agent", "-e", "--referer",
        "--url", "--url-query", "-T", "--upload-file", "-o", "--output", "-x", "--proxy", "-U", "--proxy-user", "-m", "--max-time",
        "--connect-timeout", "-c", "--cookie-jar", "-w", "--write-out", "-r", "--range", "-E", "--cert", "--key", "--cacert",
        "--capath", "--cert-type", "--key-type", "--pass", "--resolve", "--connect-to", "--interface", "--retry", "--retry-delay",
        "--retry-max-time", "-K", "--config", "--limit-rate", "-y", "--speed-time", "-Y", "--speed-limit", "--max-redirs",
        "--max-filesize", "-z", "--time-cond", "--oauth2-bearer", "--aws-sigv4", "--proto", "--proto-redir", "--dns-servers",
        "--noproxy", "--trace", "--trace-ascii", "--stderr", "--output-dir", "-D", "--dump-header", "--unix-socket",
        "--abstract-unix-socket", "--pinnedpubkey", "--request-target", "--variable", "-Q", "--quote", "-P", "--ftp-port",
        "--mail-from", "--mail-rcpt", "--mail-auth", "--sasl-authzid", "--service-name", "--tls-max", "--ciphers",
        "--tls13-ciphers", "--curves", "--doh-url", "--happy-eyeballs-timeout-ms", "--keepalive-time", "--local-port",
        "--netrc-file", "--preproxy", "--proxy-header", "--socks4", "--socks4a", "--socks5", "--socks5-hostname",
        "--socks5-gssapi-service", "-t", "--telnet-option", "--tftp-blksize", "--create-file-mode", "--etag-compare",
        "--etag-save", "--parallel-max", "--rate", "--hsts", "--alt-svc", "--expect100-timeout", "--krb", "--login-options",
        "--proxy-cacert", "--proxy-cert", "--proxy-key", "--proxy-pass", "--proxy-service-name", "--proxy-tls13-ciphers",
        "--proxy-ciphers", "--random-file", "--egd-file", "--delegation", "--ftp-account", "--ftp-alternative-to-user",
        "--ftp-method", "--ftp-ssl-ccc-mode", "--crlfile", "--ech", "--ip-tos", "--vlan-priority", "--trace-config",
        "--json-file", "--write-out-file", "-C", "--continue-at", "--max-time", "--retry-connrefused",
    ]

    /// Options that change nothing a request here keeps (output, progress, protocol tuning): not reported.
    static let quiet: Set<String> = [
        "-s", "--silent", "-S", "--show-error", "-v", "--verbose", "-i", "--include", "--compressed", "-#", "--progress-bar",
        "-f", "--fail", "--fail-with-body", "-N", "--no-buffer", "--http1.0", "--http1.1", "--http2", "--http2-prior-knowledge",
        "--http3", "--http3-only", "-0", "-4", "-6", "-g", "--globoff", "--path-as-is", "-o", "--output", "-O", "--remote-name",
        "-J", "--remote-header-name", "-w", "--write-out", "--no-progress-meter", "-m", "--max-time", "--connect-timeout",
        "--retry", "--retry-delay", "--retry-max-time", "--max-redirs", "--raw", "--tr-encoding", "-q", "--disable",
        "--location-trusted", "--no-keepalive", "--tcp-nodelay", "--styled-output", "--no-styled-output",
    ]

    private struct Options {
        var method: String?
        var urls: [String] = []
        var headers: [KV] = []
        var data: [(text: String, encode: Bool)] = []
        var fileBody: String?
        var json: [String] = []
        var form: [KV] = []
        var user: String?
        var authType = "basic"
        var bearer: String?
        var cookies: [String] = []
        var get = false, head = false, insecure = false, location = false
        var upload: String?
        var query: [String] = []
    }

    private static func options(_ args: [String], rep: inout Importer.Report) -> Options {
        var o = Options()
        var i = 0
        func ignore(_ name: String) { if !quiet.contains(name) { rep.ignoredOptions[name, default: 0] += 1 } }
        func apply(_ name: String, _ value: String?) {
            let v = value ?? ""
            switch name {
            case "-X", "--request": o.method = v.uppercased()
            case "-H", "--header":
                if let colon = v.firstIndex(of: ":") {
                    let n = v[..<colon].trimmingCharacters(in: .whitespaces)
                    let val = v[v.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    if !n.isEmpty, !val.isEmpty { o.headers.append(KV(name: n, value: val)) }   // `Name:` removes a header in curl
                } else if v.hasSuffix(";") {
                    o.headers.append(KV(name: String(v.dropLast()).trimmingCharacters(in: .whitespaces), value: ""))  // `Name;` sends it empty
                } else if v.hasPrefix("@") { ignore("-H @file") }
            case "-d", "--data", "--data-ascii", "--data-binary":
                if v.hasPrefix("@") { o.fileBody = String(v.dropFirst()) } else { o.data.append((v, false)) }
            case "--data-raw": o.data.append((v, false))
            case "--data-urlencode":
                if v.hasPrefix("@") || (v.firstIndex(of: "@").map { at in !v[..<at].contains("=") } ?? false) { ignore("--data-urlencode @file") }
                else { o.data.append((v, true)) }
            case "--json":
                if v.hasPrefix("@") { o.fileBody = String(v.dropFirst()); o.json.append("") } else { o.json.append(v) }
            case "-F", "--form", "--form-string":
                guard let eq = v.firstIndex(of: "=") else { ignore(name); return }
                let n = String(v[..<eq]); var val = String(v[v.index(after: eq)...])
                var kv = KV(name: n, value: "")
                if name != "--form-string", val.hasPrefix("@") || val.hasPrefix("<") {
                    val.removeFirst()
                    if let semi = val.firstIndex(of: ";") { val = String(val[..<semi]) }
                    kv.type = "file"; kv.fileName = val.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                } else {
                    if name != "--form-string", let semi = val.range(of: ";type=") { val = String(val[..<semi.lowerBound]) }
                    kv.value = val.count >= 2 && val.hasPrefix("\"") && val.hasSuffix("\"") ? String(val.dropFirst().dropLast()) : val
                }
                o.form.append(kv)
            case "-u", "--user": o.user = v
            case "--basic": o.authType = "basic"
            case "--digest": o.authType = "digest"
            case "--ntlm": o.authType = "ntlm"
            case "--oauth2-bearer": o.bearer = v
            case "-b", "--cookie":
                if v.contains("=") { o.cookies.append(v) } else { ignore("-b <file>") }
            case "-A", "--user-agent": o.headers.append(KV(name: "User-Agent", value: v))
            case "-e", "--referer": o.headers.append(KV(name: "Referer", value: v.replacingOccurrences(of: ";auto", with: "")))
            case "--url": o.urls.append(v)
            case "--url-query": o.query.append(v)
            case "-G", "--get": o.get = true
            case "-I", "--head": o.head = true
            case "-k", "--insecure": o.insecure = true
            case "-L", "--location": o.location = true
            case "-T", "--upload-file": o.upload = v
            case "--aws-sigv4": rep.unsupportedAuth["aws-sigv4", default: 0] += 1
            default: ignore(name)
            }
        }
        while i < args.count {
            let a = args[i]; i += 1
            if a == "--" { o.urls += args[i...]; break }
            if a.hasPrefix("--") {
                if withArgument.contains(a) {
                    let v = i < args.count ? args[i] : nil
                    i += 1
                    apply(a, v)
                } else { apply(a, nil) }
            } else if a.hasPrefix("-"), a.count > 1 {
                // A cluster of short options (`-sSL`); one that takes an argument takes the rest of the word or the next.
                let letters = Array(a.dropFirst())
                var k = 0
                while k < letters.count {
                    let flag = "-" + String(letters[k]); k += 1
                    if withArgument.contains(flag) {
                        if k < letters.count { apply(flag, String(letters[k...])) } else { apply(flag, i < args.count ? args[i] : nil); i += 1 }
                        break
                    }
                    apply(flag, nil)
                }
            } else {
                o.urls.append(a)
            }
        }
        return o
    }

    // MARK: requests

    private static func request(_ o: Options, url rawURL: String, sink: inout CredentialSink, rep: inout Importer.Report) -> Request {
        var r = Request()
        let (host, _) = ImportText.host(rawURL.contains("://") ? rawURL : "http://" + rawURL)
        r.meta = Meta.new("req")

        var method = o.method
        let hasBody = !o.data.isEmpty || o.fileBody != nil || !o.json.isEmpty || !o.form.isEmpty
        if method == nil {
            if o.head { method = "HEAD" } else if o.get { method = "GET" } else if o.upload != nil { method = "PUT" } else if hasBody { method = "POST" }
        }
        r.method = method ?? "GET"

        let (base, fromURL) = ImportText.splitURL(rawURL)
        var query = fromURL
        for q in o.query { query += ImportText.formPairs(q) }

        // Data parts in order, as curl joins them (`&`); urlencoded parts are typed as they are meant, not encoded.
        func dataPairs() -> [KV] {
            o.data.flatMap { part -> [KV] in
                if part.encode {
                    if let eq = part.text.firstIndex(of: "=") {
                        return [KV(name: String(part.text[..<eq]), value: String(part.text[part.text.index(after: eq)...]))]
                    }
                    return [KV(name: part.text, value: "")]
                }
                return ImportText.formPairs(part.text)
            }
        }
        var headers = o.headers
        let declared = headers.last { $0.name.lowercased() == "content-type" }?.value
            .split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        if o.get && !o.data.isEmpty {
            query += dataPairs()
        } else if !o.json.isEmpty {
            if let f = o.fileBody { r.body = RequestBody(mimeType: "application/octet-stream", fileName: f) }
            else { r.body = RequestBody(mimeType: "application/json", text: ImportText.literal(o.json.joined())) }
            if !headers.contains(where: { $0.name.lowercased() == "content-type" }) { headers.append(KV(name: "Content-Type", value: "application/json")) }
            if !headers.contains(where: { $0.name.lowercased() == "accept" }) { headers.append(KV(name: "Accept", value: "application/json")) }
        } else if !o.form.isEmpty {
            r.body = RequestBody(mimeType: "multipart/form-data", params: sink.take(params: o.form))
            // A boundary typed in the header would not match the one the sender writes.
            headers.removeAll { $0.name.lowercased() == "content-type" && $0.value.contains("boundary=") }
        } else if let f = o.fileBody ?? o.upload {
            // A file body; a Content-Type typed in the command stays as a header.
            r.body = RequestBody(mimeType: "application/octet-stream", fileName: f)
        } else if !o.data.isEmpty {
            let text = o.data.map { part -> String in
                guard part.encode else { return part.text }
                if let eq = part.text.firstIndex(of: "=") {
                    let v = String(part.text[part.text.index(after: eq)...])
                    return String(part.text[..<eq]) + "=" + RequestBuilder.encodeComponent(v)
                }
                return RequestBuilder.encodeComponent(part.text)
            }.joined(separator: "&")
            let pairs = dataPairs()
            // A form, as curl sends `-d` by default, when the data reads as one; otherwise the text as it is.
            let isForm = (declared == nil || declared == "application/x-www-form-urlencoded")
                && !pairs.isEmpty && pairs.allSatisfy { !$0.name.isEmpty && !$0.name.contains(" ") && !$0.name.contains("{") && !$0.name.contains("\n") }
                && o.data.allSatisfy { $0.encode || $0.text.contains("=") }
            if isForm {
                r.body = RequestBody(mimeType: "application/x-www-form-urlencoded", params: sink.take(params: pairs))
            } else {
                r.body = RequestBody(mimeType: declared ?? "application/x-www-form-urlencoded", text: ImportText.literal(text))
                // The editor keeps form bodies as fields: a text sent as a form goes as text with curl's header.
                if declared == nil { r.body?.mimeType = "text/plain"; headers.append(KV(name: "Content-Type", value: "application/x-www-form-urlencoded")) }
            }
        }

        // Credentials: -u, --oauth2-bearer, -b, and the headers that carry them.
        var auth: JSONValue?
        if let u = o.user {
            if let colon = u.firstIndex(of: ":") {
                auth = sink.basic(user: String(u[..<colon]), password: String(u[u.index(after: colon)...]), type: o.authType)
            } else { auth = sink.basic(user: u, password: "", type: o.authType) }
        }
        if let b = o.bearer {
            let ref = sink.reference(b, hint: "bearer_token")
            auth = .object([KeyVal(key: "type", value: .string("bearer")), KeyVal(key: "token", value: .string(ref))])
        }
        for ck in o.cookies { sink.addCookies(ck, host: host) }
        let taken = sink.take(headers: headers, host: host)
        r.headers = taken.headers.isEmpty ? nil : taken.headers
        r.authentication = auth ?? taken.auth ?? .object([])

        let params = sink.take(params: query)
        r.parameters = params.isEmpty ? nil : params
        r.url = ImportText.literal(base)
        r.name = r.method + " " + (host.isEmpty ? base : host + ImportText.path(rawURL.contains("://") ? rawURL : "http://" + rawURL))
        if o.insecure || o.location {
            var s = RequestSettings()
            if o.insecure { s.validateSSL = "off" }
            if o.location { s.followRedirects = "on" }
            r.settings = s
        }
        return r
    }

    static func importText(_ text: String, name: String?) throws -> Importer.Report {
        var rep = Importer.Report()
        let parsed = words(text)
        rep.shellExpansions = parsed.expansions
        var sink = CredentialSink()
        var items: [Item] = []
        for var cmd in parsed.commands {
            if cmd.first == "$" { cmd.removeFirst() }
            guard let first = cmd.first, first == "curl" || first.hasSuffix("/curl") || first == "curl.exe" else {
                rep.ignoredCommands += 1; continue
            }
            let o = options(Array(cmd.dropFirst()), rep: &rep)
            // Prefer words that are clearly URLs: an unknown option's argument must not become one.
            let urls = o.urls.contains { $0.contains("://") } ? o.urls.filter { $0.contains("://") } : o.urls
            for u in urls where rep.requests < ImportLimits.maxRequests {
                var r = request(o, url: u, sink: &sink, rep: &rep)
                r.meta.sortKey = Num(Double(rep.requests))
                items.append(.request(r))
                rep.requests += 1
            }
        }
        guard !items.isEmpty else { throw RenderError(message: L("No se encontró ningún comando curl con una URL.")) }
        var c = CollectionFile()
        c.name = (name?.isEmpty == false ? name! : "cURL")
        c.meta = Meta.new("wrk")
        c.collection = items
        sink.apply(to: &c)
        rep.credentialsMoved = sink.moved
        rep.credentialsDropped = sink.dropped
        rep.collections = [c]
        return rep
    }
}
