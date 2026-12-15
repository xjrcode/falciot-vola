import SwiftUI
import AppKit

// MARK: - Several requests at once (multiple selection in the sidebar)

/// What a bulk edit changes on every request it is applied to. Every part is opt-in: nil or empty leaves that part of
/// each request as it is.
struct BulkEdit: Equatable {
    /// The new authentication: `{}` inherits (closest folder with one, else the collection), `{type: none}` sends none,
    /// any other type with its fields. Its secret fields are stored like any other request's (sealed on save).
    var authentication: JSONValue?
    /// Each one is added, or replaces every header of the same name (any case) with a single enabled row in the place
    /// of the first one.
    var setHeaders: [KV] = []
    /// Every header with one of these names (any case) is removed. Applied before `setHeaders`.
    var removeHeaders: [String] = []
    /// The request's Settings tab.
    var renderRequestBody: Bool?
    var encodeUrl: Bool?
    var cookiesSend: Bool?
    var cookiesStore: Bool?
    /// "global", "on" or "off".
    var followRedirects: String?
    var validateSSL: String?

    var isEmpty: Bool {
        authentication == nil && setHeaders.isEmpty && removeHeaders.isEmpty && !changesSettings
    }

    private var changesSettings: Bool {
        renderRequestBody != nil || encodeUrl != nil || cookiesSend != nil || cookiesStore != nil || followRedirects != nil || validateSSL != nil
    }

    private static func key(_ name: String) -> String { name.trimmingCharacters(in: .whitespaces).lowercased() }

    func apply(to r: inout Request) {
        if let a = authentication { r.authentication = a }
        if !setHeaders.isEmpty || !removeHeaders.isEmpty {
            var headers = r.headers ?? []
            for name in removeHeaders {
                let k = Self.key(name)
                headers.removeAll { Self.key($0.name) == k }
            }
            for h in setHeaders {
                let k = Self.key(h.name)
                let name = h.name.trimmingCharacters(in: .whitespaces)
                if let i = headers.firstIndex(where: { Self.key($0.name) == k }) {
                    var kept = headers[i]
                    kept.name = name; kept.value = h.value; kept.disabled = nil
                    headers.removeAll { Self.key($0.name) == k }
                    headers.insert(kept, at: min(i, headers.count))
                } else {
                    headers.append(KV(name: name, value: h.value))
                }
            }
            if headers != (r.headers ?? []) { r.headers = headers }
        }
        if changesSettings {
            var s = r.settings ?? RequestSettings()
            if let v = renderRequestBody { s.renderRequestBody = v }
            if let v = encodeUrl { s.encodeUrl = v }
            if let v = cookiesSend { s.cookies.send = v }
            if let v = cookiesStore { s.cookies.store = v }
            if let v = followRedirects { s.followRedirects = v }
            if let v = validateSSL { s.validateSSL = v }
            if s != (r.settings ?? RequestSettings()) { r.settings = s }
        }
    }
}

/// The requests a sidebar selection reaches: the selected requests, and the requests inside selected folders (at any
/// depth; the folders themselves are not edited). The collection row counts for nothing.
struct BulkTargets: Equatable {
    /// In sidebar order, each once.
    var requestIDs: [String] = []
    /// Requests that were selected themselves.
    var direct = 0
    /// Requests reached only through a selected folder.
    var insideFolders = 0
    /// Selected folders.
    var folders = 0
    /// Collections the requests belong to (more than one only from search results).
    var collectionIDs: [String] = []
}

extension AppModel {
    /// What "Edit N Requests…" acts on for a sidebar selection.
    func bulkTargets(_ items: Set<Selection>) -> BulkTargets {
        let selected = Set(items.compactMap { s -> String? in if case .item(let id) = s { return id }; return nil })
        var t = BulkTargets()
        guard !selected.isEmpty else { return t }
        for d in docs {
            var any = false
            func walk(_ list: [Item], insideSelected: Bool) {
                for it in list.sortedForDisplay {
                    switch it {
                    case .request(let r):
                        if selected.contains(r.id) { t.requestIDs.append(r.id); t.direct += 1; any = true }
                        else if insideSelected { t.requestIDs.append(r.id); t.insideFolders += 1; any = true }
                    case .folder(let f):
                        let on = selected.contains(f.id)
                        if on { t.folders += 1 }
                        walk(f.children ?? [], insideSelected: insideSelected || on)
                    case .other: break
                    }
                }
            }
            walk(d.file.collection ?? [], insideSelected: false)
            if any { t.collectionIDs.append(d.id) }
        }
        return t
    }

