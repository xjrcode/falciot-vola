import Foundation
import AppKit

/// `--selftest <folder> <baseURL|offline>`: checks saving/loading, templating, sending and importing without any UI.
/// Writes only inside <folder>. Prints a short report and exits.
enum SelfTest {
    /// Path of the first difference, with the kinds of value (never the values).
    static func firstDiff(_ a: JSONValue, _ b: JSONValue, _ path: String) -> String? {
        switch (a, b) {
        case (.object(let x), .object(let y)):
            let kx = Set(x.map { $0.key }), ky = Set(y.map { $0.key })
            if kx != ky { return path + " claves " + kx.symmetricDifference(ky).sorted().joined(separator: ",") }
            for kv in x { if let d = firstDiff(kv.value, b[kv.key]!, path + "." + kv.key) { return d } }
            return nil
        case (.array(let x), .array(let y)):
            if x.count != y.count { return path + " longitud \(x.count)/\(y.count)" }
            for i in x.indices { if let d = firstDiff(x[i], y[i], path + "[\(i)]") { return d } }
            return nil
        default:
            if a == b { return nil }
            func kind(_ v: JSONValue) -> String { switch v { case .string(let s): return "texto(\(s.count))"; case .int: return "int"; case .double: return "double"; case .bool: return "bool"; case .null: return "null"; default: return "?" } }
            return path + " " + kind(a) + " vs " + kind(b)
        }
    }
    /// A localisation table of the source tree (`Resources/<lang>.lproj`), read directly: the self-test binary has no
    /// bundle, so `L` always gives the Spanish key.
    /// The source tree: the first folder holding `Package.swift` and `Resources`, going up from the working directory
    /// and from the executable (`make test` runs `.build/debug/Vola` from the project root). Found at run time, so the
    /// binary carries no path of the machine it was built on.
    static let sourceRoot: URL? = {
        let fm = FileManager.default
        let starts = [URL(fileURLWithPath: fm.currentDirectoryPath), Bundle.main.executableURL?.deletingLastPathComponent()].compactMap { $0 }
        for start in starts {
            var u = start.resolvingSymlinksInPath()
            while u.pathComponents.count > 1 {
                if fm.fileExists(atPath: u.appendingPathComponent("Package.swift").path),
                   fm.fileExists(atPath: u.appendingPathComponent("Resources").path) { return u }
                u.deleteLastPathComponent()
            }
        }
        return nil
    }()

    static func localizationTable(_ lang: String) -> [String: String] {
        guard let root = sourceRoot else { return [:] }
        let url = root.appendingPathComponent("Resources/\(lang).lproj/Localizable.strings")
        return (NSDictionary(contentsOf: url) as? [String: String]) ?? [:]
    }

