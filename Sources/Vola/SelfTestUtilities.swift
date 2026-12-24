import AppKit

/// The Utilities window (Conversions.swift, JWT.swift, SSHKeyMaker.swift, UtilitiesView.swift): the conversions as pure
/// functions, the check of a token's signature against tokens signed elsewhere, what a value of a response is offered
/// to be opened as, and real SSH keys in the test folder. No network; every value invented.
enum SelfTestUtilities {
    typealias Result = SelfTestSidebar.Result

    static func run(folder: URL) async -> [Result] {
        var results = conversions() + tokens() + digests()
        results += await files(folder)
        // The templates' `hash` tag goes through the same code; a name it does not know is SHA-256, as before.
        let renderer = Renderer(context: .object([]), provider: nil)
        let tags = [("md5", "hex", "900150983cd24fb0d6963f7d28e17f72"), ("sha1", "hex", "a9993e364706816aba3e25717850c26c9cd0d89d"), ("sha512", "base64", "3a81oZNherrMQXNJriBBMRLm+k6JqX6iCp7u5ktV05ohkpkqJ0/BqDa6PCOj/uu9RU1EI2Q86A4qmslPpUyknw=="),
                    ("other", "hex", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")]
        var same = true
        for t in tags {
            let made = try? await renderer.render("{% hash '\(t.0)', '\(t.1)', 'abc' %}")
            same = same && made == t.2
        }
        results.append(Result(ok: same, what: "utilities, hash: the hash tag of the templates gives what it gave"))
        results += await MainActor.run { views() + generators() }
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

    private static func digests() -> [Result] {
        var results: [Result] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: "utilities, hash: " + what)) }
        typealias V = DigestVectors
        func hex(_ d: Data?) -> String { d.map { HexText.encode($0) } ?? "" }

        check(V.md5.count == 7 && V.md5.allSatisfy { hex(Digests.hashes(of: Data($0.text.utf8)).values[.md5]) == $0.hash }, "MD5: the seven texts of RFC 1321")
        for a in DigestAlgorithm.allCases where a != .md5 {
            let of = V.sha.filter { $0.algorithm == a }
            check(of.count == 3 && of.allSatisfy { hex(Digests.hashes(of: $0.data).values[a]) == $0.hash && $0.hash.count == a.size * 2 }, "\(a.rawValue): those of FIPS 180, a million letters included")
        }
        for a in DigestAlgorithm.allCases {
            let of = V.hmac.filter { $0.algorithm == a }
            check(of.count >= 6 && of.allSatisfy { hex(Digests.macs(of: $0.data, key: $0.key).values[a]) == $0.mac },
                  "HMAC with \(a.rawValue): the \(of.count) of RFC \(a == .md5 || a == .sha1 ? "2202" : "4231"), keys longer than a block included")
        }

        // Compared with what was given, however it is written.
        let abc = Digests.hashes(of: Data("abc".utf8))
        let sha = V.sha.first { $0.algorithm == .sha256 }!.hash, md5 = V.md5[2].hash
        let bytes = abc.values[.sha256]!
        let given = [sha, sha.uppercased(), "  \(sha)\n", "sha256=\(sha)", "sha256:\(sha)", "v1=\(sha)", "SHA2-256(stdin)= \(sha)", "\(sha)  file name.txt", "\(sha) *file.bin",
                     "X-Hub-Signature-256: sha256=\(sha)", ByteEncoding.base64.encode(bytes), "sha256-" + ByteEncoding.base64.encode(bytes), "sha256=" + ByteEncoding.base64.encode(bytes),
                     ByteEncoding.base64URL.encode(bytes), "SHA256:" + ByteEncoding.base64URL.encode(bytes), "t=1700000000,v1=\(sha)", "\"\(sha)\"", String(sha.enumerated().flatMap { $0 > 0 && $0 % 2 == 0 ? [":", $1] : [$1] })]
        let wrong = given.filter { abc.compare($0) != .matches(.sha256) }
        check(wrong.isEmpty, "one is recognised in hexadecimal, Base64 and Base64URL, with a prefix, a file's name or a header's\(wrong.isEmpty ? "" : ": " + wrong.joined(separator: " | "))")
        let every = DigestAlgorithm.allCases.allSatisfy { a in ByteEncoding.allCases.allSatisfy { abc.compare($0.encode(abc.values[a]!)) == .matches(a) && abc.compare("x=" + $0.encode(abc.values[a]!)) == .matches(a) } }
        check(every && abc.compare("MD5 (\"abc\") = " + md5) == .matches(.md5), "each algorithm in each of the three")
        let last = String(sha.dropLast()) + (sha.hasSuffix("0") ? "1" : "0"), first = (sha.hasPrefix("0") ? "1" : "0") + sha.dropFirst()
        check(abc.compare(last) == .differs(.sha256) && abc.compare(first) == .differs(.sha256) && abc.compare(V.md5[0].hash) == .differs(.md5)
              && abc.compare(" \n") == .none && abc.compare("hello") == .unreadable && abc.compare(String(sha.dropLast(2))) == .unreadable && abc.compare("sha256=") == .unreadable,
              "one that differs in its first or last digit does not match, and a cut one or a word is not a hash")
        check(Digests.same(bytes, bytes) && !Digests.same(bytes, bytes.dropLast()) && !Digests.same(Data(), bytes) && Digests.same(bytes.dropFirst(), Data(bytes.dropFirst())), "two are compared whole")

        // The HMAC page: what was signed elsewhere, with its key written in each way.
        let v = V.hmac.first { $0.algorithm == .sha256 && $0.key == Data("Jefe".utf8) }!
        func form(_ key: String, _ e: HMACForm.KeyEncoding, _ signature: String, _ a: DigestAlgorithm = .sha256) -> HMACForm {
            var f = HMACForm()
            f.algorithm = a; f.message = String(decoding: v.data, as: UTF8.self); f.key = key; f.keyEncoding = e; f.signature = signature
            if let w = f.work { f.digests = Digests.macs(of: Data(w.message.utf8), key: w.key); f.done = w }
            return f
        }
        check(form("Jefe", .text, "sha256=" + v.mac).check == .valid && form("4a 65:66 65", .hex, v.mac.uppercased()).check == .valid
              && form("SmVmZQ==", .base64, ByteEncoding.base64URL.encode((try? HexText.decode(v.mac)) ?? Data())).check == .valid, "a signature is right with the key as text, hexadecimal or Base64")
        check(form("jefe", .text, v.mac).check == .invalid && form("Jefe", .text, v.mac, .sha512).check == .other(.sha256) && form("Jefe", .text, "").check == .notChecked
              && form("Jefe", .text, "abc").check == .unreadable && form("", .text, v.mac).check == .notChecked && form("4g", .hex, v.mac).check == .notChecked
              && form("4g", .hex, v.mac).keyProblem != nil && form("", .hex, "").keyProblem == nil,
              "wrong with another key; with another algorithm it says which; without a key, nothing is said")
        var late = form("Jefe", .text, v.mac)
        late.message += "\n"
        check(late.check == .notChecked && late.current == nil, "while the message has changed and its signature is not worked out yet, the old one says nothing")

        // Hexadecimal and HTML.
        func fails<T>(_ f: () throws -> T) -> Bool { (try? f()) == nil }
        let cafe = Data("Café".utf8)
        check(HexText.encode(cafe) == "436166c3a9" && HexText.encode(cafe, spaced: true) == "43 61 66 c3 a9"
              && ["436166c3a9", "43 61 66 C3 A9", "0x43, 0x61, 0x66, 0xC3, 0xA9", "43:61:66\n:c3-a9", #"\x43\x61\x66\xc3\xa9"#, "0x436166c3a9"].allSatisfy { (try? HexText.decode($0)) == cafe }
              && (try? HexText.decode("00 0a")) == Data([0, 10]) && ["436", "4 3", "zz", "0x4", "4x"].allSatisfy { t in fails { try HexText.decode(t) } }
              && Conversion.hexDecode.run("43 61 66 c3 a9") == .text("Café") && Conversion.hexDecode.run("ff00") == .bytes(Data([255, 0])) && Conversion.hexEncode(spaced: false).run("Café") == .text("436166c3a9"),
              "hexadecimal is written and read, together or apart; half a byte is refused")
        check(HTMLText.encode("<a href=\"x\">é & 'y'</a>", all: false) == "&lt;a href=&quot;x&quot;&gt;é &amp; &#39;y&#39;&lt;/a&gt;" && HTMLText.encode("é€😀", all: true) == "&#233;&#8364;&#128512;"
              && HTMLText.decode("&lt;b&gt; &eacute;&#233;&#xE9;&#XE9; &euro;&mdash;&#150; &apos;&quot; &nbsp;&yuml;&thetasym;&#128512;") == "<b> éééé €—– '\" \u{A0}ÿϑ😀"
              && HTMLText.decode("a & b &amp;amp; &nope; &eacute &#0; &#xD800; &#99999999; &; &") == "a & b &amp; &nope; &eacute &#0; &#xD800; &#99999999; &; &"
              && ["&<>\"'é€😀\n", "&amp;", "&&;"].allSatisfy { HTMLText.decode(HTMLText.encode($0, all: true)) == $0 },
              "HTML entities by name and by number, and what is not one stays as it was")
        return results
    }

    /// Files read in pieces: the published million letters, an empty one, one that is not there, a folder, a stop.
    private static func files(_ folder: URL) async -> [Result] {
        var results: [Result] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: "utilities, hash of a file: " + what)) }
        let fm = FileManager.default
        let dir = folder.appendingPathComponent("hash-\(UUID().uuidString)")
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: dir) }
            let million = dir.appendingPathComponent("a million"), empty = dir.appendingPathComponent("empty"), link = dir.appendingPathComponent("link")
            try DigestVectors.million.write(to: million)
            try Data().write(to: empty)
            try fm.createSymbolicLink(at: link, withDestinationURL: million)
            let whole = Digests.hashes(of: DigestVectors.million)
            var steps: [Int64] = [], sizes = Set<Int64>()
            // 999 does not divide the size: the last piece is shorter.
            let small = try Digests.hashes(ofFile: million, piece: 999) { steps.append($0); sizes.insert($1) }
            check(small == whole && small.count == 1_000_000 && steps.count == 1003 && steps.first == 0 && steps.last == 1_000_000 && steps == steps.sorted() && sizes == [1_000_000], "in pieces it is the same as at once, and says how far it is")
            check(DigestVectors.sha.filter { $0.data.count == 1_000_000 }.allSatisfy { HexText.encode(small.values[$0.algorithm]!) == $0.hash }, "the million letters of FIPS 180")
            check(try Digests.hashes(ofFile: empty) == Digests.hashes(of: Data()) && Digests.hashes(ofFile: link) == whole, "an empty file, and one through a link")
            check((try? Digests.hashes(ofFile: dir)) == nil && (try? Digests.hashes(ofFile: dir.appendingPathComponent("none"))) == nil && (try? Digests.hashes(ofFile: URL(fileURLWithPath: "/dev/zero"))) == nil,
                  "a folder, a file that is not there and a device are errors")
            let stopped = Task.detached { () -> Bool in
                withUnsafeCurrentTask { $0?.cancel() }
                do { _ = try Digests.hashes(ofFile: million, piece: 1); return false } catch { return error is CancellationError }
            }
            check(await stopped.value, "it stops when it is not wanted any more")
        } catch { check(false, "made: \(error.localizedDescription)") }

        // The window's conversions: what is not wanted any more gives nothing, and what came out is looked into.
        let nested = await Conversion.base64Decode.result("U0dWc2JHOD0")   // "SGVsbG8=", the Base64 of "Hello"
        let long = await Conversion.base64Encode(urlSafe: false, padding: true).result(String(repeating: "a", count: 900_000))
        let unwanted = await Task { withUnsafeCurrentTask { $0?.cancel() }; return await Conversion.base64Decode.result("SGVsbG8=") == nil }.value
        check(nested?.output == .text("SGVsbG8=") && nested?.next?.kind == .base64 && nested?.document != nil && long?.document != nil && long?.next == nil && unwanted,
              "a conversion says if what came out is encoded too, but for a text of megabytes, and gives nothing once cancelled")
        return results
    }

    @MainActor private static func generators() -> [Result] {
        var results: [Result] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: "utilities: " + what)) }

        // UUID.
        let form = /[0-9a-f]{8}-[0-9a-f]{4}-([0-9a-f])[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}/
        let four = (0..<200).compactMap { _ in try? UUIDText.v4() }, now = Date(timeIntervalSince1970: 1_645_557_742)
        let seven = (try? UUIDText.v7(100, now: now)) ?? []
        check(Set(four).count == 200 && four.allSatisfy { $0.wholeMatch(of: form)?.1 == "4" } && Set(seven).count == 100 && seven.allSatisfy { $0.wholeMatch(of: form)?.1 == "7" && $0.hasPrefix("017f22e2-79b0-7") },
              "UUID v4 and v7 as RFC 9562 lays them out, with the time of its example")
        check((0..<20).allSatisfy { _ in (try? UUIDText.v7(100, now: now)).map { $0 == $0.sorted() } == true }, "a hundred v7 made at once sort as they are listed")
        let ms: Int64 = 1_645_557_742_000
        check(UUIDText.read("017F22E2-79B0-7CC3-98C4-DC0C0C07398F") == .init(version: 7, ms: ms) && UUIDText.read("C232AB00-9414-11EC-B3C8-9F6BDECED846") == .init(version: 1, ms: ms)
              && UUIDText.read(" {919108f7-52d1-4320-9bac-f847db4148a8}\n") == .init(version: 4) && UUIDText.read("urn:uuid:919108f752d143209bacf847db4148a8") == .init(version: 4)
              && UUIDText.read("00000000-0000-0000-0000-000000000000")?.version == 0 && ["", "x", "919108f7-52d1-4320-9bac-f847db4148a", "919108f752d1-4320-9bac-f847db4148a8", "zz9108f7-52d1-4320-9bac-f847db4148a8"].allSatisfy { UUIDText.read($0) == nil },
              "a UUID is read: its version, and the date of the examples of RFC 9562")

        // Random secret.
        var r = SecretRecipe()
        r.symbols = true
        let all = Set(r.alphabet)
        let long = (0..<40).compactMap { _ in try? { var l = r; l.length = 1024; return try l.make() }() }
        check(long.count == 40 && long.allSatisfy { $0.count == 1024 && Set($0).isSubset(of: all) } && Set(long.joined()) == all && Set(long).count == 40, "a secret has its length and only its characters, all of them")
        r.noLookalikes = true
        let clear = Set(r.alphabet)
        r.lowercase = false; r.uppercase = false; r.symbols = false; r.length = 300
        let digits = try? r.make()
        r.digits = false
        check(clear.isDisjoint(with: "0Oo1lI") && digits?.count == 300 && digits?.allSatisfy { "23456789".contains($0) } == true && (try? r.make()) == nil && r.bits == 0, "without lookalikes, with digits alone, and none without characters")
        // Bytes past the last whole turn of the alphabet are not used: 62 characters fit four times in 248.
        var fed: [[UInt8]] = [[248, 255, 0, 61, 62, 247], [1, 1, 1]]
        var four62 = SecretRecipe(); four62.length = 5
        check((try? four62.make { _ in fed.removeFirst() }) == "a9a9b", "every character is as likely as the others")
        var b = SecretRecipe(); b.isBytes = true
        let sizes = ByteEncoding.allCases.allSatisfy { e in b.encoding = e; b.byteCount = 48; return (try? b.make()).flatMap { e == .hex ? try? HexText.decode($0) : try? Base64Text.decode($0) }?.count == 48 }
        check(sizes && b.bits == 384 && SecretRecipe().bits == 190 && (try? b.make { _ in throw ConversionError("x") }) == nil, "bytes in the three ways, the bits said, and no secret when the system gives no random numbers")

        // Unix time.
        let madrid = TimeZone(identifier: "Europe/Madrid")!
        func read(_ s: String, _ u: MomentText.Unit? = nil, _ z: TimeZone = .gmt) -> MomentText.Reading { MomentText.read(s, unit: u, zone: z) }
        check(read("1792567680") == .number(ms: 1_792_567_680_000, .seconds) && read(" 1792567680123\n") == .number(ms: 1_792_567_680_123, .milliseconds)
              && read("1792567680123456") == .number(ms: 1_792_567_680_123, .microseconds) && read("1792567680123456789") == .number(ms: 1_792_567_680_123, .nanoseconds)
              && read("1792567680.5") == .number(ms: 1_792_567_680_500, .seconds) && read("0") == .number(ms: 0, .seconds) && read("-1.5") == .number(ms: -1500, .seconds)
              && read("5000", .milliseconds) == .number(ms: 5000, .milliseconds) && read("") == .empty, "a number is seconds, milliseconds, microseconds or nanoseconds by its length, or as it is told")
        check(read("2026-10-21T07:28:00Z").ms == 1_792_567_680_000 && read("Wed, 21 Oct 2026 07:28:00 GMT").ms == 1_792_567_680_000 && read("2026-10-21 09:28", nil, madrid).ms == 1_792_567_680_000
              && read("2026-10-21 07:28").ms == 1_792_567_680_000 && read("2026-10-21T09:28:00+02:00", nil, madrid).ms == 1_792_567_680_000 && read("2026-01-21", nil, madrid).ms == 1_768_950_000_000,
              "a date is read in its zone, in UTC or in the Mac's hour")
        // Spain: from +01 to +02 on 29 March 2026 at 01:00 UTC, and back on 25 October.
        check(read("2026-03-29 01:59", nil, madrid).ms == 1_774_745_940_000 && read("2026-03-29 03:00", nil, madrid).ms == 1_774_746_000_000 && read("2026-10-25 04:00", nil, madrid).ms == 1_792_897_200_000,
              "also around a change of hour")
        func problem(_ s: String, _ u: MomentText.Unit? = nil) -> Bool { if case .problem = read(s, u) { true } else { false } }
        check(["x", "12:30", "2026-13-01", "2026-10-21 and more", "1e9", "99999999999999999999999", "1.2.3"].allSatisfy { problem($0) } && problem("999999999999999", .seconds), "what is no moment is said")
        check(MomentText.iso(1_792_567_680_000, zone: .gmt) == "2026-10-21T07:28:00Z" && MomentText.iso(1_792_567_680_045, zone: madrid) == "2026-10-21T09:28:00.045+02:00"
              && MomentText.http(1_792_567_680_999) == "Wed, 21 Oct 2026 07:28:00 GMT" && MomentText.iso(-1, zone: .gmt) == "1969-12-31T23:59:59.999Z" && MomentText.http(-1) == "Wed, 31 Dec 1969 23:59:59 GMT",
              "a moment is written as ISO 8601 and as HTTP")
        let old = ["0001-01-01T00:00:00Z", "1000-02-28T12:00:00Z", "1582-10-10T00:00:00Z", "9999-12-31T23:59:59Z"].filter { read($0).ms.map { MomentText.iso($0, zone: .gmt) } != $0 }
        check(old.isEmpty, "and comes back the same from year 1 to 9999\(old.isEmpty ? "" : ": " + old.joined(separator: " "))")
        check(Set(UtilitiesModel.Tool.groups.flatMap(\.tools)) == Set(UtilitiesModel.Tool.allCases) && UtilitiesModel.Tool.groups.flatMap(\.tools).count == UtilitiesModel.Tool.allCases.count, "every page is in the sidebar once")
        let m = UtilitiesModel()
        m.tool = .hex; m.input = "4869"
        let hex = m.conversion?.run(m.input) == .text("Hi")
        m.swap("Hi")
        m.tool = .html; m.input = "&lt;"
        check(hex && m.hexInput == "Hi" && m.hexEncodes && m.conversion?.run(m.input) == .text("<") && UtilitiesModel.Tool.allCases.allSatisfy { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: nil) != nil },
              "hexadecimal and HTML are pages as the other conversions, and every page has its symbol")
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

        // Short texts have their hashes at once, so nothing is blank between two keys; long ones and files wait.
        var typed = HashForm(), signed = HMACForm()
        typed.text = "abc"
        typed.hashIfShort()
        let atOnce = typed.current?.values[.md5].map { HexText.encode($0) } == "900150983cd24fb0d6963f7d28e17f72"
        typed.text = String(repeating: "a", count: 1_000_000)
        typed.hashIfShort()
        let waits = typed.current == nil
        typed.choose(URL(fileURLWithPath: "/etc/hosts"))
        typed.hashIfShort()
        signed.message = "what do ya want for nothing?"
        signed.signIfShort()
        let keyless = signed.current == nil
        signed.key = "Jefe"
        signed.signIfShort()
        check(atOnce && waits && typed.current == nil && keyless && signed.current?.values[.md5].map { HexText.encode($0) } == "750c783e6ab0b503eaa86e310a5db738",
              "short texts have their hashes and HMAC at once, long ones and files are left for later")

        // The Finder's service: a file on a pasteboard of its own, and one that holds none.
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        m.hash.isFile = false
        m.hash.expected = "d41d8cd98f00b204e9800998ecf8427e"
        board.clearContents()
        board.setString("not a file", forType: .string)
        let refused = FinderService.shared.take(board, into: m) == L("No ha llegado ningún archivo") && m.tool == .jwt && !m.hash.isFile
        board.clearContents()
        board.writeObjects([URL(fileURLWithPath: "/etc/hosts") as NSURL, URL(fileURLWithPath: "/etc/shells") as NSURL])
        check(refused && FinderService.shared.take(board, into: m) == nil && m.tool == .hash && m.hash.isFile
              && m.hash.file?.path == "/etc/hosts" && m.hash.expected.isEmpty, "a file from the Finder's service is put on the Hash page")
        if let services = Bundle.main.object(forInfoDictionaryKey: "NSServices") as? [[String: Any]] {
            let title = (services.first?["NSMenuItem"] as? [String: String])?["default"] ?? ""
            let message = services.first?["NSMessage"] as? String ?? ""
            let titled = ["es", "ca", "en"].filter { lang in
                guard let path = Bundle.main.path(forResource: "ServicesMenu", ofType: "strings", inDirectory: nil, forLocalization: lang) else { return false }
                return !((NSDictionary(contentsOfFile: path)?[title] as? String) ?? "").isEmpty
            }
            check(services.count == 1 && FinderService.shared.responds(to: Selector((message + ":userData:error:"))) && titled.count == 3,
                  "the service of the Info.plist is one the app answers, with its title in the three languages: \(titled)")
        }

        let keys = ["Utilidades", "Abrir Utilidades", "No ha llegado ningún archivo", "Clave SSH", "Descodificar", "Codificar", "Dar formato", "Compactar", "Entrada", "Resultado", "Pegar", "Vaciar", "Firmar",
                    "Abrir el JWT en Utilidades", "Abrir el JSON en Utilidades", "Abrir descodificado de Base64", "Abrir descodificado de URL",
                    "Firma sin comprobar (%@)", "Firma correcta (%@)", "La firma no es de esta clave, o el token se ha cambiado", "Caducado", "Todavía no vale", "Dentro de plazo",
                    "Crear y guardar…", "Ya existe «%@»: elige otro nombre. Vola no sobrescribe claves.",
                    "Convertir", "Firmar y comprobar", "Generar", "Hexadecimal", "Entidades HTML", "Fecha Unix", "Hash", "HMAC", "UUID", "Secreto aleatorio", "Base64URL",
                    "Mensaje", "Caracteres", "Longitud", "Mayúsculas", "Ahora", "Microsegundos", "Nanosegundos", "hora del Mac", "Copiar %@", "Usar %@",
                    "Un espacio entre bytes", "Con espacios, dos puntos o 0x, o sin nada", "También los acentos y símbolos", "El carácter %d no es una cifra hexadecimal",
                    "Falta una cifra: cada byte son dos", "Elige un archivo, no una carpeta", "Arrastra aquí un archivo o elígelo",
                    "MD5 y SHA-1 sirven para comprobar que algo llegó entero, no para seguridad: se pueden fabricar dos contenidos con el mismo hash.",
                    "Comparar con un hash, solo o con su prefijo", "Coincide con el %@",
                    "No coincide: tiene el tamaño de un %@, pero es otro", "No parece un hash: ni en hexadecimal ni en Base64 tiene el tamaño de uno",
                    "Solo para servicios que aún lo piden", "Escribe la clave",
                    "Comprobar una firma, sola o con su prefijo (sha256=)",
                    "Un HMAC no se puede descodificar: se comprueba volviéndolo a calcular con la misma clave.", "Es correcta con %@, no con %@",
                    "La firma no es de este mensaje con esta clave. El mensaje tiene que ser el original, byte a byte",
                    "No parece una firma: ni en hexadecimal ni en Base64 tiene el tamaño de una",
                    "Un número o una fecha: 1792567680, 2026-10-21 09:28", "Leído como", "Sin zona: se lee como",
                    "Fuera de los años 1 a 9999", "No es un número ni una fecha que Vola entienda", "Empieza por la hora: se ordenan por cuándo se crearon",
                    "Todo al azar", "Leer un UUID: su versión y, si la lleva, su fecha", "Un UUID sin versión", "Versión %d", "No es un UUID",
                    "Sin los que se confunden (0 O 1 l I)", "%d bits al azar", "Corto para una clave", "Elige al menos un tipo de carácter",
                    "El sistema no ha dado números aleatorios (%d)", "Sale del generador seguro del Mac y no se guarda en ningún sitio."]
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
