import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct TreeNode: Identifiable, Hashable {
    /// `module`: a GraphQL module (a folder with `module`, GraphQLModules.swift); `businessCentral`: a Business Central
    /// module (BusinessCentral.swift).
    enum Kind: Hashable { case request(String), folder, module, businessCentral, other }
    let id: String
    let name: String
    let kind: Kind
    var children: [TreeNode]?
}

func treeNodes(_ items: [Item]) -> [TreeNode] {
    items.sortedForDisplay.map(treeNode)
}

func treeNode(_ it: Item) -> TreeNode {
    switch it {
    case .request(let r): return TreeNode(id: r.id, name: r.name, kind: .request(GraphQL.displayMethod(r)), children: nil)
    case .folder(let f):
        let kind: TreeNode.Kind = f.isGraphQLModule ? .module : (f.isBusinessCentralModule ? .businessCentral : .folder)
        return TreeNode(id: f.id, name: f.name, kind: kind, children: treeNodes(f.children ?? []))
    case .other(let v): return TreeNode(id: it.id, name: v["name"]?.string ?? L("(otro)"), kind: .other, children: nil)
    }
}

/// One hit of the sidebar search: a request anywhere in any collection.
struct SearchHit: Identifiable, Hashable {
    let id: String
    let name: String
    let method: String
    let url: String
    let path: String        // "Collection › Folder › Sub"
}

/// Searches every collection by request name, URL, method and folder names. All words must match.
func searchRequests(_ docs: [CollectionDoc], query: String) -> [SearchHit] {
    let words = query.lowercased().split(separator: " ").map(String.init).filter { !$0.isEmpty }
    guard !words.isEmpty else { return [] }
    var out: [SearchHit] = []
    func walk(_ items: [Item], path: [String]) {
        for it in items.sortedForDisplay {
            switch it {
            case .request(let r):
                // A GraphQL operation is also found by "graphql" and its kind (query, mutation, subscription).
                let kind = GraphQL.isGraphQL(r) ? ["graphql", GraphQL.operationKind(r)?.rawValue ?? ""] : []
                let hay = ([r.name, r.url, r.method] + kind + path).joined(separator: " ").lowercased()
                if words.allSatisfy({ hay.contains($0) }) {
                    out.append(SearchHit(id: r.id, name: r.name, method: GraphQL.displayMethod(r), url: r.url, path: path.joined(separator: " › ")))
                }
            case .folder(let f): walk(f.children ?? [], path: path + [f.name])
            case .other: break
            }
        }
    }
    for d in docs { walk(d.file.collection ?? [], path: [d.file.displayName]) }
    return out
}

enum SheetKind: Identifiable {
    var isEnvironments: Bool { if case .environments = self { return true }; return false }
    case rename(String, String)
    case newCollection
    case environments(String)
    case cookies(String)
    case export
    case importer
    case importPaste
    case importURL
    /// "Edit N Requests…" for a sidebar selection.
    case bulkEdit(Set<Selection>)
    /// "New Group…" for a collection (its id).
    case newGroup(String)
    /// "Rename Group “name”…": the group's name (renamed on every collection that has it).
    case renameGroup(String)
    /// The Business Central assistant, opened from a folder of a module (its id).
    case bcAssistant(String)
    var id: String {
        switch self {
        case .rename(let i, _): return "rename-\(i)"
        case .newCollection: return "new"
        case .environments(let i): return "env-\(i)"
        case .cookies(let i): return "cookies-\(i)"
        case .export: return "export"
        case .importer: return "import"
        case .importPaste: return "import-paste"
        case .importURL: return "import-url"
        case .bulkEdit(let items): return "bulk-" + items.map(\.key).sorted().joined(separator: ",")
        case .newGroup(let i): return "new-group-\(i)"
        case .renameGroup(let g): return "rename-group-\(g)"
        case .bcAssistant(let f): return "bc-assistant-\(f)"
        }
    }
}

struct ContentView: View {
    @Environment(AppModel.self) var model
    @State private var sheet: SheetKind?
    @State private var filter = ""
    /// The List owns its own selection state. Writing the model from inside the List's selection callback
    /// (which also rebuilds the tree and the tabs) made NSOutlineView drop the click, so the model is
    /// updated on the next run-loop turn and mirrored back here.
    @State private var sidebarSelection: Set<Selection> = []
    /// Left edge of the detail in the window; near zero when the sidebar is closed.
    @State private var detailMinX: CGFloat = 400
    /// Whether the sidebar is shown, set by its toggle and by View › Show or Hide Sidebar; kept between runs.
    @State private var columns: NavigationSplitViewVisibility =
        uiDemo == nil && UserDefaults.standard.bool(forKey: sidebarHiddenKey) ? .detailOnly : .all
    private static let sidebarHiddenKey = "sidebarHidden"
    /// Width of the vertical tab column, set by dragging its right edge.
    @AppStorage("verticalTabsWidth") private var tabColumnWidth = TabColumnDivider.standard

