import AppKit

/// The Utilities window (Conversions.swift, JWT.swift, SSHKeyMaker.swift, UtilitiesView.swift): the conversions as pure
/// functions, the check of a token's signature against tokens signed elsewhere, what a value of a response is offered
/// to be opened as, and real SSH keys in the test folder. No network; every value invented.
enum SelfTestUtilities {
    typealias Result = SelfTestSidebar.Result

    static func run(folder: URL) async -> [Result] {
        var results = conversions() + tokens()
        results += await MainActor.run { views() }
        results += await keys(folder)
        return results
    }

    private static func conversions() -> [Result] {
        var results: [Result] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: "utilities: " + what)) }
        func fails<T>(_ f: () throws -> T) -> Bool { (try? f()) == nil }

        // Base64: the vectors of RFC 4648, then the other alphabet, no padding, spaces and what is not Base64.
        let vectors = [("", ""), ("f", "Zg=="), ("fo", "Zm8="), ("foo", "Zm9v"), ("foob", "Zm9vYg=="), ("fooba", "Zm9vYmE="), ("foobar", "Zm9vYmFy")]
        check(vectors.allSatisfy { Base64Text.encode(Data($0.0.utf8), urlSafe: false, padding: true) == $0.1 && (try? Base64Text.decode($0.1)) == Data($0.0.utf8) },
              "Base64 as RFC 4648 writes it, both ways")
        let marks = Data([0xFB, 0xEF, 0xBE, 0xFF])
        check(Base64Text.encode(marks, urlSafe: false, padding: true) == "++++/w==" && Base64Text.encode(marks, urlSafe: true, padding: false) == "----_w"
              && ["++++/w==", "++++/w", "----_w", "----_w==", " ++++\n/w= =\n"].allSatisfy { (try? Base64Text.decode($0)) == marks },
              "either alphabet is read, with padding or without, across spaces and line breaks")
        check(["Zm9vY", "Zm9v=Zg", "Zm9vYg=", "caña", "+_+_", "="].allSatisfy { t in fails { try Base64Text.decode(t) } },
              "a cut text, one with something after its padding, with both alphabets or with other characters is refused")
        check(ByteText.text(Data("a\tñ\n".utf8)) == "a\tñ\n" && ByteText.text(Data([0x61, 0x00])) == nil && ByteText.text(marks) == nil
              && ByteText.format(Data([0x89, 0x50, 0x4E, 0x47, 0x0D]))?.ext == "png" && ByteText.format(Data("text".utf8)) == nil
              && Conversion.base64Decode.run("++++/w==") == .bytes(marks) && Conversion.base64Decode.run("Y2Fmw6k") == .text("café"),
              "bytes that are not a text are told from one that is, with the kind of file they start like")
        check(ByteText.hexDump(Data("0123456789abcdefg\u{0}".utf8)) == """
              00000000  30 31 32 33 34 35 36 37  38 39 61 62 63 64 65 66  0123456789abcdef
              00000010  67 00                                             g.
              """, "bytes are written sixteen to a line")

        // URL.
        check(URLText.encode("café & co/1+1=2~", whole: false) == "caf%C3%A9%20%26%20co%2F1%2B1%3D2~"
              && URLText.encode("https://example.com/a b?q=é&x=1#t", whole: true) == "https://example.com/a%20b?q=%C3%A9&x=1#t"
              && (try? URLText.decode("caf%C3%a9%20a+b", plusIsSpace: false)) == "café a+b" && (try? URLText.decode("a+b%2B", plusIsSpace: true)) == "a b+",
              "a value and a whole address are encoded, and read back with + as itself or as a space")
        check(fails { try URLText.decode("100%", plusIsSpace: false) } && fails { try URLText.decode("%zz", plusIsSpace: false) }
              && fails { try URLText.decode("%FF%FE", plusIsSpace: false) }, "a % that says nothing, or bytes that are not text, are refused")

        // JSON.
        let json = #"{"b":1.10,"a":[1,{"t":"x \"y\" , : z"}],"n":12345678901234567890}"#
        check(JSONText.escape("a\"b\\\n\t/é\u{1}") == #""a\"b\\\n\t/é\u0001""# && (try? JSONText.unescape(JSONText.escape(json))) == json
              && (try? JSONText.unescape(#"{\"a\":\"\u00e9\/\"}"#)) == #"{"a":"é/"}"# && fails { try JSONText.unescape(#"a "b" c"#) },
              "a text goes into a JSON string and comes back, with its quotes or without them")
        let laid = try? JSONText.format(json)
        check(laid?.contains("\"b\": 1.10,\n") == true && laid?.contains("12345678901234567890") == true && laid.flatMap { try? JSONText.minify($0) } == json
              && fails { try JSONText.format("{\"a\":}") } && fails { try JSONText.minify("{'a':1}") } && fails { try JSONText.format("[1] x") },
              "JSON is laid out and packed without touching its numbers, texts or order; what is not JSON is refused")
        check(Conversion.jsonUnescape(format: true).run(JSONText.escape(json)) == .text(laid ?? "") && Conversion.jsonUnescape(format: false).run(JSONText.escape(json)) == .text(json)
              && Conversion.jsonUnescape(format: true).run(json) == .text(laid ?? "") && Conversion.jsonFormat.run("") == .empty,
              "JSON held in a text of another JSON comes out laid out")

        // What a value looks like.
        func kinds(_ s: String) -> [EncodedValue.Kind] { EncodedValue.detect(s).map(\.kind) }
        let token = JWTVectors.hs256
        check(kinds(token) == [.jwt] && EncodedValue.detect("Bearer " + token) == [EncodedValue(kind: .jwt, text: token)]
              && kinds(json) == [.json] && kinds("[1,2]") == [.json] && kinds(JSONText.escape(json)) == [.json]
              && kinds("eyJhIjoxLCJiIjpbXX0") == [.base64] && kinds("SGVsbG8=") == [.base64] && kinds("data:image/png;base64,iVBORw0KGgo=") == [.base64]
              && kinds("%7B%22a%22%3A1%7D") == [.json, .url] && EncodedValue.detect("%7B%22a%22%3A1%7D")[0].text == #"{"a":1}"# && kinds("caf%C3%A9") == [.url],
              "a JWT, JSON in a text, Base64 and percent-encoding are recognised")
        check(["Ada Example", "internationalisation", "d41d8cd98f00b204e9800998ecf8427e", "1f8b0c22-93aa-4b1e-8f60-0a1b2c3d4e5f", "2024-05-01T10:00:00Z",
               "application/json", "1700000000000000", "{}x", "{", "", "=", "1.2.3", "www.example.com", "100%", "abcdefghijklmnopqrstuvwx"].allSatisfy { kinds($0).isEmpty },
              "a name, a word, an identifier, a hash, a date or a number is not taken for one")
        let cookie = "session=\(token); Path=/; Expires=Wed, 21 Oct 2026 07:28:00 GMT; HttpOnly" as NSString
        let address = "> GET /cb?state=eyJhIjoxLCJiIjpbXX0&id_token=\(token)&n=1 HTTP/1.1" as NSString
        func offered(_ t: NSString, _ mark: String) -> [EncodedValue.Kind] { EncodedValue.offers(in: t, at: t.range(of: mark).location + 1, whole: true).map(\.kind) }
        check(offered(cookie, "eyJ") == [.jwt] && offered(cookie, "session") == [.jwt] && offered(cookie, "HttpOnly").isEmpty && offered(cookie, "Path").isEmpty
              && offered(address, "eyJhIjox") == [.base64] && offered(address, "id_token") == [.jwt] && offered(address, "GET").isEmpty
              && EncodedValue.offers(in: address, at: 0, selected: "SGVsbG8=").map(\.kind) == [.base64],
              "in a cookie and in an address, the value under the pointer is the one offered")
        return results
    }

    private static func tokens() -> [Result] {
        var results: [Result] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: "utilities, JWT: " + what)) }
        typealias V = JWTVectors
        func jwt(_ t: String) -> JWT? { try? JWT.decode(t) }
        let secret = Data("demo-secret".utf8)

        let t = jwt(V.hs256)
        check(t?.algorithm == "HS256" && t?.payload.contains("Ada Example") == true && t?.header == #"{"alg":"HS256","typ":"JWT"}"#
              && ["", "a.b", "a.b.c", "eyJhIjoxfQ.e30.", V.hs256 + ".x"].allSatisfy { jwt($0) == nil }, "a token is read; what is not one is refused")
        check(t?.check(secret: Data()) == .notChecked && jwt(V.rs256)?.check(publicKey: " \n") == .notChecked, "without a key a token is not checked, never valid")
        check([V.hs256, V.hs384, V.hs512].allSatisfy { jwt($0)?.check(secret: secret) == .valid && jwt($0)?.check(secret: Data("other".utf8)) == .invalid },
              "HS256, HS384 and HS512 made with another program are right with their secret and wrong with another")
        // The same signature under another payload.
        let parts = V.hs256.split(separator: ".").map(String.init)
        let forged = [parts[0], Base64Text.encode(Data(#"{"sub":"1"}"#.utf8), urlSafe: true, padding: false), parts[2]].joined(separator: ".")
        check(jwt(forged)?.check(secret: secret) == .invalid && jwt(parts[0] + "." + parts[1] + ".")?.check(secret: secret) == .invalid,
              "a payload that was changed, or a token whose signature was taken away, is wrong")
        let jwk = #"{"kty":"RSA","kid":"k1","n":"\#(V.rsaModulus)","e":"AQAB"}"#
        check([V.rsaPEM, V.rsaPKCS1, V.rsaCertificate, jwk, #"{"keys":[\#(jwk)]}"#].allSatisfy { jwt(V.rs256)?.check(publicKey: $0) == .valid }
              && jwt(V.ps384)?.check(publicKey: V.rsaPEM) == .valid, "RS256 and PS384 with a public key as PEM (both forms), certificate, JWK and JWKS")
        let ec = #"{"kty":"EC","crv":"P-256","x":"\#(V.es256X)","y":"\#(V.es256Y)"}"#
        check(jwt(V.es256)?.check(publicKey: V.es256PEM) == .valid && jwt(V.es256)?.check(publicKey: ec) == .valid && jwt(V.es384)?.check(publicKey: V.es384PEM) == .valid
              && jwt(V.es512)?.check(publicKey: V.es512PEM) == .valid && jwt(V.eddsa)?.check(publicKey: V.eddsaPEM) == .valid, "ES256, ES384, ES512 and EdDSA with theirs")
        func isProblem(_ c: JWT.Check?) -> Bool { if case .problem? = c { true } else { false } }
        let other = V.rs256.split(separator: ".").map(String.init)
        check(jwt([other[0], parts[1], String(other[2].reversed())].joined(separator: "."))?.check(publicKey: V.rsaPEM) == .invalid
              && isProblem(jwt(V.rs256)?.check(publicKey: V.es256PEM)) && isProblem(jwt(V.es256)?.check(publicKey: "hello"))
              && isProblem(jwt(V.es256)?.check(publicKey: "-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----"))
              && isProblem(jwt(V.rs256)?.check(secret: secret)), "a signature of another text is wrong; a key of another kind, or a private one, is said to be so")

        // Signed again: order and numbers as written, `alg` made to agree.
        let payload = "{\n  \"z\": 1.50,\n  \"a\": \"é\"\n}"
        let made = try? JWT.sign(header: #"{"typ":"JWT","alg":"RS256","kid":"k1"}"#, payload: payload, algorithm: "HS384", secret: secret)
        let back = made.flatMap(jwt)
        check(back?.check(secret: secret) == .valid && back?.algorithm == "HS384" && back?.payload == #"{"z":1.50,"a":"é"}"# && back?.header == #"{"typ":"JWT","alg":"HS384","kid":"k1"}"#
              && (try? JWT.sign(header: "{}", payload: "{x}", algorithm: "HS256", secret: secret)) == nil
              && (try? JWT.sign(header: "{}", payload: "{}", algorithm: "HS256", secret: Data())) == nil, "a token signed here is right with its secret, and keeps what was written")
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func state(_ p: String) -> JWT.Dates.State { JWT.Dates(payload: p).state(now: now) }
        check(state(#"{"exp":1700000000}"#) == .expired && state(#"{"exp":1700000001.5}"#) == .current && state(#"{"nbf":1700000060,"exp":1700003600}"#) == .notYet
              && state(#"{"iat":1}"#) == .none && state(#"{"exp":true}"#) == .none && state(#"{"exp":1e300}"#) == .none && state("x") == .none,
              "expired, not yet and in time are told from exp and nbf")

        var e = JWTEditing()
        e.token = V.hs256
        let read = e.check == .notChecked && !e.isEdited && e.payload.contains("\n  \"sub\": \"2041\"")
        e.secret = "demo-secret"
        let right = e.check == .valid
        e.payload = e.payload.replacingOccurrences(of: "2041", with: "7")
        let edited = e.isEdited
        e.sign()
        check(read && right && edited && !e.isEdited && e.check == .valid && e.token != V.hs256 && e.signProblem == nil
              && jwt(e.token)?.payload.contains(#""sub":"7""#) == true, "the page: read is not checked; the secret checks it; edited and signed, it is another token")
        e.secret = "ZGVtby1zZWNyZXQ"; e.secretIsBase64 = true; e.token = V.hs256
        let encoded = e.check == .valid
        e.secret = "?"
        check(encoded && isProblem(e.check), "the page: a secret in Base64 is its bytes")
        return results
    }

    @MainActor private static func views() -> [Result] {
        var results: [Result] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: "utilities: " + what)) }
        // The code view: the text of a JSON, not its escapes; a parameter of an address inside one; a selection.
        let c = CodeFoldController()
        let scroll = c.makeScrollView(lineNumbers: true)
        scroll.frame = NSRect(x: 0, y: 0, width: 5000, height: 300)
        let inner = #"{"a":[1,2],"t":"x"}"#
        let text = "{\n  \"id\": 7,\n  \"raw\": \(JSONText.escape(inner)),\n  \"token\": \"\(JWTVectors.hs256)\",\n  \"link\": \"https://example.com/?a=1&t=SGVsbG8gd29ybGQh\",\n  \"name\": \"Ada Example\"\n}"
        c.show(CodeDocument.make(text: text, language: .json))
        guard let tv = scroll.documentView as? FoldingTextView, let lm = tv.layoutManager, let tc = tv.textContainer else { check(false, "the code view is there"); return results }
        tv.setFrameSize(NSSize(width: 4900, height: 300))
        lm.ensureLayout(for: tc)
        func point(_ v: NSTextView, _ s: String) -> NSPoint {
            guard let lm = v.layoutManager, let tc = v.textContainer else { return .zero }
            let r = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: NSRange(location: (v.string as NSString).range(of: s).location, length: 1), actualCharacterRange: nil), in: tc)
            return NSPoint(x: r.midX + v.textContainerOrigin.x, y: r.midY + v.textContainerOrigin.y)
        }
        check(tv.offers(at: point(tv, "[1,2]")) == [EncodedValue(kind: .json, text: inner)] && tv.offers(at: point(tv, "eyJ")) == [EncodedValue(kind: .jwt, text: JWTVectors.hs256)]
              && tv.offers(at: point(tv, "SGVs")) == [EncodedValue(kind: .base64, text: "SGVsbG8gd29ybGQh")]
              && tv.offers(at: point(tv, "Ada")).isEmpty && tv.offers(at: point(tv, "7,")).isEmpty && tv.offers(at: NSPoint(x: 4800, y: 200)).isEmpty,
              "the body offers what is encoded in the text under the pointer, and nothing elsewhere")
        tv.setSelectedRange((tv.string as NSString).range(of: "SGVsbG8gd29y"))
        let selected = tv.offers(at: point(tv, "SGVs"))
        check(selected.isEmpty == EncodedValue.detect("SGVsbG8gd29y").isEmpty, "a selection is taken as it is")

        let h = HintTextView.make()
        h.header = "Cookie"
        h.setFrameSize(NSSize(width: 4000, height: 60)); h.textContainer?.containerSize = NSSize(width: 4000, height: 1000)
        h.string = "Bearer " + JWTVectors.hs256
        let whole = h.offers(at: point(h, "Bearer"))
        h.string = "theme=dark; data=%7B%22a%22%3A1%7D; Path=/"
        check(whole.map(\.kind) == [.jwt] && h.offers(at: point(h, "%7B")).map(\.kind) == [.json, .url] && h.offers(at: point(h, "dark")).isEmpty,
              "a header and a cookie offer theirs")
        let menu = NSMenu(); menu.addItem(withTitle: "x", action: nil, keyEquivalent: "")
        DecodeMenu.add(EncodedValue.detect("%7B%22a%22%3A1%7D"), to: menu)
        DecodeMenu.add([], to: menu)
        check(menu.items.map(\.title) == [L("Abrir el JSON en Utilidades"), L("Abrir descodificado de URL"), "", "x"] && menu.items[0].target != nil, "the menu has them first, apart from the rest")

        // What is opened lands decoded.
        let m = UtilitiesModel()
        m.load(EncodedValue(kind: .base64, text: "SGVsbG8="))
        let base64 = m.tool == .base64 && m.conversion?.run(m.input) == .text("Hello")
        m.swap("Hello")
        let swapped = m.input == "Hello" && m.conversion?.run(m.input) == .text("SGVsbG8=")
        m.load(EncodedValue(kind: .json, text: JSONText.escape(inner)))
        let json = m.tool == .json && m.conversion?.run(m.input) == .text(BodyFormatter.indentJSON(inner))
        m.load(EncodedValue(kind: .jwt, text: JWTVectors.es256))
        check(base64 && swapped && json && m.tool == .jwt && m.jwt.decoded?.algorithm == "ES256" && m.jwt.check == .notChecked,
              "a value opened in Utilities is there, decoded, and a token is not said to be right")

        let keys = ["Utilidades", "Abrir Utilidades", "Clave SSH", "Descodificar", "Codificar", "Dar formato", "Compactar", "Entrada", "Resultado", "Pegar", "Vaciar", "Firmar",
                    "Abrir el JWT en Utilidades", "Abrir el JSON en Utilidades", "Abrir descodificado de Base64", "Abrir descodificado de URL",
                    "Firma sin comprobar (%@)", "Firma correcta (%@)", "La firma no es de esta clave, o el token se ha cambiado", "Caducado", "Todavía no vale", "Dentro de plazo",
                    "Crear y guardar…", "Ya existe «%@»: elige otro nombre. Vola no sobrescribe claves."]
        for lang in ["ca", "en"] {
            let table = SelfTest.localizationTable(lang)
            let missing = keys.filter { (table[$0] ?? "").isEmpty }
            check(missing.isEmpty, "every text is translated to \(lang)\(missing.isEmpty ? "" : ": " + missing.joined(separator: " | "))")
        }
        return results
    }

    /// Real keys, in the test folder and nowhere else.
    private static func keys(_ folder: URL) async -> [Result] {
        var results: [Result] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: "utilities, SSH key: " + what)) }
        let fm = FileManager.default
        let dir = folder.appendingPathComponent("ssh-\(UUID().uuidString)")
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: dir) }
            func mode(_ u: URL) -> Int { ((try? fm.attributesOfItem(atPath: u.path))?[.posixPermissions] as? Int) ?? 0 }
            /// Whether ssh-keygen itself opens the private key with this passphrase, and gives the same public one.
            func opens(_ p: SSHKeyMaker.Pair, _ passphrase: String) -> Bool {
                let k = Process(), out = Pipe(), input = Pipe()
                k.executableURL = URL(fileURLWithPath: "/bin/sh")
                k.arguments = ["-c", "IFS= read -r p; exec /usr/bin/ssh-keygen -y -P \"$p\" -f \"$1\"", "sh", p.privateFile.path]
                k.standardOutput = out; k.standardError = FileHandle.nullDevice; k.standardInput = input
                try? input.fileHandleForWriting.write(contentsOf: Data((passphrase + "\n").utf8))
                try? input.fileHandleForWriting.close()
                guard (try? k.run()) != nil else { return false }
                k.waitUntilExit()
                let line = String(decoding: (try? out.fileHandleForReading.readToEnd()) ?? Data(), as: UTF8.self)
                return k.terminationStatus == 0 && line.split(separator: " ").prefix(2) == p.publicKey.split(separator: " ").prefix(2)
            }
            let plain = try await SSHKeyMaker.make(.ed25519, comment: "demo key", passphrase: "", at: dir.appendingPathComponent("a key"))
            check(plain.publicKey.hasPrefix("ssh-ed25519 ") && plain.publicKey.hasSuffix(" demo key") && plain.fingerprint.hasPrefix("SHA256:")
                  && mode(plain.privateFile) == 0o600 && opens(plain, ""), "Ed25519: made by ssh-keygen, readable only by its owner")
            let locked = try await SSHKeyMaker.make(.ed25519, comment: "-N portátil \"$1\" ñ", passphrase: "demo \"pass\" ñ $1", at: dir.appendingPathComponent("locked"))
            check(opens(locked, "demo \"pass\" ñ $1") && !opens(locked, "") && Array(locked.publicKey.utf8).suffix(20) == Array("-N portátil \"$1\" ñ".utf8).suffix(20), "a passphrase is the one typed, whatever is in it")
            let rsa = try await SSHKeyMaker.make(.rsa4096, comment: "", passphrase: "", at: dir.appendingPathComponent("rsa"))
            let size = Data(base64Encoded: rsa.publicKey.split(separator: " ")[1].description)?.count ?? 0
            check(rsa.publicKey.hasPrefix("ssh-rsa ") && size > 512 && mode(rsa.privateFile) == 0o600, "RSA of 4096 bits")
            let before = try Data(contentsOf: plain.publicFile)
            let again = try? await SSHKeyMaker.make(.ed25519, comment: "x", passphrase: "", at: plain.privateFile)
            try fm.removeItem(at: plain.privateFile)
            let beside = try? await SSHKeyMaker.make(.ed25519, comment: "x", passphrase: "", at: plain.privateFile)
            let after = try Data(contentsOf: plain.publicFile)
            check(again == nil && beside == nil && !fm.fileExists(atPath: plain.privateFile.path) && after == before, "nothing that exists is written over, the .pub included")
            let nowhere = try? await SSHKeyMaker.make(.ed25519, comment: "", passphrase: "", at: dir.appendingPathComponent("no/such/key"))
            let left = ((try? fm.contentsOfDirectory(atPath: fm.temporaryDirectory.path)) ?? []).filter { $0.hasPrefix("vola-ssh-") }
            check(nowhere == nil && left.isEmpty, "a folder that is not there is an error, and the helper's folder is always removed")
        } catch { check(false, "made: \(error.localizedDescription)") }
        return results
    }
}

