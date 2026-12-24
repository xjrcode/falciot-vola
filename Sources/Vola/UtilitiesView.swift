import AppKit
import SwiftUI

/// What the Utilities window converts, as data: one operation over one text. Pure (Conversions.swift does the work).
enum Conversion: Equatable, Sendable {
    case base64Encode(urlSafe: Bool, padding: Bool), base64Decode
    case urlEncode(whole: Bool), urlDecode(plusIsSpace: Bool)
    case jsonUnescape(format: Bool), jsonEscape, jsonFormat, jsonMinify
    case hexEncode(spaced: Bool), hexDecode
    case htmlEncode(all: Bool), htmlDecode

    enum Output: Equatable, Sendable {
        case empty
        case text(String)
        /// Bytes that are not a text.
        case bytes(Data)
        case problem(String)
    }

    func run(_ input: String) -> Output {
        guard !input.isEmpty else { return .empty }
        do {
            switch self {
            case .base64Encode(let urlSafe, let padding): return .text(Base64Text.encode(Data(input.utf8), urlSafe: urlSafe, padding: padding))
            case .base64Decode:
                return Self.read(try Base64Text.decode(input))
            case .urlEncode(let whole): return .text(URLText.encode(input, whole: whole))
            case .urlDecode(let plus): return .text(try URLText.decode(input, plusIsSpace: plus))
            case .jsonUnescape(let format):
                // JSON that is not escaped has nothing to undo: it is only laid out.
                let t = JSONText.isContainer(input) ? input : try JSONText.unescape(input)
                return .text(format && JSONText.isContainer(t) ? BodyFormatter.indentJSON(t) : t)
            case .jsonEscape: return .text(JSONText.escape(input))
            case .jsonFormat: return .text(try JSONText.format(input))
            case .jsonMinify: return .text(try JSONText.minify(input))
            case .hexEncode(let spaced): return .text(HexText.encode(Data(input.utf8), spaced: spaced))
            case .hexDecode: return Self.read(try HexText.decode(input))
            case .htmlEncode(let all): return .text(HTMLText.encode(input, all: all))
            case .htmlDecode: return .text(HTMLText.decode(input))
            }
        } catch { return .problem(error.message) }
    }

    private static func read(_ d: Data) -> Output { ByteText.text(d).map(Output.text) ?? .bytes(d) }

    /// What came out, ready to show.
    struct Result: Sendable {
        var output = Output.empty
        var document: CodeDocument?
        /// What came out is itself encoded.
        var next: EncodedValue?
    }

    /// `run` and what is shown of it, off the main actor: a pasted text can be megabytes. nil when its task is cancelled,
    /// so of what is typed meanwhile only the last goes to the end.
    @concurrent func result(_ input: String) async -> Result? {
        if Task.isCancelled { return nil }
        var r = Result(output: run(input))
        if Task.isCancelled { return nil }
        switch r.output {
        case .text(let s):
            r.document = CodeDocument.make(text: s, language: JSONText.isContainer(s) ? .json : .plain)
            if s.utf8.count < 1_000_000 { r.next = EncodedValue.detect(s).first }
        case .bytes(let d): r.document = CodeDocument.make(text: ByteText.hexDump(d), language: .plain)
        case .empty, .problem: r.document = CodeDocument.make(text: "", language: .plain)
        }
        return Task.isCancelled ? nil : r
    }
}

extension EncodedValue.Kind {
    /// The name of its page, the same in every language.
    var page: String { self == .base64 ? "Base64" : rawValue.uppercased() }
}

/// What the Utilities window holds. In memory only: a token or a password typed here is never written anywhere.
@MainActor @Observable
final class UtilitiesModel {
    static let shared = UtilitiesModel()

    enum Tool: String, CaseIterable {
        case base64 = "Base64", url = "URL", json = "JSON", hex = "Hexadecimal", html = "Entidades HTML", time = "Fecha Unix"
        case jwt = "JWT", hash = "Hash", hmac = "HMAC"
        case uuid = "UUID", secret = "Secreto aleatorio", ssh = "Clave SSH"

        /// The groups of the sidebar and of the menu.
        static let groups: [(title: String, tools: [Tool])] = [
            ("Convertir", [.base64, .url, .json, .hex, .html, .time]),
            ("Firmar y comprobar", [.jwt, .hash, .hmac]),
            ("Generar", [.uuid, .secret, .ssh]),
        ]