    /// The window's content, apart from `body`'s sheets, alerts and menu commands: one long modifier chain took the
    /// type checker over its limit on an older compiler (Swift 6.3), so it is checked in two halves.
    private var root: some View {
        Group {
            if model.needsSetup {
                WelcomeView()
            } else {
                NavigationSplitView(columnVisibility: $columns) {
                    SidebarList(selection: $sidebarSelection, filter: $filter, sheet: $sheet)
                        .modifier(SidebarSurface(floating: model.settings.liquidGlass, translucent: model.settings.translucentSidebar))
                        // The column's part of the title bar (beside the traffic lights) is top band (TitleBarDoubleClick).
                        .background { TitleBarArea(titleBarOnly: true).ignoresSafeArea() }
                        .toolbar(removing: model.settings.liquidGlass ? .sidebarToggle : nil)
                        .toolbar {
                            if model.settings.liquidGlass && columns != .detailOnly {
                                // At the column's right edge. Without the spacer the column also opens only as wide
                                // as the window buttons and this item, under its own minimum.
                                ToolbarSpacer(.flexible)
                                SidebarToggleItem(placement: .automatic, columns: $columns)
                            }
                        }
                        .navigationSplitViewColumnWidth(min: 230, ideal: 290, max: 440)
                } detail: {
                    // No system toolbar (see VolaApp): the detail runs to the top of the window and the tabs
                    // are its first row (horizontal) or a column (vertical). A toolbar item is laid out at its
                    // ideal size, so the strip needed a measured width; the toolbar then animated every resize,
                    // stopped it short of the edge and moved it to the overflow menu at some widths.
                    let hasTabs = model.openTabs.contains(where: { model.exists($0) })
                    // With the sidebar closed the traffic lights and the sidebar button sit over the detail.
                    let underChrome = detailMinX < 140
                    Group {
                        if model.settings.verticalTabs {
                            // A plain HStack rather than a third NavigationSplitView column: a fixed column
                            // with no collapse behaviour of its own.
                            HStack(spacing: 0) {
                                if hasTabs {
                                    VerticalTabList().padding(.top, underChrome ? 44 : 0)
                                        // The room left for the traffic lights is top band (TitleBarDoubleClick).
                                        .overlay(alignment: .top) { TitleBarArea().frame(height: underChrome ? 44 : 0) }
                                        .frame(width: CGFloat(tabColumnWidth))
                                        // The tab column is chrome, as the strip is: the grey surface.
                                        .chromeSurface()
                                    TabColumnDivider(width: $tabColumnWidth)
                                }
                                detail
                            }
                        } else {
                            VStack(spacing: 0) {
                                if hasTabs {
                                    // Not painted with the chrome surface: the system already draws this title band grey
                                    // (its title-bar effect lies over it), and the surface under that effect came out a
                                    // step darker than the header block below it.
                                    TabStrip().padding(.leading, underChrome ? 136 - detailMinX : 0).frame(height: 46)
                                    Divider()
                                }
                                // Backgrounds below reach up into the band; the strip must stay above them.
                                detail.zIndex(-1)
                            }
                        }
                    }
                    // The top band: the strip's 46 pt row (horizontal tabs, the room beside the traffic lights
                    // included), or with tabs on the side the part of the column and the detail inside the title bar
                    // area. A double-click on its empty parts does the title bar's (TitleBarDoubleClick). Put before
                    // `ignoresSafeArea`, so it goes up with the content (after it, it sat under the title bar area).
                    .background(alignment: .top) {
                        if model.settings.verticalTabs || !hasTabs {
                            TitleBarArea(titleBarOnly: true).ignoresSafeArea()
                        } else {
                            TitleBarArea().frame(height: 46)
                        }
                    }
                    .ignoresSafeArea(.container, edges: .top)
                    .background {
                        GeometryReader { g in
                            Color.clear.onChange(of: g.frame(in: .global).minX, initial: true) { _, x in detailMinX = x }
                        }
                    }
                    .toolbar {
                        if model.settings.liquidGlass && columns == .detailOnly {
                            SidebarToggleItem(placement: .navigation, columns: $columns)
                        }
                    }
                }
                .overlay(alignment: .topLeading) { if model.settings.liquidGlass { SidebarDividerCover(edge: detailMinX) } }
                // `--hide-sidebar YES` (website pictures, `--ui-demo`): the sidebar closed, as its button does.
                .task {
                    guard uiDemo != nil, CommandLine.arguments.contains("--hide-sidebar") else { return }
                    try? await Task.sleep(for: .milliseconds(300))
                    columns = .detailOnly
                }
                .onChange(of: columns) { _, c in
                    if !model.readOnly { UserDefaults.standard.set(c == .detailOnly, forKey: Self.sidebarHiddenKey) }
                }
                .onChange(of: sidebarSelection) { _, rows in
                    DispatchQueue.main.async { if model.sidebarItems != rows { model.sidebarItems = rows } }
                    // Several rows (⌘-click, ⇧-click) open nothing: the tab shown stays; one row shows it.
                    guard rows.count == 1, let new = rows.first, new != model.selection else { return }
                    DispatchQueue.main.async {
                        // A single click or an arrow key only previews; a double-click (primaryAction below)
                        // makes the tab permanent.
                        model.openPreview(new)
                        if case .item(let id) = new, model.request(id) != nil { model.settings.lastSelectedRequest = id }
                    }
                }
                .onChange(of: model.selection, initial: true) { _, new in
                    if case .item(let id)? = new { model.reveal(id) }
                    // Quick tabs have no row in the tree.
                    let row = (new?.isQuick ?? false) ? nil : new
                    let rows: Set<Selection> = row.map { [$0] } ?? []
                    if sidebarSelection != rows { sidebarSelection = rows }
                }
            }
        }
    }

    private var plainSheet: Binding<SheetKind?> {
        Binding(get: { sheet.flatMap { $0.isEnvironments ? nil : $0 } }, set: { sheet = $0 })
    }

    private var secretImport: Binding<AppModel.SecretImport?> {
        Binding(get: { sheet == nil ? model.secretImports.first : nil },
                set: { if $0 == nil, let p = model.secretImports.first { model.cancelSecretImport(p) } })
    }

    private var fileApprovalShown: Binding<Bool> {
        Binding(get: { model.fileApproval != nil }, set: { if !$0 { model.fileApproval = nil } })
    }