    /// The selected folders and requests without those inside another selected folder, in sidebar order: what
    /// duplicate, move and delete act on (a folder takes what it holds with it).
    func topLevelItems(_ items: Set<Selection>) -> [String] {
        let selected = Set(items.compactMap { s -> String? in if case .item(let id) = s { return id }; return nil })
        var out: [String] = []
        func walk(_ list: [Item]) {
            for it in list.sortedForDisplay {
                if selected.contains(it.id), !(it.isOther) { out.append(it.id); continue }
                if case .folder(let f) = it { walk(f.children ?? []) }
            }
        }
        for d in docs { walk(d.file.collection ?? []) }
        return out
    }

    /// Applies `edit` to the requests `ids` in one change per collection: one save of each affected collection file
    /// through the collection writer (`changed`, debounced), however many of its requests change. Open tabs show the
    /// change at once: the editors read the model. Returns how many requests changed and in how many collections.
    @discardableResult
    func applyBulkEdit(_ edit: BulkEdit, to ids: [String]) -> (requests: Int, collections: Int) {
        guard !edit.isEmpty else { return (0, 0) }
        let wanted = Set(ids)
        var requests = 0, collections = 0
        for d in docs {
            var items = d.file.collection ?? []
            var n = 0
            func walk(_ list: inout [Item]) {
                for i in list.indices {
                    switch list[i] {
                    case .request(var r) where wanted.contains(r.id):
                        let before = r
                        edit.apply(to: &r)
                        if r != before { list[i] = .request(r); n += 1 }
                    case .folder(var f):
                        guard var kids = f.children else { continue }
                        let before = n
                        walk(&kids)
                        if n != before { f.children = kids; list[i] = .folder(f) }
                    default: break
                    }
                }
            }
            walk(&items)
            guard n > 0 else { continue }
            d.file.collection = items
            changed(d)
            requests += n; collections += 1
        }
        return (requests, collections)
    }

    /// Duplicate for several items: each copy next to its original, one change per collection. Returns the copies' ids.
    @discardableResult
    func duplicate(_ ids: [String]) -> [String] {
        var copies: [String] = []
        for d in docs {
            var items = d.file.collection ?? []
            var any = false
            for id in ids {
                guard let it = items.find(id) else { continue }
                var copy = reidentify(it)
                switch copy {
                case .request(var r): r.name += L(" (copia)"); copy = .request(r)
                case .folder(var f): f.name += L(" (copia)"); copy = .folder(f)
                default: continue
                }
                items.insert(copy, into: items.ancestors(of: id)?.last?.id)
                copies.append(copy.id)
                any = true
            }
            if any { d.file.collection = items; changed(d) }
        }
        return copies
    }

    /// Move for several items of one collection, into `target` (nil: the collection's root), after what is there and in
    /// the order given. A folder is never moved into itself or into a folder inside it.
    func move(_ ids: [String], toFolder target: String?) {
        guard let first = ids.first, let d = doc(containing: first) else { return }
        var items = d.file.collection ?? []
        if let t = target, items.find(t) == nil { return }
        var any = false
        var refused: String?
        for id in ids where id != target {
            guard let it = items.find(id) else { continue }
            if let t = target, case .folder(let f) = it, (f.children ?? []).find(t) != nil { continue }
            // GraphQL modules: an operation stays in a module, nothing else goes into one, no module inside another.
            guard Modules.canMove(id, into: target, in: items) else { refused = refused ?? Self.moveRefusal(id, items); continue }
            if (items.ancestors(of: id)?.last?.id) == target { continue }        // already there
            guard var moved = items.remove(id) else { continue }
            let siblings: [Item] = target.flatMap { t -> [Item]? in if case .folder(let f)? = items.find(t) { return f.children ?? [] }; return nil } ?? items
            let key = Num(((siblings.map { $0.sortKey }.max() ?? 0) + 100).rounded())
            switch moved {
            case .request(var r): r.meta.sortKey = key; moved = .request(r)
            case .folder(var f): f.meta.sortKey = key; moved = .folder(f)
            default: break
            }
            items.insert(moved, into: target)
            any = true
        }
        if any { d.file.collection = items; changed(d) }
        if let refused { banner = refused }
    }

