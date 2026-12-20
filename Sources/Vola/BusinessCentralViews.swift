import FalciotBusinessCentral
import SwiftUI
import AppKit

// The pages of a Business Central module (BusinessCentral.swift): the module's own row of settings and findings, and
// the assistant that writes a request (family → entity set or action → operation → options).

/// A Business Central module's own row of its page: tenant, environment, company (picked from the companies found, or
/// typed), the custom root (advanced), the root every request uses, and what was found out.
struct BCModuleHeader: View {
    @Environment(AppModel.self) var model
    let folderID: String
    @Binding var folder: Folder
    @State private var advanced = false
    @State private var manualCompany = false
    @State private var assistant = false
    /// The root with its variables resolved (a tenant written as `{{ _.name }}`), for showing; nil until worked out.
    @State private var resolvedRoot: String?

    private func setting(_ path: WritableKeyPath<FolderModule, String?>) -> Binding<String> {
        Binding(get: { folder.module?[keyPath: path] ?? "" }, set: { (v: String) in folder.module?[keyPath: path] = v })
    }

    private var customRoot: Binding<String> {
        Binding(get: { folder.module?.url ?? "" }, set: { (v: String) in folder.module?.url = v })
    }

    var body: some View {
        let m = folder.module ?? FolderModule(kind: FolderModule.businessCentral, url: "")
        let key = model.bcStateKey(folderID) ?? ""
        let state = model.bcStore.state(key)
        let requests = (folder.children ?? []).allRequests.count
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: SidebarSymbol.businessCentralModule.rawValue).foregroundStyle(.teal)
                Text("Módulo Business Central").font(.callout.weight(.semibold))
                Text(String(format: L("%d peticiones"), requests)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Asistente…") { assistant = true }
                    .help("Crea una petición de este módulo a partir de su $metadata")
            }
            row(L("Tenant")) { TemplateField(L("Id del tenant de Microsoft Entra"), text: setting(\.tenant)) }
            row(L("Entorno")) { TemplateField(BusinessCentral.defaultEnvironment, text: setting(\.environment)) }
            row(L("Empresa")) { companyRow(m, state) }
            DisclosureGroup("Avanzado", isExpanded: $advanced) {
                VStack(alignment: .leading, spacing: 6) {
                    row(L("URL raíz")) {
                        TemplateField(L("Vacía para Business Central online  ·  https://bc.example.com:7048/BC/"), text: customRoot)
                    }
                    Text("Para Business Central on-premises u otro alojamiento: sustituye la raíz de Business Central online.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.top, 4)
            }
            HStack(spacing: 4) {
                Text("Raíz:").font(.caption).foregroundStyle(.secondary)
                Text(verbatim: resolvedRoot ?? BusinessCentral.root(m)).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }
            .help("bc_root: todas las peticiones del módulo empiezan por esta raíz")
            // Shown as it is sent: variables in the settings resolved with the active environment (nothing is sent).
            .task(id: BusinessCentral.root(m) + "|" + key) {
                guard BusinessCentral.root(m).contains("{{") else { resolvedRoot = nil; return }
                let root = await model.bcResolvedRoot(folderID)
                if !Task.isCancelled { resolvedRoot = root }
            }
            HStack(spacing: 8) {
                BCStatus(store: model.bcStore, stateKey: key, companyID: m.companyId ?? "")
                Spacer()
                Button("Recargar") { Task { await model.discoverBusinessCentral(folderID) } }
                    .help("Vuelve a pedir las empresas y las rutas de API con la autenticación del módulo")
            }
        }
        .appSheet(isPresented: $assistant) {
            BCAssistant(folderID: folderID) { assistant = false }.environment(model)
        }
        // Settings typed or a company picked: found out again once the typing stops (the companies of another
        // environment or tenant, the routes of another company).
        .task(id: BusinessCentral.variables(m).map(\.value).joined(separator: "|")) {
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            model.refreshBusinessCentralOnOpen(folderID)
        }
        // Test aid (`--ui-demo open:bc-module | open:bc-assistant`, read-only run): invented findings, and the assistant.
        .task {
            guard UIDemoOpen.target?.hasPrefix("bc-") == true else { return }
            await BCDemo.seed(model, moduleID: folderID)
            if UIDemoOpen.wants("bc-assistant") { assistant = true }
        }
    }