    var body: some View {
        root
        // The window title is kept for the Window menu and Mission Control, but not drawn.
        .navigationTitle(navTitle)
        .toolbar(removing: .title)
        .toolbar(removing: .sidebarToggle)
        // Environments open in a sheet resizable by its edges (`ResizableSheet`); the rest are plain SwiftUI sheets.
        .sheet(item: plainSheet) { s in sheetView(s) }
        .background(ResizableSheet(isPresented: sheet?.isEnvironments == true, sizeKey: "envSheetSize") {
            if case .environments(let id)? = sheet { EnvironmentEditor(collectionID: id) { sheet = nil }.environment(model).environment(\.liquidGlass, model.settings.liquidGlass) }
        })
        .sheet(item: secretImport) { p in
            SecretImportPrompt(pending: p).environment(model)
        }
        .overlay(alignment: .bottom) { bannerView }
        // Requests that left the document of a collection's URL: delete or keep (SourceSync.swift). Not over a sheet.
        .modifier(SourceRemovalAlert(blocked: sheet != nil))
        .alert(L("¿Permitir que la petición lea este archivo?"),
               isPresented: fileApprovalShown,
               presenting: model.fileApproval) { a in
            Button(L("Permitir y enviar")) { model.approveFile(a) }
            Button(L("Cancelar"), role: .cancel) { model.fileApproval = nil }
        } message: { a in
            Text(String(format: L("La petición lee %@ y envía su contenido al servidor. Si la colección viene de otra persona, comprueba antes a dónde se envía."), a.path))
        }
        .onReceive(NotificationCenter.default.publisher(for: .volaNewRequest)) { _ in
            if let c = model.selectedCollectionID { model.addRequest(in: c, parent: model.currentFolderTarget()) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .volaNewFolder)) { _ in
            if let c = model.selectedCollectionID { model.addFolder(in: c, parent: model.currentFolderTarget()) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .volaNewCollection)) { _ in sheet = .newCollection }
        .onReceive(NotificationCenter.default.publisher(for: .volaNewGraphQLModule)) { _ in
            if let c = model.selectedCollectionID { model.addGraphQLModule(in: c, parent: model.currentFolderTarget()) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .volaNewBusinessCentral)) { _ in
            if let c = model.selectedCollectionID { model.addBusinessCentralModule(in: c, parent: model.currentFolderTarget()) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .volaSendRequest)) { _ in
            if let r = model.selectedRequestID { model.send(r) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .volaImportFile)) { _ in sheet = .importer }
        .onReceive(NotificationCenter.default.publisher(for: .volaBulkEdit)) { _ in
            if model.sidebarItems.count > 1, !model.bulkTargets(model.sidebarItems).requestIDs.isEmpty { sheet = .bulkEdit(model.sidebarItems) }
        }
        .onAppear {
            offerImport()
            // With the sidebar hidden the request name is the window's first key view and would open selected.
            DispatchQueue.main.async { NSApp.windows.first { $0.canBecomeMain }?.makeFirstResponder(nil) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .volaExportAll)) { _ in sheet = .export }
    }

    private var navTitle: String {
        guard let s = model.selection else { return "Vola" }
        return model.tabTitle(s)
    }