        var symbol: String {
            switch self {
            case .base64: "textformat"
            case .url: "link"
            case .json: "curlybraces"
            case .hex: "number"
            case .html: "chevron.left.forwardslash.chevron.right"
            case .time: "clock"
            case .jwt: "person.text.rectangle"
            case .hash: "checkmark.seal"
            case .hmac: "signature"
            case .uuid: "tag"
            case .secret: "dice"
            case .ssh: "key"
            }
        }
    }
    enum JSONAction: String, CaseIterable {
        case unescape = "Descodificar", escape = "Codificar", format = "Dar formato", minify = "Compactar"
    }

    var tool = Tool.base64

    var base64Input = ""
    var base64Encodes = false
    var base64URLSafe = false
    var base64Padding = true

    var urlInput = ""
    var urlEncodes = false
    var urlWhole = false
    var urlPlusIsSpace = false

    var jsonInput = ""
    var jsonAction = JSONAction.unescape
    var jsonFormatsInside = true

    var hexInput = ""
    var hexEncodes = false
    var hexSpaced = true

    var htmlInput = ""
    var htmlEncodes = false
    var htmlAll = false

    var jwt = JWTEditing()
    var ssh = SSHKeyForm()
    var hash = HashForm()
    var hmac = HMACForm()
    var time = TimeForm()
    var uuid = UUIDForm()
    var secret = SecretForm()

    /// The operation of a page and the text it reads; nil for the pages that are not one text into another.
    var conversion: Conversion? {
        switch tool {
        case .base64: base64Encodes ? .base64Encode(urlSafe: base64URLSafe, padding: base64Padding) : .base64Decode
        case .url: urlEncodes ? .urlEncode(whole: urlWhole) : .urlDecode(plusIsSpace: urlPlusIsSpace)
        case .json:
            switch jsonAction {
            case .unescape: .jsonUnescape(format: jsonFormatsInside)
            case .escape: .jsonEscape
            case .format: .jsonFormat
            case .minify: .jsonMinify
            }
        case .hex: hexEncodes ? .hexEncode(spaced: hexSpaced) : .hexDecode
        case .html: htmlEncodes ? .htmlEncode(all: htmlAll) : .htmlDecode
        case .time, .jwt, .hash, .hmac, .uuid, .secret, .ssh: nil
        }
    }

    var input: String {
        get {
            switch tool {
            case .base64: base64Input
            case .url: urlInput
            case .json: jsonInput
            case .hex: hexInput
            case .html: htmlInput
            case .time, .jwt, .hash, .hmac, .uuid, .secret, .ssh: ""
            }
        }
        set {
            switch tool {
            case .base64: base64Input = newValue
            case .url: urlInput = newValue
            case .json: jsonInput = newValue
            case .hex: hexInput = newValue
            case .html: htmlInput = newValue
            case .time, .jwt, .hash, .hmac, .uuid, .secret, .ssh: break
            }
        }
    }

    /// The result becomes the text to convert, the other way round.
    func swap(_ result: String) {
        input = result
        switch tool {
        case .base64: base64Encodes.toggle()
        case .url: urlEncodes.toggle()
        case .json: jsonAction = [.unescape: .escape, .escape: .unescape, .format: .minify, .minify: .format][jsonAction] ?? jsonAction
        case .hex: hexEncodes.toggle()
        case .html: htmlEncodes.toggle()
        case .time, .jwt, .hash, .hmac, .uuid, .secret, .ssh: break
        }
    }

    /// A value of a response: the window comes to the front on its page, with the value already decoded.
    func open(_ value: EncodedValue) {
        load(value)
        NotificationCenter.default.post(name: .volaOpenUtilities, object: nil)
    }

    func load(_ value: EncodedValue) {
        switch value.kind {
        case .jwt:
            tool = .jwt
            jwt.token = value.text
        case .json:
            tool = .json
            jsonAction = .unescape
            jsonInput = value.text
        case .base64:
            tool = .base64
            base64Encodes = false
            base64Input = value.text
        case .url:
            tool = .url
            urlEncodes = false
            urlInput = value.text
        }
    }
}

extension Notification.Name {
    /// The Utilities window is wanted; what it shows is already in `UtilitiesModel`.
    static let volaOpenUtilities = Notification.Name("vola.openUtilities")
}

