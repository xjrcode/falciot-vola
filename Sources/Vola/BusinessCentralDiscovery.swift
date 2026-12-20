import FalciotBusinessCentral
import Foundation

// What a Business Central module finds out about its environment, in the background (BusinessCentral.swift): the
// companies (`api/v2.0/companies`), then, with a company chosen, the API routes published in the tenant
// (`api/microsoft/runtime/beta/companies(…)/apiRoutes`), and a family's `$metadata` only when the assistant needs it
// (it can be several MB). Kept in memory for the run, never in the collection. Every call goes through the app's
// sending path with the module's resolved authentication, headers and variables, as a GraphQL module's schema does
// (`AppModel.moduleBuilder`). Nothing blocks the interface, and a failure only shows in the module's status line.

/// What a discovery call brought back.
struct BCFetch: Sendable {
    var status = 0
    var body = Data()
    var error: String?
    var url: URL?
    var rows: [JSONValue]?
}

@MainActor
@Observable
final class BCStore {
    struct Company: Equatable, Sendable, Identifiable {
        var id: String
        var name: String
        var displayName: String
    }

    /// One module's findings, for one root (`AppModel.bcStateKey`).
    struct State: Equatable {
        var companies: [Company]?
        var companiesAt: Date?
        var companiesError: String?
        var routes: [String]?
        var routesAt: Date?
        var routesError: String?
        /// The company the routes were asked for.
        var routesCompany: String?
    }

    private(set) var states: [String: State] = [:]
    var loading: Set<String> = []
    private(set) var metadata: [String: CSDL] = [:]
    var metadataErrors: [String: String] = [:]
    /// Modules discovered by themselves in this run (`refreshBusinessCentralOnOpen`), by module, root, company and
    /// environment; and how many calls were made (for the self-test).
    @ObservationIgnored var refreshed: Set<String> = []
    @ObservationIgnored var calls = 0
    /// Test hook: answers instead of the network, given the resolved URL (the self-test makes no connection).
    @ObservationIgnored var fetcher: (@MainActor (URL) async -> BCFetch)?

    func state(_ key: String) -> State { states[key] ?? State() }
    func update(_ key: String, _ body: (inout State) -> Void) {
        var s = states[key] ?? State()
        body(&s)
        states[key] = s
    }
    func setMetadata(_ key: String, _ c: CSDL) { metadata[key] = c; metadataErrors[key] = nil }
    /// The same documents by module and family (`AppModel.bcFamilyKey`): what a request's fields are offered from,
    /// found without resolving a URL.
    private(set) var familyMetadata: [String: CSDL] = [:]
    func setFamilyMetadata(_ key: String, _ c: CSDL) {
        if familyMetadata[key] != c { familyMetadata[key] = c }
        familyErrors[key] = nil
    }
    /// Why a family's document could not be read, and the ones being asked for from a request's fields.
    @ObservationIgnored var familyErrors: [String: String] = [:]
    @ObservationIgnored var familyLoading: Set<String> = []
}

extension AppModel {
    /// The key of a module's findings: its collection, its id and its root (another environment, tenant or custom
    /// root starts afresh).
    func bcStateKey(_ moduleID: String) -> String? {
        guard let d = doc(containing: moduleID), let m = folder(moduleID)?.module else { return nil }
        // With a variable in the settings the root as written is the same in every environment: the active one is
        // part of the key, so one environment's companies are never offered in another.
        let vars = BusinessCentral.variables(m).map(\.value).joined(separator: "|")
        let env = vars.contains("{{") || vars.contains("{%") ? "|" + (activeSubEnvironment(for: d)?.meta?.id ?? activeSubEnvironment(for: d)?.name ?? "") : ""
        return d.id + "|bc|" + moduleID + "|" + BusinessCentral.root(m) + env
    }

    /// A request of the module's own connection to `path` (after the root): the module's variables, and the
    /// authentication and headers it and the folders above it give (as one of its requests with nothing of its own).
    func bcBuilder(_ moduleID: String, path: String, accept: String) -> RequestBuilder? {
        guard let d = doc(containing: moduleID), let m = folder(moduleID), m.isBusinessCentralModule else { return nil }
        var r = Request()
        // The module's id: OAuth's token, cached by request, is shared by its discovery calls.
        r.meta = Meta(id: moduleID, description: nil, sortKey: nil)
        r.name = m.name
        r.url = "{{ _.\(BusinessCentral.Var.root) }}/" + path
        r.method = "GET"
        r.authentication = .object([])
        r.headers = [KV(name: "Accept", value: accept)]
        let anc = ((d.file.collection ?? []).ancestors(of: moduleID) ?? []) + [m]
        return RequestBuilder(file: d.file, request: r, ancestors: anc, subEnvironment: activeSubEnvironment(for: d), settings: settings, provider: self)
    }