    @ViewBuilder
    private var bannerView: some View {
        if let b = model.banner {
            HStack(alignment: .top) {
                Image(systemName: "info.circle")
                Text(b).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                Button { model.banner = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
            }
            .padding(12)
            .glassCard(cornerRadius: 14)
            .padding(14)
            .frame(maxWidth: 640)
        }
    }

    /// The format is read from each file, whichever source's button opened the panel.
    private func importFile(_ source: ImportSource? = nil) {
        let p = NSOpenPanel()
        p.allowedContentTypes = source?.fileTypes ?? ImportSource.allCases.flatMap { $0.fileTypes }
        p.allowsMultipleSelection = true
        if let source { p.message = L(source.fileHint) }
        if p.runModal() == .OK { for u in p.urls { model.importFile(u) } }
    }

    /// Once, the first time the window opens with another API client on this Mac.
    private func offerImport() {
        let key = "importOffered"
        guard screenshotPath == nil, !model.readOnly, !UserDefaults.standard.bool(forKey: key), ImportSource.allCases.contains(where: { $0.detected }) else { return }
        UserDefaults.standard.set(true, forKey: key)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { if sheet == nil { sheet = .importer } }
    }

    private func exportOne(_ d: CollectionDoc, _ format: AppModel.ExportFormat, _ password: String?) {
        let p = NSSavePanel()
        p.allowedContentTypes = [format == .postman ? .json : .yaml]
        p.nameFieldStringValue = FolderStore.slug(d.file.displayName) + (format == .postman ? ".postman_collection.json" : ".yaml")
        switch format {
        case .vola: p.message = L("Colección de Vola: se importa en otro Vola desde Importar.")
        case .insomnia: p.message = L("Archivo Insomnia v5: en Insomnia, Importar → desde archivo.")
        case .postman: p.message = L("Colección Postman v2.1: se importa tal cual en Postman y en RapidAPI. Los entornos se escriben al lado.")
        }
        if p.runModal() == .OK, let u = p.url { model.export(d.id, toFile: u, format: format, password: password) }
    }

    /// One collection goes to a file the person names; several go to a folder, one file each.
    private func export(_ ids: [String], _ format: AppModel.ExportFormat, _ password: String?) {
        if ids.count == 1, let d = model.docs.first(where: { $0.id == ids[0] }) { exportOne(d, format, password); return }
        guard !ids.isEmpty else { return }
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = L("Exportar aquí")
        switch format {
        case .vola: p.message = L("Se escribe un archivo de Vola por colección.")
        case .insomnia: p.message = L("Se escribe un archivo Insomnia v5 por colección.")
        case .postman: p.message = L("Se escribe un archivo Postman v2.1 por colección.")
        }
        if p.runModal() == .OK, let u = p.url {
            let n = model.export(ids, to: u, format: format, password: password)
            model.banner = String(format: L("%d colecciones exportadas a %@."), n, u.lastPathComponent) + model.exportedNote
        }
    }

    // MARK: detail

    /// What the active tab shows, with that tab's own view state (sections, filter, folds, scroll positions): going
    /// back to a tab shows it as it was left. Every tab's views are made anew (`.id`), so nothing of one tab's view
    /// carries over to another; whatever should is in `TabViewState`.
    private var detail: some View {
        detailContent.environment(\.tabViewState, model.selection.map { model.viewState(for: $0) })
    }

    @ViewBuilder
    private var detailContent: some View {
        switch model.selection {
        case .quick(let id)? where model.quickDrafts[id] != nil:
            requestSplit(AppModel.quickRequestID(id))
        case .item(let id)? where model.request(id) != nil:
            requestSplit(id)
        case .item(let id)? where model.folder(id) != nil:
            FolderEditor(folderID: id).id(id)
        case .collection(let id)? where model.docs.contains { $0.id == id }:
            CollectionEditor(collectionID: id, openEnvironments: { sheet = .environments(id) }).id(id)
        default:
            VStack(spacing: 10) {
                Image(systemName: "paperplane").font(.system(size: 40)).foregroundStyle(.tertiary)
                Text("Elige o crea una petición").foregroundStyle(.secondary)
                Text("⌘N nueva petición · ⌘T petición rápida · ⌘↩ enviar").font(.caption).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func requestSplit(_ id: String) -> some View {
        RequestSplit {
            RequestEditor(requestID: id).frame(maxWidth: .infinity, maxHeight: .infinity)
        } right: {
            ResponseViewer(requestID: id).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .id(id)
    }

    @ViewBuilder
    private func sheetView(_ s: SheetKind) -> some View {
        switch s {
        case .rename(let id, let name):
            NamePrompt(title: L("Renombrar"), text: name) { new in
                if let n = new { model.rename(id, to: n) }
                sheet = nil
            }
        case .newCollection:
            NamePrompt(title: L("Nueva colección"), text: "") { new in
                if let n = new { model.newCollection(name: n) }
                sheet = nil
            }
        case .newGroup(let id):
            NamePrompt(title: L("Grupo nuevo"), text: "") { new in
                if let n = new { model.setGroup(id, n) }
                sheet = nil
            }
        case .renameGroup(let old):
            NamePrompt(title: L("Renombrar el grupo"), text: old) { new in
                if let n = new { model.renameGroup(old, to: n) }
                sheet = nil
            }
        case .environments(let id):
            EnvironmentEditor(collectionID: id) { sheet = nil }.environment(model)
        case .cookies(let id):
            CookieEditor(collectionID: id) { sheet = nil }.environment(model)
        case .bulkEdit(let items):
            BulkEditSheet(targets: model.bulkTargets(items)) { sheet = nil }.environment(model)
        case .bcAssistant(let folderID):
            BCAssistant(folderID: folderID) { sheet = nil }.environment(model)
        case .importer:
            ImportAssistant { action in
                sheet = nil
                // After the sheet is gone: a panel opened from inside a closing sheet does not show.
                DispatchQueue.main.async {
                    switch action {
                    case .installedInsomnia: model.importFromInstalledInsomnia()
                    case .file(let source): importFile(source)
                    case .paste: sheet = .importPaste
                    case .url: sheet = .importURL
                    case nil: break
                    }
                }
            }
        case .importPaste:
            ImportPasteSheet { text in
                sheet = nil
                if let text { model.importText(text) }
            }
        case .importURL:
            ImportURLSheet { text, name in
                sheet = nil
                if let text { model.importURL(text, name: name) }
            }
        case .export:
            ExportPicker(preselected: model.selectedCollectionID) { ids, format, password in
                sheet = nil
                // After the sheet is gone: a panel opened from inside a closing sheet does not show.
                if let ids { DispatchQueue.main.async { export(ids, format, password) } }
            }
            .environment(model)
        }
    }
}

func envColor(_ e: SubEnvironment?) -> Color {
    e?.color.flatMap { Color(hex: $0) } ?? Color.secondary.opacity(0.45)
}

// MARK: - Collection picker (searchable)

/// The collections with a search field on top (Return opens the first match) and the collection commands below.
/// With groups (`CollectionGroup`): each row shows its collection's group as a pill beside the name, the list is by
/// group then name, a filter beside the search field lists one group per tick (session only), and the search also
/// matches group names. A row's context menu moves its collection to a group or renames its group.
struct CollectionPicker: View {
    enum Action: Equatable { case new, rename, export, reveal, delete, newGroup(String), renameGroup(String) }
    @Environment(AppModel.self) var model
    let close: () -> Void
    let run: (Action) -> Void
    @State private var query = ""
    @FocusState private var searching: Bool

    var body: some View {
        let entries = model.collectionEntries
        let summary = CollectionGroup.summary(entries)
        let ticked = CollectionGroup.effective(model.collectionGroupFilter, summary)
        let recent = model.settings.collectionSort == "recent"
        let shown = CollectionGroup.listed(entries, ticked: ticked, query: query, lastUsed: recent ? model.settings.collectionLastUsed : nil)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                TextField("Buscar colección", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($searching)
                    .onSubmit { if let first = shown.first { pick(first.id) } }
                groupFilter(summary, ticked: ticked, shown: shown.count)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(shown) { e in
                        let selected = e.id == model.selectedCollectionID
                        Button { pick(e.id) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "shippingbox").foregroundStyle(.secondary)
                                Text(e.name).lineLimit(1)
                                if let g = e.group { GroupPill(name: g) }
                                Spacer(minLength: 0)
                                if selected { Image(systemName: "checkmark").foregroundStyle(Color.brandText) }
                            }
                            .padding(.horizontal, 6).padding(.vertical, 5)
                            .contentShape(Rectangle())
                            .background(selected ? Color.brand.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            GroupMenuItems(collectionID: e.id, newGroup: { run(.newGroup(e.id)) }, renameGroup: { g in run(.renameGroup(g)) })
                        }
                    }
                    if shown.isEmpty { Text("Ninguna colección coincide").foregroundStyle(.secondary).padding(6) }
                }
            }
            .frame(maxHeight: 340)
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                command("Nueva colección…", "plus", .new)
                if let d = model.currentDoc {
                    command("Renombrar colección…", "pencil", .rename)
                    // The current collection's group, like its other commands.
                    Menu {
                        GroupMenuItems(collectionID: d.id, newGroup: { run(.newGroup(d.id)) }, renameGroup: { g in run(.renameGroup(g)) })
                    } label: { Label(L("Grupo"), systemImage: "rectangle.3.group") }
                    .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize()
                    command("Exportar colecciones…", "square.and.arrow.up", .export)
                    command("Mostrar archivo en Finder", "folder", .reveal)
                    command("Eliminar colección…", "trash", .delete).foregroundStyle(.red)
                }
            }
            // A read-only model cannot run them; the website's pictures (`--ui-demo`, which quits by itself) show them as in use.
            .disabled(model.readOnly && uiDemo == nil)
        }
        .padding(12)
        .frame(width: 320)
        .onAppear { searching = true }
    }

    /// Beside the search field, when some collection has a group: a menu with a "Group" section (one tick per group
    /// in use, "No group" when some collection has none) and "Show All"; the ticks add up. While it is on, its icon is
    /// filled and tinted and "shown/total" says how many collections are listed. Session only (`collectionGroupFilter`).
    /// The menu starts with the order: by group and name, or by last use (`AppSettings.collectionSort`, kept between
    /// launches; the dates are `collectionLastUsed`, written each time a collection is opened). It is always shown.
    @ViewBuilder
    private func groupFilter(_ summary: CollectionGroup.Summary, ticked: Set<String>, shown: Int) -> some View {
        let on = !ticked.isEmpty
        Group {
            if on {
                Text(verbatim: "\(shown)/\(summary.total)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(String(format: L("%d de %d colecciones visibles"), shown, summary.total))
            }
            Menu {
                Section(L("Ordenar")) {
                    Picker(L("Ordenar"), selection: Binding(get: { model.settings.collectionSort == "recent" ? "recent" : "name" },
                                                           set: { v in model.settings.collectionSort = v; model.saveSettings() })) {
                        Text(summary.groups.isEmpty ? L("Nombre") : L("Grupo y nombre")).tag("name")
                        Text(L("Último uso")).tag("recent")
                    }
                    .pickerStyle(.inline).labelsHidden()
                }
                if !summary.groups.isEmpty {
                Section(L("Grupo")) {
                    ForEach(summary.groups, id: \.self) { g in
                        Toggle(g, isOn: Binding(get: { ticked.contains(CollectionGroup.key(g)) },
                                                set: { v in model.setGroupFilter(CollectionGroup.key(g), v) }))
                    }
                    if summary.ungrouped {
                        Toggle(L("Sin grupo"), isOn: Binding(get: { ticked.contains(CollectionGroup.noGroupKey) },
                                                            set: { v in model.setGroupFilter(CollectionGroup.noGroupKey, v) }))
                    }
                }
                Divider()
                Button("Mostrar todo") { model.collectionGroupFilter = [] }.disabled(!on)
                }
            } label: {
                Image(systemName: on ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            }
            .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(on ? AnyShapeStyle(Color.brandText) : AnyShapeStyle(.secondary))
            .tint(on ? Color.brandText : nil)
            .help(L("Ordenar y filtrar por grupo"))
            .accessibilityLabel(L("Ordenar y filtrar por grupo"))
        }
    }

    private func pick(_ id: String) { model.switchCollection(id); close() }

    private func command(_ title: String, _ icon: String, _ action: Action) -> some View {
        Button { run(action) } label: { Label(L(title), systemImage: icon) }.buttonStyle(.borderless)
    }
}

// MARK: - Environment picker (searchable)

struct EnvironmentPicker: View {
    @Environment(AppModel.self) var model
    let doc: CollectionDoc
    let close: () -> Void
    let manage: () -> Void
    @State private var query = ""

    var body: some View {
        let subs = doc.file.environments?.subEnvironments ?? []
        let active = model.activeSubEnvironment(for: doc)?.meta?.id
        let shown = query.isEmpty ? subs : subs.filter { $0.name.localizedCaseInsensitiveContains(query) }
        VStack(alignment: .leading, spacing: 8) {
            TextField("Buscar entorno", text: $query)
                .textFieldStyle(.roundedBorder)
                .onSubmit { if let first = shown.first { pick(first.meta?.id ?? first.name) } }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if query.isEmpty {
                        envRow(name: L("Solo entorno base"), color: Color.secondary.opacity(0.45), selected: active == nil) { pick(nil) }
                        Divider().padding(.vertical, 2)
                    }
                    ForEach(EnvRow.rows(shown)) { row in
                        let e = row.env
                        envRow(name: e.name, color: envColor(e), selected: e.meta?.id == active) {
                            pick(e.meta?.id ?? e.name)
                        }
                    }
                    if shown.isEmpty && !query.isEmpty {
                        Text("Ningún entorno coincide").foregroundStyle(.secondary).padding(6)
                    }
                }
            }
            .frame(maxHeight: 320)
            Divider()
            // A row as wide as the pop-over, as the environments above it: the whole width takes the click.
            Button { manage() } label: {
                Label("Gestionar entornos…", systemImage: "slider.horizontal.3")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6).padding(.vertical, 5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(width: 300)
    }

    private func pick(_ id: String?) { model.setActiveEnvironment(id, for: doc); close() }

    private func envRow(name: String, color: Color, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 9, height: 9)
                Text(name).lineLimit(1)
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(Color.brandText) }
            }
            .padding(.horizontal, 6).padding(.vertical, 5)
            .contentShape(Rectangle())
            .background(selected ? Color.brand.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Liquid Glass (macOS 26+), with a material fallback

extension View {
    @ViewBuilder
    func glassCard(cornerRadius: CGFloat) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius))
        } else {
            self.background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
        }
    }

    @ViewBuilder
    func tabChip(active: Bool) -> some View {
        if #available(macOS 26.0, *) {
            if active { self.glassEffect(.regular.interactive(), in: Capsule()) }
            else { self.background(Color.primary.opacity(0.04), in: Capsule()) }
        } else {
            self.background(active ? AnyShapeStyle(.regularMaterial) : AnyShapeStyle(Color.primary.opacity(0.04)), in: Capsule())
        }
    }

    @ViewBuilder
    func prominentGlassButton() -> some View {
        if #available(macOS 26.0, *) { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.borderedProminent) }
    }
}