    /// A setting's row: its label in a fixed column, then its field.
    private func row<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label).foregroundStyle(.secondary).frame(width: 90, height: TemplateField.height, alignment: .leading)
            content()
        }
    }

    @ViewBuilder
    private func companyRow(_ m: FolderModule, _ state: BCStore.State) -> some View {
        let companies = state.companies ?? []
        if !manualCompany && !companies.isEmpty {
            HStack(spacing: 6) {
                Picker("", selection: Binding(get: { m.companyId ?? "" }, set: { (id: String) in choose(id, companies) })) {
                    Text("Ninguna").tag("")
                    ForEach(companies) { c in Text(c.displayName.isEmpty ? c.name : c.displayName).tag(c.id) }
                    if let id = m.companyId, !id.isEmpty, !companies.contains(where: { $0.id == id }) {
                        Text(m.companyName ?? id).tag(id)
                    }
                }.valuePopUp()
                .labelsHidden().fixedSize()
                Button("A mano") { manualCompany = true }.help("Escribe el id y el nombre de la empresa")
                Spacer(minLength: 0)
            }
        } else {
            HStack(spacing: 6) {
                TemplateField(L("Id (GUID)"), text: setting(\.companyId))
                TemplateField(L("Nombre"), text: setting(\.companyName))
                if !companies.isEmpty {
                    Button("Elegir de la lista") { manualCompany = false }
                }
            }
        }
    }

    /// A company of the list: its id and its name (`Name`, the key the web services address it by).
    private func choose(_ id: String, _ companies: [BCStore.Company]) {
        let c = companies.first { $0.id == id }
        folder.module?.companyId = id
        folder.module?.companyName = c?.name ?? (id.isEmpty ? "" : folder.module?.companyName)
    }
}

/// What a module found out: loading, the companies and routes and when, or what went wrong (in plain words).
struct BCStatus: View {
    var store: BCStore
    let stateKey: String
    let companyID: String