    /// Delete for several items: one change per collection; the tabs of what went away (requests inside a deleted
    /// folder too) close, and the active tab moves to a neighbour that is still there.
    func delete(_ ids: [String]) {
        var gone: [String] = []
        for d in docs {
            var items = d.file.collection ?? []
            var any = false
            for id in ids {
                guard let it = items.remove(id) else { continue }
                any = true
                gone.append(id)
                if case .folder(let f) = it { gone += (f.children ?? []).allRequests.map(\.id) }
            }
            if any { d.file.collection = items; changed(d) }
        }
        for id in gone { responses[id] = nil }
        guard openTabs.contains(where: { !exists($0) }) else { return }
        if let s = selection, !exists(s), let i = openTabs.firstIndex(of: s) {
            let after = openTabs[(i + 1)...].first { exists($0) }
            let before = openTabs[..<i].last { exists($0) }
            openTabs.removeAll { !exists($0) }
            selection = after ?? before
            if case .item(let id)? = selection, let d = doc(containing: id) { selectedCollectionID = d.id }
        } else {
            openTabs.removeAll { !exists($0) }
        }
        persistTabs()
    }
}

extension Item {
    var isOther: Bool { if case .other = self { return true }; return false }
}

// MARK: - The sheet

/// "Edit N Requests…": the changes to make on every request of a multiple selection, each one switched on by its own
/// checkbox. Nothing is changed until the button that states the count is pressed (Vola has no undo for request
/// edits); Cancel changes nothing.
struct BulkEditSheet: View {
    @Environment(AppModel.self) var model
    /// Taken when the sheet opens: what it says it will change is what it changes.
    let targets: BulkTargets
    let done: () -> Void

    @State private var authOn = false
    @State private var auth: JSONValue? = .object([])          // inherit: the main case
    @State private var setOn = false
    @State private var setName = ""
    @State private var setValue = ""
    @State private var removeOn = false
    @State private var removeName = ""
    @State private var renderBody = SettingChange(value: true)
    @State private var encodeURL = SettingChange(value: true)
    @State private var cookiesSend = SettingChange(value: true)
    @State private var cookiesStore = SettingChange(value: true)
    @State private var redirects = SettingChange(value: "global")
    @State private var ssl = SettingChange(value: "global")

    /// One opt-in setting: whether it changes, and to what.
    struct SettingChange<V: Hashable>: Equatable {
        var on = false
        var value: V
        var change: V? { on ? value : nil }
    }

    private var count: Int { targets.requestIDs.count }