    /// `baseURL` "offline": no server; the checks that need one are reported as skipped, not failed.
    static func run(folder: URL, baseURL baseArgument: String) async -> Int32 {
        let offline = baseArgument == "offline"
        let baseURL = offline ? "http://127.0.0.1:1" : baseArgument
        var failures = 0, skipped = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "OK   " : "FAIL ") + what); if !ok { failures += 1 } }
        func skip(_ what: String) { print("SKIP " + what); skipped += 1 }
        await SelfTestResilience.run { check($0, "Resilience: " + $1) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The test uses its own key, never the person's, and starts with secrets inside the files.
        let testKey = "selftest-key-ABCDE-12345"
        SecretStore.config.withLock { $0.separate = false; $0.legacy = nil }
        SecretStore.use(key: testKey)

        if ProcessInfo.processInfo.environment["VOLA_SELFTEST_ONLY"] == "tabs" {
            let tabs = await SelfTestTabs.run()
            for line in tabs.info { print(line) }
            for r in tabs.results { check(r.ok, r.what) }
            return Int32(failures)
        }
        if ProcessInfo.processInfo.environment["VOLA_SELFTEST_ONLY"] == "big" {
            // VOLA_SELFTEST_MB=10 measures one size alone; a debug build is only fit for the small one.
            let sizes = ProcessInfo.processInfo.environment["VOLA_SELFTEST_MB"].flatMap(Int.init).map { [$0] } ?? [1, 10, 50]
            for r in await SelfTestBigBody.run(sizes: sizes) { check(r.ok, r.what) }
            return Int32(failures)
        }
        if ProcessInfo.processInfo.environment["VOLA_SELFTEST_ONLY"] == "dates" {
            for r in await MainActor.run(body: { SelfTestDates.run() }) { check(r.ok, r.what) }
            return Int32(failures)
        }
        if ProcessInfo.processInfo.environment["VOLA_SELFTEST_ONLY"] == "utilities" {
            for r in await SelfTestUtilities.run(folder: folder) { check(r.ok, r.what) }
            return Int32(failures)
        }
        if ProcessInfo.processInfo.environment["VOLA_SELFTEST_ONLY"] == "find" {
            for r in await SelfTestFind.run() { check(r.ok, r.what) }
            return Int32(failures)
        }

        // 1. YAML round trip
        var c = SampleData.collection()
        c.environments?.data = .object([KeyVal(key: "base_url", value: .string(baseURL)), KeyVal(key: "user", value: .object([KeyVal(key: "id", value: .int(7))]))])
        var other = JSONValue.object([]); other["url"] = .string("grpc://x"); other["name"] = .string("grpc"); other["reflectionApi"] = .object([])
        other["meta"] = .object([KeyVal(key: "id", value: .string("greq_1"))])
        c.collection?.append(.other(other))
        let doc = CollectionDoc(file: c, url: folder.appendingPathComponent("ejemplo.yaml"))
        check(FolderStore.save(doc) == nil, "guardar YAML")
        let loaded = FolderStore.load(folder: folder)
        check(loaded.docs.count == 1 && loaded.docs[0].file == c, "releer YAML sin pérdidas")
        let text = (try? String(contentsOf: doc.url, encoding: .utf8)) ?? ""
        check(text.hasPrefix("type: collection.vola\nschema_version: '1.0'"), "formato Vola 1.0")

        // 1b. Export to Insomnia and back; a file in that format in the data folder is not loaded nor touched
        let exported = (try? InsomniaFormat.yaml(c)) ?? ""
        check(exported.hasPrefix("type: collection.insomnia.rest/5.0\nschema_version: '5.1'"), "exportación con el tipo de Insomnia v5")
        check(exported.contains("cookieJar:") && exported.contains("rebuildPath: true") && exported.contains("created:") && exported.contains("name: Base Environment"),
              "exportación con los campos que Insomnia escribe")
        let reread = try? YAMLIO.decode(exported)
        check(reread != nil && (try? YAMLIO.encode(reread!)) == text, "la exportación releída es la misma colección")
        let old = folder.appendingPathComponent("otro-formato")
        try? FileManager.default.removeItem(at: old)
        try? FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try? exported.write(to: old.appendingPathComponent("viejo.yaml"), atomically: true, encoding: .utf8)
        let foreign = FolderStore.load(folder: old)
        check(foreign.docs.isEmpty && foreign.skipped == ["viejo.yaml"]
              && (try? String(contentsOf: old.appendingPathComponent("viejo.yaml"), encoding: .utf8)) == exported,
              "un archivo en otro formato en la carpeta de datos se deja intacto")

        // 1c. Secrets: kept apart from the file, back on load, encrypted in an export
        do {
            let marks = ["pw-fixture-1", "key-fixture-2", "key-fixture-3", "tok-fixture-4", "bearer-fixture-5", "cookie-fixture-6"]
            var s = SampleData.collection()
            s.name = "Secretos"; s.meta = Meta.new("wrk")
            s.authentication = .object([KeyVal(key: "type", value: .string("basic")), KeyVal(key: "username", value: .string("ana")),
                                        KeyVal(key: "password", value: .string(marks[0]))])
            s.environments = Environments(
                data: .object([KeyVal(key: "api_key", value: .string(marks[1])), KeyVal(key: "host", value: .string("example.test")),
                               KeyVal(key: "ref", value: .string("{{ _.host }}"))]),
                subEnvironments: [SubEnvironment(name: "prod", meta: Meta.new("env"),
                                                 data: .object([KeyVal(key: "api_key", value: .string(marks[2])), KeyVal(key: "pin", value: .int(4821))]),
                                                 confidentialKeys: ["api_key", "pin"])],
                confidentialKeys: ["api_key", "ref"])
            var fo = Folder(); fo.name = "Privada"
            fo.environment = .object([KeyVal(key: "tok", value: .string(marks[3]))]); fo.confidentialKeys = ["tok"]
            if var rq = (s.collection ?? []).allRequests.first {
                rq.meta = Meta.new("req")
                rq.authentication = .object([KeyVal(key: "type", value: .string("bearer")), KeyVal(key: "token", value: .string(marks[4]))])
                fo.children = [.request(rq)]
            }
            s.collection?.append(.folder(fo))
            let noCookies = s
            s.cookieJar = CookieJar(cookies: [Cookie(key: "sid", value: marks[5])])

            let values = Secrets.extract(s)
            check(values.count == 6 && values["env/base/ref"] == nil, "secretos: 6 valores, una referencia {{ }} no cuenta")
            let bare = Secrets.stripped(s)
            let bareText = (try? YAMLIO.encode(bare)) ?? marks[0]
            check(!marks.contains { bareText.contains($0) } && bareText.contains("{{ _.host }}") && bareText.contains("example.test"),
                  "secretos: el archivo sin secretos no lleva ninguno y conserva lo demás")
            check(Secrets.filled(bare, from: values) == noCookies, "secretos: vuelven todos a su sitio")

            let dir = folder.appendingPathComponent("secretos")
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? "*.log\n".write(to: dir.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
            let sd = CollectionDoc(file: s, url: dir.appendingPathComponent("secretos.yaml"))
            func onDisk() -> String { (try? String(contentsOf: sd.url, encoding: .utf8)) ?? marks[0] }
            func withoutCookies(_ f: CollectionFile) -> CollectionFile { var x = f; x.cookieJar = CookieJar(); return x }
            func reload() -> CollectionDoc? { FolderStore.load(folder: dir).docs.first }
            func complete(_ f: CollectionFile?) -> Bool { f.map(withoutCookies) == noCookies && f?.cookieJar?.cookies?.first?.value == marks[5] }

            // Team: nothing secret in the file, everything encrypted in .secrets, which git ignores
            SecretStore.separate = true
            check(FolderStore.save(sd) == nil && !marks.contains { onDisk().contains($0) } && !onDisk().contains(SecretStore.inlinePrefix),
                  "equipo: el archivo guardado no lleva ningún secreto")
            let storeFile = SecretStore.url(s.id, in: dir)
            let stored = (try? Data(contentsOf: storeFile)) ?? Data(marks[0].utf8)
            let perms = ((try? FileManager.default.attributesOfItem(atPath: storeFile.path))?[.posixPermissions] as? NSNumber)?.intValue
            check(storeFile.path.hasPrefix(dir.appendingPathComponent(".secrets").path) && perms == 0o600
                  && !marks.contains { stored.range(of: Data($0.utf8)) != nil }, "equipo: secretos cifrados en .secrets, solo legibles por el usuario")
            let ignore = (try? String(contentsOf: dir.appendingPathComponent(".gitignore"), encoding: .utf8)) ?? ""
            check(ignore == "*.log\n.secrets/\n", ".gitignore: se añade .secrets/ sin tocar lo que había")
            SecretStore.ensureIgnored(in: dir)
            check((try? String(contentsOf: dir.appendingPathComponent(".gitignore"), encoding: .utf8)) == ignore, ".gitignore: la línea no se repite")
            check(complete(reload()?.file), "equipo: al cargar vuelven los valores y las cookies")
            let before = (try? Data(contentsOf: storeFile))
            sd.file.name = "Secretos 2"; _ = FolderStore.save(sd); sd.file.name = s.name; _ = FolderStore.save(sd)
            check((try? Data(contentsOf: storeFile)) == before, "equipo: un guardado sin cambios en los secretos no reescribe .secrets")

            // Another Mac with another key: nothing opens, nothing is lost, and the right key brings it all back
            SecretStore.use(key: "otra-clave-de-otro-mac-9999")
            let foreign = reload()
            check((foreign?.lockedSecrets ?? 0) > 0 && foreign?.file.authentication?["password"]?.string == "", "otra clave: los secretos quedan cerrados y se avisa")
            if let foreign {
                foreign.file.environments?.data?["api_key"] = .string("nuevo-en-el-otro-mac")
                _ = FolderStore.save(foreign)
            }
            check(FileManager.default.fileExists(atPath: SecretStore.asideURL(s.id, in: dir).path), "otra clave: lo que no se pudo abrir se aparta, no se pisa")
            SecretStore.use(key: testKey)
            let recovered = reload()
            check(recovered?.file.authentication?["password"]?.string == marks[0] && recovered?.file.environments?.subEnvironments?.first?.data?["api_key"]?.string == marks[2],
                  "clave correcta de nuevo: vuelven los secretos apartados")
            try? FileManager.default.removeItem(at: SecretStore.folder(in: dir))
            sd.lastWritten = ""; sd.file = s

            // Personal: the file carries the secrets, encrypted, and writes the same text every time
            SecretStore.separate = false
            check(FolderStore.save(sd) == nil && !marks.contains { onDisk().contains($0) } && onDisk().contains(SecretStore.inlinePrefix),
                  "personal: el archivo lleva los secretos cifrados, ninguno en claro")
            let firstText = onDisk()
            sd.lastWritten = ""; _ = FolderStore.save(sd)
            check(onDisk() == firstText, "personal: guardar otra vez escribe el mismo texto")
            try? FileManager.default.removeItem(at: SecretStore.folder(in: dir))
            check(complete(reload()?.file), "personal: el archivo solo, con la clave, basta para recuperarlo todo")
            SecretStore.use(key: "otra-clave-de-otro-mac-9999")
            let shut = reload()
            check((shut?.lockedSecrets ?? 0) >= 6 && SecretStore.isSealed(shut?.file.authentication?["password"] ?? .null), "personal con otra clave: los valores siguen cifrados")
            if let shut { shut.file.name = "Tocado"; _ = FolderStore.save(shut); shut.file.name = s.name; _ = FolderStore.save(shut) }
            SecretStore.use(key: testKey)
            check(complete(reload()?.file), "personal: tras guardar con otra clave, la clave correcta lo sigue abriendo todo")

            SecretStore.separate = true
            _ = FolderStore.save(sd)
            sd.file.authentication?["password"] = .string("")
            _ = FolderStore.save(sd)
            check(reload()?.file.authentication?["password"]?.string == "", "secretos: uno borrado en la app no reaparece")
            sd.file = CollectionFile(); sd.file.meta = s.meta
            _ = FolderStore.save(sd)
            check(!FileManager.default.fileExists(atPath: storeFile.path), "secretos: sin secretos no queda archivo en .secrets")
            SecretStore.separate = false

            let odd = SecretStore.url("../../etc/x", in: dir)
            check(odd.deletingLastPathComponent().standardizedFileURL.path == SecretStore.folder(in: dir).standardizedFileURL.path && !odd.lastPathComponent.contains(".."),
                  "secretos: el id de la colección no elige la ruta")
            let k1 = SecretKey.generate(), k2 = SecretKey.generate()
            check(k1 != k2 && k1.count == 29 && SecretKey.problem(k1) == nil && SecretKey.problem("corta") != nil, "clave: generada al azar, con longitud mínima")
            // Settings shows the key hidden: dots only, none of its characters, never longer than a generated key.
            let masked = SecretKey.masked(k1)
            check(masked.count == 29 && Set(masked) == ["•"] && !masked.contains { k1.contains($0) }
                  && SecretKey.masked(String(repeating: "x", count: 80)).count == 29 && SecretKey.masked("").isEmpty,
                  "clave: oculta en Configuración, sin ningún carácter de la clave")
            // A read-only model (screenshots, --ui-demo) shows the demo key and never reads the real one.
            check(SecretKey.forSettings(readOnly: true) == SecretKey.demo && SecretKey.problem(SecretKey.demo) == nil,
                  "clave: en modo de solo lectura, la clave de demostración")
            let revealKeys = ["Mostrar", "Ocultar", "Mostrar la clave de cifrado", "Ocultar la clave de cifrado", "Clave de cifrado oculta"]
            for lang in ["en", "ca"] {
                let table = localizationTable(lang)
                check(revealKeys.allSatisfy { table[$0]?.isEmpty == false }, "clave [\(lang)]: mostrar y ocultar traducidos")
            }

            let sealed = try? SealedSecrets.seal(values, password: "correct horse battery")
            let sealedText = sealed?.prettyJSON() ?? marks[0]
            check(sealed != nil && !marks.contains { sealedText.contains($0) }, "exportación: sección de secretos cifrada")
            check((try? SealedSecrets.open(sealed ?? .null, password: "correct horse battery")) == values, "exportación: la contraseña abre los secretos")
            var wrong = ""
            do { _ = try SealedSecrets.open(sealed ?? .null, password: "otra contraseña") } catch { wrong = error.localizedDescription }
            check(wrong == L("Contraseña incorrecta."), "exportación: otra contraseña no los abre")
            var tampered = sealed ?? .null
            if let d = tampered["data"]?.string, var raw = Data(base64Encoded: d) { raw[raw.count - 1] ^= 1; tampered["data"] = .string(raw.base64EncodedString()) }
            check((try? SealedSecrets.open(tampered, password: "correct horse battery")) == nil, "exportación: un archivo alterado no se abre")

            var out = bare; out.secrets = sealed
            let outText = (try? YAMLIO.encode(out)) ?? marks[0]
            let again = try? YAMLIO.decode(outText)
            check(!marks.contains { outText.contains($0) } && again?.secrets != nil, "exportación Vola: el archivo lleva la sección cifrada y nada en claro")
            if let again, let sec = again.secrets, let opened = try? SealedSecrets.open(sec, password: "correct horse battery") {
                var full = Secrets.filled(again, from: opened); full.secrets = nil
                check(full == noCookies, "importación Vola: con la contraseña se recupera la colección entera")
            } else { check(false, "importación Vola: con la contraseña se recupera la colección entera") }
        }

        // 1d. Stored secrets keep opening (fixed vectors), only `enc:vola:v1:` counts as sealed, `.gitignore` comment.
        compatibilityChecks(folder: folder, testKey: testKey, check: check)

        // 2. Templating
        let r = Renderer(context: Renderer.merge([c.environments!.data!, .object([KeyVal(key: "a", value: .string("{{ _.base_url }}/x"))])]), provider: nil)
        let rendered = (try? await r.render("{{ _.a }}?id={{ _.user.id }}&h={% hash 'md5', 'hex', 'abc' %}")) ?? "ERR"
        check(rendered == "\(baseURL)/x?id=7&h=900150983cd24fb0d6963f7d28e17f72", "variables y etiquetas: \(rendered)")
        let today = Renderer.momentFormat(Date(), "YYYY-MM-DD")
        check((try? await r.render("{% DateTimeAdd 0, 0, 0, 0, 0, 0, 'YYYY-MM-DD' %}")) == today, "DateTimeAdd: \(today)")
        check((try? await r.render("{% now 'millis', '' %}"))?.count == 13, "now millis")
        check((try? await r.render("{{ _.missing }}")) == nil, "variable no definida da error")

        // 2b. Template tokens (editor pills): same recognition as the renderer, UTF-16 ranges
        let tplText = "😀{{ _.COMPANY_ID }}/a/{{user.id}}?x={% uuid %}&y={{ _['a-b'] | default('z') }}&n={{ _.nope }}{% foo 1 %}{{ open"
        let toks = TemplateToken.scan(tplText)
        check(toks.map { $0.name } == ["COMPANY_ID", "user.id", "uuid", "['a-b']", "nope", "foo"], "variables reconocidas: \(toks.map { $0.name })")
        let tplNS = tplText as NSString
        check(toks.first.map { tplNS.substring(with: $0.range) == "{{ _.COMPANY_ID }}" && tplNS.substring(with: $0.nameRange) == "COMPANY_ID" } == true,
              "rangos de la variable (UTF-16)")
        if toks.count == 6 {
            check(toks[0].resolution(in: r.context) == .undefined && toks[4].resolution(in: r.context) == .undefined, "variable no definida detectada")
            check(toks[1].resolution(in: r.context) == .defined("7"), "variable definida con su valor")
            check(toks[3].resolution(in: r.context) == .defined(""), "variable con default no es aviso")
            check(toks[2].resolution(in: r.context) == .tag(supported: true) && toks[5].resolution(in: r.context) == .tag(supported: false), "etiquetas conocidas y desconocidas")
        }
        check(TemplateToken.scan("{ {x}} {%x").isEmpty, "llaves sueltas no son variables")

        // 2c. Resolved URL for the editor = URL that build() sends; no side effects
        do {
            var pr = Request(); pr.url = " {{ _.base_url }}/users/:id"
            pr.pathParameters = [KV(name: "id", value: "{{ _.user.id }}")]
            pr.parameters = [KV(name: "q", value: "a b&c"), KV(name: "off", value: "1", disabled: true)]
            pr.authentication = .object([KeyVal(key: "type", value: .string("apikey")), KeyVal(key: "key", value: .string("api_key")),
                                         KeyVal(key: "value", value: .string("K 1")), KeyVal(key: "addTo", value: .string("queryParams"))])
            let pb = RequestBuilder(file: c, request: pr, ancestors: [], subEnvironment: nil, settings: AppSettings(), provider: nil)
            let preview = try await pb.resolvedURL().absoluteString
            let sent = try await pb.build(oauth: OAuth2Client()).urlRequest.url?.absoluteString
            check(preview == "\(baseURL)/users/7?q=a%20b%26c&api_key=K%201" && preview == sent, "URL resuelta = URL enviada: \(preview)")
            let counting = CountingProvider()
            var chained = Request(); chained.url = "{{ _.base_url }}/x?t={% response 'body', 'req_1', '', 'always' %}"
            let cb = RequestBuilder(file: c, request: chained, ancestors: [], subEnvironment: nil, settings: AppSettings(), provider: counting)
            let failed = (try? await cb.resolvedURL()) == nil
            check(failed && counting.sends == 0, "la vista previa no envía la petición enlazada")
        } catch { check(false, "URL resuelta: \(error)") }

        // 2d. Insomnia built-in tags (faker, now, base64 hex, hash, file, os, jsonpath, request, cookie)
        do {
            let fr = Renderer(context: .object([]), provider: nil)
            var fakerOK = true
            for n in Faker.names {
                let v = (try? await fr.render("{% faker '\(n)' %}")) ?? ""
                if v.isEmpty { fakerOK = false; print("faker vacío: \(n)") }
            }
            check(fakerOK && Faker.names.count == 118, "faker: \(Faker.names.count) funciones generan valor")
            let email = (try? await fr.render("{% faker 'randomEmail' %}")) ?? ""
            check(email.contains("@") && !email.contains(" "), "faker randomEmail con forma de correo")
            let ip = (try? await fr.render("{% faker 'randomIP' %}")) ?? ""
            check(ip.split(separator: ".").compactMap { Int($0) }.filter { (0...255).contains($0) }.count == 4, "faker randomIP")
            let iban = (try? await fr.render("{% faker 'randomBankAccountIban' %}")) ?? ""
            let ibanDigits = (iban.dropFirst(4) + "1314" + iban.dropFirst(2).prefix(2)).compactMap { $0.wholeNumberValue }
            check(iban.count == 22 && ibanDigits.reduce(0) { ($0 * 10 + $1) % 97 } == 1, "faker IBAN con control válido")
            check((try? await fr.render("{% faker 'noExiste' %}")) == nil, "faker desconocido da error")
            // Preview mode: random tags are stable (seeded by the tag text), so the URL label does not flicker.
            func preview(_ t: String) async -> String? {
                let p = Renderer(context: .object([]), provider: nil); p.allowsSideEffects = false
                return try? await p.render(t)
            }
            let p1 = await preview("{% faker 'randomFullName' %}/{% uuid 'v4' %}/{% uuid 'v4' %}")
            let p2 = await preview("{% faker 'randomFullName' %}/{% uuid 'v4' %}/{% uuid 'v4' %}")
            let parts = p1?.split(separator: "/") ?? []
            check(p1 != nil && p1 == p2 && parts.count == 3 && parts[1] != parts[2], "vista previa: valores aleatorios estables")
            let sent1 = try? await fr.render("{% uuid 'v4' %}"), sent2 = try? await fr.render("{% uuid 'v4' %}")
            check(sent1 != nil && sent1 != sent2 && UUID(uuidString: sent1 ?? "") != nil, "al enviar: uuid nuevo cada vez")
            let unix = (try? await fr.render("{% now 'unix' %}")) ?? ""
            check(unix.count == 10 && Int(unix) != nil, "now unix")
            let todayDF = Renderer.momentFormat(Date(), "YYYY-MM-DD")
            check((try? await fr.render("{% now 'custom', 'yyyy-MM-dd' %}")) == todayDF, "now custom date-fns")
            check((try? await fr.render("{% now 'custom', 'YYYY-MM-DD' %}")) == todayDF, "now custom con formato moment")
            check(Renderer.customDateFormat(Date(timeIntervalSince1970: 86400 * 2), "do 'of' MMMM").hasSuffix(" of January"), "now custom: ordinal y literal")
            check((try? await fr.render("{% now 'bad' %}")) == nil, "now con formato no válido da error")
            check((try? await fr.render("{% base64 'encode', 'hex', '48656c6c6f' %}")) == "SGVsbG8=", "base64 hex → base64")
            check((try? await fr.render("{% base64 'decode', 'hex', 'SGVsbG8=' %}")) == "48656c6c6f", "base64 → hex")
            check((try? await fr.render("{% hash 'other', 'hex', 'abc' %}")) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "hash desconocido = SHA-256 (como Insomnia)")
            let tmp = folder.appendingPathComponent("tag-file.txt")
            try? "contenido ñ".write(to: tmp, atomically: true, encoding: .utf8)
            check((try? await fr.render("{% file '\(tmp.path)' %}")) == "contenido ñ", "file lee el archivo")
            check((try? await fr.render("{% file '' %}")) == nil, "file sin ruta da error")
            // Local files only when the gate lets them through; the same gate covers file bodies.
            fr.fileGate = { path in throw FileApprovalNeeded(path: path) }
            check((try? await fr.render("{% file '\(tmp.path)' %}")) == nil, "file: no se lee un archivo sin permiso")
            fr.fileGate = nil
            var fileReq = Request(); fileReq.url = "https://example.com"; fileReq.method = "POST"
            fileReq.body = RequestBody(mimeType: "application/octet-stream", text: nil, fileName: tmp.path, params: nil)
            var gated = RequestBuilder(file: CollectionFile(), request: fileReq, ancestors: [], subEnvironment: nil, settings: AppSettings(), provider: nil)
            gated.fileGate = { path in if path != tmp.standardizedFileURL.path { throw FileApprovalNeeded(path: path) } }
            check((try? await gated.build(oauth: OAuth2Client()))?.urlRequest.httpBody == Data("contenido ñ".utf8), "cuerpo de archivo: se envía si está permitido")
            gated.fileGate = { path in throw FileApprovalNeeded(path: path) }
            check((try? await gated.build(oauth: OAuth2Client())) == nil, "cuerpo de archivo: se bloquea sin permiso")
            // A value the key does not open reads as missing: never sent as ciphertext, wherever it would go.
            do {
                let locked = SecretStore.inlinePrefix + Data(repeating: 7, count: 40).base64EncodedString()
                var lf = CollectionFile()
                lf.environments = Environments(data: .object([KeyVal(key: "tok", value: .string(locked)), KeyVal(key: "ok", value: .string("fine"))]),
                                               subEnvironments: nil, confidentialKeys: ["tok"])
                var lockedCookie = Cookie(key: "sid", value: locked); lockedCookie.domain = "example.com"; lockedCookie.path = "/"
                lf.cookieJar = CookieJar(cookies: [lockedCookie])
                func req(_ edit: (inout Request) -> Void) -> Request { var q = Request(); q.url = "https://example.com/a"; q.method = "POST"; edit(&q); return q }
                func builder(_ q: Request) -> RequestBuilder { RequestBuilder(file: lf, request: q, ancestors: [], subEnvironment: nil, settings: AppSettings(), provider: nil) }
                /// Refused, and the refusal does not repeat the ciphertext.
                func refused(_ q: Request) async -> Bool {
                    do { _ = try await builder(q).build(oauth: OAuth2Client()); return false }
                    catch { return !error.localizedDescription.contains(locked) && !error.localizedDescription.isEmpty }
                }
                let places: [(String, Request)] = [
                    ("URL", req { $0.url = "https://example.com/{{ _.tok }}" }),
                    ("query", req { $0.parameters = [KV(name: "k", value: "{{ _.tok }}")] }),
                    ("header", req { $0.headers = [KV(name: "X-Key", value: "Bearer {{ _.tok }}")] }),
                    ("written header", req { $0.headers = [KV(name: "X-Key", value: locked)] }),
                    ("body", req { $0.body = RequestBody(mimeType: "application/json", text: "{\"k\": \"{{ _.tok }}\"}", fileName: nil, params: nil) }),
                    ("form", req { $0.body = RequestBody(mimeType: "application/x-www-form-urlencoded", text: nil, fileName: nil, params: [KV(name: "k", value: "{{ _.tok }}")]) }),
                    ("multipart", req { $0.body = RequestBody(mimeType: "multipart/form-data", text: nil, fileName: nil, params: [KV(name: "k", value: "{{ _.tok }}")]) }),
                    ("auth", req { $0.authentication = .object([KeyVal(key: "type", value: .string("bearer")), KeyVal(key: "token", value: .string("{{ _.tok }}"))]) }),
                ]
                for (place, q) in places {
                    check(await refused(q), "valor cifrado con otra clave: no se envía (\(place))")
                }
                let fallback = try? await builder(req { $0.url = "https://example.com/{{ _.tok | default('none') }}" }).build(oauth: OAuth2Client())
                check(fallback?.urlRequest.url?.absoluteString == "https://example.com/none", "valor cifrado con otra clave: cuenta como ausente, default() lo sustituye")
                let preview = try? await builder(req { $0.url = "https://example.com/{{ _.tok }}" }).resolvedURL()
                check(preview == nil, "valor cifrado con otra clave: la vista previa de la URL no lo muestra")
                let plain = try? await builder(req { $0.headers = [KV(name: "X-Ok", value: "{{ _.ok }}")] }).build(oauth: OAuth2Client())
                let sent = plain?.urlRequest
                check(sent?.value(forHTTPHeaderField: "X-Ok") == "fine" && sent?.value(forHTTPHeaderField: "Cookie") == nil
                      && (plain?.timeline ?? []).contains { $0.contains("1") }, "valor cifrado con otra clave: la cookie no se envía, el resto de la petición sí")
            }
            // Redirects: credentials stay with the host they were meant for.
            var redirect = URLRequest(url: URL(string: "https://other.example/b")!)
            for h in ["Authorization", "Cookie", "X-Api-Key", "X-Custom", "Accept"] { redirect.setValue("v", forHTTPHeaderField: h) }
            var redirectNotes: [String] = []
            let crossed = SendDelegate.redirected(redirect, from: URL(string: "https://api.example/a"), credentialHeaders: ["authorization", "cookie", "x-custom"]) { redirectNotes.append($0) }
            check(Set((crossed.allHTTPHeaderFields ?? [:]).keys) == ["Accept"] && redirectNotes.count == 1, "redirección a otro servidor: sin credenciales")
            redirect.url = URL(string: "https://api.example/b")
            let same = SendDelegate.redirected(redirect, from: URL(string: "https://api.example/a"), credentialHeaders: ["authorization"]) { _ in }
            check((same.allHTTPHeaderFields ?? [:]).count == 5, "redirección al mismo servidor: cabeceras intactas")
            redirect.url = URL(string: "http://api.example/b")
            let down = SendDelegate.redirected(redirect, from: URL(string: "https://api.example/a"), credentialHeaders: ["authorization"]) { _ in }
            check(down.value(forHTTPHeaderField: "Cookie") == nil, "redirección de https a http: sin credenciales")
            // Per-request certificate validation overrides the general setting and is only written when set.
            var sslReq = Request(); sslReq.url = "https://example.com"
            var sslSettings = RequestSettings(); sslSettings.validateSSL = "off"; sslReq.settings = sslSettings
            let sslBuilder = RequestBuilder(file: CollectionFile(), request: sslReq, ancestors: [], subEnvironment: nil, settings: AppSettings(), provider: nil)
            check((try? await sslBuilder.build(oauth: OAuth2Client()))?.validateSSL == false, "validación SSL desactivada en la petición")
            let oa = { (id: String, secret: String, url: String) -> String in
                let json = "{\"grantType\":\"client_credentials\",\"accessTokenUrl\":\"\(url)\",\"clientId\":\"\(id)\",\"clientSecret\":\"\(secret)\"}"
                return (try? OrderedJSON.parse(json)).map { OAuth2Client.cacheKey("req_1", $0) } ?? ""
            }
            let t1 = "https://login.example.test/t1/token"
            let k0 = oa("app", "s3cret-demo", t1)
            let oaSame = k0 == oa("app", "s3cret-demo", t1) && k0.hasPrefix("req_1") && !k0.contains("s3cret-demo")
            let oaOthers = k0 != oa("app", "other-demo", t1) && k0 != oa("app2", "s3cret-demo", t1)
            let oaMoved = k0 != oa("app", "s3cret-demo", "https://login.example.test/t2/token")
            check(oaSame && oaOthers && oaMoved,
                  "OAuth 2.0: el token guardado es de la petición y de sus credenciales, sin el secreto en la clave")
            let enc = String(decoding: (try? JSONEncoder().encode(RequestSettings())) ?? Data(), as: UTF8.self)
            let encOff = String(decoding: (try? JSONEncoder().encode(sslSettings)) ?? Data(), as: UTF8.self)
            check(!enc.contains("validateSSL") && encOff.contains("validateSSL"), "validateSSL solo se guarda si cambia el ajuste general")
            check((try? await fr.render("{% os 'platform' %}")) == "darwin", "os platform")
            check(((try? await fr.render("{% os 'userInfo', '$.username' %}")) ?? "").isEmpty == false, "os userInfo con filtro")
            let filter = "b64::" + Data("$.a[1].b".utf8).base64EncodedString() + "::46b"
            check((try? await fr.render("{% jsonpath '{\"a\":[0,{\"b\":\"x\"}]}', '\(filter)' %}")) == "x", "jsonpath con filtro b64")

            var tr = Request(); tr.name = "Mi petición"; tr.url = "{{ _.base_url }}/r"
            tr.parameters = [KV(name: "page", value: "{{ _.user.id }}")]
            tr.headers = [KV(name: "X-Trace", value: "t-{{ _.user.id }}")]
            var fold = Folder(); fold.name = "Carpeta"
            var cf = c
            var ck = Cookie(key: "sid", value: "abc"); ck.domain = "127.0.0.1"; ck.path = "/"
            cf.cookieJar = CookieJar(cookies: [ck])
            let tb = RequestBuilder(file: cf, request: tr, ancestors: [fold], subEnvironment: nil, settings: AppSettings(), provider: nil)
            let rr = tb.makeRenderer()
            let reqOut = try await rr.render("{% request 'name' %}|{% request 'folder', '', 0 %}|{% request 'folder', '', 1 %}|{% request 'header', 'x-trace' %}|{% request 'parameter', 'page' %}|{% request 'url' %}")
            check(reqOut == "Mi petición|Carpeta|\(cf.displayName)|t-7|7|\(baseURL)/r?page=7", "request: \(reqOut)")
            check((try? await rr.render("{% cookie '', 'sid' %}")) == "abc", "cookie del bote")
            check((try? await rr.render("{% request 'oauth2' %}")) == nil, "request oauth2 no disponible (error claro)")
            check(Renderer.supportedTags.isSuperset(of: ["faker", "file", "os", "jsonpath", "cookie", "request"]), "etiquetas nuevas reconocidas por las píldoras")
        } catch { check(false, "etiquetas: \(error)") }

        // 2e. Autocomplete catalogue
        do {
            let ctx = JSONValue.object([KeyVal(key: "base_url", value: .string("https://x")), KeyVal(key: "CLIENT_SECRET", value: .string("s3cr3t")),
                                        KeyVal(key: "plain", value: .string("enc:insomnia:v1:abc")), KeyVal(key: "a-b", value: .int(1)),
                                        KeyVal(key: "user", value: .object([KeyVal(key: "id", value: .int(7))])), KeyVal(key: "conf", value: .string("v"))])
            let items = TemplateCompletionCatalog.variableItems(TemplateVariables(ctx, secretKeys: ["conf"]))
            check(items.map { $0.label } == ["base_url", "CLIENT_SECRET", "plain", "a-b", "user.id", "conf"], "autocompletar: variables \(items.map { $0.label })")
            check(items.map { $0.body } == ["_.base_url", "_.CLIENT_SECRET", "_.plain", "_['a-b']", "_.user.id", "_.conf"], "autocompletar: expresiones")
            check(items[1].detail == "••••••" && items[2].detail == "••••••" && items[5].detail == "••••••" && items[0].detail == "https://x",
                  "autocompletar: secretos enmascarados")
            check(!items.contains { $0.detail.contains("s3cr3t") }, "autocompletar: el valor secreto no aparece")
            let all = items + TemplateCompletionCatalog.tagItems
            check(TemplateCompletionCatalog.filter(all, query: "faker email").map { $0.label } == ["faker · randomEmail", "faker · randomExampleEmail"],
                  "autocompletar: filtro por palabras")
            check(TemplateCompletionCatalog.filter(all, query: "base").first?.label == "base_url", "autocompletar: prefijo primero")
            let ins = items[0].insertion
            check(ins.text == "{{ _.base_url }}" && ins.selection == NSRange(location: 16, length: 0), "autocompletar: inserta {{ _.VAR }}")
            let hashItem = TemplateCompletionCatalog.tagItems.first { $0.label == "hash · sha256" }?.insertion
            check(hashItem?.text == "{% hash 'sha256', 'hex', '' %}" && hashItem?.selection == NSRange(location: 26, length: 0), "autocompletar: etiqueta lista para editar")
            let nowItem = TemplateCompletionCatalog.tagItems.first { $0.label == "now · custom" }?.insertion
            check(nowItem.map { ($0.text as NSString).substring(with: $0.selection) } == "yyyy-MM-dd HH:mm:ss", "autocompletar: argumento seleccionado")
            var tagsRenderOK = true
            let renderer = Renderer(context: ctx, provider: nil)
            for it in TemplateCompletionCatalog.tagItems where !["file", "jsonpath", "cookie"].contains(it.label) && !it.body.hasPrefix("request")
                && !it.body.hasPrefix("response") && !it.label.hasPrefix("base64 · decode") {
                if (try? await renderer.render(it.insertion.text)) == nil { tagsRenderOK = false; print("no se evalúa: \(it.insertion.text)") }
            }
            check(tagsRenderOK, "autocompletar: las etiquetas insertadas se evalúan")

            // Every built-in tag says what it does, in the three languages; the response of another request is found
            // by the words people type, and is a section of its own, first, apart from the data of this request.
            for lang in ["es", "ca", "en"] {
                let table = localizationTable(lang)
                var missing = Set<String>()
                let tr: (String) -> String = { k in
                    if let v = table[k] { return v }
                    if lang != "es" { missing.insert(k) }
                    return k
                }
                let tags = TemplateCompletionCatalog.makeTagItems(tr)
                check(missing.isEmpty, "autocompletar [\(lang)]: textos traducidos \(missing.sorted())")
                check(tags.allSatisfy { !$0.info.isEmpty && !$0.group.isEmpty }, "autocompletar [\(lang)]: cada etiqueta con descripción y sección")
                let chain = tags.filter { $0.chaining }
                check(chain.count == 2 && tags.prefix(2).allSatisfy { $0.chaining } && Set(chain.map { $0.group }).count == 1
                      && !tags.contains { !$0.chaining && $0.group == chain[0].group },
                      "autocompletar [\(lang)]: respuesta de otra petición primero, en su sección")
                var lost: [String] = []
                for word in ["response", "request", "token", "another", "otra", "altra", "respuesta", "resposta", "Respuesta de otra", "body"] {
                    let found = TemplateCompletionCatalog.filter(tags, query: word)
                    if !(found.filter { $0.chaining }.count == 2 || (word == "body" && found.contains { $0.chaining })) { lost.append(word) }
                }
                // The section name in the interface language finds them too.
                if !TemplateCompletionCatalog.filter(tags, query: chain[0].group).contains(where: { $0.chaining }) { lost.append(chain[0].group) }
                check(lost.isEmpty, "autocompletar [\(lang)]: se encuentra la respuesta de otra petición \(lost)")
                check(TemplateCompletionCatalog.filter(tags, query: "request").contains { $0.body == "request 'name'" },
                      "autocompletar [\(lang)]: «request» encuentra también los datos de esta petición")
                let hints = (0...3).map { TemplateCompletionCatalog.argumentHint($0, field: "body", request: "POST Login", tr) }
                check(hints.allSatisfy { ($0 ?? "").count > 10 } && hints[2]?.contains("POST Login") == true
                      && TemplateCompletionCatalog.argumentHint(2, field: "body", request: nil, tr) == nil,
                      "autocompletar [\(lang)]: ayuda de cada argumento de response")
                let none = TemplateCompletionCatalog.noResponseHint("POST Login", tr)
                let expected = ["es": "Envía «POST Login» una vez para elegir un campo de su respuesta",
                                "ca": "Envia «POST Login» un cop per triar un camp de la seva resposta",
                                "en": "Send “POST Login” once to pick a field of its response"][lang]
                check(none == expected, "autocompletar [\(lang)]: aviso sin respuesta guardada: \(none)")
            }
            let ca = localizationTable("ca"), en = localizationTable("en")
            check(!ca.isEmpty && Set(ca.keys) == Set(en.keys), "idiomas: ca y en tienen las mismas claves \(Set(ca.keys).symmetricDifference(en.keys).sorted().prefix(5))")
            let uiKeys = ["Insertar respuesta de otra petición…", "Cómo usar la respuesta de otra petición", "Usar la respuesta de otra petición",
                          "No hay otras peticiones en esta colección", "Variables del entorno"]
            check(uiKeys.allSatisfy { ca[$0] != nil && en[$0] != nil }, "idiomas: textos nuevos de la interfaz traducidos")
        }

        // 2f. Response chaining: jq and JSONPath filters, and what autocomplete offers inside `{% response %}`
        do {
            let stored = StoredResponse(requestID: "req_login", headers: [HeaderPair(name: "X-Trace", value: "t-1")],
                                        body: Data(#"{"data":{"token":"abc","items":[{"id":7,"on":false},{"id":9,"on":true}]},"a-b":1}"#.utf8))
            let fixed = FixedProvider(stored)   // the renderer holds its provider weakly
            let rr = Renderer(context: .object([]), provider: fixed)
            let viaPath = try? await rr.render("{% response 'body', 'req_login', '$.data.items[1].id' %}")
            check(viaPath == "9", "encadenar: JSONPath sobre la respuesta guardada: \(viaPath ?? "nil")")
            if ResponseFilter.jqPath != nil {
                let viaJQ = try? await rr.render("{% response 'body', 'req_login', '.data.token' %}")
                check(viaJQ == "abc", "encadenar: jq devuelve la cadena sin comillas: \(viaJQ ?? "nil")")
                let picked = try? await rr.render("{% response 'body', 'req_login', '.data.items[] | select(.on) | .id' %}")
                check(picked == "9", "encadenar: programa jq con select: \(picked ?? "nil")")
                let missing = (try? await rr.render("{% response 'body', 'req_login', '.data.nope' %}")) == nil
                let broken = (try? await rr.render("{% response 'body', 'req_login', '.data[' %}")) == nil
                check(missing && broken, "encadenar: jq sin resultado o inválido es un error")
            }
            let header = try? await rr.render("{% response 'header', 'req_login', 'x-trace' %}")
            check(header == "t-1", "encadenar: cabecera de la respuesta")
            _ = fixed

            let spot = TemplateCompletionCatalog.responseArgument(" response 'body', 'req_login', '$.da")
            check(spot?.index == 2 && spot?.earlier == ["body", "req_login"] && spot?.contentStart == 32, "encadenar: argumento bajo el cursor \(String(describing: spot))")
            check(TemplateCompletionCatalog.responseArgument(" response 'body', '")?.index == 1
                  && TemplateCompletionCatalog.responseArgument(" response 'body', 'x', ") == nil
                  && TemplateCompletionCatalog.responseArgument(" hash 'sha256', '") == nil, "encadenar: solo dentro de comillas de response")
            let json = try OrderedJSON.parse(stored.bodyText)
            let paths = TemplateCompletionCatalog.pathItems(json, jq: false)
            check(paths.map { $0.label } == ["$.data", "$.data.token", "$.data.items", "$.data.items[0]", "$.data.items[0].id", "$.data.items[0].on", "$['a-b']"],
                  "encadenar: rutas JSONPath \(paths.map { $0.label })")
            check(paths[1].detail == "••••••" && paths[4].detail == "7", "encadenar: valores con pinta de credencial ocultos")
            let jqPaths = TemplateCompletionCatalog.pathItems(json, jq: true).map { $0.label }
            check(jqPaths.contains(".data.items[0].id") && jqPaths.contains(".[\"a-b\"]"), "encadenar: rutas jq \(jqPaths)")
            var pathsWork = true
            for p in paths where JSONPath.query(json, p.body).isEmpty { pathsWork = false; print("ruta sin resultado: \(p.body)") }
            check(pathsWork, "encadenar: las rutas ofrecidas encuentran su valor")
            let reqs = TemplateCompletionCatalog.requestItems([LinkedRequest(id: "req_login", name: "Login", method: "POST", path: "Auth"),
                                                               LinkedRequest(id: "req_2", name: "Me", method: "GET", path: "")])
            check(TemplateCompletionCatalog.filter(reqs, query: "auth").map { $0.body } == ["req_login"] && reqs[0].label == "POST Login",
                  "encadenar: peticiones filtradas por carpeta, insertan su id")
            let tag = TemplateCompletionCatalog.tagItems.first { $0.chaining && $0.body.hasPrefix("response 'body'") }
            let chainLabel = tag?.label ?? "?"
            check(tag?.insertion.text == "{% response 'body', '', '', 'never', 60 %}" && tag?.insertion.selection == NSRange(location: 21, length: 0)
                  && tag?.next == .reopen, "encadenar: la etiqueta deja el cursor en la petición")
            // The real controller on a text view in a window that is never shown: tag → request → field.
            let flow: [String] = await MainActor.run {
                var seen: [String] = []
                let (storage, container) = PillTextView.textKit1Stack(containerSize: NSSize(width: 400, height: 1000), widthTracksTextView: true)
                let tv = PillTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 40), textContainer: container)
                tv.ownedStorage = storage
                tv.configurePlainCode(font: .monospacedSystemFont(ofSize: 12, weight: .regular))
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 40), styleMask: [.titled], backing: .buffered, defer: true)
                window.isReleasedWhenClosed = false
                window.contentView = tv
                let links = TemplateLinks(requests: [LinkedRequest(id: "req_login", name: "Login", method: "POST", path: "Auth"),
                                                     LinkedRequest(id: "req_me", name: "Me", method: "GET", path: "")]) { $0 == "req_login" ? stored : nil }
                let vars = TemplateVariables(.object([]), links: links)
                tv.enableTemplateCompletion { vars }
                guard let c = tv.completion else { return ["sin controlador"] }
                tv.insertText("id={%", replacementRange: tv.selectedRange())
                seen.append(c.openLabels.first == chainLabel ? "tags" : "sin tags \(c.openLabels.prefix(2))")
                c.pick(label: chainLabel)
                seen.append(tv.string); seen.append(c.openLabels.joined(separator: "|")); seen.append(c.openCaptions.joined(separator: "|"))
                c.pick(label: "POST Login")
                seen.append(tv.string); seen.append(c.openLabels.prefix(3).joined(separator: "|"))
                tv.insertText("$.data.items", replacementRange: tv.selectedRange())
                seen.append(c.openLabels.joined(separator: "|"))
                c.pick(label: "$.data.items[0].id")
                seen.append(tv.string); seen.append(c.openLabels.isEmpty ? "cerrada" : "abierta")
                // Back into the request argument: every request is offered again, and choosing one replaces the id.
                tv.setSelectedRange(NSRange(location: ("id={% response 'body', 'req_" as NSString).length, length: 0))
                c.openManually()
                seen.append(c.openLabels.joined(separator: "|"))
                c.pick(label: "GET Me")
                // GET Me has no stored response: the list stays, saying why it has nothing to offer.
                seen.append(tv.string); seen.append(c.openLabels.isEmpty ? "vacía" : "con elementos"); seen.append(c.openCaptions.joined(separator: "|"))
                c.close()
                // Context menu of the field: the item is there, and it inserts the tag and opens the list of requests.
                tv.string = "Bearer "
                tv.setSelectedRange(NSRange(location: 7, length: 0))
                let event = NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                let menu = event.flatMap { tv.menu(for: $0) }
                seen.append(menu?.items.first?.action == #selector(PillTextView.insertResponseOfAnotherRequest(_:)) ? "menú" : "sin menú")
                tv.insertResponseOfAnotherRequest(nil)
                seen.append(tv.string); seen.append(c.openLabels.joined(separator: "|")); seen.append(c.openCaptions.joined(separator: "|"))
                c.close()
                return seen
            }
            check(flow == ["tags",
                           "id={% response 'body', '', '', 'never', 60 %}", "POST Login|GET Me",
                           L("De qué petición: se usa su última respuesta guardada"),
                           "id={% response 'body', 'req_login', '', 'never', 60 %}", "$.data|$.data.token|$.data.items",
                           "$.data.items|$.data.items[0]|$.data.items[0].id|$.data.items[0].on",
                           "id={% response 'body', 'req_login', '$.data.items[0].id', 'never', 60 %}", "cerrada",
                           "POST Login|GET Me",
                           "id={% response 'body', 'req_me', '$.data.items[0].id', 'never', 60 %}", "vacía",
                           String(format: L("Envía «%@» una vez para elegir un campo de su respuesta"), "GET Me"),
                           "menú", "Bearer {% response 'body', '', '', 'never', 60 %}", "POST Login|GET Me",
                           L("De qué petición: se usa su última respuesta guardada")],
                  "encadenar: flujo del autocompletado \(flow)")
        } catch { check(false, "encadenar: \(error)") }

        // 2g. Ctrl-Tab: tabs in recently used order (TabRecency), and which keys count as Ctrl-(Shift-)Tab
        do {
            var r = TabRecency<Int>()
            r.sync(open: [1]); r.use(1)
            for t in 2...5 { r.sync(open: Array(1...t)); r.use(t) }      // tabs 1…5 opened one after another
            for t in [1, 3, 5] { r.use(t) }                              // then visited 1, 3, 5
            check(r.order == [5, 3, 1, 4, 2], "Ctrl-Tab: order of use \(r.order)")
            check(r.step(back: true, from: 5) == 3 && r.isWalking, "Ctrl-Tab: goes to the previously used tab (3)")
            r.use(3)                                                     // activating the tab during the walk changes nothing
            check(r.step(back: true, from: 3) == 1 && r.order == [5, 3, 1, 4, 2], "Ctrl-Tab: Tab again with Ctrl held goes one step further back (1); order frozen")
            r.endWalk(on: 1)
            check(!r.isWalking && r.order == [1, 5, 3, 4, 2], "Ctrl-Tab: releasing Ctrl moves the tab landed on to the front \(r.order)")
            check(r.step(back: true, from: 1) == 5, "Ctrl-Tab: again goes back to 5")
            r.endWalk(on: 5)
            check(r.order == [5, 1, 3, 4, 2], "Ctrl-Tab: there and back \(r.order)")
            // Ctrl-Shift-Tab: the other way, wrapping to the least recently used.
            check(r.step(back: false, from: 5) == 2 && r.step(back: false, from: 2) == 4 && r.step(back: true, from: 4) == 2,
                  "Ctrl-Shift-Tab: the other way, starting at the least recently used")
            r.endWalk(on: 2)
            check(r.order == [2, 5, 1, 3, 4], "Ctrl-Shift-Tab: the tab landed on moves to the front \(r.order)")
            // Wrap-around: as many steps as tabs come back to the start.
            var w = TabRecency([1, 2, 3])
            let walk = (0..<4).compactMap { _ in w.step(back: true, from: 1) }
            check(walk == [2, 3, 1, 2], "Ctrl-Tab: wraps around \(walk)")
            w.endWalk(on: 2)
            check(w.order == [2, 1, 3], "Ctrl-Tab: order after wrapping \(w.order)")
            // Close: the tab drops out, also from the middle of a walk.
            var c = TabRecency([5, 1, 3, 4, 2])
            c.remove(3)
            check(c.order == [5, 1, 4, 2] && c.step(back: true, from: 5) == 1, "close: the tab drops out of the order")
            c.remove(1)                                                  // the tab landed on is closed mid-walk
            check(c.isWalking && c.target == 4, "close during a walk: the walk moves on to the next one (4)")
            c.remove(5)                                                  // one before the target
            check(c.target == 4 && c.step(back: true, from: nil) == 2, "close a tab before the one landed on: the walk goes on")
            c.endWalk(on: 2)
            check(c.order == [2, 4], "close: final order \(c.order)")
            c.sync(open: [4])
            check(c.order == [4], "sync: what is no longer open drops out")
            c.remove(4)
            check(c.order.isEmpty && c.step(back: true, from: nil) == nil && !c.isWalking, "no tabs: nothing happens")
            // Reopen: a tab that comes back enters at the front, like any new tab.
            var o = TabRecency([1, 2, 3])
            o.sync(open: [1, 3]); o.sync(open: [1, 3, 2])
            check(o.order == [2, 1, 3], "reopen: the tab comes back at the front \(o.order)")
            o.sync(open: [1, 3, 2, 7, 8])
            check(o.order == [7, 8, 2, 1, 3], "new tabs: enter at the front, in their order \(o.order)")
            _ = o.step(back: true, from: 7)                              // on 8
            o.sync(open: [1, 3, 2, 7, 8, 9])
            check(o.target == 8 && o.order.first == 9, "new tab during a walk: the tab landed on stays")
            o.endWalk(on: nil)
            check(o.order.first == 8, "release with no active tab: the walk target moves to the front")
            // Single tab: Ctrl-Tab stays where it is, both ways.
            var s = TabRecency([1])
            check(s.step(back: true, from: 1) == 1 && s.step(back: false, from: 1) == 1, "single tab: stays on it, both ways")
            s.endWalk(on: 1)
            check(s.order == [1] && !s.isWalking, "single tab: order unchanged")
            // The first step starts from the active tab even if the order had not seen it yet.
            var f = TabRecency([1, 2])
            check(f.step(back: true, from: 3) == 1 && f.order == [3, 1, 2], "the walk starts from the active tab")
            // Keys: Ctrl-Tab and Ctrl-Shift-Tab only (Caps Lock does not matter); Command/Option or plain Tab are not.
            let k = TabSwitchKeys.classify
            check(k(48, .control) == (true, true) && k(48, [.control, .shift]) == (true, false) && k(48, [.control, .capsLock]) == (true, true),
                  "keys: Ctrl-Tab and Ctrl-Shift-Tab (Caps Lock ignored)")
            check(!k(48, []).isSwitch && !k(48, .shift).isSwitch && !k(48, [.control, .option]).isSwitch && !k(48, [.control, .command]).isSwitch
                  && !k(49, .control).isSwitch, "keys: Tab, Shift-Tab, Ctrl-Option-Tab, Ctrl-Cmd-Tab and Ctrl-Space do not switch tabs")
        }

        // 3. Build + send (bearer inheritance, headers, json body, cookies)
        var req = Request(); req.method = "POST"; req.url = "{{ _.base_url }}/echo"
        req.parameters = [KV(name: "q", value: "a b"), KV(name: "off", value: "1", disabled: true)]
        req.body = RequestBody(mimeType: "application/json", text: "{\"n\": {{ _.user.id }}}")
        req.authentication = .object([])
        var folderAuth = Folder(); folderAuth.authentication = .object([KeyVal(key: "type", value: .string("bearer")), KeyVal(key: "token", value: .string("T0K"))])
        folderAuth.headers = [KV(name: "X-Folder", value: "1")]
        var settings = AppSettings(); settings.timeoutMs = 5000
        let b = RequestBuilder(file: c, request: req, ancestors: [folderAuth], subEnvironment: nil, settings: settings, provider: nil)
        do {
            let p = try await b.build(oauth: OAuth2Client())
            check(p.urlRequest.url?.absoluteString == "\(baseURL)/echo?q=a%20b", "URL final: \(p.urlRequest.url?.absoluteString ?? "")")
            // The request's own timeout wins over the general one; without one, the general one; never written unless set.
            var slow = req; var slowSettings = RequestSettings(); slowSettings.timeoutMs = 90_000; slow.settings = slowSettings
            let ps = try await RequestBuilder(file: c, request: slow, ancestors: [folderAuth], subEnvironment: nil, settings: settings, provider: nil).build(oauth: OAuth2Client())
            let plainJSON = String(decoding: (try? JSONEncoder().encode(RequestSettings())) ?? Data(), as: UTF8.self)
            let back = try? JSONDecoder().decode(RequestSettings.self, from: (try? JSONEncoder().encode(slowSettings)) ?? Data())
            check(ps.urlRequest.timeoutInterval == 90 && p.urlRequest.timeoutInterval == 5 && !plainJSON.contains("timeoutMs") && back?.timeoutMs == 90_000,
                  "tiempo de espera propio de la petición: \(ps.urlRequest.timeoutInterval) s frente a \(p.urlRequest.timeoutInterval) s del general")
            check(p.urlRequest.value(forHTTPHeaderField: "Authorization") == "Bearer T0K", "Bearer heredado de la carpeta")
            check(p.urlRequest.value(forHTTPHeaderField: "X-Folder") == "1", "cabecera heredada")
            check(p.urlRequest.value(forHTTPHeaderField: "Content-Type") == "application/json", "Content-Type automático")
            check(String(decoding: p.urlRequest.httpBody ?? Data(), as: UTF8.self) == "{\"n\": 7}", "cuerpo con variables")
            if offline {
                ["envío HTTP", "el servidor recibió la petición", "cookie guardada", "cookie se reenvía al mismo dominio"]
                    .forEach { skip($0 + " (sin servidor)") }
            } else {
                let (res, cookies) = await HTTPClient.send(p, requestID: "t") { _ in }
                check(res.error == nil && res.statusCode == 200, "envío HTTP: \(res.statusCode) \(res.error ?? "")")
                check(res.bodyText.contains("POST /echo?q=a%20b") && res.bodyText.contains("{\"n\": 7}"), "el servidor recibió la petición")
                check(cookies.first?.key == "sid", "cookie guardada: \(cookies.map { $0.key })")
                let jar = CookieMatcher.merge([], with: cookies)
                check(!CookieMatcher.matching(jar, url: URL(string: baseURL + "/x")!).isEmpty, "cookie se reenvía al mismo dominio")
            }
            print(CurlExport.command(p).split(separator: "\n").first ?? "")
        } catch { check(false, "construir petición: \(error)") }

        // Multi-line query values
        let flat = "customer($select=systemId;$expand=salesperson($select=eMail))"
        let nice = "customer(\n    $select=systemId;\n    $expand=salesperson($select=eMail)\n)"
        check(QueryFormat.pretty(flat) == nice, "formatear valor: \(QueryFormat.pretty(flat))")
        check(QueryFormat.compact(nice) == flat, "compactar valor")
        check(QueryFormat.compact("a eq 'x y'  \n   and b") == "a eq 'x y'and b" && QueryFormat.compact("no eq 'a b'") == "no eq 'a b'", "compactar conserva espacios dentro de la línea")
        check(QueryFormat.pretty("f(a;'x;(y')") == "f(\n    a;\n    'x;(y'\n)" && QueryFormat.pretty("f({{ _.a(b;c) }})") == "f({{ _.a(b;c) }})", "formatear respeta comillas y plantillas")
        var exReq = Request(); exReq.parameters = [KV(name: "$expand", value: nice)]; exReq.headers = [KV(name: "X", value: "a,\n  b")]
        var exFolder = Folder(); exFolder.children = [.request(exReq)]
        var exFile = CollectionFile(); exFile.collection = [.folder(exFolder)]
        if case .folder(let f)? = exFile.compactedValues().collection?.first, case .request(let r)? = f.children?.first {
            check(r.parameters?.first?.value == flat && r.headers?.first?.value == "a,b", "exportación compacta los valores")
        } else { check(false, "exportación compacta los valores") }
        if case .folder(let f)? = exFile.collection?.first, case .request(let r)? = f.children?.first {
            check(r.parameters?.first?.value == nice, "la exportación no toca la colección guardada")
        }
        let nested = QueryFormat.pretty("a(b;c(d;e))")
        check(nested == "a(\n    b;\n    c(\n        d;\n        e\n    )\n)", "formatear anidado: \(nested)")

        // 4. Import from the installed Insomnia (read only), written into the test folder
        if FileManager.default.fileExists(atPath: Importer.insomniaDataFolder.path) {
            do {
                let rep = try Importer.fromInstalledInsomnia()
                print("Insomnia instalado: \(rep.collections.count) colecciones, \(rep.folders) carpetas, \(rep.requests) peticiones, otros: \(rep.skippedKinds)")
                let imp = folder.appendingPathComponent("import", isDirectory: true)
                // The test folder outlives a run: without this every run added the collections again under new
                // names and the count read back no longer matched.
                try? FileManager.default.removeItem(at: imp)
                try? FileManager.default.createDirectory(at: imp, withIntermediateDirectories: true)
                var roundTripOK = true
                for col in rep.collections {
                    let d = CollectionDoc(file: col, url: FolderStore.uniqueURL(folder: imp, name: col.displayName))
                    if let e = FolderStore.save(d) { print(e); roundTripOK = false }
                }
                let back = FolderStore.load(folder: imp)
                var stable = 0
                for d in back.docs {
                    let before = d.lastWritten
                    d.lastWritten = ""
                    if let t = try? YAMLIO.encode(SecretStore.prepared(d.file)), t == before { stable += 1 } else {
                        roundTripOK = false
                        let t = (try? YAMLIO.encode(SecretStore.prepared(d.file))) ?? ""
                        let la = before.split(separator: "\n", omittingEmptySubsequences: false), lb = t.split(separator: "\n", omittingEmptySubsequences: false)
                        let i = zip(la, lb).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(la.count, lb.count)
                        func shape(_ l: Substring?) -> String { guard let l = l else { return "(fin)" }; return String(l.prefix { $0 != ":" }) + (l.contains(":") ? ": <\(l.count) car.>" : " <\(l.count) car.>") }
                        print("no estable: \(d.url.lastPathComponent) línea \(i + 1): \(shape(la[safe: i])) → \(shape(lb[safe: i]))")
                    }
                }
                let reqsBack = back.docs.reduce(0) { $0 + ($1.file.collection ?? []).allRequests.count }
                let reqsIn = rep.collections.reduce(0) { $0 + ($1.collection ?? []).allRequests.count }
                print("archivos estables: \(stable)/\(back.docs.count), peticiones \(reqsIn) → \(reqsBack)")
                if reqsBack != reqsIn { roundTripOK = false }
                check(roundTripOK && back.docs.count == rep.collections.count && back.errors.isEmpty, "importación guardada y releída (\(back.errors))")
                // Postman on the real collections: exporting what was imported from an export gives the same file.
                var unstable: [String] = [], reqsOut = 0, droppedAll: [String: Int] = [:]
                for col in rep.collections {
                    let first = Postman.export(col)
                    for (k, v) in first.dropped { droppedAll[k, default: 0] += v }
                    guard let parsed = try? OrderedJSON.parse(first.collection.prettyJSON()) else { unstable.append(col.displayName + " (JSON)"); continue }
                    let again = Postman.importCollection(parsed)
                    reqsOut += again.requests
                    if let c2 = again.collections.first {
                        let second = Postman.export(c2).collection
                        // Where they differ, as a path: values may be secrets and are never printed.
                        func diff(_ a: JSONValue?, _ b: JSONValue?, _ path: String) -> String? {
                            if a == b { return nil }
                            if case .object(let x)? = a, case .object? = b {
                                for kv in x { if let d = diff(kv.value, b?[kv.key], path + "." + kv.key) { return d } }
                                return path + " (claves)"
                            }
                            if case .array(let x)? = a, case .array(let y)? = b {
                                if x.count != y.count { return path + " (\(x.count) → \(y.count) elementos)" }
                                for i in x.indices { if let d = diff(x[i], y[i], path + "[\(i)]") { return d } }
                            }
                            return path
                        }
                        if let d = diff(first.collection, second, "") { unstable.append(col.displayName + " " + d) }
                    }
                }
                print("Postman: \(reqsOut) de \(reqsIn) peticiones, sin equivalente: \(droppedAll), inestables: \(unstable.count)")
                check(unstable.isEmpty && reqsOut == reqsIn, "Postman: exportar, importar y volver a exportar da el mismo archivo (\(unstable.prefix(5)))")
            } catch { check(false, "importar Insomnia: \(error)") }
        }
        // Postman v2.1 (also RapidAPI's exchange format): import of a file written by Postman, and what export writes.
        do {
            let src = """
            {"info":{"_postman_id":"0f8fad5b-d9cb-469f-a165-70867728950e","name":"Demo","schema":"https://schema.getpostman.com/json/collection/v2.1.0/collection.json"},
             "item":[{"name":"Users","item":[
               {"name":"Create","event":[{"listen":"test","script":{"exec":["pm.test('ok', () => {});"],"type":"text/javascript"}}],
                "request":{"method":"POST","header":[{"key":"X-Id","value":"{{$guid}}"},{"key":"Off","value":"1","disabled":true}],
                 "body":{"mode":"raw","raw":"{\\"name\\":\\"{{user-name}}\\"}","options":{"raw":{"language":"json"}}},
                 "url":{"raw":"{{base_url}}/users/:id?page=2&x={{x}}","host":["{{base_url}}"],"path":["users",":id"],
                        "query":[{"key":"page","value":"2"},{"key":"x","value":"{{x}}"}],"variable":[{"key":"id","value":"7"}]},
                 "auth":{"type":"bearer","bearer":[{"key":"token","value":"{{token}}","type":"string"}]}}},
               {"name":"Form","request":{"method":"PUT","header":[],"body":{"mode":"urlencoded","urlencoded":[{"key":"a","value":"b"}]},
                 "url":"https://api.example.test:8443/form?q=1","auth":{"type":"hawk","hawk":[]}}}]},
              {"name":"Ping","request":"https://example.test/ping"}],
             "auth":{"type":"basic","basic":[{"key":"username","value":"u"},{"key":"password","value":"p"}]},
             "variable":[{"key":"base_url","value":"https://api.example.test"}]}
            """
            let rep = Postman.importCollection(try OrderedJSON.parse(src))
            let c = rep.collections[0]
            check(rep.requests == 3 && rep.folders == 1 && c.id == "wrk_0f8fad5bd9cb469fa16570867728950e", "Postman: carpetas, peticiones e id estable")
            let reqs = (c.collection ?? []).allRequests
            let create = reqs.first { $0.name == "Create" }
            check(create?.url == "{{ _.base_url }}/users/:id" && create?.parameters?.map { $0.name + "=" + $0.value } == ["page=2", "x={{ _.x }}"]
                  && create?.pathParameters?.first?.value == "7", "Postman: URL, parámetros y variables de ruta (\(create?.url ?? ""))")
            check(create?.headers?.first?.value == "{% uuid %}" && create?.headers?.last?.disabled == true, "Postman: cabeceras y variable dinámica")
            check(create?.body?.mimeType == "application/json" && create?.body?.text == "{\"name\":\"{{ _['user-name'] }}\"}", "Postman: cuerpo JSON (\(create?.body?.text ?? ""))")
            check(create?.authentication?["type"]?.string == "bearer" && create?.authentication?["token"]?.string == "{{ _.token }}", "Postman: bearer")
            check(create?.scripts?.afterResponse == "pm.test('ok', () => {});", "Postman: script de test")
            let form = reqs.first { $0.name == "Form" }
            check(form?.body?.params?.first?.name == "a" && form?.url == "https://api.example.test:8443/form" && form?.parameters?.first?.name == "q"
                  && form?.authentication?.isEmptyObject == true && rep.unsupportedAuth == ["hawk": 1], "Postman: formulario, URL como texto y auth sin equivalente")
            check(reqs.first { $0.name == "Ping" }?.url == "https://example.test/ping", "Postman: petición abreviada")
            check(c.authentication?["username"]?.string == "u" && c.environments?.data?["base_url"]?.string == "https://api.example.test", "Postman: auth y variables de colección")

            var c2 = c
            c2.headers = [KV(name: "X-Team", value: "it")]
            c2.environments?.subEnvironments = [SubEnvironment(name: "Producción", meta: Meta.new("env"), data: .object([KeyVal(key: "token", value: .string("abc"))]))]
            let ex = Postman.export(c2)
            let out = try OrderedJSON.parse(ex.collection.prettyJSON())
            let first = out["item"]?.arrayValue.first?["item"]?.arrayValue.first
            check(out["info"]?["_postman_id"]?.string == "0f8fad5b-d9cb-469f-a165-70867728950e" && out["info"]?["schema"]?.string == Postman.schema, "Postman: info al exportar")
            check(first?["request"]?["url"]?["raw"]?.string == "{{base_url}}/users/:id?page=2&x={{x}}"
                  && first?["request"]?["url"]?["host"]?.arrayValue.first?.string == "{{base_url}}"
                  && first?["request"]?["url"]?["path"]?.arrayValue.map { $0.string ?? "" } == ["users", ":id"], "Postman: URL exportada (\(first?["request"]?["url"]?["raw"]?.string ?? ""))")
            let hs = first?["request"]?["header"]?.arrayValue ?? []
            check(hs.first?["key"]?.string == "X-Team" && hs.contains { $0["value"]?.string == "{{$guid}}" }, "Postman: cabeceras heredadas dentro de cada petición")
            check(first?["request"]?["body"]?["raw"]?.string == "{\"name\":\"{{user-name}}\"}" && first?["request"]?["auth"]?["bearer"]?.arrayValue.first?["value"]?.string == "{{token}}", "Postman: cuerpo y bearer exportados")
            let formOut = out["item"]?.arrayValue.first?["item"]?.arrayValue.last?["request"]?["url"]
            check(formOut?["port"]?.string == "8443" && formOut?["host"]?.arrayValue.count == 3 && formOut?["protocol"]?.string == "https", "Postman: host, puerto y protocolo")
            check(ex.environments.count == 1 && ex.environments[0].json["values"]?.arrayValue.first?["key"]?.string == "token"
                  && Postman.isEnvironment(ex.environments[0].json) && Postman.importEnvironment(ex.environments[0].json).data?["token"]?.string == "abc", "Postman: entorno exportado e importado")
        } catch { check(false, "Postman: \(error)") }

        // RapidAPI: a real .paw document, when one is given (VOLA_PAW_SAMPLE). Only shapes are printed.
        if let sample = ProcessInfo.processInfo.environment["VOLA_PAW_SAMPLE"] {
            do {
                let rep = try Importer.fromFile(URL(fileURLWithPath: sample))
                let reqs = (rep.collections.first?.collection ?? []).allRequests
                print("RapidAPI: \(rep.requests) peticiones, \(rep.folders) carpetas, entornos \(rep.collections.first?.environments?.subEnvironments?.count ?? 0), sin equivalente \(rep.unsupportedValues)")
                for r in reqs {
                    print("  \(r.method) «\(r.name)» url \(r.url.split(separator: "?").first.map(String.init)?.prefix(60) ?? "") · params \((r.parameters ?? []).map { ($0.enabled ? "" : "-") + $0.name }) · headers \((r.headers ?? []).map { ($0.enabled ? "" : "-") + $0.name }) · body \(r.body?.mimeType ?? "no")")
                }
                check(rep.requests > 0 && reqs.allSatisfy { !$0.url.isEmpty && !$0.method.isEmpty }, "RapidAPI: documento .paw leído")
            } catch { check(false, "RapidAPI: \(error.localizedDescription)") }
        }

        // A response body is indented from its text, also when it was cut and is no longer valid JSON.
        do {
            let compact = "{\"a\":[1,2.50,{\"b\":\"x, {y}: \\\"z\\\"\",\"c\":[],\"d\":{}}],\"e\":null,\"f\":true}"
            let pretty = (try? OrderedJSON.parse(compact))?.prettyJSON().replacingOccurrences(of: "2.5,", with: "2.50,")
            check(BodyFormatter.indentJSON(compact) == pretty, "respuesta JSON sangrada como prettyJSON\n\(BodyFormatter.indentJSON(compact))")
            check(BodyFormatter.indentJSON(pretty ?? "") == pretty, "sangrar JSON es estable")
            check(BodyFormatter.indentJSON("{\"value\":[{\"id\":1,\"name\":\"Bo") == "{\n  \"value\": [\n    {\n      \"id\": 1,\n      \"name\": \"Bo", "respuesta JSON recortada: se sangra hasta donde llega")
        }

        // GraphQL: the meta-type, the schema read from an introspection answer and the operation the assistant writes.
        do {
            var g = Request(); g.method = "GET"
            GraphQL.setMethod(GraphQL.label, on: &g)
            check(g.method == "POST" && g.body?.mimeType == GraphQL.mime && GraphQL.displayMethod(g) == "GQL"
                  && g.headers?.first?.value == "application/json", "GraphQL: el meta-tipo es un POST con cuerpo GraphQL")
            GraphQL.setMethod("QUERY", on: &g)
            check(g.method == "QUERY" && g.body?.mimeType == "application/json" && !GraphQL.isGraphQL(g), "GraphQL: al cambiar de método queda el JSON")
            func ref(_ s: String) -> String {
                var t = s, out = "%@"
                while true {
                    if t.hasSuffix("!") { t.removeLast(); out = String(format: out, "{\"kind\":\"NON_NULL\",\"ofType\":%@}") }
                    else if t.hasPrefix("[") { t = String(t.dropFirst().dropLast()); out = String(format: out, "{\"kind\":\"LIST\",\"ofType\":%@}") }
                    else { return String(format: out, "{\"kind\":\"X\",\"name\":\"\(t)\"}") }
                }
            }
            func field(_ n: String, _ t: String, _ args: [(String, String)] = []) -> String {
                "{\"name\":\"\(n)\",\"isDeprecated\":false,\"type\":\(ref(t)),\"args\":[" + args.map { "{\"name\":\"\($0.0)\",\"type\":\(ref($0.1))}" }.joined(separator: ",") + "]}"
            }
            let intro = """
            {"data":{"__schema":{"queryType":{"name":"Query"},"mutationType":{"name":"Mutation"},"types":[
             {"kind":"OBJECT","name":"Query","fields":[\(field("user", "User", [("id", "ID!"), ("lang", "Lang")])),\(field("users", "[User!]!", [("first", "Int"), ("filter", "UserFilter")])),\(field("node", "Node"))]},
             {"kind":"OBJECT","name":"Mutation","fields":[\(field("rename", "User", [("id", "ID!"), ("name", "String!")]))]},
             {"kind":"OBJECT","name":"User","fields":[\(field("id", "ID!")),\(field("name", "String")),\(field("posts", "[Post!]", [("first", "Int")]))]},
             {"kind":"OBJECT","name":"Post","fields":[\(field("title", "String")),\(field("author", "User"))]},
             {"kind":"UNION","name":"Node","possibleTypes":[{"name":"User"},{"name":"Post"}]},
             {"kind":"INPUT_OBJECT","name":"UserFilter","inputFields":[{"name":"active","type":\(ref("Boolean"))}]},
             {"kind":"ENUM","name":"Lang","enumValues":[{"name":"CA"},{"name":"ES"}]},
             {"kind":"SCALAR","name":"ID"},{"kind":"SCALAR","name":"String"},{"kind":"SCALAR","name":"Int"},{"kind":"SCALAR","name":"Boolean"}]}}}
            """
            guard let schema = GQLSchema(json: try OrderedJSON.parse(intro)) else { throw RenderError(message: "esquema no leído") }
            let users = schema.rootType("query")?.fields.first { $0.name == "users" }
            check(schema.types.count == 11 && schema.operations == ["query", "mutation"] && users?.type.text == "[User!]!" && users?.type.base == "User"
                  && schema.types["Lang"]?.enumValues == ["CA", "ES"], "GraphQL: esquema leído de la introspección")
            var sel = GQLSelection()
            sel.selected = ["user", "user/name", "user/posts", "user/posts/title", "users", "node", "node/... on Post", "node/... on Post/title"]
            sel.args = ["user#id": "42", "user#lang": "CA", "user/posts#first": "5", "users#first": "10", "users#filter": "{\"active\": true}"]
            let apart = GQLBuilder.build(schema, sel, separateVariables: true, name: "Demo")
            let wantApart = """
            query Demo($id: ID!, $lang: Lang, $first: Int, $first2: Int, $filter: UserFilter) {
              user(id: $id, lang: $lang) {
                name
                posts(first: $first) {
                  title
                }
              }
              users(first: $first2, filter: $filter) {
                id
                name
              }
              node {
                ... on Post {
                  title
                }
              }
            }
            """
            check(apart.query == wantApart, "GraphQL: consulta con variables aparte\n\(apart.query)")
            check(apart.variables == (try? OrderedJSON.parse("{\"id\":\"42\",\"lang\":\"CA\",\"first\":5,\"first2\":10,\"filter\":{\"active\":true}}")), "GraphQL: variables \(Renderer.compactJSON(apart.variables))")
            sel.args["users#filter"] = "{active: true}"
            let inline = GQLBuilder.build(schema, sel, separateVariables: false)
            check(inline.query.contains("user(id: \"42\", lang: CA) {") && inline.query.contains("posts(first: 5) {")
                  && inline.query.contains("users(first: 10, filter: {active: true}) {") && inline.query.hasPrefix("query {") && inline.variables.isEmptyObject,
                  "GraphQL: todo en la consulta\n\(inline.query)")
            var mut = GQLSelection(operation: "mutation"); mut.selected = ["rename"]; mut.args = ["rename#id": "7", "rename#name": "Ada \"L\""]
            check(GQLBuilder.build(schema, mut, separateVariables: false).query.contains("rename(id: \"7\", name: \"Ada \\\"L\\\"\") {"), "GraphQL: mutación con texto entre comillas")
            let messy = "query Q($id:ID!,$n:Int=5){user(id:$id,filter:{active:true,tags:[\"a\",\"b\"]}){id name:fullName posts(first:$n)@include(if:$x){title} ...on Admin{level} ...Bits}}\n# nota\nfragment Bits on User{ email }"
            let pretty = """
            query Q($id: ID!, $n: Int = 5) {
              user(id: $id, filter: {active: true, tags: ["a", "b"]}) {
                id
                name: fullName
                posts(first: $n) @include(if: $x) {
                  title
                }
                ... on Admin {
                  level
                }
                ...Bits
              }
            }

            # nota
            fragment Bits on User {
              email
            }
            """
            let formatted = GQLFormat.format(messy)
            check(formatted == pretty, "GraphQL: formatear\n\(formatted)")
            check(GQLFormat.format(formatted) == formatted && GQLFormat.format(apart.query) == apart.query && GQLFormat.format(inline.query) == inline.query, "GraphQL: formatear es estable")
            check(GQLFormat.format("{ a(id: \"{{ _.id }}\", n: {{ _.n }}) { b } }") == "{\n  a(id: \"{{ _.id }}\", n: {{ _.n }}) {\n    b\n  }\n}", "GraphQL: formatear respeta las plantillas")
            check((try? OrderedJSON.parse(GraphQL.introspectionBody()))?["query"]?.string?.contains("__schema") == true, "GraphQL: cuerpo de introspección")

            // The operation is read back into the assistant, and the editor knows what fits at the caret.
            let readApart = GQLLang.parse(apart.query, variables: apart.variables, schema: schema)
            check(readApart.name == "Demo" && readApart.usesVariables == true && readApart.unsupported.isEmpty
                  && readApart.selection.selected.isSuperset(of: sel.selected) && readApart.selection.args["user#id"] == "42"
                  && readApart.selection.args["user/posts#first"] == "5" && readApart.selection.args["users#first"] == "10",
                  "GraphQL: el asistente lee la consulta con variables \(readApart.selection.selected.sorted()) \(readApart.selection.args)")
            let againApart = GQLBuilder.build(schema, readApart.selection, separateVariables: true, name: readApart.name)
            check(againApart.query == apart.query && againApart.variables == apart.variables, "GraphQL: leer y volver a escribir no cambia nada\n\(againApart.query)")
            let readText = GQLLang.parse(apart.query, variables: .string(Renderer.compactJSON(apart.variables)), schema: schema)
            check(readText.selection.args == readApart.selection.args, "GraphQL: variables guardadas como texto JSON")
            let readLoose = GQLLang.parse("query Q($who: ID!) { user(id: $who) { name } }", variables: nil, schema: schema)
            let loose = GQLBuilder.build(schema, readLoose.selection, separateVariables: true, name: readLoose.name)
            check(readLoose.selection.args["user#id"] == "$who" && loose.query.hasPrefix("query Q($who: ID!) {\n  user(id: $who) {") && loose.variables.isEmptyObject,
                  "GraphQL: una variable sin valor se conserva por su nombre\n\(loose.query)")
            let readInline = GQLLang.parse(inline.query, variables: nil, schema: schema)
            check(readInline.usesVariables == false && GQLBuilder.build(schema, readInline.selection, separateVariables: false).query == inline.query,
                  "GraphQL: el asistente lee la consulta con valores dentro \(readInline.selection.args)")
            let readMut = GQLLang.parse("mutation { rename(id: \"7\", name: \"Ada\") { id } }", variables: nil, schema: schema)
            check(readMut.selection.operation == "mutation" && readMut.selection.selected == ["rename", "rename/id"] && readMut.selection.args["rename#name"] == "\"Ada\"", "GraphQL: el asistente lee una mutación")
            let readMessy = GQLLang.parse(messy, variables: nil, schema: schema)
            check(["name:", "@include", "...Bits", "…"].allSatisfy(readMessy.unsupported.contains) && readMessy.selection.selected.contains("user/posts/title"),
                  "GraphQL: avisa de lo que el asistente no representa \(readMessy.unsupported)")
            func offered(_ text: String) -> [String]? { GQLLang.suggestions(text, caret: (text as NSString).length, schema: schema)?.items.map(\.label) }
            check(offered("query { user(id: 1) { ") == ["id", "name", "posts", "__typename"], "GraphQL: sugiere los campos del tipo \(offered("query { user(id: 1) { ") ?? [])")
            check(offered("query { user(id: 1) { posts { au") == ["title", "author", "__typename"], "GraphQL: sugiere dentro de un campo anidado")
            check(offered("{ user(") == ["id *", "lang"] && offered("{ user(id: $a, lang: ") == ["CA", "ES", "$a"], "GraphQL: sugiere argumentos y valores \(offered("{ user(id: $a, lang: ") ?? [])")
            check(offered("{ users(filter: {") == ["active"] && offered("{ users(filter: {active: ") == ["true", "false"], "GraphQL: sugiere dentro de un objeto de entrada")
            check(offered("{ node { ... on ") == ["User", "Post"] && offered("{ node { ") == ["__typename", "... on User", "... on Post"], "GraphQL: sugiere fragmentos \(offered("{ node { ") ?? [])")
            check(offered("") == ["query", "mutation", "fragment"] && offered("mutation { ") == ["rename", "__typename"] && offered("query Q($id: ")?.prefix(5) == ["String", "Int", "Float", "Boolean", "ID"],
                  "GraphQL: sugiere operaciones y tipos")
            check(offered("{ user(id: \"ab") == nil && offered("{ user # no") == nil && offered("{ user(id: {{ _.") == nil, "GraphQL: sin sugerencias dentro de textos, comentarios y plantillas")
            let roles: [GQLLang.Role] = {
                let toks = GQLLang.tokens("{ user(idd: 1) { nope name } }")
                var w = GQLLang.Walker(schema: schema)
                return toks.enumerated().map { w.feed($1, next: $0 + 1 < toks.count ? toks[$0 + 1] : nil) }
            }()
            check(roles.contains(.argument(known: false)) && roles.contains(.field(known: false)) && roles.filter { $0 == .field(known: true) }.count == 2, "GraphQL: marca los nombres que el esquema no tiene")
        } catch { check(false, "GraphQL: \(error)") }

        // MCP server: transport rules, tools, secrets hidden. Uses a read-only model holding only sample data.
        do {
            let port = 47397, token = "selftest-token"
            let (model, reqID, colID): (AppModel, String, String) = await MainActor.run {
                let m = AppModel(readOnly: true)
                var f = CollectionFile(); f.name = "MCP"
                f.environments?.data = .object([KeyVal(key: "base_url", value: .string(baseURL)), KeyVal(key: "client_secret", value: .string("s3cr3t-value"))])
                var r = Request(); r.name = "Eco"; r.url = "{{ _.base_url }}/echo"
                r.headers = [KV(name: "Authorization", value: "Bearer s3cr3t-value"), KV(name: "X-Ref", value: "{{ _.client_secret }}")]
                r.authentication = .object([KeyVal(key: "type", value: .string("basic")), KeyVal(key: "password", value: .string("s3cr3t-value"))])
                f.collection = [.request(r)]
                m.docs = [CollectionDoc(file: f, url: URL(fileURLWithPath: "/dev/null"))]
                m.mcp.model = m
                m.mcp.apply(enabled: true, port: port, token: token)
                return (m, r.id, f.id)
            }
            for _ in 0..<50 { if await MainActor.run(body: { model.mcp.state == .running(port) }) { break }; try? await Task.sleep(nanoseconds: 50_000_000) }
            check(await MainActor.run { model.mcp.state == .running(port) }, "MCP: servidor en marcha")
            func post(_ body: String, auth: String? = "Bearer \(token)", origin: String? = nil, method: String = "POST") async -> (Int, String) {
                var u = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/mcp")!)
                u.httpMethod = method
                if method == "POST" { u.httpBody = Data(body.utf8) }
                u.setValue("application/json", forHTTPHeaderField: "Content-Type")
                if let a = auth { u.setValue(a, forHTTPHeaderField: "Authorization") }
                if let o = origin { u.setValue(o, forHTTPHeaderField: "Origin") }
                guard let (d, resp) = try? await URLSession.shared.data(for: u) else { return (0, "") }
                return ((resp as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: d, as: UTF8.self))
            }
            func tool(_ name: String, _ args: String = "{}") async -> String {
                await post(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"\#(name)","arguments":\#(args)}}"#).1
            }
            let ping = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#
            let noAuth = await post(ping, auth: nil).0, badAuth = await post(ping, auth: "Bearer nope").0
            check(noAuth == 401 && badAuth == 401, "MCP: sin token, 401")
            check(await post(ping, origin: "https://evil.example").0 == 403, "MCP: Origin ajeno, 403")
            check(await post("", method: "GET").0 == 405, "MCP: GET, 405")
            check(await post(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#).0 == 202, "MCP: notificación, 202")
            let initAnswer = await post(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
            check(initAnswer.0 == 200 && initAnswer.1.contains(#""protocolVersion":"2025-06-18""#) && initAnswer.1.contains(#""name":"vola""#), "MCP: initialize")
            let tools = await post(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#).1
            check(["list_collections", "list_requests", "get_request", "send_request", "get_response", "quick_request", "create_request", "update_request", "list_environments", "set_active_environment"].allSatisfy { tools.contains("\"\($0)\"") }, "MCP: tools/list")
            check(await tool("list_collections").contains(colID), "MCP: list_collections")
            check(await tool("list_requests", #"{"query":"eco"}"#).contains(reqID), "MCP: list_requests con filtro")
            let got = await tool("get_request", #"{"request_id":"\#(reqID)"}"#)
            let envs = await tool("list_environments", #"{"collection_id":"\#(colID)"}"#)
            check(got.contains("_.client_secret") && got.contains("(hidden)") && !got.contains("s3cr3t") && !envs.contains("s3cr3t") && envs.contains("base_url"), "MCP: los secretos no salen")
            check(await tool("create_request", #"{"collection_id":"\#(colID)","name":"n","url":"http://x"}"#).contains(#""isError":true"#), "MCP: solo lectura rechaza crear")
            let sent = await tool("send_request", #"{"request_id":"\#(reqID)"}"#)
            check(sent.contains("request_id") && !sent.contains("s3cr3t"), "MCP: send_request responde")
            let secretNames = await MainActor.run { ["clientSecret", "CLIENT_SECRET", "password", "api_key", "accessToken"].allSatisfy(MCPTools.looksSecret)
                && !["accessTokenUrl", "tokenPrefix", "grantType", "base_url", "CLIENT_ID"].contains(where: MCPTools.looksSecret) }
            check(secretNames, "MCP: nombres que se ocultan")
            check(await tool("nope").contains("Unknown tool"), "MCP: herramienta desconocida")
            await MainActor.run { model.mcp.apply(enabled: false, port: port, token: token) }
            check(await post(ping).0 == 0, "MCP: apagado no responde")
        }

        // OpenAPI / Swagger, cURL, HAR and WSDL imports, with hostile files (SelfTestImport.swift).
        let formats = await SelfTestImport.run(folder: folder)
        for line in formats.info { if line.hasPrefix("SKIP ") { skip(String(line.dropFirst(5))) } else { print(line) } }
        for r in formats.results { check(r.ok, r.what) }

        // Hoppscotch collections and environments, every schema version (SelfTestHoppscotch.swift).
        let hoppscotch = await SelfTestHoppscotch.run()
        for r in hoppscotch.results { check(r.ok, r.what) }

        // The security review: file gate, file names from ids, MCP redaction and origin, Digest/NTLM origin, jq
        // environment, XML entities, cookies, imports over an existing id (SelfTestSecurity.swift).
        for result in await SelfTestAPI.run(echo: offline ? nil : baseURL) { check(result.ok, result.what) }
        let security = await SelfTestSecurity.run(folder: folder)
        for line in security.info { if line.hasPrefix("SKIP ") { skip(String(line.dropFirst(5))) } else { print(line) } }
        for r in security.results { check(r.ok, r.what) }

        // Work off the main actor and its cancellation: writers, flush at quit, jq, chaining (SelfTestBackground.swift).
        let background = await SelfTestBackground.run(folder: folder)
        for line in background.info { if line.hasPrefix("SKIP ") { skip(String(line.dropFirst(5))) } else { print(line) } }
        for r in background.results { check(r.ok, r.what) }

        // The sidebar's density and its own outline, in the real window (SelfTestSidebar.swift).
        let sidebar = await SelfTestSidebar.run()
        for line in sidebar.info { if line.hasPrefix("SKIP ") { skip(String(line.dropFirst(5))) } else { print(line) } }
        for r in sidebar.results { check(r.ok, r.what) }

        // Groups of collections: the file, export and import, the picker's filter, order and search, colours (SelfTestGroups.swift).
        let groups = await SelfTestGroups.run(folder: folder)
        for line in groups.info { print(line) }
        for r in groups.results { check(r.ok, r.what) }

        // What each open tab was showing, kept per tab for the session (SelfTestTabs.swift).
        let tabs = await SelfTestTabs.run()
        for line in tabs.info { if line.hasPrefix("SKIP ") { skip(String(line.dropFirst(5))) } else { print(line) } }
        for r in tabs.results { check(r.ok, r.what) }
        // The chrome surface: colours, keys, and the bands of the real window painted with it (SelfTestChromeSurface.swift).
        let surface = await SelfTestChromeSurface.run()
        for line in surface.info { print(line) }
        for r in surface.results { check(r.ok, r.what) }
        // Import from a URL: addresses, servers resolved against it, a download from a loopback server (SelfTestImportURL.swift).
        for r in await SelfTestImportURL.run() { check(r.ok, r.what) }
        // A collection that follows the URL it came from: the name, the file, the comparison, an end-to-end update (SelfTestSourceSync.swift).
        let source = await SelfTestSourceSync.run(folder: folder)
        for line in source.info { print(line) }
        for r in source.results { check(r.ok, r.what) }
        // The title bar's double-click on the empty top band, in a window never shown (SelfTestTitleBar.swift).
        for r in await SelfTestTitleBar.run() { check(r.ok, r.what) }
        // GraphQL modules: the file, the conversion, creating and moving, the schema, exports, MCP (SelfTestModules.swift).
        let modules = await SelfTestModules.run(folder: folder)
        for line in modules.info { print(line) }
        for r in modules.results { check(r.ok, r.what) }
        // Business Central modules: URLs, $metadata, variables, the assistant, the file, discovery without network (SelfTestBusinessCentral.swift).
        let bc = await SelfTestBusinessCentral.run(folder: folder)
        for line in bc.info { print(line) }
        for r in bc.results { check(r.ok, r.what) }
        // Several requests at once: bulk edit, duplicate, move, delete; the sidebar's multiple selection (SelfTestBulkEdit.swift).
        let bulk = await SelfTestBulkEdit.run(folder: folder)
        for line in bulk.info { if line.hasPrefix("SKIP ") { skip(String(line.dropFirst(5))) } else { print(line) } }
        for r in bulk.results { check(r.ok, r.what) }

        // The code font: faces, older stored values, the pop-up buttons that choose them (SelfTestFonts.swift).
        let fonts = await SelfTestFonts.run()
        for line in fonts.info { if line.hasPrefix("SKIP ") { skip(String(line.dropFirst(5))) } else { print(line) } }
        for r in fonts.results { check(r.ok, r.what) }

        // The card of a date in a response's body (SelfTestDates.swift).
        for r in await SelfTestDates.run() { check(r.ok, r.what) }

        // The find bar of the response body: the matcher, the code view's matches and the keys (SelfTestFind.swift).
        for r in await SelfTestFind.run() { check(r.ok, r.what) }

        // A JSON body of any size shown whole (SelfTestBigBody.swift; `VOLA_SELFTEST_ONLY=big` also measures 10 and 50 MB).
        for r in await SelfTestBigBody.run(sizes: [1]) { check(r.ok, r.what) }

        // The Utilities window: conversions, tokens and SSH keys (SelfTestUtilities.swift).
        for r in await SelfTestUtilities.run(folder: folder) { check(r.ok, r.what) }

        // Following @odata.nextLink: the next page and every page in one answer (SelfTestODataPaging.swift).
        for r in await SelfTestODataPaging.run() { check(r.ok, r.what) }

        // Updates: when the updater runs and what Sparkle compares; no network (SelfTestUpdates.swift).
        let updates = await SelfTestUpdates.run()
        for line in updates.info { print(line) }
        for r in updates.results { check(r.ok, r.what) }
        // Settings › MCP › Client setup: fake clients in a temporary home, never a real one (SelfTestMCPClients.swift).
        let mcpClients = await SelfTestMCPClients.run(folder: folder)
        for line in mcpClients.info { print(line) }
        for r in mcpClients.results { check(r.ok, r.what) }

        print((failures == 0 ? "TODO OK" : "\(failures) fallos") + (skipped > 0 ? " (\(skipped) omitidas)" : ""))
        return failures == 0 ? 0 : 1
    }

    /// Section 1d. Writes only inside `<folder>/compat-<uuid>`, removed at the end.
    static func compatibilityChecks(folder: URL, testKey: String, check: (Bool, String) -> Void) {
        let fm = FileManager.default
        let root = folder.appendingPathComponent("compat-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root); SecretStore.use(key: testKey) }

        // Made with an invented key under the current salt: a value sealed inside a collection file, and a `.secrets`
        // file. If the salt or the derivation ever changed, neither would open and sealing would give another text.
        let vectorKey = "VECTOR-KEY-AAAAA-BBBBB-CCCCC"
        let inline = "enc:vola:v1:DbQA3nPO8zpLh5cRSBFYhCT38Nhm01Cmk/gfPG2qW1ShAoO2vVxQbLV49w1oMmU="
        let container = "rgh546BqB3eckqeKyM3Z/6Fdtevr8j3tJbR8RNrfF9lA0Qzgu55EHIXVxCK2hIny8fIJYaYFLaWP0gbDfw9ccycuQ69hy/OemwZ0HAPf7ThQ4Mu2E0Yg"
        SecretStore.use(key: vectorKey)
        check(SecretStore.openInline(inline, with: SecretStore.keys)?.string == "vector-secret-3", "compatibility: a value sealed in a file with the current salt opens")
        check(SecretStore.sealInline(.string("vector-secret-3"), slot: "auth/collection/password").string == inline,
              "compatibility: the same value in the same place is sealed to the same text as before")
        let vectorFile = root.appendingPathComponent("vector.enc")
        try? Data(base64Encoded: container)?.write(to: vectorFile)
        check(Data(base64Encoded: container).flatMap { SecretStore.openEntry($0, with: SecretStore.keys) }?.values["auth/collection/password"]?.string == "vector-secret-4",
              "compatibility: a .secrets file written with the current salt opens")

        // Only `enc:vola:v1:` is ours: the same payload under another tag is plain text; Insomnia's tag stays foreign.
        let payload = String(inline.dropFirst(SecretStore.inlinePrefix.count))
        check(SecretStore.openInline("enc:other7:v1:" + payload) == nil && !SecretStore.isSealed(.string("enc:other7:v1:" + payload))
              && !EncryptedValue.isEncrypted("enc:other7:v1:" + payload), "compatibility: a value under another tag is not taken for a sealed one")
        let foreign = EncryptedValue.importedPrefix + payload
        check(!SecretStore.hasSealedPrefix(foreign) && SecretStore.openInline(foreign) == nil && EncryptedValue.isEncrypted(foreign) && !EncryptedValue.isLocked(foreign),
              "compatibility: a value encrypted by the app an import came from is not taken for ours")
        check(["enc:", "enc::v1:" + payload, "enc:Vola:v1:" + payload, "enc:other7:v1:" + payload, "enc:vola:v2:" + payload, "vola:v1:" + payload, "plain"]
                .allSatisfy { !SecretStore.hasSealedPrefix($0) } && SecretStore.hasSealedPrefix(inline), "compatibility: only enc:vola:v1:<data> counts as sealed")
        SecretStore.use(key: "another-key-for-the-vectors-9")
        check(SecretStore.openInline(inline) == nil && SecretStore.isSealed(.string(inline)) && SecretStore.read(vectorFile) == nil,
              "compatibility: with another key nothing opens and the value stays sealed")

        // `.gitignore`: an earlier comment in the app's format is replaced; every other line stays byte for byte.
        let g = root.appendingPathComponent(".gitignore")
        let earlier = "# Earlier Name: secrets of the collections (encrypted). Never commit them."
        let lookalike = "# notes: secrets of the collections (encrypted). Never commit them!"
        let mine = "node_modules/\r\n# mine: keep\n" + lookalike + "\n# a: b: secrets of the collections (encrypted). Never commit them.\n*.log"
        try? (earlier + "\n.secrets/\n" + earlier + "\r\n" + mine).write(to: g, atomically: true, encoding: .utf8)
        SecretStore.refreshIgnoreHeader(in: g.deletingLastPathComponent())
        let refreshed = (try? String(contentsOf: g, encoding: .utf8)) ?? ""
        check(refreshed == SecretStore.ignoreHeader + "\n.secrets/\n" + SecretStore.ignoreHeader + "\r\n" + mine,
              ".gitignore: the app's earlier comment is replaced, the person's lines are kept byte for byte")
        let stamp = (try? fm.attributesOfItem(atPath: g.path))?[.modificationDate] as? Date
        SecretStore.refreshIgnoreHeader(in: root); SecretStore.ensureIgnored(in: root)
        check((try? String(contentsOf: g, encoding: .utf8)) == refreshed && (try? fm.attributesOfItem(atPath: g.path))?[.modificationDate] as? Date == stamp,
              ".gitignore: a current one is not written again")
        let bare = root.appendingPathComponent("no-ignore", isDirectory: true)
        try? fm.createDirectory(at: bare, withIntermediateDirectories: true)
        SecretStore.refreshIgnoreHeader(in: bare)
        check(!fm.fileExists(atPath: bare.appendingPathComponent(".gitignore").path), ".gitignore: refreshing never creates one")
        SecretStore.ensureIgnored(in: bare)
        check((try? String(contentsOf: bare.appendingPathComponent(".gitignore"), encoding: .utf8)) == SecretStore.ignoreHeader + "\n.secrets/\n",
              ".gitignore: a new one carries the current comment")
    }
}

/// `{% response %}` provider that only counts the sends it is asked for.
private final class FixedProvider: ResponseProvider, @unchecked Sendable {   // immutable
    let response: StoredResponse
    init(_ r: StoredResponse) { response = r }
    func storedResponse(for requestID: String) async -> StoredResponse? { requestID == response.requestID ? response : nil }
    func sendForChaining(requestID: String, origin: SendOrigin) async throws -> StoredResponse { response }
}

private final class CountingProvider: ResponseProvider, @unchecked Sendable {   // one test, one task
    var sends = 0
    func storedResponse(for requestID: String) async -> StoredResponse? { nil }
    func sendForChaining(requestID: String, origin: SendOrigin) async throws -> StoredResponse {
        sends += 1
        throw RenderError(message: "no")
    }
}