    var body: some View {
        let s = store.state(stateKey)
        let busy = store.loading.contains(stateKey + "|companies") || store.loading.contains(stateKey + "|routes|" + companyID)
        HStack(spacing: 8) {
            if busy { ProgressView().controlSize(.small) }
            if let e = s.companiesError {
                Label(e, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).lineLimit(2).help(e)
            } else if let list = s.companies {
                let when = s.companiesAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
                Text(String(format: L("%d empresas · %@"), list.count, when)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            } else if !busy {
                Text("Sin descubrir todavía").font(.caption).foregroundStyle(.tertiary)
            }
            if s.routesCompany == companyID, !companyID.isEmpty {
                if let e = s.routesError {
                    Label(L("Rutas: ") + e, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).lineLimit(1).help(e)
                } else if let r = s.routes {
                    Text(String(format: L("%d rutas de API"), r.count)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .help(r.joined(separator: "\n"))
                }
            }
        }
    }
}

// MARK: - Assistant

/// Writes one request of the module: the family (standard API, an extension's route, the web services), an entity set
/// or an action from its `$metadata`, the operation and its options. The request is created in the folder the
/// assistant was opened from; its query options are query parameters, so they stay editable.
struct BCAssistant: View {
    @Environment(AppModel.self) var model
    let folderID: String
    /// A request to fill in with what is built, instead of adding a new one ("Business Central" in its method menu).
    var replacing: String? = nil
    let done: () -> Void

    @State private var family: BusinessCentral.Family = .standard("v2.0")
    @State private var manualRoute = ""
    @State private var showAdvanced = false
    @State private var addedRoutes: [String] = []
    @State private var metadata: CSDL?
    @State private var metaKey: String?
    @State private var targetID: String?
    @State private var search = ""
    @State private var operation: BusinessCentral.Operation = .list
    @State private var actionName: String?
    @State private var keyValues: [String: String] = [:]
    @State private var fields: Set<String> = []
    /// The navigation properties ticked, by path (`paymentTerm`, `salesOrders/salesOrderLines`), each with its own options.
    @State private var expandOptions: [String: BCExpandOptions] = [:]
    @State private var filter = ""
    @State private var top = ""
    @State private var orderby = ""
    @State private var schemaVersion1 = false
    @State private var readOnlyIntent = false
    @State private var name = ""

    private var moduleID: String? {
        guard let d = model.doc(containing: folderID) else { return nil }
        return BusinessCentral.context(of: folderID, in: d.file.collection ?? [])?.id
    }

    private var families: [BusinessCentral.Family] {
        let key = moduleID.flatMap { model.bcStateKey($0) } ?? ""
        let routes = (model.bcStore.state(key).routes ?? []) + addedRoutes
        return BusinessCentral.families(routes: routes)
    }

    private var targets: [CSDL.Target] { metadata?.targets(webServices: family.isWebServices) ?? [] }
    private var imports: [CSDL.ActionImport] { metadata?.actionImports ?? [] }
    private var target: CSDL.Target? {
        guard let id = targetID, id.hasPrefix("set:") else { return nil }
        return targets.first { $0.name == String(id.dropFirst(4)) }
    }
    private var importName: String? { targetID.flatMap { $0.hasPrefix("import:") ? String($0.dropFirst(7)) : nil } }
    private var entityType: CSDL.EntityType? { target.flatMap { metadata?.entityType($0.type) } }
    private var boundActions: [CSDL.Action] { entityType.flatMap { t in metadata?.boundActions(t.qualifiedName) } ?? [] }

    private var operations: [BusinessCentral.Operation] {
        if importName != nil { return [.action] }
        guard target != nil else { return [] }
        let base: [BusinessCentral.Operation] = [.list, .get, .create, .update, .delete]
        return boundActions.isEmpty ? base : base + [.action]
    }

    private var keyProperties: [CSDL.Property] {
        guard let t = entityType else { return [] }
        return t.key.compactMap { k in t.properties.first { $0.name == k } }
    }

    private var spec: BusinessCentral.Spec {
        var s = BusinessCentral.Spec()
        s.family = family
        s.target = target
        s.actionImport = importName
        s.operation = operations.contains(operation) ? operation : (operations.first ?? .list)
        s.keys = keyProperties.map { p in (p.name, p.type, keyValues[p.name] ?? "") }
        let props = entityType?.properties ?? []
        s.select = props.map(\.name).filter { fields.contains($0) }
        s.expand = entityType.map { BCExpandOptions.texts(type: $0, path: "", options: expandOptions, metadata: metadata) } ?? []
        s.filter = filter; s.top = top; s.orderby = orderby
        if let t = entityType {
            let chosen = props.filter { fields.contains($0.name) }
            s.body = chosen.isEmpty ? (metadata?.writable(t) ?? []) : chosen
        }
        s.action = actionName.flatMap { a in boundActions.first { $0.qualifiedName == a } } ?? boundActions.first
        s.schemaVersion1 = schemaVersion1
        s.readOnlyIntent = readOnlyIntent
        s.name = name
        return s
    }

    var body: some View {
        let key = metaKey ?? ""
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Asistente Business Central").font(.headline)
                Spacer()
                Picker("", selection: $family) {
                    ForEach(families, id: \.self) { f in Text(f.label).tag(f) }
                }.valuePopUp()
                .labelsHidden().frame(maxWidth: 320)
                // An extension's API that `apiRoutes` does not list: asked for rarely, so kept out of the way.
                Button { showAdvanced.toggle() } label: { Image(systemName: "ellipsis.circle") }
                    .iconControl(L("Avanzado"))
                    .appPopover(isPresented: $showAdvanced, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Añadir la API de una extensión").font(.headline)
                            HStack(spacing: 6) {
                                TextField(L("Ruta de una extensión: editor/grupo/versión"), text: $manualRoute).textFieldStyle(.roundedBorder)
                                    .frame(width: 300).onSubmit { if manualRoute.split(separator: "/").count == 3 { addRoute(); showAdvanced = false } }
                                Button("Añadir") { addRoute(); showAdvanced = false }.disabled(manualRoute.split(separator: "/").count != 3)
                            }
                        }
                        .padding(14)
                    }
            }
            // Two plain columns with sizes of their own: a split view laid the list out with no height once the
            // $metadata arrived after the sheet was shown.
            HStack(alignment: .top, spacing: 12) {
                leftColumn(key).frame(width: 320).frame(maxHeight: .infinity, alignment: .top)
                Divider()
                rightColumn.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).glassPanel(padding: 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Text("Crea una petición en la carpeta desde la que se abrió, con las variables del módulo.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancelar") { done() }.keyboardShortcut(.cancelAction)
                Button(replacing == nil ? L("Crear petición") : L("Aplicar a la petición")) { create() }.primaryAction().disabled(target == nil && importName == nil)
            }
        }
        .padding(18)
        .frame(width: 980, height: 740)
        .glassSheet()
        .task(id: family) { await loadMetadata(again: false) }
    }

    @ViewBuilder
    private func leftColumn(_ key: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if model.bcStore.loading.contains(key) { ProgressView().controlSize(.small) }
                if let e = model.bcStore.metadataErrors[key], metadata == nil {
                    Label(e, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).lineLimit(2).help(e)
                } else if let c = metadata {
                    Text(String(format: L("$metadata: %d conjuntos · %d acciones"), targets.count, c.actions.count + c.actionImports.count))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Recargar $metadata") { Task { await loadMetadata(again: true) } }.controlSize(.small)
            }
            TextField(L("Filtrar"), text: $search).textFieldStyle(.roundedBorder)
            List(selection: Binding(get: { targetID }, set: { (id: String?) in select(id) })) {
                let q = search.trimmingCharacters(in: .whitespaces).lowercased()
                let shown = targets.filter { q.isEmpty || $0.name.lowercased().contains(q) }.sorted { BCSort.before($0.name, $1.name) }
                ForEach(shown, id: \.name) { t in
                    Label { Text(verbatim: t.name) } icon: { Image(systemName: "tablecells").foregroundStyle(Color.paletteIcon) }
                        .neutralRow(selected: targetID == "set:" + t.name, inset: 4).tag("set:" + t.name)
                }
                let acts = imports.filter { q.isEmpty || $0.name.lowercased().contains(q) }.sorted { BCSort.before($0.name, $1.name) }
                ForEach(acts, id: \.name) { a in
                    Label { Text(verbatim: a.name) } icon: { Image(systemName: "bolt").foregroundStyle(Color.paletteIcon) }
                        .neutralRow(selected: targetID == "import:" + a.name, inset: 4).tag("import:" + a.name)
                }
            }
            .listStyle(.bordered)
            .glassPanel()
            .frame(minHeight: 240, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var rightColumn: some View {
        let ops = operations
        VStack(alignment: .leading, spacing: 8) {
            if ops.isEmpty {
                Text("Elige un conjunto de entidades o una acción de la izquierda.").foregroundStyle(.secondary)
            } else {
                SegmentedPicker(selection: Binding(get: { ops.contains(operation) ? operation : ops[0] }, set: { (o: BusinessCentral.Operation) in operation = o }),
                                options: ops.map { ($0, $0.label) })
                ScrollView { options(spec.operation).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: .infinity)
                TextField(L("Nombre (opcional)"), text: $name).textFieldStyle(.roundedBorder)
                CodeTextView(text: .constant(preview()), editable: false).frame(height: 110)
            }
        }
    }

    @ViewBuilder
    private func options(_ op: BusinessCentral.Operation) -> some View {
        let props = (entityType?.properties ?? []).sorted { BCSort.before($0.name, $1.name) }
        VStack(alignment: .leading, spacing: 10) {
            if op.needsKey || (op == .action && spec.action.map { !CSDL.bindsCollection($0) } == true && target != nil) {
                BCSection(L("Clave")) {
                    ForEach(keyProperties, id: \.name) { p in
                        HStack {
                            Text(p.name).font(MonoFont.ui(-1)).frame(width: 130, alignment: .trailing)
                            TextField(placeholderKey(p.type), text: Binding(get: { keyValues[p.name] ?? "" }, set: { (v: String) in keyValues[p.name] = v }))
                                .textFieldStyle(.roundedBorder).font(MonoFont.ui(-1))
                        }
                    }
                }
            }
            if op == .action, !boundActions.isEmpty {
                BCSection(L("Acción")) {
                    Picker("", selection: Binding(get: { spec.action?.qualifiedName ?? "" }, set: { (v: String) in actionName = v })) {
                        ForEach(boundActions, id: \.qualifiedName) { a in Text(a.name).tag(a.qualifiedName) }
                    }.valuePopUp()
                    .labelsHidden().frame(maxWidth: 360)
                }
            }
            if op == .list {
                BCSection(L("Consulta")) {
                    queryField("$filter", L("p. ej. displayName eq 'Bookshop'"), $filter, words: words("$filter"))
                    queryField("$orderby", L("p. ej. number desc"), $orderby, words: words("$orderby"))
                    queryField("$top", "50", $top)
                }
            }
            if op == .list || op == .get || op == .create || op == .update {
                BCSection(op == .create || op == .update ? L("Campos del cuerpo (sin marcar: todos los que se pueden escribir)") : L("Campos ($select; sin marcar: todos)")) {
                    BCCheckGrid(items: props.map { ($0.name, $0.type) }, set: $fields)
                }
            }
            if (op == .list || op == .get), let t = entityType, !t.navigation.isEmpty {
                BCSection(L("Expandir ($expand)")) {
                    BCExpandPicker(metadata: metadata, type: t, path: "", depth: 0, options: $expandOptions)
                }
            }
            BCSection(L("Opciones")) {
                if op == .list || op == .get {
                    Toggle("Cabecera Data-Access-Intent: ReadOnly", isOn: $readOnlyIntent).toggleStyle(.checkbox)
                        .help("Pide leer de una réplica de solo lectura, si la hay")
                }
                Toggle("$schemaversion=1.0 (enumeraciones como texto)", isOn: $schemaVersion1).toggleStyle(.checkbox)
            }
        }
    }

    private func queryField(_ label: String, _ placeholder: String, _ text: Binding<String>, words: TemplateWords? = nil) -> some View {
        HStack {
            Text(verbatim: label).font(MonoFont.ui(-1)).frame(width: 80, alignment: .trailing)
            TemplateField(placeholder, text: text).words(words)
        }
    }

    /// The fields of the chosen entity, offered while one of its query options is written.
    private func words(_ option: String) -> TemplateWords? {
        guard let t = entityType, let m = metadata else { return nil }
        return ODataCompletion.words(option: option, type: t, csdl: m)
    }

    private func placeholderKey(_ type: String) -> String {
        CSDL.isBareKeyType(type) ? type : type + L(" (sin comillas: se añaden)")
    }

    private func preview() -> String {
        let r = BusinessCentral.request(spec, metadata: metadata)
        var lines = [r.method + " " + r.url]
        for p in r.parameters ?? [] { lines.append("  " + p.name + " = " + p.value) }
        for h in r.headers ?? [] { lines.append(h.name + ": " + h.value) }
        if let b = r.body?.text { lines.append(""); lines.append(b) }
        return lines.joined(separator: "\n")
    }

    /// Another target: the options of the last one go.
    private func select(_ id: String?) {
        guard id != targetID else { return }
        targetID = id
        fields = []; expandOptions = [:]; keyValues = [:]; actionName = nil; name = ""
    }

    private func addRoute() {
        let r = manualRoute.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if !addedRoutes.contains(r) { addedRoutes.append(r) }
        family = .custom(r)
        manualRoute = ""
    }

    private func loadMetadata(again: Bool) async {
        guard let id = moduleID else { return }
        // The family this load is for: an answer that comes after another family was chosen is not that one's.
        let asked = family
        if !again { select(nil) }
        metadata = nil
        let key = await model.bcMetadataKey(id, asked)
        guard family == asked, !Task.isCancelled else { return }
        metaKey = key
        if let key, !again, let c = model.bcStore.metadata[key] { metadata = c; preselect(); return }
        // A read-only run (pictures) never sends: what is in memory is all there is.
        guard !model.readOnly else { return }
        let loaded = await model.loadBusinessCentralMetadata(id, asked, again: again)
        guard family == asked, !Task.isCancelled else { return }
        metadata = loaded
        preselect()
    }

    /// Test aid: the pictures open on the customers.
    private func preselect() {
        guard UIDemoOpen.wants("bc-assistant"), targetID == nil, let t = targets.first(where: { $0.name == "customers" }) else { return }
        targetID = "set:" + t.name
        fields = ["number", "displayName", "email"]
        expandOptions = ["salesOrders": BCExpandOptions(select: ["number"], filter: "number ne ''")]
        filter = "displayName eq 'Bookshop'"
        top = "50"
    }

    private func create() {
        let r = BusinessCentral.request(spec, metadata: metadata)
        if let replacing { model.applyBusinessCentral(r, to: replacing) } else { model.insertBusinessCentralRequest(r, parent: folderID) }
        done()
    }
}

// MARK: - Assistant pieces

/// Names in alphabetical order, whatever their case (the `$metadata` lists them as declared).
enum BCSort {
    static func before(_ a: String, _ b: String) -> Bool { a.localizedCaseInsensitiveCompare(b) == .orderedAscending }
}

/// A titled group of the assistant's options.
struct BCSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    init(_ title: String, @ViewBuilder content: @escaping () -> Content) { self.title = title; self.content = content }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) { content() }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.08)))
        }
    }
}

