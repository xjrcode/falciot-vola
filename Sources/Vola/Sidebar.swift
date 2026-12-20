import FalciotBusinessCentral
import SwiftUI
import AppKit

/// The sidebar column: the collection's outline (or the search results) in one List, the quick request and the
/// collection picker above it, the environment, cookies and data folder below it.
///
/// A view of its own, so what redraws it is only what it reads. The outline is kept in `cache` and rebuilt only when
/// the collection changes (`CollectionDoc.revision`) or a folder opens or closes: a new selection, an open tab or a
/// send does not rebuild it. Each request row reads `model.sending` itself (`SidebarItemRow`), so a send starting
/// or ending redraws that row only.
struct SidebarList: View {
    @Environment(AppModel.self) var model
    /// The selected rows: one as before (click, arrow keys), or several with ⌘-click and ⇧-click (standard list
    /// selection). Only a single selected row opens in a tab; several are for the commands of the context menu.
    @Binding var selection: Set<Selection>
    /// The search text, written by the field at the top of the column (`SidebarSearchField`).
    @Binding var filter: String
    @Binding var sheet: SheetKind?
    @State private var showEnvironments = false
    @State private var showCollections = false
    @State private var cache = SidebarCache()

    // MARK: environment (sidebar footer)

    /// The environment the active tab sends with.
    private var envDoc: CollectionDoc? {
        switch model.selection {
        case .quick?: return model.quickDoc
        case .item(let id)?: return model.doc(containing: id)
        case .collection(let id)?: return model.docs.first { $0.id == id }
        default: return model.currentDoc
        }
    }