    /// One discovery call. Quiet: nothing goes to the history or the cookie jar, and a local file not allowed yet is
    /// not asked about (it fails the call).
    func bcFetch(_ moduleID: String, path: String, accept: String = "application/json") async -> BCFetch {
        guard var b = bcBuilder(moduleID, path: path, accept: accept) else { return BCFetch(error: L("El módulo ya no existe.")) }
        b.fileGate = fileGate(.user)
        do {
            // Build once. Continuations are opaque server URLs, never user templates.
            let first: URL
            let load: @MainActor (URL) async -> BCFetch
            if let fetch = bcStore.fetcher {
                first = try await b.resolvedURL()
                load = fetch
            } else {
                let prepared = try await b.build(oauth: oauth)
                guard let url = prepared.urlRequest.url else { throw URLError(.badURL) }
                first = url
                load = { target in
                    var request = prepared
                    request.urlRequest.url = target
                    if target != first { request.followRedirects = false }
                    let (res, _) = await HTTPClient.send(request, requestID: moduleID + "#bc") { _ in }
                    return BCFetch(status: res.statusCode, body: res.body, error: res.error, url: URL(string: res.url))
                }
            }
            var url = first
            var seen = Set<URL>()
            var rows: [JSONValue] = []
            while true {
                try Task.checkCancellation()
                seen.insert(url)
                bcStore.calls += 1
                var page = await load(url)
                guard accept == "application/json", page.error == nil, (200..<300).contains(page.status),
                      let json = try? OrderedJSON.parse(String(decoding: page.body, as: UTF8.self)),
                      case .array(let values)? = json["value"] else { return page }
                rows += values
                guard let link = json["@odata.nextLink"], link != .null else {
                    page.rows = rows
                    return page
                }
                // The rules for following a next link are shared with Niu (falciot-core, `OData.nextPage`).
                do {
                    guard case .string(let text) = link,
                          let next = try OData.nextPage(link: text, replyURL: page.url ?? url, first: first, seen: seen, maxPages: 100) else {
                        throw OData.PagingError.invalidLink
                    }
                    url = next
                } catch OData.PagingError.tooManyPages {
                    return BCFetch(error: L("Se alcanzó el límite de páginas de Business Central."))
                } catch {
                    return BCFetch(error: L("La paginación de Business Central devolvió un enlace no válido, repetido o de otro servidor."))
                }
            }
        } catch {
            return BCFetch(error: error.localizedDescription)
        }
    }

    /// A failed call in plain words: the connection, the status (with the server's own message when it gives one).
    nonisolated static func bcProblem(_ f: BCFetch) -> String? {
        if let e = f.error { return String(format: L("No se pudo conectar: %@"), e) }
        guard !(200..<300).contains(f.status) else { return nil }
        let message = (try? OrderedJSON.parse(String(decoding: f.body, as: UTF8.self)))?["error"]?["message"]?.string
        let base: String
        switch f.status {
        case 401: base = L("El servidor no aceptó las credenciales (HTTP 401). Revisa la autenticación del módulo.")
        case 403: base = L("Las credenciales no tienen permiso (HTTP 403).")
        case 404: base = L("No encontrado (HTTP 404). Revisa el tenant, el entorno o la URL raíz.")
        default: base = String(format: L("El servidor respondió HTTP %d."), f.status)
        }
        return message.map { base + " " + $0 } ?? base
    }

    /// The companies of the environment (`GET {root}/api/v2.0/companies`).
    func loadBusinessCentralCompanies(_ moduleID: String) async {
        guard let key = bcStateKey(moduleID), !bcStore.loading.contains(key + "|companies") else { return }
        bcStore.loading.insert(key + "|companies")
        defer { bcStore.loading.remove(key + "|companies") }
        let f = await bcFetch(moduleID, path: "api/v2.0/companies")
        if let problem = Self.bcProblem(f) { bcStore.update(key) { $0.companiesError = problem }; return }
        guard let list = f.rows else { bcStore.update(key) { $0.companiesError = L("La respuesta no es la lista de empresas esperada.") }; return }
        let companies = list.compactMap { v -> BCStore.Company? in
            guard let id = v["id"]?.string else { return nil }
            let name = v["name"]?.string ?? ""
            return BCStore.Company(id: id, name: name, displayName: v["displayName"]?.string ?? name)
        }
        bcStore.update(key) { $0.companies = companies; $0.companiesAt = Date(); $0.companiesError = nil }
    }