/// The box that narrows a long list of names to tick (shown from `BCNameFilter.from` names on).
struct BCNameFilter: View {
    static let from = 9
    @Binding var text: String

    var body: some View {
        TextField(L("Filtrar"), text: $text).textFieldStyle(.roundedBorder).controlSize(.small).frame(maxWidth: 260)
    }

    static func matches(_ name: String, _ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty || name.localizedCaseInsensitiveContains(q)
    }
}

/// Names to tick, in columns, under a filter when there are many.
struct BCCheckGrid: View {
    let items: [(String, String)]
    @Binding var set: Set<String>
    @State private var query = ""

    var body: some View {
        if items.count >= BCNameFilter.from { BCNameFilter(text: $query) }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), alignment: .leading)], alignment: .leading, spacing: 2) {
            ForEach(items.filter { BCNameFilter.matches($0.0, query) }, id: \.0) { it in
                Toggle(isOn: Binding(get: { set.contains(it.0) }, set: { (on: Bool) in
                    if on { set.insert(it.0) } else { set.remove(it.0) }
                })) {
                    Text(it.0).font(MonoFont.ui(-1)).lineLimit(1)
                }
                .toggleStyle(.checkbox).help(it.1)
            }
        }
    }
}

/// What one expanded navigation property asks for: some of its fields, and (a collection) a filter. The ones nested
/// in it are other entries of the same table, under longer paths.
struct BCExpandOptions: Equatable, Sendable {
    var select: Set<String> = []
    var filter = ""

