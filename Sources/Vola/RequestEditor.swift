import SwiftUI
import AppKit

struct BodyType: Identifiable, Hashable {
    let mime: String      // "" = no body
    let label: String
    var id: String { mime }
}

let bodyTypes: [BodyType] = [
    BodyType(mime: "", label: "Sin cuerpo"),
    BodyType(mime: "application/json", label: "JSON"),
    BodyType(mime: "application/xml", label: "XML"),
    BodyType(mime: "application/yaml", label: "YAML"),
    BodyType(mime: "text/plain", label: "Texto"),
    BodyType(mime: "application/x-www-form-urlencoded", label: "Formulario URL"),
    BodyType(mime: "multipart/form-data", label: "Multipart"),
    BodyType(mime: "application/graphql", label: "GraphQL"),
    BodyType(mime: "application/octet-stream", label: "Archivo binario"),
]

enum RequestTab: String, CaseIterable, Identifiable {
    case params = "Parámetros", body = "Cuerpo", auth = "Autenticación", headers = "Cabeceras", settings = "Ajustes", docs = "Notas"
    var id: String { rawValue }
}

struct RequestEditor: View {
    @Environment(AppModel.self) var model
    let requestID: String
    /// The tab's view state: which section is shown is kept per open tab (see `TabViewState`).
    @Environment(\.tabViewState) private var tabState
    @State private var preview = URLPreview()
    /// The Business Central module whose assistant is open to build this request ("Business Central" in the method menu).
    @State private var bcAssistantModule: String?

    private var view: TabViewState { tabState ?? .detached }

    /// Recompute the preview when the request, its collection, the environment or a send (new stored responses) changes.
    private struct PreviewKey: Hashable {
        var requestID: String
        var revision: Int
        var sending: Int
    }