    /// The API routes published in the tenant, for the chosen company
    /// (`GET {root}/api/microsoft/runtime/beta/companies({id})/apiRoutes`).
    func loadBusinessCentralRoutes(_ moduleID: String) async {
        guard let key = bcStateKey(moduleID), let company = folder(moduleID)?.module?.companyId, !company.isEmpty,
              !bcStore.loading.contains(key + "|routes|" + company) else { return }
        let loading = key + "|routes|" + company
        bcStore.loading.insert(loading)
        defer { bcStore.loading.remove(loading) }
        let path = "api/microsoft/runtime/beta/" + BusinessCentral.companySegment(.standard("v2.0")) + "/apiRoutes"
        let f = await bcFetch(moduleID, path: path)
        guard folder(moduleID)?.module?.companyId == company, bcStateKey(moduleID) == key else { return }
        if let problem = Self.bcProblem(f) { bcStore.update(key) { $0.routesError = problem; $0.routesCompany = company }; return }
        guard let list = f.rows else { bcStore.update(key) { $0.routesError = L("La respuesta no es la lista de rutas esperada."); $0.routesCompany = company }; return }
        var routes: [String] = []
        for v in list { if let r = BusinessCentral.route(v), !routes.contains(r) { routes.append(r) } }
        bcStore.update(key) { $0.routes = routes; $0.routesAt = Date(); $0.routesError = nil; $0.routesCompany = company }
    }

    /// "Reload": the companies, then the routes.
    func discoverBusinessCentral(_ moduleID: String) async {
        await loadBusinessCentralCompanies(moduleID)
        await loadBusinessCentralRoutes(moduleID)
    }

    /// The key of a family's `$metadata`: its resolved URL (the same root and family share it across modules).
    func bcMetadataKey(_ moduleID: String, _ family: BusinessCentral.Family) async -> String? {
        guard let b = bcBuilder(moduleID, path: family.path + "/$metadata", accept: "application/xml") else { return nil }
        return try? await b.resolvedURL().absoluteString
    }

    /// A family's `$metadata`, from memory or asked for once (`Accept: application/xml`), read off the main actor.
    @discardableResult
    func loadBusinessCentralMetadata(_ moduleID: String, _ family: BusinessCentral.Family, again: Bool = false) async -> CSDL? {
        guard let key = await bcMetadataKey(moduleID, family) else { return nil }
        let familyKey = bcFamilyKey(moduleID, family)
        if !again, let c = bcStore.metadata[key] {
            if let familyKey { bcStore.setFamilyMetadata(familyKey, c) }
            return c
        }
        guard !bcStore.loading.contains(key) else { return nil }
        bcStore.loading.insert(key)
        defer { bcStore.loading.remove(key) }
        let f = await bcFetch(moduleID, path: family.path + "/$metadata", accept: "application/xml")
        // Given up (another family was chosen, the window closed): not an error of this family's.
        if Task.isCancelled { return nil }
        if let problem = Self.bcProblem(f) {
            bcStore.metadataErrors[key] = problem
            if let familyKey { bcStore.familyErrors[familyKey] = problem }
            return nil
        }
        let body = f.body
        let parsed = await Task.detached { CSDL.parse(body) }.value
        guard let parsed else { bcStore.metadataErrors[key] = L("La respuesta no es un documento $metadata (CSDL)."); return nil }
        bcStore.setMetadata(key, parsed)
        if let familyKey { bcStore.setFamilyMetadata(familyKey, parsed) }
        return parsed
    }

    /// A Business Central module, or one of its requests, was opened: its companies (and, with a company, its routes)
    /// are found out in the background, at most once per run for each module, root, company and (when a setting is a
    /// template) active environment. Never in a read-only model. Returns the task (for the self-test).
    @discardableResult
    func refreshBusinessCentralOnOpen(_ itemID: String) -> Task<Void, Never>? {
        guard !readOnly, let d = doc(containing: itemID), let m = BusinessCentral.context(of: itemID, in: d.file.collection ?? []),
              let settings = m.module else { return nil }
        let vars = BusinessCentral.variables(settings).map(\.value).joined(separator: "|")
        let templated = vars.contains("{{") || vars.contains("{%")
        let env = templated ? (activeSubEnvironment(for: d)?.meta?.id ?? activeSubEnvironment(for: d)?.name ?? "") : ""
        let gate = m.id + "|" + vars + "|" + env
        guard !bcStore.refreshed.contains(gate) else { return nil }
        // Without a tenant nor a custom root there is nothing to ask.
        guard !(settings.tenant ?? "").trimmingCharacters(in: .whitespaces).isEmpty || !settings.url.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        bcStore.refreshed.insert(gate)
        let moduleID = m.id
        return Task { @MainActor in await self.discoverBusinessCentral(moduleID) }
    }

    // MARK: editing