/// The JWT page: a token, its two parts as they are being edited, and the keys.
struct JWTEditing: Equatable {
    /// Typed, pasted or signed: it is read at once, and its parts replace the ones being edited.
    var token = "" { didSet { if token != oldValue { read() } } }
    var header = ""
    var payload = ""
    var secret = ""
    var secretIsBase64 = false
    var publicKey = ""
    /// What a new token is signed with.
    var algorithm = "HS256"
    var signProblem: String?

    private(set) var decoded: JWT?
    private(set) var problem: String?
    private var original = ["", ""]

    /// The parts are not those of the token above any more.
    var isEdited: Bool { decoded != nil ? [header, payload] != original : !(header + payload).isEmpty }

    private mutating func read() {
        signProblem = nil
        guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { decoded = nil; problem = nil; return }
        do {
            let t = try JWT.decode(token)
            decoded = t
            problem = nil
            header = JSONText.isContainer(t.header) ? BodyFormatter.indentJSON(t.header) : t.header
            payload = JSONText.isContainer(t.payload) ? BodyFormatter.indentJSON(t.payload) : t.payload
            original = [header, payload]
            if t.usesSecret { algorithm = t.algorithm }
        } catch {
            decoded = nil
            problem = error.message
        }
    }

    /// The bytes of the secret; nil when it says it is Base64 and it is not.
    var secretBytes: Data? { secretIsBase64 ? try? Base64Text.decode(secret) : Data(secret.utf8) }

    /// Of the token above, with the key that goes with its algorithm. "Not checked" until there is one.
    var check: JWT.Check {
        guard let decoded else { return .notChecked }
        guard decoded.usesSecret else { return decoded.check(publicKey: publicKey) }
        guard let secretBytes else { return .problem(L("El secreto no es Base64")) }
        return decoded.check(secret: secretBytes)
    }

    /// A new token from the parts as they are now.
    mutating func sign() {
        guard let secretBytes else { signProblem = L("El secreto no es Base64"); return }
        do {
            token = try JWT.sign(header: header.isEmpty ? #"{"alg":"\#(algorithm)","typ":"JWT"}"# : header, payload: payload, algorithm: algorithm, secret: secretBytes)
            signProblem = nil
        } catch { signProblem = error.message }
    }
}

struct SSHKeyForm: Equatable {
    var kind = SSHKeyMaker.Kind.ed25519
    var comment = ""
    var passphrase = ""
    var repeated = ""
    var working = false
    var made: SSHKeyMaker.Pair?
    var problem: String?
}

// MARK: - The window

struct UtilitiesView: View {
    @Bindable var model: UtilitiesModel
    @Environment(\.liquidGlass) private var glass

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider().bandDivider()
            Group {
                switch model.tool {
                case .base64, .url, .json, .hex, .html: ConversionPage(model: model).id(model.tool)
                case .jwt: JWTPage(jwt: $model.jwt)
                case .ssh: SSHKeyPage(form: $model.ssh)
                case .hash: HashPage(form: $model.hash)
                case .hmac: HMACPage(form: $model.hmac)
                case .time: TimePage(form: $model.time)
                case .uuid: UUIDPage(form: $model.uuid)
                case .secret: SecretPage(form: $model.secret)
                }
            }
            .frame(minWidth: 580, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(nsColor: .controlBackgroundColor), ignoresSafeAreaEdges: [])
        }
        .frame(minHeight: 480)
        // One surface up to the top of the window, over the sidebar and the page alike.
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }

    private var sidebar: some View {
        List(selection: Binding(get: { model.tool }, set: { if let t = $0 { model.tool = t } })) {
            ForEach(UtilitiesModel.Tool.groups, id: \.title) { group in
                Section(L(group.title)) {
                    ForEach(group.tools, id: \.self) { tool in
                        Label { Text(verbatim: L(tool.rawValue)).lineLimit(1) } icon: { Image(systemName: tool.symbol).foregroundStyle(Color.paletteIcon) }
                            .neutralRow(selected: model.tool == tool).tag(tool)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .frame(width: 188)
        .glassPanel(padding: 0).padding(glass ? 8 : 0)
    }
}

/// The caption over an editor, with what can be done to it at its right.
struct PaneCaption<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            trailing()
        }
        .controlSize(.small)
        .frame(minHeight: 22)
        .padding(.horizontal, 12).padding(.vertical, 5)
    }
}

// MARK: Base64, URL, JSON, hexadecimal, HTML