    var body: some View {
        let req = model.requestBinding(requestID)
        @Bindable var view = view
        let isQuick = AppModel.isQuick(requestID)
        let envDoc = isQuick ? model.quickDoc : model.doc(containing: requestID)
        let env = envDoc.flatMap { model.activeSubEnvironment(for: $0) }
        // An operation of a GraphQL module: its URL and method are the module's (GraphQLModules.swift).
        let module: Folder? = isQuick ? nil : model.operationModule(requestID)
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                // The first row, with the room around it: empty top band when the header is at the top of the window.
                Group {
                  if isQuick {
                    HStack(spacing: 6) {
                        Image(systemName: "bolt.fill").foregroundStyle(.orange)
                        Text("Petición rápida").font(.title3.weight(.semibold))
                        Spacer()
                        Text("Cada envío se guarda en «\(AppModel.quickCollectionName)»").font(.caption).foregroundStyle(.secondary)
                    }
                  } else {
                    HStack(spacing: 0) { NameField(placeholder: L("Nombre"), text: req.name); Spacer(minLength: 0) }
                  }
                }
                .titleBarRow(margin: 12)
                HStack(alignment: .top, spacing: 6) {
                  if let module {
                    OperationKindLabel(request: req.wrappedValue).frame(width: 100)
                    ModuleURLBox(module: module) { model.openPreview(.item(module.id)) }
                  } else {
                    // "GraphQL" is a meta-type: a POST with a GraphQL body (see GraphQL.swift). Chosen for a request of a
                    // collection, the request becomes an operation of a GraphQL module (`makeGraphQLOperation`).
                    let shownMethod = GraphQL.isGraphQL(req.wrappedValue) ? GraphQL.label : req.wrappedValue.method
                    let known = httpMethods.contains(req.wrappedValue.method.uppercased())
                    MethodChooser(shown: shownMethod,
                                  methods: httpMethods + (known ? [] : [req.wrappedValue.method]),
                                  extras: [GraphQL.label] + (isQuick ? [] : [BusinessCentral.label])) { m in
                        // "Business Central" is an action, not a method: the assistant of the request's module, or a
                        // new module around the request.
                        if m == BusinessCentral.label {
                            bcAssistantModule = model.makeBusinessCentralRequest(requestID)
                            return
                        }
                        GraphQL.setMethod(m, on: &req.wrappedValue)
                        if m == GraphQL.label { view.requestTab = .body }
                        if GraphQL.isGraphQL(req.wrappedValue), !isQuick { model.makeGraphQLOperation(requestID) }
                    }
                    .frame(width: 100)
                    .sheet(isPresented: Binding(get: { bcAssistantModule != nil }, set: { if !$0 { bcAssistantModule = nil } })) {
                        if let m = bcAssistantModule {
                            BCAssistant(folderID: m, replacing: requestID) { bcAssistantModule = nil }.environment(model)
                        }
                    }
                    TemplateField(L("https://api.ejemplo.com/recurso  ·  usa {{ _.variable }}"), text: req.url,
                                  onSubmit: { model.send(requestID) }, multiline: true, newlines: false)
                        .overlay(alignment: .leading) {
                            if let e = env, e.color != nil {
                                RoundedRectangle(cornerRadius: 2).fill(envColor(e)).frame(width: 3).padding(.vertical, 3).padding(.leading, 1)
                                    .help(e.name)
                            }
                        }
                  }
                    if model.sending.contains(requestID) {
                        Button("Cancelar") { model.cancel(requestID) }
                    } else {
                        Button { model.send(requestID) } label: { Text("Enviar").frame(minWidth: 50) }
                            .prominentGlassButton()
                            .help("Enviar (⌘↩)")
                    }
                    Menu {
                        Button("Copiar como cURL") {
                            Task { if let c = await model.curl(requestID) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(c, forType: .string); model.banner = L("Comando cURL copiado.") } }
                        }
                        if isQuick {
                            Menu("Guardar en colección") {
                                ForEach(model.docs) { d in Button(d.file.displayName) { model.saveQuick(requestID, to: d.id) } }
                            }
                            Button("Vaciar petición rápida") { model.updateRequest(requestID) { r in r = Request(); r.name = L("Petición rápida"); r.authentication = .object([]) } }
                        } else {
                            Button("Abrir en petición rápida") { model.openInQuick(requestID) }
                            Button("Duplicar") { model.duplicate(requestID) }
                            Divider()
                            Button("Eliminar…", role: .destructive) { model.deleteAsking(requestID) }
                        }
                    } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize()
                }
                // The URL that will actually be sent, under the URL field (aligned with it: method picker 100 + spacing 6).
                ResolvedURLLabel(preview: preview, hidden: preview.requestID != requestID || req.wrappedValue.url.trimmingCharacters(in: .whitespaces).isEmpty)
                    .padding(.leading, 106)
                    .padding(.top, -4)
                // A segmented picker cannot shrink below its labels: in a narrow pane it widened the whole editor
                // (the Send button went out of sight). When it does not fit it scrolls sideways instead.
                let tabs = Picker("", selection: $view.requestTab) {
                    ForEach(RequestTab.allCases.filter { !(isQuick && $0 == .docs) }) { t in Text(label(t, req.wrappedValue)).tag(t) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                ViewThatFits(in: .horizontal) {
                    tabs
                    ScrollView(.horizontal, showsIndicators: false) { tabs.fixedSize() }
                }
            }
            .padding([.horizontal, .top], 12)
            .padding(.bottom, 8)
            // The header block (name, URL row, resolved URL, section tabs) is chrome: the grey surface, keys on it.
            .chromeSurface()
            Divider()
            Group {
                switch view.requestTab {
                case .params: ParamsTab(req: req)
                case .body: BodyTab(req: req, requestID: requestID)
                case .auth: AuthEditor(auth: req.authentication, allowInherit: true)
                case .headers: HeadersTab(req: req, requestID: requestID)
                case .settings: RequestSettingsTab(req: req)
                case .docs:
                    VStack(alignment: .leading) {
                        Text("Notas (Markdown). Se guardan en el archivo de la colección.").font(.caption).foregroundStyle(.secondary)
                        CodeTextView(text: Binding(get: { req.wrappedValue.meta.description ?? "" }, set: { req.wrappedValue.meta.description = $0.isEmpty ? nil : $0 }),
                                     scrollSlot: "notes")
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        // The content's own colour, as the response's (`controlBackgroundColor`): white, and #1E1E1E in dark mode, where the
        // detail column's default (#272726) was too close to the chrome surface of the header block above it.
        .background(Color(nsColor: .controlBackgroundColor))
        .environment(\.templateVariables, preview.requestID == requestID ? preview.variables : nil)
        .environment(\.templateSubmit, { model.send(requestID) })
        .task {
            // Website pictures (`--ui-demo open:graphql…`): a GraphQL request shows its query, not its parameters.
            if UIDemoOpen.target?.hasPrefix("graphql") == true, GraphQL.isGraphQL(req.wrappedValue) { view.requestTab = .body }
        }
        // The module's schema, loaded by itself once per run (GraphQL.swift, `refreshSchemaOnOpen`); a Business
        // Central module's companies and routes the same way (BusinessCentralDiscovery.swift).
        .task(id: requestID) { model.refreshSchemaOnOpen(requestID); model.refreshBusinessCentralOnOpen(requestID) }
        .task(id: PreviewKey(requestID: requestID, revision: model.revision, sending: model.sending.count)) {
            await refreshPreview()
        }
    }

    /// Variables + resolved URL, off the keystroke path: debounced (the task is cancelled by the next change),
    /// immediate when another request is shown. Never sends anything (see `RequestBuilder.resolvedURL`).
    private func refreshPreview() async {
        if preview.requestID == requestID {
            try? await Task.sleep(for: .milliseconds(150))
        }
        guard !Task.isCancelled, let b = model.builder(for: requestID) else { return }
        let confidential = (b.file.environments?.confidentialKeys ?? []) + (b.subEnvironment?.confidentialKeys ?? [])
        let links = templateLinks(model, doc: model.doc(containing: requestID), excluding: requestID)
        var p = URLPreview(requestID: requestID, variables: TemplateVariables(b.renderContext(), secretKeys: Set(confidential), links: links))
        do { p.url = try await b.resolvedURL().absoluteString }
        catch { p.error = error.localizedDescription }
        guard !Task.isCancelled else { return }
        preview = p
    }

    private func label(_ t: RequestTab, _ r: Request) -> String {
        let name = L(t.rawValue)
        switch t {
        case .params: let n = (r.parameters ?? []).filter { $0.enabled }.count; return n > 0 ? "\(name) (\(n))" : name
        case .headers: let n = (r.headers ?? []).filter { $0.enabled }.count; return n > 0 ? "\(name) (\(n))" : name
        case .body: return (r.body?.mimeType ?? "").isEmpty ? name : (bodyTypes.first { $0.mime == r.body?.mimeType }.map { L($0.label) } ?? name)
        case .auth:
            let type = r.authentication?["type"]?.string
            return type.map { AuthKind(rawValue: $0).map { L($0.label) } ?? $0 } ?? name
        default: return name
        }
    }
}

/// Path parameters `/:name` found in the URL (their values are kept in `pathParameters`).
func pathParamNames(_ url: String) -> [String] {
    var out: [String] = []
    let pattern = try! NSRegularExpression(pattern: "/:([^/?#:]+)")
    let ns = url as NSString
    for m in pattern.matches(in: url, range: NSRange(location: 0, length: ns.length)) {
        let n = ns.substring(with: m.range(at: 1))
        if !out.contains(n) { out.append(n) }
    }
    return out
}

struct ParamsTab: View {
    @Binding var req: Request
    @Environment(AppModel.self) private var model
    var body: some View {
        // In a Business Central module the values of `$filter`, `$orderby`, `$select` and `$expand` offer the fields
        // of what the URL addresses, once its `$metadata` is in memory (asked for here when some option is used).
        let odata = model.odataTarget(requestID: req.id, url: req.url)
        let wanted = odata != nil && (req.parameters ?? []).contains { ODataCompletion.isOption($0.name) }
        VStack(alignment: .leading, spacing: 12) {
            Text("Parámetros de consulta").font(.headline)
            KeyValueEditor(pairs: nonOptional($req.parameters), multilineValues: true, bulkSlot: "params",
                           valueWords: odata.map { t in { name in model.odataWords(t, parameter: name) } })
                .task(id: wanted ? odata?.key : nil) { if wanted, let odata { await model.loadODataMetadata(odata) } }
            inherited
            let names = pathParamNames(req.url)
            if !names.isEmpty {
                Divider()
                Text("Parámetros de ruta").font(.headline)
                ForEach(names, id: \.self) { n in
                    HStack {
                        Text(":" + n).font(MonoFont.ui()).frame(width: 140, alignment: .leading)
                        TemplateField(L("valor"), text: Binding(get: {
                            req.pathParameters?.first { $0.name == n }?.value ?? ""
                        }, set: { v in
                            var list = req.pathParameters ?? []
                            if let i = list.firstIndex(where: { $0.name == n }) { list[i].value = v } else { list.append(KV(name: n, value: v)) }
                            req.pathParameters = list
                        }))
                    }
                }
            }
        }
    }
}

extension ParamsTab {
    /// What the folders above give this request: each one ticked while it is sent. Unticking writes the request a
    /// parameter of its own with that name, unticked (it then shows above, where it can be given another value);
    /// ticking again takes those unticked ones away.
    @ViewBuilder
    fileprivate var inherited: some View {
        let anc = model.doc(containing: req.id).flatMap { ($0.file.collection ?? []).ancestors(of: req.id) } ?? []
        let list = RequestBuilder.inheritedParameters(request: req, ancestors: anc)
        if !list.isEmpty {
            Divider()
            Text("Heredados").font(.headline)
            ForEach(list, id: \.parameter.id) { p in
                let name = p.parameter.name.trimmingCharacters(in: .whitespaces)
                let ownTicked = (req.parameters ?? []).contains { $0.enabled && $0.name.trimmingCharacters(in: .whitespaces) == name }
                HStack {
                    Toggle("", isOn: Binding(get: { !p.replaced }, set: { on in
                        var own = req.parameters ?? []
                        if on { own.removeAll { !$0.enabled && $0.name.trimmingCharacters(in: .whitespaces) == name } }
                        else { var off = KV(name: name, value: p.parameter.value); off.disabled = true; own.append(off) }
                        req.parameters = own.isEmpty ? nil : own
                    }))
                    .toggleStyle(.checkbox).labelsHidden().disabled(ownTicked)
                    .help(ownTicked ? "Esta petición envía su propio valor" : "Enviar o no en esta petición")
                    Text(p.parameter.name).font(MonoFont.ui())
                    Text(QueryFormat.compact(p.parameter.value)).font(MonoFont.ui()).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Text(p.folder).font(.caption).foregroundStyle(.tertiary)
                }
                .opacity(p.replaced ? 0.55 : 1)
            }
        }
    }
}

struct BodyTab: View {
    @Environment(AppModel.self) var model
    @Binding var req: Request
    var requestID: String?
    @State private var jsonError: String?

    var body: some View {
        let mime = req.body?.mimeType ?? ""
        let operation = requestID.map { !AppModel.isQuick($0) && model.operationModule($0) != nil } ?? false
        VStack(alignment: .leading, spacing: 8) {
            if operation {
                // An operation of a GraphQL module: its body is a GraphQL document, nothing else.
                GraphQLEditor(text: bodyText, requestID: requestID, store: model.gqlSchemas)
            } else {
            HStack {
                Picker("Tipo", selection: Binding(get: { bodyTypes.contains { $0.mime == mime } ? mime : "__other" }, set: { setType($0) })) {
                    ForEach(bodyTypes) { t in Text(L(t.label)).tag(t.mime) }
                    if !bodyTypes.contains(where: { $0.mime == mime }) { Text(mime).tag("__other") }
                }
                .frame(maxWidth: 260)
                Spacer()
            }
            switch mime {
            case "":
                Text("Esta petición no envía cuerpo.").foregroundStyle(.secondary)
            case "application/x-www-form-urlencoded":
                KeyValueEditor(pairs: bodyParams, bulkSlot: "body")
            case "multipart/form-data":
                KeyValueEditor(pairs: bodyParams, allowFiles: true, bulkSlot: "body")
            case "application/octet-stream":
                HStack {
                    Text(req.body?.fileName ?? L("Ningún archivo")).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Button("Elegir archivo…") {
                        let p = NSOpenPanel()
                        if p.runModal() == .OK, let u = p.url { req.body?.fileName = u.path; model.trustFile(u.path) }
                    }
                }
            case "application/graphql":
                GraphQLEditor(text: bodyText, requestID: requestID, store: model.gqlSchemas)
            default:
                CodeTextView(text: bodyText, highlightTemplates: true, scrollSlot: "body")
                // Under the field: it acts on what was just typed.
                if mime.contains("json") {
                    HStack {
                        Button("Formatear") {
                            do { req.body?.text = try OrderedJSON.parse(req.body?.text ?? "").prettyJSON(); jsonError = nil }
                            catch { jsonError = error.localizedDescription }
                        }
                        .help("Ordena y sangra el JSON")
                        if let e = jsonError { Text(e).font(.caption).foregroundStyle(.red).lineLimit(1) }
                        Spacer()
                    }
                }
            }
            }
        }
    }

    private var bodyText: Binding<String> {
        Binding(get: { req.body?.text ?? "" }, set: { req.body = RequestBody(mimeType: req.body?.mimeType, text: $0, fileName: req.body?.fileName, params: req.body?.params) })
    }

    private var bodyParams: Binding<[KV]> {
        Binding(get: { req.body?.params ?? [] }, set: { req.body = RequestBody(mimeType: req.body?.mimeType, text: req.body?.text, fileName: req.body?.fileName, params: $0) })
    }

    /// Changing the body type also sets the Content-Type header row.
    private func setType(_ mime: String) {
        guard mime != "__other" else { return }
        if mime.isEmpty {
            req.body = nil
            req.headers?.removeAll { $0.name.lowercased() == "content-type" }
            return
        }
        var b = req.body ?? RequestBody()
        b.mimeType = mime
        if mime == GraphQL.mime && (b.text ?? "").isEmpty { b.text = GraphQL.emptyBody }
        req.body = b
        defer {
            // A GraphQL request of a collection goes into a GraphQL module (GraphQLModules.swift).
            if mime == GraphQL.mime, req.method.uppercased() == "POST", let id = requestID, !AppModel.isQuick(id) {
                model.makeGraphQLOperation(id)
            }
        }
        var headers = req.headers ?? []
        let ct: String? = {
            switch mime {
            case "multipart/form-data", "application/x-www-form-urlencoded", "application/octet-stream": return mime
            case "application/graphql": return "application/json"
            default: return mime
            }
        }()
        if let ct = ct {
            if let i = headers.firstIndex(where: { $0.name.lowercased() == "content-type" }) { headers[i].value = ct }
            else { headers.insert(KV(name: "Content-Type", value: ct), at: 0) }
        }
        req.headers = headers
    }
}

struct HeadersTab: View {
    @Environment(AppModel.self) var model
    @Binding var req: Request
    let requestID: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            KeyValueEditor(pairs: nonOptional($req.headers), namePlaceholder: L("Cabecera"), valuePlaceholder: L("valor"), multilineValues: true, bulkSlot: "headers")
            if let d = (AppModel.isQuick(requestID) ? model.quickDoc : model.doc(containing: requestID)) {
                let anc = (d.file.collection ?? []).ancestors(of: requestID) ?? []
                let inherited = (d.file.headers ?? []).filter { $0.enabled }.map { ($0, L("colección")) } +
                    anc.flatMap { f in (f.headers ?? []).filter { $0.enabled }.map { ($0, f.name) } }
                if !inherited.isEmpty {
                    Divider()
                    Text("Heredadas").font(.headline)
                    ForEach(inherited, id: \.0.id) { h in
                        HStack {
                            Text(h.0.name).font(MonoFont.ui())
                            Text(h.0.value).font(MonoFont.ui()).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            Text(h.1).font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
    }
}

struct RequestSettingsTab: View {
    @Binding var req: Request
    var body: some View {
        let s = Binding(get: { req.settings ?? RequestSettings() }, set: { req.settings = $0 })
        Form {
            Toggle("Sustituir variables en el cuerpo", isOn: s.renderRequestBody)
            Toggle("Codificar la URL automáticamente", isOn: s.encodeUrl)
            Toggle("Enviar cookies del bote", isOn: s.cookies.send)
            Toggle("Guardar las cookies recibidas", isOn: s.cookies.store)
            Picker("Seguir redirecciones", selection: s.followRedirects) {
                Text("Según ajustes generales").tag("global")
                Text("Sí").tag("on")
                Text("No").tag("off")
            }
            .frame(maxWidth: 360)
            Picker("Validar certificados SSL", selection: s.validateSSL) {
                Text("Según ajustes generales").tag("global")
                Text("Sí").tag("on")
                Text("No").tag("off")
            }
            .frame(maxWidth: 360)
            // Empty: the general setting. A negative number is no number.
            TextField("Tiempo de espera (ms)", value: Binding(get: { s.wrappedValue.timeoutMs }, set: { v in s.wrappedValue.timeoutMs = v.flatMap { $0 >= 0 ? $0 : nil } }),
                      format: .number.grouping(.never), prompt: Text("Según ajustes generales"))
                .frame(maxWidth: 360)
                .help("Milisegundos que esta petición espera la respuesta. 0 = sin límite. Vacío: el de los ajustes generales.")
            if req.scripts?.preRequest != nil || req.scripts?.afterResponse != nil {
                Text("Esta petición tiene scripts de Insomnia. Se conservan en el archivo pero no se ejecutan aquí.")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }
}

/// Authentication editor shared by requests, folders and collections. Unknown types are kept untouched.
struct AuthEditor: View {
    @Binding var auth: JSONValue?
    var allowInherit: Bool

    var body: some View {
        let type = auth?["type"]?.string
        let kind: String = type ?? (allowInherit ? "inherit" : "none")
        VStack(alignment: .leading, spacing: 10) {
            Picker("Tipo", selection: Binding(get: { kind }, set: { setType($0) })) {
                ForEach(AuthKind.allCases.filter { allowInherit || $0 != .inherit }) { k in Text(L(k.label)).tag(k.rawValue) }
                if AuthKind(rawValue: kind) == nil { Text("\(kind) (no disponible)").tag(kind) }
            }
            .frame(maxWidth: 320)
            if type != nil && type != "none" {
                Toggle("Activada", isOn: Binding(get: { auth?["disabled"]?.bool != true }, set: { auth?["disabled"] = $0 ? nil : .bool(true) }))
                    .toggleStyle(.checkbox)
            }
            Form {
                switch kind {
                case "inherit":
                    Text("Usa la autenticación de la carpeta más cercana que tenga una; si no, la de la colección.").foregroundStyle(.secondary)
                case "none":
                    Text("No se envía ninguna autenticación.").foregroundStyle(.secondary)
                case "basic":
                    field("Usuario", "username"); secure("Contraseña", "password")
                    Toggle("Codificar en ISO-8859-1", isOn: boolField("useISO88591"))
                case "bearer":
                    secure("Token", "token"); field("Prefijo", "prefix", placeholder: "Bearer")
                case "apikey":
                    field("Clave", "key"); secure("Valor", "value")
                    Picker("Añadir a", selection: Binding(get: { auth?["addTo"]?.string ?? "header" }, set: { auth?["addTo"] = .string($0) })) {
                        Text("Cabecera").tag("header"); Text("Parámetros de consulta").tag("queryParams"); Text("Cookie").tag("cookie")
                    }
                case "digest", "ntlm":
                    field("Usuario", "username"); secure("Contraseña", "password")
                case "oauth2":
                    Picker("Tipo de concesión", selection: Binding(get: { auth?["grantType"]?.string ?? "client_credentials" }, set: { auth?["grantType"] = .string($0) })) {
                        Text("Client credentials").tag("client_credentials")
                        Text("Usuario y contraseña").tag("password")
                        Text("Refresh token").tag("refresh_token")
                        Text("Authorization code (pegar token)").tag("authorization_code")
                        Text("Implícito (pegar token)").tag("implicit")
                    }
                    field("URL del token", "accessTokenUrl")
                    field("Client ID", "clientId"); secure("Client secret", "clientSecret")
                    if auth?["grantType"]?.string == "password" { field("Usuario", "username"); secure("Contraseña", "password") }
                    if auth?["grantType"]?.string == "refresh_token" { secure("Refresh token", "refreshToken") }
                    field("Scope", "scope"); field("Audience", "audience")
                    Toggle("Enviar credenciales en el cuerpo", isOn: boolField("credentialsInBody"))
                    secure("Access token (opcional)", "accessToken")
                    field("Prefijo del token", "tokenPrefix", placeholder: "Bearer")
                default:
                    Text("Este tipo de autenticación se conserva en el archivo, pero esta versión no lo envía.").foregroundStyle(.orange)
                }
            }
            .frame(maxWidth: 520, alignment: .leading)
            Text("Escribe {{ o pulsa ⌃Espacio para insertar variables de entorno y etiquetas.").font(.caption).foregroundStyle(.tertiary)
        }
    }

    private func setType(_ k: String) {
        if k == "inherit" { auth = .object([]); return }
        if k == (auth?["type"]?.string ?? "") { return }
        var v = JSONValue.object([KeyVal(key: "type", value: .string(k))])
        // keep shared fields when switching
        for key in ["username", "password", "token"] { if let old = auth?[key] { v[key] = old } }
        if k == "oauth2" { v["grantType"] = .string("client_credentials") }
        if k == "apikey" { v["addTo"] = .string("header") }
        auth = v
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { auth?[key]?.string ?? "" }, set: { auth?[key] = .string($0) })
    }
    private func boolField(_ key: String) -> Binding<Bool> {
        Binding(get: { auth?[key]?.bool ?? false }, set: { auth?[key] = .bool($0) })
    }
    @ViewBuilder private func field(_ label: String, _ key: String, placeholder: String = "") -> some View {
        LabeledContent(L(label)) {
            TemplateField(placeholder, text: binding(key))
        }
    }
    /// Secrets: masked, but `{{ _.CLIENT_SECRET }}` and tags stay readable pills (see `SecretTemplateField`).
    @ViewBuilder private func secure(_ label: String, _ key: String) -> some View {
        LabeledContent(L(label)) {
            SecretTemplateField("", text: binding(key))
        }
    }
}

/// Variables for autocomplete in folder and collection editors: base environment, active sub-environment and the
/// folders from the root down to (and including) `folderID`. Pills there keep the neutral colour (see `templateVariables`).
@MainActor
func completionVariables(_ model: AppModel, doc: CollectionDoc?, folderID: String?) -> TemplateVariables? {
    guard let d = doc else { return nil }
    let sub = model.activeSubEnvironment(for: d)
    var layers: [JSONValue] = []
    if let e = d.file.environments?.data { layers.append(e) }
    if let e = sub?.data { layers.append(e) }
    if let id = folderID {
        let items = d.file.collection ?? []
        var chain = items.ancestors(of: id) ?? []
        if case .folder(let f)? = items.find(id) { chain.append(f) }
        for f in chain { if let e = f.environment, case .object = e { layers.append(e) } }
    }
    let confidential = (d.file.environments?.confidentialKeys ?? []) + (sub?.confidentialKeys ?? [])
    return TemplateVariables(Renderer.merge(layers), secretKeys: Set(confidential), links: templateLinks(model, doc: d))
}

/// The collection's requests in sidebar order, for `{% response %}` autocomplete and its pill tooltip.
@MainActor
func templateLinks(_ model: AppModel, doc: CollectionDoc?, excluding: String? = nil) -> TemplateLinks? {
    guard let d = doc else { return nil }
    var out: [LinkedRequest] = []
    func walk(_ items: [Item], _ path: [String]) {
        for it in items.sortedForDisplay {
            switch it {
            case .request(let r):
                if r.id != excluding {
                    out.append(LinkedRequest(id: r.id, name: r.name, method: r.method.uppercased(), path: path.joined(separator: " / ")))
                }
            case .folder(let f): walk(f.children ?? [], path + [f.name])
            default: break
            }
        }
    }
    walk(d.file.collection ?? [], [])
    return TemplateLinks(requests: out) { [weak model] id in model?.history(id).first { $0.error == nil } }
}

struct FolderEditor: View {
    @Environment(AppModel.self) var model
    let folderID: String
    @State private var envText = ""
    @State private var envError: String?
    @Environment(\.tabViewState) private var tabState

    var body: some View {
        let f = model.folderBinding(folderID)
        @Bindable var view = tabState ?? .detached
        let isModule = f.wrappedValue.isGraphQLModule
        let isBC = f.wrappedValue.isBusinessCentralModule
        // The page scrolls when what it holds is taller than the window (a module's settings above a long
        // authentication form): left to itself it pushed the whole window's content up under the title bar.
        GeometryReader { geo in
        ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 0) { NameField(placeholder: L("Nombre"), text: f.name); Spacer(minLength: 0) }
                .titleBarRow(margin: 16)
            // A GraphQL module: its URL and schema first, then the connection it gives its operations (GraphQLModules.swift).
            // A Business Central module: its settings and what it found out (BusinessCentral.swift).
            if isModule || isBC {
                if isBC { BCModuleHeader(folderID: folderID, folder: f) } else { ModuleHeader(folderID: folderID, folder: f) }
                Picker("", selection: $view.folderTab) {
                    Text("Autenticación").tag(2); Text("Cabeceras").tag(1); Text("Parámetros").tag(4); Text("Variables del módulo").tag(0); Text("Notas").tag(3)
                }
                .pickerStyle(.segmented).labelsHidden()
            } else {
                Picker("", selection: $view.folderTab) {
                    Text("Variables de carpeta").tag(0); Text("Cabeceras").tag(1); Text("Parámetros").tag(4); Text("Autenticación").tag(2); Text("Notas").tag(3)
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            Divider()
            switch view.folderTab {
            case 0:
                Text("JSON. Estas variables tienen prioridad sobre los entornos para las peticiones de esta carpeta.").font(.caption).foregroundStyle(.secondary)
                if isBC {
                    Text("bc_root, bc_tenant, bc_environment, bc_company_id, bc_company_name y bc_company_key las escribe el módulo a partir de sus ajustes: cámbialas arriba.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                CodeTextView(text: Binding(get: { envText }, set: { t in
                    envText = t
                    do {
                        let v = try OrderedJSON.parse(t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}" : t)
                        guard case .object = v else { envError = L("Debe ser un objeto JSON { }"); return }
                        envError = nil
                        f.wrappedValue.environment = v.isEmptyObject ? nil : v
                    } catch { envError = error.localizedDescription }
                }), highlightTemplates: true, json: true)
                .frame(minHeight: 160)
                SecretKeysBar(keys: (f.wrappedValue.environment ?? .object([])).topLevelKeys, marked: f.confidentialKeys)
                if let e = envError { Text(e).font(.caption).foregroundStyle(.red) }
            case 1:
                KeyValueEditor(pairs: nonOptional(f.headers), namePlaceholder: L("Cabecera"), multilineValues: true, bulkSlot: "headers")
            case 2:
                AuthEditor(auth: f.authentication, allowInherit: true)
            case 4:
                Text("Parámetros de consulta que envían todas las peticiones de esta carpeta. Una petición con un parámetro del mismo nombre usa el suyo.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                KeyValueEditor(pairs: nonOptional(f.parameters), multilineValues: true, bulkSlot: "params")
            default:
                CodeTextView(text: Binding(get: { f.wrappedValue.meta.description ?? "" }, set: { f.wrappedValue.meta.description = $0.isEmpty ? nil : $0 }))
                    .frame(minHeight: 160)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .topLeading)
        }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.templateCompletionVariables, completionVariables(model, doc: model.doc(containing: folderID), folderID: folderID))
        .onAppear { envText = (model.folder(folderID)?.environment ?? .object([])).prettyJSON() }
        .onChange(of: folderID) { _, id in envText = (model.folder(id)?.environment ?? .object([])).prettyJSON() }
        // Variables changed elsewhere (a Business Central module's settings write theirs): the text follows, unless
        // it is what was just typed.
        .onChange(of: f.wrappedValue.environment) { _, env in
            let typed = try? OrderedJSON.parse(envText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}" : envText)
            if typed != (env ?? .object([])) { envText = (env ?? .object([])).prettyJSON() }
        }
        // The module's schema, loaded by itself once per run (GraphQL.swift, `refreshSchemaOnOpen`); a Business
        // Central module's companies and routes the same way (BusinessCentralDiscovery.swift).
        .task(id: folderID) { model.refreshSchemaOnOpen(folderID); model.refreshBusinessCentralOnOpen(folderID) }
    }
}

struct CollectionEditor: View {
    @Environment(AppModel.self) var model
    let collectionID: String
    let openEnvironments: () -> Void
    @Environment(\.tabViewState) private var tabState

    var body: some View {
        let c = model.collectionBinding(collectionID)
        @Bindable var view = tabState ?? .detached
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(c.wrappedValue.displayName).font(.title2.weight(.semibold))
                Spacer()
                Button("Entornos…", action: openEnvironments)
                Button("Exportar colecciones…") { NotificationCenter.default.post(name: .volaExportAll, object: nil) }
            }
            .titleBarRow(margin: 16)
            if let d = model.docs.first(where: { $0.id == collectionID }) {
                let reqs = (d.file.collection ?? []).allRequests.count
                Text("\(reqs) peticiones · archivo \(d.url.lastPathComponent)").foregroundStyle(.secondary)
                // Imported from a URL: the address it follows (SourceSync.swift).
                if let address = d.file.source?.url { CollectionSourceRow(collectionID: collectionID, address: address) }
            }
            Picker("", selection: $view.collectionTab) {
                Text("Cabeceras comunes").tag(0); Text("Autenticación común").tag(1); Text("Notas").tag(2)
            }
            .pickerStyle(.segmented).labelsHidden()
            Divider()
            switch view.collectionTab {
            case 0: KeyValueEditor(pairs: nonOptional(c.headers), namePlaceholder: L("Cabecera"), multilineValues: true, bulkSlot: "headers")
            case 1: AuthEditor(auth: c.authentication, allowInherit: false)
            default:
                CodeTextView(text: Binding(get: { c.wrappedValue.meta?.description ?? "" }, set: { v in
                    var m = c.wrappedValue.meta ?? Meta.new("wrk"); m.description = v.isEmpty ? nil : v; c.wrappedValue.meta = m
                }))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.templateCompletionVariables, completionVariables(model, doc: model.docs.first { $0.id == collectionID }, folderID: nil))
    }
}

/// The name of a request or folder, edited in place. An AppKit field with `refusesFirstResponder`: it takes
/// focus on a click only. As the first text field of the window a SwiftUI TextField was given focus, with its
/// text selected, at launch and every time a sheet closed, so the next key typed renamed the request.
struct NameField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let f = NSTextField(string: text)
        f.placeholderString = placeholder
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .title3).pointSize, weight: .semibold)
        f.lineBreakMode = .byTruncatingTail
        f.cell?.usesSingleLineMode = true
        f.refusesFirstResponder = true
        f.delegate = context.coordinator
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        context.coordinator.parent = self
        if f.stringValue != text { f.stringValue = text }
    }

    /// As wide as its text, with room for the next letters, so that the rest of the row is not the field's.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView f: NSTextField, context: Context) -> CGSize? {
        let shown = f.stringValue.isEmpty ? placeholder : f.stringValue
        let text = (shown as NSString).size(withAttributes: [.font: f.font ?? .systemFont(ofSize: NSFont.systemFontSize)]).width
        let wanted = max(80, ceil(text) + 24)
        return CGSize(width: min(wanted, proposal.width ?? wanted), height: f.intrinsicContentSize.height)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: NameField
        init(_ p: NameField) { parent = p }
        func controlTextDidChange(_ n: Notification) {
            if let f = n.object as? NSTextField, parent.text != f.stringValue { parent.text = f.stringValue }
        }
    }
}