    /// "New Business Central Module": at the place new items go, but never inside another module (then beside the
    /// outermost one). Opened on its page.
    @discardableResult
    func addBusinessCentralModule(in collectionID: String, parent: String?) -> String? {
        guard let d = docs.first(where: { $0.id == collectionID }) else { return nil }
        var items = d.file.collection ?? []
        var target = parent
        if let p = parent {
            let chain = (items.ancestors(of: p) ?? []) + [folder(p)].compactMap { $0 }
            if let outer = chain.firstIndex(where: { $0.module != nil }) { target = outer == 0 ? nil : chain[outer - 1].id }
        }
        var f = BusinessCentral.newModule()
        let siblings = target.flatMap { t -> [Item]? in if case .folder(let x)? = items.find(t) { return x.children ?? [] }; return nil } ?? items
        f.meta.sortKey = Num(((siblings.map { $0.sortKey }.min() ?? 0) - 100).rounded())
        items.insert(.folder(f), into: target)
        d.file.collection = items
        changed(d)
        selectedCollectionID = collectionID
        selection = .item(f.id)
        return f.id
    }

    /// A module's root as it is sent: the variables in its settings resolved with the active environment. Nothing is
    /// sent. nil when it cannot be resolved (an unknown variable): the caller shows it as written.
    func bcResolvedRoot(_ moduleID: String) async -> String? {
        guard let b = bcBuilder(moduleID, path: "", accept: "application/json"), let u = try? await b.resolvedURL() else { return nil }
        var s = u.absoluteString
        while s.hasSuffix("/") { s.removeLast() }
        return s.contains("{{") ? nil : s
    }

    /// A new, empty GraphQL module (its URL is typed on its page), shown first where it was asked for; asked for
    /// inside a module, it goes beside the outermost one (no module holds another).
    @discardableResult
    func addGraphQLModule(in collectionID: String, parent: String?) -> String? {
        guard let d = docs.first(where: { $0.id == collectionID }) else { return nil }
        var items = d.file.collection ?? []
        var target = parent
        if let p = parent {
            let chain = (items.ancestors(of: p) ?? []) + [folder(p)].compactMap { $0 }
            if let outer = chain.firstIndex(where: { $0.module != nil }) { target = outer == 0 ? nil : chain[outer - 1].id }
        }
        var f = Folder()
        f.name = L("Módulo GraphQL")
        f.module = FolderModule(kind: FolderModule.graphQL, url: "")
        let siblings = target.flatMap { t -> [Item]? in if case .folder(let x)? = items.find(t) { return x.children ?? [] }; return nil } ?? items
        f.meta.sortKey = Num(((siblings.map { $0.sortKey }.min() ?? 0) - 100).rounded())
        items.insert(.folder(f), into: target)
        d.file.collection = items
        changed(d)
        selectedCollectionID = collectionID
        selection = .item(f.id)
        return f.id
    }

    /// A request the assistant made, into the folder it was opened from (inside the module), shown first there and opened.
    func insertBusinessCentralRequest(_ request: Request, parent: String) {
        guard let d = doc(containing: parent) else { return }
        var r = request
        var items = d.file.collection ?? []
        let siblings: [Item] = { if case .folder(let f)? = items.find(parent) { return f.children ?? [] }; return [] }()
        r.meta.sortKey = Num(((siblings.map { $0.sortKey }.min() ?? 0) - 100).rounded())
        items.insert(.request(r), into: parent)
        d.file.collection = items
        changed(d)
        selection = .item(r.id)
    }

    /// "Business Central" chosen in a request's method menu. Inside a Business Central module: its id, for the
    /// assistant to fill the request in. Elsewhere a new module takes the request in and is shown for its settings
    /// (tenant, environment, company), and nil is returned: there is nothing to build from yet.
    func makeBusinessCentralRequest(_ requestID: String) -> String? {
        guard !Self.isQuick(requestID), let d = doc(containing: requestID) else { return nil }
        let items = d.file.collection ?? []
        if let m = BusinessCentral.module(holding: requestID, in: items) { return m.id }
        let parent = items.ancestors(of: requestID)?.last?.id
        guard let module = addBusinessCentralModule(in: d.id, parent: parent) else { return nil }
        move(requestID, toFolder: module)
        selection = .item(module)
        return nil
    }

    /// What the assistant built goes into an existing request: method, URL, query, headers and body. Its name stays,
    /// unless it is still the one a new request gets.
    func applyBusinessCentral(_ built: Request, to requestID: String) {
        let fresh = L("Nueva petición")
        updateRequest(requestID) { r in
            r.method = built.method
            r.url = built.url
            r.parameters = built.parameters
            r.headers = built.headers
            r.body = built.body
            if r.name == fresh { r.name = built.name }
        }
    }
}