private struct ConversionPage: View {
    @Bindable var model: UtilitiesModel
    @State private var result = Conversion.Result()
    @State private var folds = CodeFoldController()

    private struct Work: Equatable { var conversion: Conversion?, input: String }

    var body: some View {
        VStack(spacing: 0) {
            options
                .controlSize(.small)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            PaneCaption(title: L("Entrada")) {
                Spacer()
                Button("Pegar") { if let s = NSPasteboard.general.string(forType: .string) { model.input = s } }
                Button("Vaciar") { model.input = "" }.disabled(model.input.isEmpty)
            }
            CodeTextView(text: $model.input)
                .frame(minHeight: 90, maxHeight: .infinity)
            Divider()
            PaneCaption(title: L("Resultado")) {
                status
                Spacer()
                if case .text(let s) = result.output {
                    Button { model.swap(s) } label: { Image(systemName: "arrow.up.arrow.down") }
                        .iconControl(L("Usar como entrada"), help: L("El resultado pasa a ser la entrada, en el sentido contrario"))
                    Button("Copiar") { ResponseExport.copy(s) }
                }
                if case .bytes(let d) = result.output { Button("Guardar…") { ResponseExport.saveBytes(d, ext: ByteText.format(d)?.ext ?? "bin") } }
            }
            CodeBodyView(document: result.document, controller: folds)
                .frame(minHeight: 110, maxHeight: .infinity)
        }
        .task(id: Work(conversion: model.conversion, input: model.input)) { await convert() }
    }

    @ViewBuilder private var options: some View {
        HStack(spacing: 14) {
            switch model.tool {
            case .base64:
                direction($model.base64Encodes)
                if model.base64Encodes {
                    Toggle("Alfabeto para URL (- _)", isOn: $model.base64URLSafe)
                    Toggle("Relleno (=)", isOn: $model.base64Padding)
                } else {
                    Text("Lee los dos alfabetos, con relleno o sin él").foregroundStyle(.secondary).font(.caption)
                }
            case .url:
                direction($model.urlEncodes)
                if model.urlEncodes {
                    Toggle("Es una URL entera: conserva / ? & =", isOn: $model.urlWhole)
                } else {
                    Toggle("El + es un espacio", isOn: $model.urlPlusIsSpace)
                }
            case .json:
                SegmentedPicker(selection: $model.jsonAction, options: UtilitiesModel.JSONAction.allCases.map { ($0, L($0.rawValue)) })
                if model.jsonAction == .unescape { Toggle("Dar formato al JSON de dentro", isOn: $model.jsonFormatsInside) }
            case .hex:
                direction($model.hexEncodes)
                if model.hexEncodes {
                    Toggle("Un espacio entre bytes", isOn: $model.hexSpaced)
                } else {
                    Text("Con espacios, dos puntos o 0x, o sin nada").foregroundStyle(.secondary).font(.caption)
                }
            case .html:
                direction($model.htmlEncodes)
                if model.htmlEncodes { Toggle("También los acentos y símbolos", isOn: $model.htmlAll) }
            case .time, .jwt, .hash, .hmac, .uuid, .secret, .ssh: EmptyView()
            }
        }
    }

    private func direction(_ encodes: Binding<Bool>) -> some View {
        SegmentedPicker(selection: encodes, options: [(false, L("Descodificar")), (true, L("Codificar"))])
    }

    @ViewBuilder private var status: some View {
        switch result.output {
        case .problem(let p):
            Label { Text(verbatim: p) } icon: { Image(systemName: "exclamationmark.triangle") }
                .font(.caption).foregroundStyle(.orange).lineLimit(1).help(p)
        case .bytes(let d):
            let kind = ByteText.format(d)?.name ?? L("Binario")
            Text(verbatim: "\(kind) · \(formatBytes(d.count))" + (d.count > ByteText.hexLimit ? " · " + String(format: L("se ven los primeros %@"), formatBytes(ByteText.hexLimit)) : ""))
                .font(.caption).foregroundStyle(.secondary)
        case .text:
            // What came out may itself be encoded: one click goes on.
            if let next = result.next, !(model.tool == .json && next.kind == .json) {
                Button(String(format: L("Seguir en %@"), next.kind.page)) { model.load(next) }.buttonStyle(LinkButtonStyle()).font(.caption)
            }
        case .empty: EmptyView()
        }
    }