struct WelcomeView: View {
    @Environment(AppModel.self) var model

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Vola").font(.largeTitle.bold())
            Text("Cliente de APIs local. Todo se guarda como archivos YAML en una carpeta tuya, lista para git o Drive. Sin cuentas, sin nube, sin telemetría.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Usar \(Paths.defaultDataFolder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))") {
                    model.chooseFolder(Paths.defaultDataFolder, importInsomnia: false)
                }
                .prominentGlassButton()
                Button("Elegir otra carpeta…") {
                    let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
                    p.prompt = L("Usar esta carpeta")
                    if p.runModal() == .OK, let u = p.url { model.chooseFolder(u, importInsomnia: false) }
                }
            }
        }
        .padding(40)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension Notification.Name {
    static let volaNewRequest = Notification.Name("vola.newRequest")
    static let volaNewFolder = Notification.Name("vola.newFolder")
    static let volaNewBusinessCentral = Notification.Name("vola.newBusinessCentral")
    static let volaNewGraphQLModule = Notification.Name("vola.newGraphQLModule")
    static let volaNewCollection = Notification.Name("vola.newCollection")
    static let volaSendRequest = Notification.Name("vola.sendRequest")
    static let volaImportFile = Notification.Name("vola.importFile")
    static let volaExportAll = Notification.Name("vola.exportAll")
    static let volaBulkEdit = Notification.Name("vola.bulkEdit")
}

/// Where collections can come from. Only Insomnia keeps its data where another app can read it:
/// Rows for a list of sub-environments, identified by the environment's own id: deleting or reordering one keeps
/// each row's state with its environment. Falls back to the position when ids are missing or repeated in the file.
struct EnvRow: Identifiable {
    let id: String
    let index: Int
    let env: SubEnvironment