    /// How deep the assistant nests expands (Business Central answers slowly, or not at all, beyond a few levels).
    static let maxDepth = 3

    /// One `$expand` entry: `name`, or `name($select=a,b;$filter=…;$expand=…)` with its options.
    static func text(_ name: String, select: [String], filter: String, nested: [String]) -> String {
        var parts: [String] = []
        if !select.isEmpty { parts.append("$select=" + select.joined(separator: ",")) }
        let f = filter.trimmingCharacters(in: .whitespaces)
        if !f.isEmpty { parts.append("$filter=" + f) }
        if !nested.isEmpty { parts.append("$expand=" + nested.joined(separator: ",")) }
        return parts.isEmpty ? name : name + "(" + parts.joined(separator: ";") + ")"
    }

    /// The `$expand` entries of `type` at `path`, in alphabetical order: those ticked, each with what is ticked in it.
    static func texts(type: CSDL.EntityType, path: String, options: [String: BCExpandOptions], metadata: CSDL?, depth: Int = 0) -> [String] {
        let navs = type.navigation.sorted { BCSort.before($0.name, $1.name) }
        var out: [String] = []
        for n in navs {
            let p = path.isEmpty ? n.name : path + "/" + n.name
            guard let o = options[p] else { continue }
            let inner = metadata?.entityType(n.type)
            let fields = (inner?.properties ?? []).map(\.name).filter { o.select.contains($0) }.sorted { BCSort.before($0, $1) }
            var nested: [String] = []
            if let inner, depth + 1 < maxDepth { nested = texts(type: inner, path: p, options: options, metadata: metadata, depth: depth + 1) }
            out.append(text(n.name, select: fields, filter: o.filter, nested: nested))
        }
        return out
    }
}