    private func convert() async {
        guard let conversion = model.conversion, let made = await conversion.result(model.input), !Task.isCancelled else { return }
        result = made
    }
}

// MARK: JWT

/// A secret being typed, hidden until it is asked for.
struct SecretField: View {
    let title: String
    @Binding var text: String
    @State private var shown = false

    var body: some View {
        Group {
            if shown { TextField(title, text: $text) } else { SecureField(title, text: $text) }
        }
        .textFieldStyle(.roundedBorder).font(MonoFont.ui(-1))
        Button { shown.toggle() } label: { Image(systemName: shown ? "eye.slash" : "eye") }
            .iconControl(shown ? L("Ocultar el secreto") : L("Mostrar el secreto"))
    }
}

/// What was found out about a signature or a hash, in a line.
struct VerdictLabel: View {
    let symbol: String
    let text: String
    let color: Color

    var body: some View {
        Label { Text(verbatim: text) } icon: { Image(systemName: symbol).foregroundStyle(color) }
            .font(.caption).lineLimit(1).help(text)
    }
}

private struct JWTPage: View {
    @Binding var jwt: JWTEditing

    var body: some View {
        VStack(spacing: 0) {
            PaneCaption(title: L("Token")) {
                verdict
                Spacer()
                Button("Pegar") { if let s = NSPasteboard.general.string(forType: .string) { jwt.token = s } }
                Button("Copiar") { ResponseExport.copy(jwt.token) }.disabled(jwt.token.isEmpty)
            }
            CodeTextView(text: $jwt.token).frame(height: 92)
            Divider()
            GeometryReader { page in
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        PaneCaption(title: L("Cabecera")) { Spacer() }
                        CodeTextView(text: $jwt.header, json: true)
                    }
                    .frame(width: page.size.width * 0.38)
                    Divider()
                    VStack(spacing: 0) {
                        PaneCaption(title: L("Contenido")) { Spacer() }
                        CodeTextView(text: $jwt.payload, json: true)
                    }
                }
            }
            .frame(minHeight: 130, maxHeight: .infinity)
            dates
            Divider().bandDivider()
            keys
                .controlSize(.small)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .chromeSurface()
        }
    }

    /// Never "valid" for a token that was only read.
    @ViewBuilder private var verdict: some View {
        if let p = jwt.problem {
            mark("exclamationmark.triangle", p, .orange)
        } else if jwt.isEdited {
            mark("pencil", L("Partes cambiadas: firma para obtener el token nuevo"), .orange)
        } else if let t = jwt.decoded {
            switch jwt.check {
            case .notChecked: mark("questionmark.circle", String(format: L("Firma sin comprobar (%@)"), t.algorithm), .orange)
            case .valid: mark("checkmark.seal.fill", String(format: L("Firma correcta (%@)"), t.algorithm), .green)
            case .invalid: mark("xmark.seal.fill", L("La firma no es de esta clave, o el token se ha cambiado"), .red)
            case .problem(let p): mark("exclamationmark.triangle", p, .orange)
            }
        }
    }

    private func mark(_ symbol: String, _ text: String, _ color: Color) -> some View { VerdictLabel(symbol: symbol, text: text, color: color) }

    /// The dates of the payload being edited, and whether they have passed.
    @ViewBuilder private var dates: some View {
        let d = JWT.Dates(payload: jwt.payload)
        let rows = [("iat", L("Emitido"), d.issued), ("nbf", L("Vale desde"), d.notBefore), ("exp", L("Caduca"), d.expires)].filter { $0.2 != nil }
        if !rows.isEmpty {
            Divider()
            TimelineView(.periodic(from: .now, by: 30)) { context in
                HStack(alignment: .firstTextBaseline, spacing: 22) {
                    ForEach(rows, id: \.0) { row in
                        let ms = (row.2 ?? 0) * 1000
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: "\(row.1) · \(row.0)").font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: DateHint.lines(ms).local).font(MonoFont.ui(-1))
                            Text(verbatim: DateHint.ago(ms, now: context.date)).font(.caption).foregroundStyle(.secondary)
                        }
                        .dateHint(DateHint.Moment(ms: ms, zoned: true))
                    }
                    Spacer(minLength: 0)
                    switch d.state(now: context.date) {
                    case .expired: badge(L("Caducado"), .red)
                    case .notYet: badge(L("Todavía no vale"), .orange)
                    case .current: badge(L("Dentro de plazo"), .secondary)
                    case .none: EmptyView()
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
            }
        }
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(verbatim: text).font(.caption.weight(.semibold)).foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(0.13), in: Capsule())
    }

    private var keys: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let t = jwt.decoded, !t.usesSecret, t.algorithm != "none" {
                Text(verbatim: String(format: L("Clave pública para comprobar la firma %@ (PEM, certificado, JWK o JWKS)"), t.algorithm)).font(.caption).foregroundStyle(.secondary)
                CodeTextView(text: $jwt.publicKey).frame(height: 74)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(nsColor: .separatorColor)))
            }
            HStack(spacing: 8) {
                SecretField(title: L("Secreto"), text: $jwt.secret)
                Toggle("Está en Base64", isOn: $jwt.secretIsBase64)
                SurfacePicker(selection: $jwt.algorithm) {
                    ForEach(JWT.secretAlgorithms, id: \.self) { Text(verbatim: $0).tag($0) }
                } label: { Text(verbatim: jwt.algorithm) }
                .fixedSize()
                .help("Algoritmo con el que se firma")
                Button("Firmar") { jwt.sign() }
                    .disabled(jwt.payload.isEmpty)
                    .help("Hace un token nuevo con la cabecera y el contenido de arriba")
            }
            if let p = jwt.signProblem { mark("exclamationmark.triangle", p, .orange) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: SSH key

private struct SSHKeyPage: View {
    @Binding var form: SSHKeyForm

    private var mismatch: Bool { form.passphrase != form.repeated }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
                    GridRow {
                        Text("Tipo").foregroundStyle(.secondary)
                        SegmentedPicker(selection: $form.kind, options: [(.ed25519, "Ed25519"), (.rsa4096, "RSA 4096")])
                    }
                    GridRow {
                        Color.clear.frame(width: 1, height: 1)
                        Text(form.kind == .ed25519 ? L("La recomendada: corta y rápida") : L("Para servidores antiguos que no aceptan Ed25519"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    GridRow {
                        Text("Comentario").foregroundStyle(.secondary)
                        TextField("Para reconocerla, por ejemplo portátil-2026", text: $form.comment).textFieldStyle(.roundedBorder)
                    }
                    GridRow {
                        Text("Contraseña").foregroundStyle(.secondary)
                        SecureField("Opcional", text: $form.passphrase).textFieldStyle(.roundedBorder)
                    }
                    GridRow {
                        Text("Repetir").foregroundStyle(.secondary)
                        SecureField("La misma contraseña", text: $form.repeated).textFieldStyle(.roundedBorder)
                    }
                }
                HStack(spacing: 10) {
                    Button("Crear y guardar…") { create() }.primaryButton().disabled(form.working || mismatch)
                    if form.working { ProgressView().controlSize(.small) }
                    if mismatch, !form.repeated.isEmpty { Text("Las contraseñas no coinciden").font(.caption).foregroundStyle(.orange) }
                }
                Text("La clave privada la escribe ssh-keygen, el programa del Mac, en el archivo que elijas, que solo tú puedes leer (0600). Vola no la lee, no la guarda y no sobrescribe ninguna.")
                    .font(.caption).foregroundStyle(.secondary)
                if let p = form.problem {
                    Label { Text(verbatim: p).textSelection(.enabled) } icon: { Image(systemName: "exclamationmark.triangle") }.foregroundStyle(.orange)
                }
                if let m = form.made { result(m) }
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func result(_ m: SSHKeyMaker.Pair) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Clave creada", systemImage: "checkmark.circle.fill").font(.callout.weight(.semibold)).foregroundStyle(.green)
                Spacer()
                Button("Mostrar en el Finder") { NSWorkspace.shared.activateFileViewerSelecting([m.privateFile, m.publicFile]) }
                Button("Copiar la clave pública") { ResponseExport.copy(m.publicKey) }
            }
            .controlSize(.small)
            Text(verbatim: m.publicKey).font(MonoFont.ui(-2)).textSelection(.enabled)
            Text(verbatim: m.fingerprint).font(MonoFont.ui(-2)).foregroundStyle(.secondary).textSelection(.enabled)
            Text(verbatim: m.privateFile.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
        .padding(12)
        .background(Color(nsColor: Palette.segmentTrack).opacity(0.6), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func create() {
        let p = NSSavePanel()
        p.nameFieldStringValue = form.kind.fileName
        p.canCreateDirectories = true
        p.showsHiddenFiles = true
        p.message = L("Al lado se guarda la clave pública, con el mismo nombre y .pub")
        guard p.runModal() == .OK, let file = p.url else { return }
        form.working = true
        form.problem = nil
        form.made = nil
        let f = form
        Task {
            do {
                form.made = try await SSHKeyMaker.make(f.kind, comment: f.comment, passphrase: f.passphrase, at: file)
                form.passphrase = ""
                form.repeated = ""
            } catch { form.problem = error.localizedDescription }
            form.working = false
        }
    }
}

// MARK: - Pictures

extension UtilitiesModel {
    /// Invented values for a picture (`--ui-demo utilities:<page>`).
    func loadDemo(_ page: String) {
        let person = #"{"id":2041,"name":"Ada Example","roles":["editor","reviewer"],"since":"2024-05-01T10:00:00Z"}"#
        switch page {
        case "base64": load(EncodedValue(kind: .base64, text: Base64Text.encode(Data(person.utf8), urlSafe: false, padding: true)))
        case "binary": load(EncodedValue(kind: .base64, text: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
        case "url": load(EncodedValue(kind: .url, text: "https%3A%2F%2Fexample.com%2Fsearch%3Fq%3Dcaf%C3%A9%20con%20leche%26page%3D2"))
        case "json": load(EncodedValue(kind: .json, text: JSONText.escape(person)))
        case "hex": tool = .hex; hexInput = "43 61 66 c3 a9 20 63 6f 6e 20 6c 65 63 68 65"
        case "html": tool = .html; htmlInput = "&lt;p class=&quot;note&quot;&gt;Caf&eacute; &amp; t&#233; &mdash; 3&nbsp;&euro;&lt;/p&gt;"
        case "time": tool = .time; time.text = "1792567680"
        case "time-date": tool = .time; time.text = "2026-10-21 09:28"
        case "hash", "hash-match", "hash-wrong":
            tool = .hash
            hash.text = person
            if page == "hash-match" { hash.expected = "sha256:" + ByteEncoding.hex.encode(DigestAlgorithm.sha256.hash(Data(person.utf8))) }
            if page == "hash-wrong" { hash.expected = "d41d8cd98f00b204e9800998ecf8427e" }
        case "hash-file": tool = .hash; hash.isFile = true; hash.file = Bundle.main.executableURL
        case "hmac", "hmac-valid", "hmac-wrong", "hmac-other":
            tool = .hmac
            hmac.message = person
            hmac.key = "demo-secret"
            let other: DigestAlgorithm = page == "hmac-other" ? .sha1 : .sha256
            if page != "hmac" { hmac.signature = "sha256=" + ByteEncoding.hex.encode(other.mac(Data(person.utf8), key: Data((page == "hmac-wrong" ? "x" : "demo-secret").utf8))) }
        case "uuid": tool = .uuid; uuid.version = 7; uuid.count = 10; uuid.reading = "017f22e2-79b0-7cc3-98c4-dc0c0c07398f"
        case "secret": tool = .secret
        case "secret-bytes": tool = .secret; secret.recipe.isBytes = true
        case "ssh":
            tool = .ssh
            ssh.comment = "demo-laptop"
            ssh.made = SSHKeyMaker.Pair(privateFile: URL(fileURLWithPath: "/Users/demo/Keys/id_ed25519"), publicFile: URL(fileURLWithPath: "/Users/demo/Keys/id_ed25519.pub"),
                                        publicKey: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDemoDemoDemoDemoDemoDemoDemoDemoDemoDemoDemo demo-laptop",
                                        fingerprint: "SHA256:DemoDemoDemoDemoDemoDemoDemoDemoDemoDemoDem")
        default:
            let now = Int(Date().timeIntervalSince1970)
            let payload = #"{"sub":"2041","name":"Ada Example","iat":\#(now - 7200),"exp":\#(now + (page == "jwt-expired" ? -3600 : 3600))}"#
            let token = (try? JWT.sign(header: #"{"alg":"HS256","typ":"JWT"}"#, payload: payload, algorithm: "HS256", secret: Data("demo-secret".utf8))) ?? ""
            load(EncodedValue(kind: .jwt, text: token))
            if page == "jwt-valid" { jwt.secret = "demo-secret" }
            if page == "jwt-wrong" { jwt.secret = "another-secret" }
        }
    }
}