    static func rows(_ envs: [SubEnvironment]) -> [EnvRow] {
        let ids = envs.map { $0.meta?.id ?? "" }
        let unique = !ids.contains("") && Set(ids).count == ids.count
        return envs.enumerated().map { EnvRow(id: unique ? ids[$0.offset] : "#\($0.offset)", index: $0.offset, env: $0.element) }
    }
}

/// Postman keeps collections in its account (they come as exported files) and RapidAPI in documents the person saves.
/// Hoppscotch keeps them in the browser or its own server: they come as its exported JSON files.
/// OpenAPI / Swagger, cURL, HAR and WSDL are formats, not apps: they come as files (cURL also pasted).
enum ImportSource: String, CaseIterable, Identifiable {
    case vola = "Vola", insomnia = "Insomnia", postman = "Postman", hoppscotch = "Hoppscotch", rapidapi = "RapidAPI"
    case openapi = "OpenAPI · Swagger", curl = "cURL", har = "HAR", wsdl = "WSDL"
    var id: String { rawValue }

    var detected: Bool {
        switch self {
        case .vola, .hoppscotch, .openapi, .curl, .har, .wsdl: return false
        case .insomnia: return FileManager.default.fileExists(atPath: Importer.insomniaDataFolder.path)
        case .postman: return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.postmanlabs.mac") != nil
        case .rapidapi: return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.luckymarmot.Paw") != nil
        }
    }
    var detail: String {
        switch self {
        case .vola: return "Colecciones exportadas desde Vola (.yaml). Si el archivo trae secretos cifrados, se pide la contraseña; también se puede importar sin ellos."
        case .insomnia: return "Lee las colecciones de la instalación de este Mac, sin modificarla. También acepta sus exportaciones (JSON v4 o YAML v5)."
        case .postman: return "Postman guarda las colecciones en su cuenta: expórtalas allí (⋯ › Export › Collection v2.1) y elige el archivo. También acepta entornos."
        case .hoppscotch: return "Colecciones (REST y GraphQL) y entornos exportados desde Hoppscotch (.json), de cualquier versión de su formato hasta la actual, y la exportación de sus espacios de trabajo (.zip). Los valores secretos no vienen en la exportación: llegan marcados como secretos y vacíos."
        case .rapidapi: return "Elige el documento .paw (la app se llamaba Paw). Se leen peticiones, carpetas, cabeceras, parámetros y entornos."
        case .openapi: return "Especificaciones OpenAPI 3.0 y 3.1 y Swagger 2.0, en JSON o YAML: una petición por operación, carpetas por etiqueta y el servidor como variable base_url. Las referencias a otros archivos no se siguen."
        case .curl: return "Uno o varios comandos curl, pegados o en un archivo de texto. Solo se lee el texto: no se ejecuta nada."
        case .har: return "Archivos HAR exportados desde el navegador: una petición por entrada, en carpetas por servidor. Las cookies y credenciales se guardan como secretos."
        case .wsdl: return "Servicios SOAP (WSDL 1.1, SOAP 1.1 y 1.2): una petición por operación con un sobre XML de ejemplo. Los esquemas externos no se descargan."
        }
    }
    var fileHint: String {
        switch self {
        case .vola: return "Colección exportada de Vola (.yaml)."
        case .insomnia: return "Exportación de Insomnia (JSON v4 o YAML v5)."
        case .postman: return "Colección o entorno exportado de Postman (.json)."
        case .hoppscotch: return "Colección o entorno exportado de Hoppscotch (.json), o la exportación de sus espacios de trabajo (.zip)."
        case .rapidapi: return "Documento de RapidAPI (.paw)."
        case .openapi: return "Especificación OpenAPI o Swagger (.json, .yaml)."
        case .curl: return "Comandos curl en un archivo de texto."
        case .har: return "Archivo HAR (.har)."
        case .wsdl: return "Descripción de servicio WSDL (.wsdl, .xml)."
        }
    }
    var fileTypes: [UTType] {
        switch self {
        case .vola: return [.yaml, UTType(filenameExtension: "yml") ?? .yaml]
        case .insomnia: return [.json, .yaml, UTType(filenameExtension: "yml") ?? .yaml]
        case .postman: return [.json]
        case .hoppscotch: return [.json, .zip]
        case .rapidapi: return [UTType(filenameExtension: "paw") ?? .data]
        case .openapi: return [.json, .yaml, UTType(filenameExtension: "yml") ?? .yaml]
        case .curl: return [.plainText, .shellScript, UTType(filenameExtension: "curl") ?? .plainText]
        case .har: return [UTType(filenameExtension: "har") ?? .json, .json]
        case .wsdl: return [UTType(filenameExtension: "wsdl") ?? .xml, .xml]
        }
    }
}

/// One place to import from, whatever the source: the counterpart of the export sheet.
struct ImportAssistant: View {
    enum Action { case installedInsomnia, file(ImportSource), paste, url }
    let done: (Action?) -> Void
    /// Looked up once when the sheet opens (it asks the disk and Launch Services), not on every redraw.
    @State private var installed: Set<ImportSource> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Importar colecciones").font(.headline)
            Text("Lo importado se copia a tu carpeta de datos; la otra aplicación no se toca.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            // The list scrolls: with every source it is taller than a small window.
            ScrollView {
              VStack(spacing: 0) {
                ForEach(Array(ImportSource.allCases.enumerated()), id: \.element) { i, source in
                    if i > 0 { Divider() }
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(source.rawValue).fontWeight(.medium)
                                if installed.contains(source) {
                                    Text("Instalada").font(.caption2).padding(.horizontal, 6).padding(.vertical, 1)
                                        .background(Color.brand.opacity(0.18), in: Capsule()).foregroundStyle(Color.brandText)
                                }
                            }
                            Text(L(source.detail)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 6) {
                            if source == .insomnia && installed.contains(source) {
                                Button("Importar todo") { done(.installedInsomnia) }
                            }
                            if source == .curl {
                                Button("Pegar…") { done(.paste) }
                            }
                            if source == .openapi {
                                Button("Desde una URL…") { done(.url) }
                            }
                            Button("Elegir archivo…") { done(.file(source)) }
                        }
                    }
                    .padding(.vertical, 10).padding(.horizontal, 12)
                }
              }
            }
            .frame(maxHeight: 460)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12)))
            HStack {
                Spacer()
                Button("Cerrar") { done(nil) }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(width: 520)
        .onAppear { installed = Set(ImportSource.allCases.filter(\.detected)) }
    }
}