/// Tokens and public keys made outside the app, with OpenSSL and Python's `hmac`, from invented keys that were thrown
/// away: what the check of a signature is tried on.
enum JWTVectors {
    static let hs256 = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIyMDQxIiwibmFtZSI6IkFkYSBFeGFtcGxlIiwiaWF0IjoxNzAwMDAwMDAwLCJleHAiOjE3MDAwMDM2MDB9.f-cQkUVd4ElprpjRGCFKTE2pmqVMxALtvb1q5pODL3U"
    static let hs384 = "eyJhbGciOiJIUzM4NCIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIyMDQxIiwibmFtZSI6IkFkYSBFeGFtcGxlIiwiaWF0IjoxNzAwMDAwMDAwLCJleHAiOjE3MDAwMDM2MDB9.Cy7rzu8a_LihIJGh1IDKPpE4JUxddN_k2B1DMd2s2QEdhMZVBBsCfn8HjUBBGIED"
    static let hs512 = "eyJhbGciOiJIUzUxMiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIyMDQxIiwibmFtZSI6IkFkYSBFeGFtcGxlIiwiaWF0IjoxNzAwMDAwMDAwLCJleHAiOjE3MDAwMDM2MDB9.ajZeIOBoqlunz1qKheEw8rGywBVnWrzLqy2R41YBG3mkCYcvxNYIMOk9cUI_O6EMAWlpd05DJ7BVqRGT_-LL8g"
    static let rsaPEM = """
        -----BEGIN PUBLIC KEY-----
        MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAoqsORnuoK8HDR0dq+vWg
        hr6gQ/yxkvHdRC/y6GY8xccXwrkJVlN92UR9WeurscTPyAG0SNnc+316shzQrHdS
        TA7yNxX91trDfJ5zzOWRDcojis0NXhsSKPfBaVbFraCbDd6G1fk5ORwm2vaAhmC5
        //TGz41CNwm/855wzjc3Pet+DNOZSPsyM2jdlSFFMBuL3zy4J674Yk4mSrZR3zws
        5TB/uqVbt2pSwUcABkc7bHGrZleoDUOOhfyb5vWgPyrwsV9FOrnerXBijTDRvIck
        luiil4ELKJ2NG8kFeXbfr4sTAqv0+oZus62igAFN9gXPDAUn5hF4TyrLKhHBNNoA
        eQIDAQAB
        -----END PUBLIC KEY-----
        """
    static let rsaPKCS1 = """
        -----BEGIN RSA PUBLIC KEY-----
        MIIBCgKCAQEAoqsORnuoK8HDR0dq+vWghr6gQ/yxkvHdRC/y6GY8xccXwrkJVlN9
        2UR9WeurscTPyAG0SNnc+316shzQrHdSTA7yNxX91trDfJ5zzOWRDcojis0NXhsS
        KPfBaVbFraCbDd6G1fk5ORwm2vaAhmC5//TGz41CNwm/855wzjc3Pet+DNOZSPsy
        M2jdlSFFMBuL3zy4J674Yk4mSrZR3zws5TB/uqVbt2pSwUcABkc7bHGrZleoDUOO
        hfyb5vWgPyrwsV9FOrnerXBijTDRvIckluiil4ELKJ2NG8kFeXbfr4sTAqv0+oZu
        s62igAFN9gXPDAUn5hF4TyrLKhHBNNoAeQIDAQAB
        -----END RSA PUBLIC KEY-----
        """
    static let rsaCertificate = """
        -----BEGIN CERTIFICATE-----
        MIIC7jCCAdagAwIBAgIUNR26F4CJ/i6UJfWIFQlXQSM+4a8wDQYJKoZIhvcNAQEL
        BQAwFzEVMBMGA1UEAwwMZXhhbXBsZS50ZXN0MB4XDTI2MTIyNDE1MjYzNFoXDTM2
        MTIyMTE1MjYzNFowFzEVMBMGA1UEAwwMZXhhbXBsZS50ZXN0MIIBIjANBgkqhkiG
        9w0BAQEFAAOCAQ8AMIIBCgKCAQEAoqsORnuoK8HDR0dq+vWghr6gQ/yxkvHdRC/y
        6GY8xccXwrkJVlN92UR9WeurscTPyAG0SNnc+316shzQrHdSTA7yNxX91trDfJ5z
        zOWRDcojis0NXhsSKPfBaVbFraCbDd6G1fk5ORwm2vaAhmC5//TGz41CNwm/855w
        zjc3Pet+DNOZSPsyM2jdlSFFMBuL3zy4J674Yk4mSrZR3zws5TB/uqVbt2pSwUcA
        Bkc7bHGrZleoDUOOhfyb5vWgPyrwsV9FOrnerXBijTDRvIckluiil4ELKJ2NG8kF
        eXbfr4sTAqv0+oZus62igAFN9gXPDAUn5hF4TyrLKhHBNNoAeQIDAQABozIwMDAd
        BgNVHQ4EFgQU+Z+l4xiyg2moLaUnXpBbtJNgXzcwDwYDVR0TAQH/BAUwAwEB/zAN
        BgkqhkiG9w0BAQsFAAOCAQEAn05TP3uUOK85oMobrwTOYKdE9A6vRs3XIs031gTc
        8FA7HR+njaulIKzHNVG0y81Y2MeU/PFdDGmbanpWBhyUyFyoZJsOxG6tATIfWCSy
        mlEvwvEyr91TRJPlELfeOCYSWHRtAkeYidm91/o0av7pYH3ARC5Jp2/CoeL2rRsL
        rMFswa0UlkVFIE4WsdOh1fOD0d+77jBIG1BCBdwi2aIMLfpkAqwBzTW+0jIInzv/
        3POPnOF79TCIZKVJSGYnUHRkSjhlejoTC3hMwnVblfTUzXPNIV8RRGATHlZCamV9
        m47CKWwUEgPv/b453imRNU8+DZgV7Rp4F0gRJ137s4U9lg==
        -----END CERTIFICATE-----
        """
    static let rsaModulus = "oqsORnuoK8HDR0dq-vWghr6gQ_yxkvHdRC_y6GY8xccXwrkJVlN92UR9WeurscTPyAG0SNnc-316shzQrHdSTA7yNxX91trDfJ5zzOWRDcojis0NXhsSKPfBaVbFraCbDd6G1fk5ORwm2vaAhmC5__TGz41CNwm_855wzjc3Pet-DNOZSPsyM2jdlSFFMBuL3zy4J674Yk4mSrZR3zws5TB_uqVbt2pSwUcABkc7bHGrZleoDUOOhfyb5vWgPyrwsV9FOrnerXBijTDRvIckluiil4ELKJ2NG8kFeXbfr4sTAqv0-oZus62igAFN9gXPDAUn5hF4TyrLKhHBNNoAeQ"
    static let rs256 = "eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIyMDQxIiwibmFtZSI6IkFkYSBFeGFtcGxlIiwiaWF0IjoxNzAwMDAwMDAwLCJleHAiOjE3MDAwMDM2MDB9.nxvyOsocnnKhA2Zn0Q3Jz2XN7b1YoQlyrRBrgrbT-fBqIOaLxnw0EiXzKnfSyYsRujRys0LcaLVUu1qQcA-p_Qp_lgcCBeikV1szUJbIZ5U6pdEfh1BDqCmzcsNu48ashy5lWRAsfSBw7-nH2eVWkk7K56Ijg-vUJ0O1C02xO8F47q198L51jxEBzG6LrVWskQ5Rrms3Nf4Be0ohZ7lgOCMQB7fkcAFtkvaZbAB5ua5VVCxr-KqvD6qnLKWiiC5t_maFJR3oG6yTjX1jQ6UHHb5RB4AXrcZ-geFGi3dzvChNT9bCw2QwZ55bUF51p-w70nmE4Qj3cV8AFjuOj8k0PQ"
    static let ps384 = "eyJhbGciOiJQUzM4NCIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIyMDQxIiwibmFtZSI6IkFkYSBFeGFtcGxlIiwiaWF0IjoxNzAwMDAwMDAwLCJleHAiOjE3MDAwMDM2MDB9.OoDJn1ZcDU4pSp5ltGXv-GjSikoEfZP90Pt8VecGNV7mlb6xnYmmu8vdI4zjyOdBDB2h8BNechv-fwrras80YifpaymdQk7MJblZ5-kR2OSMY6_UE5X0HIVwNjFCKzyBdWUCGw9Wne97zaGgXhVC6f94ED1CS-tp1O3TNfDH-VyQwIIgsXCOJeN5QueyBpBl53UmHJKy2i8YpF_lrsJG_LENTlGmeKefw5rPjXJnvq3GMg1zF7cJDhnBDC5p95cg3bxgSCqQiVHBnJj9prALvmfRk94Fn-iuaw-mK2Sxh8-J82stGsemB0WEapLYNFqUluP5TZyw9Gs9OFWjfQ_xqQ"
    static let es256PEM = """
        -----BEGIN PUBLIC KEY-----
        MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEw+pw+IaqeF5urvRWtkpA/723qph4
        sY7SjDTlGknPeRtUVOEXPwsoP5Mk5iIkeNM59n6rOsbzM8S7AOXoNZX06A==
        -----END PUBLIC KEY-----
        """
    static let es256 = "eyJhbGciOiJFUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIyMDQxIiwibmFtZSI6IkFkYSBFeGFtcGxlIiwiaWF0IjoxNzAwMDAwMDAwLCJleHAiOjE3MDAwMDM2MDB9.QgZh7nP7tzl3c4g6L2L2qoWsUZHf8vwyg83B7vu3C06pzptaK1uDwKxFT45cQN57J7VWvS_QggaI5QIN4ebktA"
    static let es256X = "w-pw-IaqeF5urvRWtkpA_723qph4sY7SjDTlGknPeRs"
    static let es256Y = "VFThFz8LKD-TJOYiJHjTOfZ-qzrG8zPEuwDl6DWV9Og"
    static let es384PEM = """
        -----BEGIN PUBLIC KEY-----
        MHYwEAYHKoZIzj0CAQYFK4EEACIDYgAEQ3TOdFgCJzIqncyPeZJlJ5ugdy1NTkdI
        ufylLeV1nMxexSEfbro8SYVyMl1bM5Vj2mZ/LTj9//HdU0wntf4G8BHdukct3Qcq
        ChrUWdkBDFtsoLnL1lWltAIe+fSr+P6Z
        -----END PUBLIC KEY-----
        """
    static let es384 = "eyJhbGciOiJFUzM4NCIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIyMDQxIiwibmFtZSI6IkFkYSBFeGFtcGxlIiwiaWF0IjoxNzAwMDAwMDAwLCJleHAiOjE3MDAwMDM2MDB9.d2nbEFB9huOZQywMl8rvhgpiJnA8Nk0jNOszgR5fxDKdiriwv11E13i1YTLu0CauKWQ3dky5HXtmRlfGavQOgeSU9UQp_3ZVoCgHNzD5AXq5yMU-Dow9HVPoYi8PTWES"
    static let es512PEM = """
        -----BEGIN PUBLIC KEY-----
        MIGbMBAGByqGSM49AgEGBSuBBAAjA4GGAAQByUCE3RSnYQDs4QK6EodWGXUoCeNv
        r8NNSpdJmGelSUjwL2/GWzJ8f/LmgAdIM6nbjh1ZuPkk/7pr6/s4M3OBVDQA4Evn
        iwFzDJjvn4Dbvm99A3KQ0WWb13VgGPLaO7t5+qPIlhcJGmLrtmbmkdpmeDUFeya9
        ntu1MOXHGa7AoolnnHQ=
        -----END PUBLIC KEY-----
        """
    static let es512 = "eyJhbGciOiJFUzUxMiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIyMDQxIiwibmFtZSI6IkFkYSBFeGFtcGxlIiwiaWF0IjoxNzAwMDAwMDAwLCJleHAiOjE3MDAwMDM2MDB9.Ad1cWE720TG_ISEFLnvLMwOoRi0wO7vBRXEros8pBLtEa87rLtDtNMgLSJxKdfdkDOdBVgmMWXQTlQyuvwezjYRdARQ7d28Lge4ZW2xF1IP0XkXen15Frc1ozUFJm6Zv5V2Dkz2JOMqTJmW5PksKR_5gn32A5abKITiKcyrOiK7c6qik"
    static let eddsaPEM = """
        -----BEGIN PUBLIC KEY-----
        MCowBQYDK2VwAyEAEQAgnh7Qh70NTIqwt2M9UQr19mAaqCeeY6lukWrgfu0=
        -----END PUBLIC KEY-----
        """
    static let eddsa = "eyJhbGciOiJFZERTQSIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIyMDQxIiwibmFtZSI6IkFkYSBFeGFtcGxlIiwiaWF0IjoxNzAwMDAwMDAwLCJleHAiOjE3MDAwMDM2MDB9.MQMCeYhiYkDAWrE52zpd0gce6u6ZQounNzoeaRiPDilkxj-nWgCn93EFeDWgEtRSVtNFFyY6jWNPCCtiCyptDA"
}