    private static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }

    var edit: BulkEdit {
        var e = BulkEdit()
        if authOn { e.authentication = auth ?? .object([]) }
        if setOn, !Self.trimmed(setName).isEmpty { e.setHeaders = [KV(name: Self.trimmed(setName), value: setValue)] }
        if removeOn, !Self.trimmed(removeName).isEmpty { e.removeHeaders = [Self.trimmed(removeName)] }
        e.renderRequestBody = renderBody.change
        e.encodeUrl = encodeURL.change
        e.cookiesSend = cookiesSend.change
        e.cookiesStore = cookiesStore.change
        e.followRedirects = redirects.change
        e.validateSSL = ssl.change
        return e
    }

    /// A header row switched on without a name.
    private var incomplete: Bool {
        (setOn && Self.trimmed(setName).isEmpty) || (removeOn && Self.trimmed(removeName).isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(count == 1 ? L("Editar 1 petición") : String(format: L("Editar %d peticiones"), count)).font(.headline)
            Text(summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    section(L("Cambiar la autenticación"),
                            L("«Heredar de la carpeta» hace que usen la autenticación de su carpeta o, si no tiene, la de la colección."),
                            on: $authOn) {
                        AuthEditor(auth: $auth, allowInherit: true)
                    }
                    Divider()
                    section(L("Añadir o sustituir una cabecera"),
                            L("Si ya tiene alguna con ese nombre (sin distinguir mayúsculas), queda una sola, con este valor y activada."),
                            on: $setOn) {
                        HStack(alignment: .top, spacing: 6) {
                            TemplateField(L("Cabecera"), text: $setName).frame(width: 180)
                            TemplateField(L("valor"), text: $setValue, multiline: true)
                        }
                    }
                    Divider()
                    section(L("Quitar una cabecera"), L("Se quitan todas las que tengan ese nombre."), on: $removeOn) {
                        TemplateField(L("Cabecera"), text: $removeName).frame(width: 180)
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Ajustes de la petición").fontWeight(.medium)
                            Text("Marca los que quieras cambiar.").font(.caption).foregroundStyle(.secondary)
                        }
                        settingRow("Sustituir variables en el cuerpo", $renderBody, yesNo)
                        settingRow("Codificar la URL automáticamente", $encodeURL, yesNo)
                        settingRow("Enviar cookies del bote", $cookiesSend, yesNo)
                        settingRow("Guardar las cookies recibidas", $cookiesStore, yesNo)
                        settingRow("Seguir redirecciones", $redirects, generalYesNo)
                        settingRow("Validar certificados SSL", $ssl, generalYesNo)
                    }
                    .padding(.vertical, 10).padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 540)
            .fixedSize(horizontal: false, vertical: true)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12)))
            Text("Solo cambia lo que marques. No se puede deshacer.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancelar") { done() }.keyboardShortcut(.cancelAction)
                Button(count == 1 ? L("Aplicar a 1 petición") : String(format: L("Aplicar a %d peticiones"), count)) { apply() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(edit.isEmpty || incomplete || count == 0)
            }
        }
        .padding(18)
        .frame(width: 560)
        .onAppear {
            // Test aid (`--ui-demo open:bulk-edit | open:bulk-edit-full`, read-only run): rows switched on for a picture.
            if UIDemoOpen.target?.hasPrefix("bulk-edit") == true { authOn = true }
            if UIDemoOpen.wants("bulk-edit-full") {
                auth = .object([KeyVal(key: "type", value: .string("bearer")), KeyVal(key: "token", value: .string("{{ _.token }}"))])
                setOn = true; setName = "X-Client"; setValue = "vola"
                removeOn = true; removeName = "X-Debug"
                redirects.on = true; redirects.value = "off"
                cookiesStore.on = true; cookiesStore.value = false
            }
        }
        .environment(\.templateCompletionVariables, targets.collectionIDs.count == 1
                     ? completionVariables(model, doc: model.docs.first { $0.id == targets.collectionIDs[0] }, folderID: nil) : nil)
    }

    /// What will be changed, in words: how many requests, from where, and what happens to selected folders.
    private var summary: String {
        var parts: [String] = []
        if targets.collectionIDs.count == 1, let d = model.docs.first(where: { $0.id == targets.collectionIDs[0] }) {
            parts.append(String(format: L("Cambia %d petición(es) de «%@»."), count, d.file.displayName))
        } else {
            parts.append(String(format: L("Cambia %d petición(es) de %d colecciones; cada archivo se guarda una vez."), count, targets.collectionIDs.count))
        }
        if targets.folders > 0 {
            parts.append(String(format: L("Incluye %d petición(es) de dentro de %d carpeta(s) seleccionada(s); las carpetas en sí no cambian."),
                                targets.insideFolders, targets.folders))
        }
        return parts.joined(separator: " ")
    }

    private func section<C: View>(_ title: String, _ detail: String, on: Binding<Bool>, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: on) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).fontWeight(.medium)
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.checkbox)
            if on.wrappedValue { content().padding(.leading, 20) }
        }
        .padding(.vertical, 10).padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var yesNo: [(LocalizedStringKey, Bool)] { [("Sí", true), ("No", false)] }
    private var generalYesNo: [(LocalizedStringKey, String)] { [("Según ajustes generales", "global"), ("Sí", "on"), ("No", "off")] }

    private func settingRow<V: Hashable>(_ title: LocalizedStringKey, _ change: Binding<SettingChange<V>>, _ choices: [(LocalizedStringKey, V)]) -> some View {
        HStack(spacing: 8) {
            Toggle(title, isOn: change.on).toggleStyle(.checkbox)
            Spacer(minLength: 8)
            Picker("", selection: change.value) {
                ForEach(choices.indices, id: \.self) { i in Text(choices[i].0).tag(choices[i].1) }
            }
            .labelsHidden().fixedSize()
            .disabled(!change.wrappedValue.on)
        }
    }

    private func apply() {
        // Whatever field of the main window is being edited ends first: its text is already in the model, and it
        // cannot write a half-typed value back over the change afterwards.
        for w in NSApp.windows where w.attachedSheet != nil { w.makeFirstResponder(nil) }
        let r = model.applyBulkEdit(edit, to: targets.requestIDs)
        model.banner = r.requests == 0 ? L("No ha cambiado ninguna petición: ya tenían esos valores.")
            : String(format: L("%d petición(es) cambiada(s)."), r.requests)
        done()
    }
}