/// The navigation properties of a type to tick, and under each ticked one its own options: its fields, a filter (a
/// collection) and the navigation properties of its type, the same way.
struct BCExpandPicker: View {
    let metadata: CSDL?
    let type: CSDL.EntityType
    let path: String
    let depth: Int
    @Binding var options: [String: BCExpandOptions]
    @State private var query = ""

    private func key(_ name: String) -> String { path.isEmpty ? name : path + "/" + name }

    private func toggle(_ p: String, _ on: Bool) {
        if on { options[p] = BCExpandOptions(); return }
        // Unticked: what was ticked inside it goes too.
        for k in options.keys where k == p || k.hasPrefix(p + "/") { options[k] = nil }
    }

    var body: some View {
        let navs = type.navigation.sorted { BCSort.before($0.name, $1.name) }
        VStack(alignment: .leading, spacing: 6) {
            if navs.count >= BCNameFilter.from { BCNameFilter(text: $query) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), alignment: .leading)], alignment: .leading, spacing: 2) {
                ForEach(navs.filter { BCNameFilter.matches($0.name, query) }, id: \.name) { n in
                    let p = key(n.name)
                    Toggle(isOn: Binding(get: { options[p] != nil }, set: { (on: Bool) in toggle(p, on) })) {
                        Text(n.name).font(MonoFont.ui(-1)).lineLimit(1)
                    }
                    .toggleStyle(.checkbox).help(CSDL.elementType(n.type))
                }
            }
            ForEach(navs.filter { options[key($0.name)] != nil }, id: \.name) { n in
                detail(n)
            }
        }
    }

    @ViewBuilder
    private func detail(_ n: CSDL.Navigation) -> some View {
        let p = key(n.name)
        if let t = metadata?.entityType(n.type) {
            let props = t.properties.sorted { BCSort.before($0.name, $1.name) }
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: n.name).font(MonoFont.ui(-1).weight(.semibold))
                if n.type.hasPrefix("Collection(") {
                    HStack {
                        Text(verbatim: "$filter").font(MonoFont.ui(-1)).frame(width: 60, alignment: .trailing)
                        TemplateField("", text: Binding(get: { options[p]?.filter ?? "" }, set: { (v: String) in options[p]?.filter = v }))
                            .words(metadata.flatMap { ODataCompletion.words(option: "$filter", type: t, csdl: $0) })
                    }
                }
                if !props.isEmpty {
                    Text(verbatim: "$select").font(MonoFont.ui(-1)).foregroundStyle(.secondary)
                    BCCheckGrid(items: props.map { ($0.name, $0.type) },
                                set: Binding(get: { options[p]?.select ?? [] }, set: { (v: Set<String>) in options[p]?.select = v }))
                }
                if depth + 1 < BCExpandOptions.maxDepth, !t.navigation.isEmpty {
                    Text(verbatim: "$expand").font(MonoFont.ui(-1)).foregroundStyle(.secondary)
                    BCExpandPicker(metadata: metadata, type: t, path: p, depth: depth + 1, options: $options)
                }
            }
            .padding(.leading, 10)
            .overlay(alignment: .leading) { Rectangle().fill(Color.paletteTint.opacity(0.5)).frame(width: 2) }
        }
    }
}