    private func environmentButton(_ d: CollectionDoc) -> some View {
        let active = model.activeSubEnvironment(for: d)
        return Button { showEnvironments.toggle() } label: {
            HStack(spacing: 6) {
                Circle().fill(envColor(active)).frame(width: 9, height: 9)
                Text(active?.name ?? L("Entorno base")).lineLimit(1).foregroundStyle(.primary)
                Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help("Entorno activo de «\(d.file.displayName)»")
        .appPopover(isPresented: $showEnvironments, arrowEdge: .top) {
            EnvironmentPicker(doc: d, close: { showEnvironments = false }, manage: {
                showEnvironments = false; sheet = .environments(d.id)
            })
            .environment(model)
        }
    }


    private var isSearching: Bool { !filter.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The List is the root of the sidebar column (header and footer are attached as safe-area bars, not
    /// stacked around it in a VStack), so NavigationSplitView can treat it as the sidebar's scroll view.
    var body: some View {
        let density = SidebarDensity(setting: model.settings.sidebarDensity)
        return ScrollViewReader { proxy in
        List(selection: $selection) {
            if isSearching { searchResults } else { tree }
        }
        .sidebarDensity(density)
        // A new list at each density: a list told a new row size redraws only some of its rows at it (see
        // MECHANICS.md). What is open lives in the model and the selection in this view, so both stay.
        .id(density)
        .onChange(of: density) { _, _ in
            guard selection.count == 1, case .item(let id)? = selection.first else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { MainActor.assumeIsolated { proxy.scrollTo(id) } }
        }
        // Left and right arrows fold and unfold, as in an outline: the list itself has no nesting to do it.
        .onKeyPress(.rightArrow) { foldKey(open: true, proxy) }
        .onKeyPress(.leftArrow) { foldKey(open: false, proxy) }
        // One context menu for the whole List: its primaryAction is the List's own double-click (and Return),
        // which keeps single-click selection untouched. Per-row .contextMenu modifiers were folded into it.
        .contextMenu(forSelectionType: Selection.self) { items in
            sidebarMenu(items)
        } primaryAction: { items in
            if items.count == 1, let s = items.first { model.openPermanent(s) }
        }
        .safeAreaBar(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                SidebarSearchField(text: $filter).padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 6)
                if !isSearching { collectionHeader }
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) { footer }
        .environment(\.sidebarDensity, density)
        }
    }

    /// The outline's rows as the list shows them now (no search).
    /// From `cache`: rebuilt only when the collection or what is open changed, not on every redraw.
    private var outlineRows: [SidebarOutlineRow] {
        guard let d = model.currentDoc else { return [] }
        return cache.rows(d, expanded: model.settings.expandedFolders)
    }

    private func foldKey(open: Bool, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        guard !isSearching, selection.count == 1, case .item(let current)? = selection.first else { return .ignored }
        switch SidebarOutlineRow.key(open: open, selected: current, in: outlineRows) {
        case .toggle(let id): model.setExpanded(id, open)
        case .select(let id): selection = [.item(id)]; proxy.scrollTo(id)
        case .none: break
        }
        return .handled
    }

    @ViewBuilder
    private var searchResults: some View {
        let hits = cache.hits(model.docs, query: filter)
        headerRow(Text(hits.isEmpty ? L("Sin resultados") : String(format: L("%d resultados"), hits.count)))
        ForEach(hits) { h in
            VStack(alignment: .leading, spacing: 2) {
                MethodRowLabel(method: h.method) { Text(h.name).lineLimit(1) }
                Text(h.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).padding(.leading, density.iconWidth + density.iconGap)
            }
            .sidebarIndent(level: 1, fixedHeight: false)
            .sidebarDensityRow()
            .neutralRow(selected: selection.contains(.item(h.id)))
            .tag(Selection.item(h.id))
        }
    }

    private var density: SidebarDensity { SidebarDensity(setting: model.settings.sidebarDensity) }

    /// The header ("Requests", the number of search results): a plain row of the list at level 0, not a section of
    /// it. A sidebar list makes every section header an item it can fold by itself (still so with
    /// `.collapsible(false)`; checked by the self-test), so there is none. Being a row, it is as tall as the rows
    /// (Comfortable 32 pt, Cosy 24 pt; the system's section header was 19 pt): a sidebar list draws no row shorter
    /// than its row size. Compact: 22 pt. Not selectable.
    private func headerRow(_ text: Text) -> some View {
        text.font(.system(size: density.headerFont, weight: .semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: density.headerContentHeight)
            .padding(.leading, density.plain ? 0 : 1)
            .sidebarIndent(level: 0, chevron: density.headerChevronSlot, fixedHeight: false)
            .accessibilityAddTraits(.isHeader)
            .selectionDisabled()
            .sidebarDensityRow()
    }

    /// At the end of the "Requests" header, when the collection has folders: opens every folder, or closes them all
    /// when all are open (`AppModel.setAllFoldersExpanded`).
    @ViewBuilder
    private func foldAllButton(_ d: CollectionDoc) -> some View {
        if !(d.file.collection ?? []).folderIDs.isEmpty {
            let open = model.allFoldersExpanded
            let title = open ? L("Plegar todas las carpetas") : L("Desplegar todas las carpetas")
            Button { model.setAllFoldersExpanded(!open) } label: {
                Image(systemName: open ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 20, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help(title)
            .accessibilityLabel(title)
        }
    }

    @ViewBuilder
    private var tree: some View {
        if let d = model.currentDoc {
            headerRow(Text("Peticiones"))
                .overlay(alignment: .trailing) { foldAllButton(d) }
            Group {
                Label { Text(d.file.displayName) } icon: { SidebarSymbolIcon(.collection).sidebarRowIcon() }
                    .sidebarIndent(level: 1)
                    .sidebarDensityRow()
                    .neutralRow(selected: selection.contains(.collection(d.id)))
                    .tag(Selection.collection(d.id))
                // The app's own outline: every folder and request is a plain row of the list at its level, with the
                // app's chevron; what is open lives in the model (`expandedFolders`). No DisclosureGroup, OutlineGroup,
                // Section(isExpanded:) or List(children:): see `SidebarDensity.indentStep` and MECHANICS.md.
                ForEach(outlineRows) { r in
                    SidebarItemRow(id: r.node.id, name: r.node.name, kind: r.node.kind, assistant: { moduleAssistant(r.node) })
                        .sidebarIndent(level: r.level, disclosure: r.open.map { open in
                            SidebarDisclosureState(open: open, toggle: { model.setExpanded(r.id, !open) })
                        })
                        .sidebarDensityRow()
                        .neutralRow(selected: selection.contains(.item(r.id)))
                        .tag(Selection.item(r.id))
                }
            }
        }
    }

    /// The magic wand of a module's row: the Business Central assistant, which makes a request in the module; or the
    /// GraphQL assistant, whose operation becomes a new request of the module once it is done.
    private func moduleAssistant(_ node: TreeNode) {
        switch node.kind {
        case .businessCentral: sheet = .bcAssistant(node.id)
        case .module: sheet = .gqlAssistant(node.id)
        default: break
        }
    }

    @ViewBuilder
    private func sidebarMenu(_ items: Set<Selection>) -> some View {
        if items.count == 1, let s = items.first {
            switch s {
            case .collection(let id):
                if let d = model.docs.first(where: { $0.id == id }) { rootMenu(d) }
            case .item(let id):
                if let d = model.doc(containing: id), let it = (d.file.collection ?? []).find(id) {
                    itemMenu(treeNode(it), doc: d)
                }
            case .quick:
                EmptyView()
            }
        } else if items.count > 1 {
            multipleMenu(items)
        }
    }

    /// Several rows selected: edit their requests together, and the commands of one item that make sense for many
    /// (duplicate, move, delete), each acting once on every selected item that is not inside another selected folder.
    @ViewBuilder
    private func multipleMenu(_ items: Set<Selection>) -> some View {
        let targets = model.bulkTargets(items)
        let top = model.topLevelItems(items)
        let n = targets.requestIDs.count
        Button(n == 1 ? L("Editar 1 petición…") : String(format: L("Editar %d peticiones…"), n)) { sheet = .bulkEdit(items) }
            .disabled(n == 0)
        if !top.isEmpty {
            Divider()
            Button("Duplicar") {
                let copies = model.duplicate(top)
                if !copies.isEmpty { selection = Set(copies.map { Selection.item($0) }) }
            }
            // Moving stays inside one collection (search results can list several).
            if let d = model.doc(containing: top[0]), top.allSatisfy({ model.doc(containing: $0) === d }) {
                let locked = foldersWithin(top, in: d)
                let items = d.file.collection ?? []
                // A target some selected item may not go to (GraphQL modules) is disabled.
                Menu("Mover a") {
                    Button("Raíz de la colección") { model.move(top, toFolder: nil) }
                        .disabled(!top.allSatisfy { Modules.canMove($0, into: nil, in: items) })
                    ForEach(allFolders(items, prefix: ""), id: \.0) { f in
                        Button(f.1) { model.move(top, toFolder: f.0) }
                            .disabled(locked.contains(f.0) || !top.allSatisfy { Modules.canMove($0, into: f.0, in: items) })
                    }
                }
            }
            Divider()
            Button(String(format: L("Eliminar %d elementos…"), top.count), role: .destructive) { confirmDelete(top) }
        }
    }

    /// The selected folders and every folder inside them: none of them can receive the selection.
    private func foldersWithin(_ ids: [String], in d: CollectionDoc) -> Set<String> {
        var out = Set<String>()
        func add(_ f: Folder) {
            out.insert(f.id)
            for case .folder(let sub) in f.children ?? [] { add(sub) }
        }
        let items = d.file.collection ?? []
        for id in ids { if case .folder(let f)? = items.find(id) { add(f) } }
        return out
    }

    /// One question for the whole selection, with how many requests and folders go.
    private func confirmDelete(_ ids: [String]) {
        let folders = ids.filter { model.folder($0) != nil }.count
        let a = NSAlert()
        a.messageText = String(format: L("¿Eliminar %d elementos?"), ids.count)
        a.informativeText = String(format: L("%d petición(es) y %d carpeta(s), con todo lo que contienen. No se puede deshacer."), ids.count - folders, folders)
        a.addButton(withTitle: L("Eliminar")); a.addButton(withTitle: L("Cancelar"))
        a.buttons.first?.hasDestructiveAction = true
        if a.runModal() == .alertFirstButtonReturn {
            model.delete(ids)
            selection = selection.filter { model.exists($0) }
        }
    }

    /// Above the collection: the quick request does not belong to it. Every press opens a new blank one.
    private var quickButton: some View {
        Button { model.newQuick() } label: {
            HStack(spacing: 6) {
                Image(systemName: "bolt.fill").foregroundStyle(.orange)
                Text("Petición rápida")
                Spacer(minLength: 0)
                Text("⌘T").font(.caption).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.primary)
        .padding(.horizontal, 12).padding(.top, density.quickPadding.top).padding(.bottom, density.quickPadding.bottom)
        .help("Abre una petición rápida nueva, en blanco")
        .disabled(model.readOnly)
    }

    @ViewBuilder
    private var collectionHeader: some View {
        VStack(spacing: 0) {
            quickButton
            collectionPicker
        }
    }

    private var collectionPicker: some View {
        HStack(spacing: 6) {
            // A popover with a search field instead of a menu: with many collections a menu is a long scroll.
            Button { showCollections = true } label: {
                HStack(spacing: 4) {
                    Label { Text(model.currentDoc?.file.displayName ?? L("Sin colecciones")).foregroundStyle(Color.paletteText) } icon: {
                        Image(systemName: "shippingbox").foregroundStyle(Color.paletteIcon)
                    }
                    .lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(Color.paletteIcon)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help("Cambiar de colección")
            // Test aid (`--ui-demo open:collections | open:environments | open:import | open:import-paste | open:bc-module`,
            // read-only run): open it for a picture.
            .task {
                guard UIDemoOpen.target != nil else { return }
                try? await Task.sleep(for: .milliseconds(700))
                if UIDemoOpen.wants("collections") {
                    // `open:collections:<group>,<group>`: the picker's group filter on with those ticked (`-`: No group).
                    for n in (uiDemo?.count ?? 0) > 2 ? (uiDemo?[2] ?? "").split(separator: ",").map(String.init) : [] {
                        model.setGroupFilter(n == "-" ? CollectionGroup.noGroupKey : CollectionGroup.key(n), true)
                    }
                    showCollections = true
                }
                if UIDemoOpen.wants("environments"), let id = model.currentDoc?.id { sheet = .environments(id) }
                if UIDemoOpen.wants("import") { sheet = .importer }
                if UIDemoOpen.wants("import-paste") { sheet = .importPaste }
                if UIDemoOpen.wants("import-url") { sheet = .importURL }
                // `open:bc-module | open:bc-assistant`: the current collection's first Business Central module, open on
                // its page (BusinessCentralViews.swift seeds invented findings and opens the assistant).
                if UIDemoOpen.target?.hasPrefix("bc-") == true, let d = model.currentDoc {
                    // None in the collection shown: an empty one, in memory (a demo run saves nothing).
                    if let m = BusinessCentral.all(d.file.collection ?? []).first { model.selection = .item(m.id) }
                    else { model.addBusinessCentralModule(in: d.id, parent: nil) }
                }
                // `open:bulk-edit[-full]`: the first folder and the first two requests at the root, selected, and the sheet.
                if UIDemoOpen.target?.hasPrefix("bulk-edit") == true, let d = model.currentDoc {
                    let root = (d.file.collection ?? []).sortedForDisplay
                    let folder = root.first { if case .folder = $0 { return true }; return false }
                    let requests = root.filter { if case .request = $0 { return true }; return false }.prefix(2)
                    let rows = Set(([folder].compactMap { $0 } + requests).map { Selection.item($0.id) })
                    selection = rows
                    try? await Task.sleep(for: .milliseconds(300))
                    sheet = .bulkEdit(rows)
                }
            }
            .appPopover(isPresented: $showCollections, arrowEdge: .bottom) {
                CollectionPicker(close: { showCollections = false }) { action in
                    showCollections = false
                    guard let d = model.currentDoc else {
                        if action == .new { sheet = .newCollection }
                        if action == .swagger { sheet = .importURL }
                        return
                    }
                    switch action {
                    case .swagger: sheet = .importURL
                    case .new: sheet = .newCollection
                    case .rename: sheet = .rename(d.id, d.file.displayName)
                    case .export: sheet = .export
                    case .reveal: NSWorkspace.shared.activateFileViewerSelecting([d.url])
                    case .delete: confirmDeleteCollection(d)
                    case .newGroup(let id): sheet = .newGroup(id)
                    case .renameGroup(let g): sheet = .renameGroup(g)
                    }
                }
                .environment(model)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Button("Nueva petición") { if let c = model.selectedCollectionID { model.addRequest(in: c, parent: model.currentFolderTarget()) } }
                Button("Nueva carpeta") { if let c = model.selectedCollectionID { model.addFolder(in: c, parent: model.currentFolderTarget()) } }
                Button("Nuevo módulo GraphQL") { if let c = model.selectedCollectionID { model.addGraphQLModule(in: c, parent: model.currentFolderTarget()) } }
                Button("Nuevo módulo Business Central") { if let c = model.selectedCollectionID { model.addBusinessCentralModule(in: c, parent: model.currentFolderTarget()) } }
                Button("Petición rápida") { model.newQuick() }
                Button("Nueva colección…") { sheet = .newCollection }
                Button("Nueva colección desde Swagger…") { sheet = .importURL }
                Divider()
                Button("Importar colecciones…") { sheet = .importer }
                Divider()
                Button("Exportar colecciones…") { sheet = .export }
            } label: { Image(systemName: "plus") }
            .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize()
            .tint(Color.sidebarGlyph)
            .iconControl(L("Nuevo, importar y exportar"))
            .disabled(model.readOnly)
        }
        .padding(.horizontal, 12).padding(.vertical, density.barPadding)
    }

    /// Environment of the active tab's collection, its cookies, and the data folder.
    private var footer: some View {
        let path = model.dataFolderURL?.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") ?? "—"
        return HStack(spacing: 10) {
            if let d = envDoc {
                environmentButton(d)
                Spacer(minLength: 0)
                Button { sheet = .cookies(d.id) } label: {
                    Label("Cookies", systemImage: "list.bullet.rectangle").labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("Cookies de la colección")
            } else {
                Spacer(minLength: 0)
            }
            Button { if let u = model.dataFolderURL { NSWorkspace.shared.open(u) } } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless)
            .help(L("Abrir la carpeta de datos") + "\n" + path)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12).padding(.vertical, density.barPadding)
    }

    @ViewBuilder
    private func rootMenu(_ d: CollectionDoc) -> some View {
        Button("Nueva petición") { model.addRequest(in: d.id, parent: nil) }
        Button("Nueva carpeta") { model.addFolder(in: d.id, parent: nil) }
        Button("Nuevo módulo GraphQL") { model.addGraphQLModule(in: d.id, parent: nil) }
        Button("Nuevo módulo Business Central") { model.addBusinessCentralModule(in: d.id, parent: nil) }
        Divider()
        Button("Entornos…") { sheet = .environments(d.id) }
        Button("Cookies…") { sheet = .cookies(d.id) }
        Button("Renombrar…") { sheet = .rename(d.id, d.file.displayName) }
        GroupMenuItems(collectionID: d.id, newGroup: { sheet = .newGroup(d.id) }, renameGroup: { g in sheet = .renameGroup(g) })
        // Imported from a URL (SourceSync.swift).
        if d.file.source != nil {
            Divider()
            Button("Actualizar desde la URL") { model.updateFromSource(d.id, manual: true) }
            Button("Dejar de seguir la URL") { model.stopFollowingSource(d.id) }
            Divider()
        }
        Button("Exportar colecciones…") { sheet = .export }
    }

    @ViewBuilder
    private func itemMenu(_ node: TreeNode, doc d: CollectionDoc) -> some View {
        let items = d.file.collection ?? []
        if node.kind == .folder || node.kind == .module || node.kind == .businessCentral {
            // Inside a GraphQL module a new request is an operation and a new folder is part of the module.
            let bc = BusinessCentral.context(of: node.id, in: items)
            if Modules.context(of: node.id, in: items) != nil {
                Button("Nueva operación GraphQL aquí") { model.addRequest(in: d.id, parent: node.id) }
            } else {
                Button("Nueva petición aquí") { model.addRequest(in: d.id, parent: node.id) }
            }
            // Inside a Business Central module the assistant makes the request in this folder (BusinessCentral.swift).
            if bc != nil {
                Button("Asistente Business Central…") { sheet = .bcAssistant(node.id) }
            }
            Button("Nueva carpeta aquí") { model.addFolder(in: d.id, parent: node.id) }
            if BusinessCentral.anyModule(node.id, in: items) == nil {
                Button("Nuevo módulo GraphQL aquí") { model.addGraphQLModule(in: d.id, parent: node.id) }
                Button("Nuevo módulo Business Central aquí") { model.addBusinessCentralModule(in: d.id, parent: node.id) }
            }
            if node.kind == .module {
                Button("Cargar esquema") { Task { await model.loadModuleSchema(node.id) } }
            }
            if node.kind == .businessCentral {
                Button("Recargar empresas y rutas") { Task { await model.discoverBusinessCentral(node.id) } }
            }
            Divider()
        }
        if case .request = node.kind {
            Button("Enviar") { model.send(node.id) }
            Button("Abrir en petición rápida") { model.openInQuick(node.id) }
            Button("Copiar como cURL") {
                Task { if let c = await model.curl(node.id) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(c, forType: .string) } }
            }
            Divider()
        }
        Button("Renombrar…") { sheet = .rename(node.id, node.name) }
        Button("Duplicar") { model.duplicate(node.id) }
        // Where it may not go (GraphQL modules: `Modules.canMove`) is disabled.
        Menu("Mover a") {
            Button("Raíz de la colección") { model.move(node.id, toFolder: nil) }
                .disabled(!Modules.canMove(node.id, into: nil, in: items))
            ForEach(allFolders(items, prefix: ""), id: \.0) { f in
                Button(f.1) { model.move(node.id, toFolder: f.0) }
                    .disabled(f.0 == node.id || !Modules.canMove(node.id, into: f.0, in: items))
            }
        }
        Divider()
        Button("Eliminar…", role: .destructive) { model.deleteAsking(node.id) }
    }

    private func allFolders(_ items: [Item], prefix: String) -> [(String, String)] {
        items.sortedForDisplay.flatMap { it -> [(String, String)] in
            guard case .folder(let f) = it else { return [] }
            return [(f.id, prefix + f.name)] + allFolders(f.children ?? [], prefix: prefix + f.name + " / ")
        }
    }

    private func confirmDeleteCollection(_ d: CollectionDoc) {
        let a = NSAlert()
        a.messageText = String(format: L("¿Eliminar «%@»?"), d.file.displayName)
        a.informativeText = String(format: L("El archivo %@ irá a la Papelera."), d.url.lastPathComponent)
        a.addButton(withTitle: L("Eliminar")); a.addButton(withTitle: L("Cancelar"))
        a.buttons.first?.hasDestructiveAction = true
        if a.runModal() == .alertFirstButtonReturn { model.deleteCollection(d) }
    }
}

/// One row of the outline: a request (method, name, and a spinner while it is being sent), a folder, or an item the
/// app keeps but cannot send. Takes the node's own fields, not the node (a folder's node holds its whole subtree,
/// which SwiftUI would compare on every redraw).
struct SidebarItemRow: View {
    @Environment(AppModel.self) private var model
    let id: String
    let name: String
    let kind: TreeNode.Kind
    /// The module's assistant (the magic wand of a GraphQL or Business Central module's row).
    var assistant: () -> Void = {}
    @State private var hovered = false

    var body: some View {
        switch kind {
        case .request(let m):
            MethodRowLabel(method: m) {
                Text(name).lineLimit(1)
                Spacer(minLength: 0)
                if model.sending.contains(id) { ProgressView().controlSize(.mini) }
            }
        case .folder:
            Label { Text(name) } icon: { SidebarSymbolIcon(.folder).sidebarRowIcon() }
        case .module:
            HStack(spacing: 2) {
                Label { Text(name).lineLimit(1) } icon: { SidebarSymbolIcon(.graphQLModule).sidebarRowIcon() }
                    .help("Módulo GraphQL")
                Spacer(minLength: 0)
                moduleButtons(new: L("Nueva operación GraphQL en el módulo"),
                              assistant: L("Asistente GraphQL: crea una operación en el módulo"))
            }
            .onHover { hovered = $0 }
        case .businessCentral:
            HStack(spacing: 2) {
                Label { Text(name).lineLimit(1) } icon: { SidebarSymbolIcon(.businessCentralModule).sidebarRowIcon() }
                    .help("Módulo Business Central")
                Spacer(minLength: 0)
                moduleButtons(new: L("Nueva petición en el módulo"),
                              assistant: L("Asistente Business Central: crea una petición en el módulo"))
            }
            .onHover { hovered = $0 }
        case .other:
            Label { Text(name) } icon: { SidebarSymbolIcon(.other) }.foregroundStyle(.secondary)
                .help("gRPC / WebSocket: se conserva en el archivo, no se puede enviar desde aquí")
        }
    }
}

extension SidebarItemRow {
    /// "+" (a new request in the module, as "New Request Here") and the magic wand (its assistant); the context menu
    /// has both too. Always there, brighter under the pointer: a row shown only on hover lost them as soon as "+"
    /// selected the new request (the list redraws the row, and its hover state starts again as false until the
    /// pointer moves).
    func moduleButtons(new: String, assistant assistantTitle: String) -> some View {
        HStack(spacing: 0) {
            rowButton("plus", title: new) {
                if let d = model.doc(containing: id) { model.addRequest(in: d.id, parent: id) }
            }
            .accessibilityIdentifier("module-new-request")
            rowButton("wand.and.stars", title: assistantTitle, action: assistant)
                .accessibilityIdentifier("module-assistant")
        }
        .foregroundStyle(hovered ? .secondary : .tertiary)
    }

    private func rowButton(_ symbol: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 20, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(title)
        .accessibilityLabel(title)
    }
}

/// The sidebar's outline and search results, kept between redraws. Not observed: reading or refilling it never
/// redraws anything by itself.
@MainActor
final class SidebarCache {
    /// Outlines built since launch (for the self-test: a redraw that is not a change must not add one).
    static private(set) var treeBuilds = 0

    private struct TreeKey: Equatable { let doc: ObjectIdentifier; let id: String; let revision: Int }
    private var treeKey: TreeKey?
    private var tree: [TreeNode] = []
    private var rowsKey: (tree: TreeKey, expanded: [String])?
    private var rowsValue: [SidebarOutlineRow] = []
    private var hitsKey: (query: String, docs: [TreeKey])?
    private var hitsValue: [SearchHit] = []

    /// The outline of `doc` with the folders in `expanded` open. The tree is rebuilt when the collection changed
    /// (`revision`, or another document); the rows when the tree or what is open changed.
    func rows(_ doc: CollectionDoc, expanded: [String]) -> [SidebarOutlineRow] {
        let key = TreeKey(doc: ObjectIdentifier(doc), id: doc.id, revision: doc.revision)
        if key != treeKey {
            tree = treeNodes(doc.file.collection ?? [])
            treeKey = key
            rowsKey = nil
            Self.treeBuilds += 1
        }
        if let k = rowsKey, k.tree == key, k.expanded == expanded { return rowsValue }
        let open = Set(expanded)
        // The collection's row is level 1 and what it holds is under it, as a folder's rows are under the folder.
        rowsValue = SidebarOutlineRow.rows(tree, level: 2, isOpen: { open.contains($0) })
        rowsKey = (key, expanded)
        return rowsValue
    }

    /// The search over every collection, again only when the text or a collection changed.
    func hits(_ docs: [CollectionDoc], query: String) -> [SearchHit] {
        let keys = docs.map { TreeKey(doc: ObjectIdentifier($0), id: $0.id, revision: $0.revision) }
        if let k = hitsKey, k.query == query, k.docs == keys { return hitsValue }
        hitsValue = searchRequests(docs, query: query)
        hitsKey = (query, keys)
        return hitsValue
    }
}

extension AppModel {
    /// The folder new items go into: the selected folder, or the folder of the selected request.
    func currentFolderTarget() -> String? {
        if case .item(let id)? = selection {
            if folder(id) != nil { return id }
            if let d = doc(containing: id) { return (d.file.collection ?? []).ancestors(of: id)?.last?.id }
        }
        return nil
    }
}

extension AppModel {
    /// Deleting a request or a folder always asks first: there is no undo. Returns whether it was deleted.
    @discardableResult
    func deleteAsking(_ id: String) -> Bool {
        let folder = self.folder(id)
        guard let name = folder?.name ?? request(id)?.name else { return false }
        let a = NSAlert()
        a.messageText = String(format: L("¿Eliminar «%@»?"), name)
        a.informativeText = folder != nil ? L("La carpeta y todo lo que contiene. No se puede deshacer.") : L("No se puede deshacer.")
        a.addButton(withTitle: L("Eliminar")); a.addButton(withTitle: L("Cancelar"))
        a.buttons.first?.hasDestructiveAction = true
        guard a.runModal() == .alertFirstButtonReturn else { return false }
        delete(id)
        return true
    }
}