/// Text to import pasted by the person (cURL commands above all). The format is read from the text, as from a file;
/// nothing in it is run.
struct ImportPasteSheet: View {
    let done: (String?) -> Void
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pegar para importar").font(.headline)
            Text("Pega uno o varios comandos curl (sirve también el texto de una especificación OpenAPI, un archivo HAR o un WSDL). Solo se lee el texto: no se ejecuta nada.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text)
                .font(MonoFont.ui())
                .frame(minHeight: 220)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12)))
            HStack {
                Spacer()
                Button("Cancelar") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("Importar") { done(text) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 560)
    }
}

/// The address of an OpenAPI or Swagger document to download and import (what a server publishes at `/openapi.json`,
/// `/v3/api-docs`, `/docs-json` and the like). One GET, without cookies or stored credentials. The collection's name
/// is optional: left empty, the document's title (`info.title`) names it. The collection then follows the address
/// (SourceSync.swift).
struct ImportURLSheet: View {
    let done: (_ url: String?, _ name: String) -> Void
    @State private var text = ""
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Importar desde una URL").font(.headline)
            Text("La dirección de una especificación OpenAPI o Swagger, en JSON o YAML, sin cookies ni credenciales; si el documento no dice el servidor, se usa el de la dirección. La colección la recuerda: cada vez que se abre se vuelve a descargar y se añaden las operaciones nuevas.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("https://api.example.com/openapi.json", text: $text)
                .textFieldStyle(.roundedBorder)
                .font(MonoFont.ui())
                .onSubmit(submit)
            TextField("Nombre de la colección (vacío: el título del documento)", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(submit)
            HStack {
                Spacer()
                Button("Cancelar") { done(nil, "") }.keyboardShortcut(.cancelAction)
                Button("Importar", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!valid)
            }
        }
        .padding(18)
        .frame(width: 520)
    }

    private var valid: Bool { Importer.documentURL(text) != nil }
    private func submit() { if valid { done(text, name) } }
}

/// Choose which collections to export and in which format (Vola's own, Insomnia v5 YAML or Postman v2.1 JSON).
struct ExportPicker: View {
    @Environment(AppModel.self) var model
    let done: ([String]?, AppModel.ExportFormat, String?) -> Void
    @State private var chosen: Set<String>
    @State private var filter = ""
    @AppStorage("exportFormat") private var format = AppModel.ExportFormat.vola
    @State private var withSecrets = false
    @State private var password = ""
    @State private var repeated = ""

    /// Long enough that guessing it against the file is not practical.
    static let minimumPassword = 10
    private var sealing: Bool { format == .vola && withSecrets }
    private var passwordProblem: String? {
        guard sealing else { return nil }
        if password.count < Self.minimumPassword { return String(format: L("La contraseña debe tener al menos %d caracteres."), Self.minimumPassword) }
        if password != repeated { return L("Las dos contraseñas no coinciden.") }
        return nil
    }

    init(preselected: String?, done: @escaping ([String]?, AppModel.ExportFormat, String?) -> Void) {
        self.done = done
        _chosen = State(initialValue: preselected.map { [$0] } ?? [])
    }

    private var shown: [CollectionDoc] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? model.docs : model.docs.filter { $0.file.displayName.lowercased().contains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Exportar colecciones").font(.headline)
            Picker("Formato", selection: $format) {
                Text("Vola").tag(AppModel.ExportFormat.vola)
                Text("Insomnia v5").tag(AppModel.ExportFormat.insomnia)
                Text("Postman v2.1 · RapidAPI").tag(AppModel.ExportFormat.postman)
            }
            .pickerStyle(.segmented).labelsHidden()
            Text(caption).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if format == .vola {
                Toggle("Incluir los secretos, cifrados con una contraseña", isOn: $withSecrets)
                if withSecrets {
                    HStack {
                        SecureField("Contraseña", text: $password).textFieldStyle(.roundedBorder)
                        SecureField("Repetir contraseña", text: $repeated).textFieldStyle(.roundedBorder)
                    }
                    Text(passwordProblem ?? L("Quien importe el archivo tendrá que escribir esta contraseña. Pásala por otro canal, nunca junto al archivo."))
                        .font(.caption).foregroundStyle(passwordProblem == nil ? Color.secondary : Color.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            TextField("Filtrar", text: $filter).textFieldStyle(.roundedBorder)
            List(shown) { d in
                Toggle(isOn: Binding(get: { chosen.contains(d.id) },
                                     set: { if $0 { chosen.insert(d.id) } else { chosen.remove(d.id) } })) {
                    HStack {
                        Text(d.file.displayName).lineLimit(1)
                        Spacer()
                        Text("\((d.file.collection ?? []).allRequests.count)").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .listStyle(.bordered)
            .frame(minHeight: 280)
            HStack {
                Button("Todas") { chosen.formUnion(shown.map { $0.id }) }
                Button("Ninguna") { chosen.subtract(shown.map { $0.id }) }
                Spacer()
                Text(String(format: L("%d seleccionadas"), chosen.count)).font(.caption).foregroundStyle(.secondary)
                Button("Cancelar") { done(nil, format, nil) }.keyboardShortcut(.cancelAction)
                Button("Exportar…") { done(model.docs.map { $0.id }.filter { chosen.contains($0) }, format, sealing ? password : nil) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty || passwordProblem != nil)
            }
        }
        .padding(18)
        .frame(width: 540, height: 540)
    }

    private var caption: String {
        switch format {
        case .vola: return L("Cada colección se escribe como un archivo de Vola (.yaml), para importarlo en otro Vola. Los secretos no van nunca en claro: o cifrados con contraseña, o fuera del archivo.")
        case .insomnia: return L("Cada colección se escribe como un archivo Insomnia v5 (.yaml). En Insomnia: Importar → desde archivo. Los secretos van en claro.")
        case .postman: return L("Cada colección se escribe como un archivo Postman v2.1 (.json), el formato que importan Postman y RapidAPI. Los entornos van en archivos aparte. Los secretos van en claro.")
        }
    }
}

/// An imported Vola file brings encrypted secrets: type the password, or import without them.
struct SecretImportPrompt: View {
    @Environment(AppModel.self) var model
    let pending: AppModel.SecretImport
    @State private var password = ""
    @State private var error: String?
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Este archivo trae secretos cifrados").font(.headline)
            Text(String(format: L("«%@» incluye contraseñas y tokens cifrados con una contraseña. Escríbela para importarlos, o importa la colección sin ellos."), pending.source))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            SecureField("Contraseña", text: $password).textFieldStyle(.roundedBorder).onSubmit(unlock)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Button("Cancelar") { model.cancelSecretImport(pending) }.keyboardShortcut(.cancelAction)
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("Importar sin secretos") { model.finishSecretImport(pending, password: nil) }
                Button("Importar", action: unlock).keyboardShortcut(.defaultAction).disabled(password.isEmpty || working)
            }
        }
        .padding(18)
        .frame(width: 460)
    }

    /// Deriving the key takes a moment on purpose: let the button show it before the work starts.
    private func unlock() {
        guard !password.isEmpty, !working else { return }
        working = true; error = nil
        DispatchQueue.main.async {
            error = model.finishSecretImport(pending, password: password)
            working = false
        }
    }
}

/// The variables of an environment that are secrets: they leave the collection file with the other secrets and
/// are never listed in suggestions. One chip per top-level variable; a click marks or unmarks it.
struct SecretKeysBar: View {
    let keys: [String]
    @Binding var marked: [String]?

    var body: some View {
        if !keys.isEmpty {
            HStack(alignment: .top, spacing: 6) {
                Text("Secretas:").font(.caption).foregroundStyle(.secondary).padding(.top, 3)
                    .help(L("Las variables marcadas se tratan como secretos: se guardan cifradas y no se exportan en claro."))
                // The names wrap onto as many lines as they need (a mouse cannot scroll sideways); with a great many
                // of them the block scrolls instead of pushing the editor away.
                ScrollView(.vertical) {
                    FlowLayout(spacing: 4) {
                        ForEach(keys, id: \.self) { k in
                            let on = (marked ?? []).contains(k)
                            Button {
                                var m = (marked ?? []).filter { keys.contains($0) }
                                if on { m.removeAll { $0 == k } } else { m.append(k) }
                                marked = m.isEmpty ? nil : m
                            } label: {
                                Label(k, systemImage: on ? "lock.fill" : "lock.open")
                                    .font(.caption).padding(.horizontal, 7).padding(.vertical, 2)
                                    .background(on ? Color.brand.opacity(0.22) : Color.primary.opacity(0.06), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(k).accessibilityValue(on ? L("Secreta") : L("No secreta"))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 74)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Left to right, onto a new line when the next item does not fit.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    private func place(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, points: [CGPoint]) {
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        var points: [CGPoint] = []
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += line + spacing; line = 0 }
            points.append(CGPoint(x: x, y: y))
            x += s.width + spacing
            line = max(line, s.height); widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + line), points)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        place(subviews, width: proposal.width ?? .greatestFiniteMagnitude).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let points = place(subviews, width: bounds.width).points
        for (v, p) in zip(subviews, points) { v.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified) }
    }
}

extension JSONValue {
    /// Names of the top-level variables of an environment.
    var topLevelKeys: [String] { if case .object(let o) = self { return o.map(\.key) }; return [] }
}


/// Request on the left, response on the right, with a divider that can be dragged (double-click: half and half).
/// In a pane too narrow for both at their minimum widths (a wide sidebar and tab column in a small window) the
/// response goes below the request, half the height each: side by side, the request was squeezed to a strip.
/// Drawn here rather than with HSplitView: NSSplitView paints its divider over the whole height of the window,
/// through the toolbar band, and a SwiftUI stack stays inside the safe area.
struct RequestSplit<Left: View, Right: View>: View {
    @AppStorage("requestSplitFraction") private var fraction = 0.5
    @State private var dragStart: CGFloat?
    @State private var hovering = false
    @ViewBuilder var left: Left
    @ViewBuilder var right: Right

    private static var minLeft: CGFloat { 400 }
    private static var minRight: CGFloat { 340 }

    private func clamp(_ w: CGFloat, total: CGFloat) -> CGFloat {
        let hi = max(120, total - Self.minRight)
        return min(max(w, min(Self.minLeft, hi)), hi)
    }

    var body: some View {
        GeometryReader { g in
            let total = g.size.width
            let width = clamp(total * fraction, total: total)
            if total < Self.minLeft + Self.minRight {
                VStack(spacing: 0) {
                    left.frame(maxWidth: .infinity).frame(height: max(0, (g.size.height - 1) / 2), alignment: .top).clipped()
                    Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
                    right.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
            HStack(spacing: 0) {
                // In a pane narrower than the editor's own minimum, cut it at the divider rather than letting
                // it spill to both sides (the left half went under the sidebar).
                left.frame(width: width, alignment: .leading).clipped()
                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(width: 1)
                    .overlay {
                        // A wider strip than the line itself to grab.
                        Color.clear.frame(width: 9).contentShape(Rectangle())
                            .onHover { inside in
                                guard inside != hovering else { return }
                                hovering = inside
                                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                            }
                            .gesture(
                                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                    .onChanged { v in
                                        let start = dragStart ?? width
                                        dragStart = start
                                        if total > 0 { fraction = Double(clamp(start + v.translation.width, total: total) / total) }
                                    }
                                    .onEnded { _ in dragStart = nil }
                            )
                            .onTapGesture(count: 2) { fraction = 0.5 }
                    }
                    .zIndex(1)
                right.frame(maxWidth: .infinity)
            }
            }
        }
        .onDisappear { if hovering { NSCursor.pop(); hovering = false } }
    }
}

/// The right edge of the vertical tab column: drag it to make the column wider or narrower (double-click: the
/// standard width). Same hand-made divider as `RequestSplit`, for the same reason.
struct TabColumnDivider: View {
    static let standard = 200.0
    static let range = 140.0...480.0
    @Binding var width: Double
    @State private var dragStart: Double?
    @State private var hovering = false

    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: 1)
            .overlay {
                Color.clear.frame(width: 9).contentShape(Rectangle())
                    .onHover { inside in
                        guard inside != hovering else { return }
                        hovering = inside
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { v in
                                let start = dragStart ?? width
                                dragStart = start
                                width = min(max(start + Double(v.translation.width), Self.range.lowerBound), Self.range.upperBound)
                            }
                            .onEnded { _ in dragStart = nil }
                    )
                    .onTapGesture(count: 2) { width = Self.standard }
            }
            .zIndex(1)
            .onDisappear { if hovering { NSCursor.pop(); hovering = false } }
    }
}
