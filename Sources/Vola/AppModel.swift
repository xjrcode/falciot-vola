import FalciotBusinessCentral
import Foundation
import AppKit
import SwiftUI

enum Selection: Hashable {
    case collection(String)
    case item(String)
    /// A quick request tab (there can be several; the associated value is the draft's id).
    case quick(String)

    var key: String {
        switch self { case .collection(let i): return "c:" + i; case .item(let i): return "i:" + i; case .quick(let i): return "q:" + i }
    }
    var isQuick: Bool { if case .quick = self { return true }; return false }
    init?(key: String) {
        if key == "q" { self = .quick(AppModel.legacyQuickDraftID) }      // settings written before 1.3
        else if key.hasPrefix("q:") { self = .quick(String(key.dropFirst(2))) }
        else if key.hasPrefix("c:") { self = .collection(String(key.dropFirst(2))) }
        else if key.hasPrefix("i:") { self = .item(String(key.dropFirst(2))) }
        else { return nil }
    }
}

/// Localised text for strings that are not SwiftUI literals (enum labels, messages, alerts).
func L(_ s: String) -> String { Bundle.main.localizedString(forKey: s, value: s, table: nil) }

/// A request that asked to read a local file not allowed yet (see `AppModel.fileGate`).
struct FileApproval: Equatable {
    let requestID: String
    let path: String
    /// Asked by "Load Schema" (GraphQL), which is then run again instead of the request's own send.
    var schema = false
}

enum SendOrigin: Sendable { case user, mcp }

/// File pickers call this with the chosen path, so a file the person picked themselves never needs to be allowed again.
@MainActor
enum FileTrust {
    static var picked: (String) -> Void = { _ in }
}

@MainActor
@Observable
final class AppModel: ResponseProvider {
    var settings: AppSettings
    let mcp = MCPServer()
    let gqlSchemas = GQLSchemaStore()
    /// What Business Central modules found out in this run (BusinessCentralDiscovery.swift).
    let bcStore = BCStore()
    var docs: [CollectionDoc] = []
    /// The current collection. Opening one that follows a URL downloads its document again, once per run (SourceSync.swift).
    var selectedCollectionID: String? {
        didSet {
            guard let id = selectedCollectionID, id != oldValue, !restoring else { return }
            // When it was opened, for the picker's "last used" order (this Mac only).
            if !readOnly { settings.collectionLastUsed[id] = Date().timeIntervalSince1970; saveSettings() }
            followSourceOnOpen(id)
        }
    }
    /// Following the URL a collection was imported from (SourceSync.swift), for this run only: the collections already
    /// downloaded again, the downloads running, what the last one found, the requests the person chose to keep.
    @ObservationIgnored var sourceChecked: Set<String> = []
    @ObservationIgnored var sourceTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var sourceKept: [String: Set<String>] = [:]
    var sourceStatus: [String: SourceStatus] = [:]
    /// GraphQL modules whose schema was loaded by itself in this run (`refreshSchemaOnOpen`), by module, URL and
    /// environment; and how many schema loads were started (for the self-test).
    @ObservationIgnored var gqlSchemaRefreshed: Set<String> = []
    @ObservationIgnored var gqlSchemaLoads = 0
    /// Requests that left their collection's document, waiting for the person to delete or keep them.
    var sourceRemovals: [SourceRemoval] = []
    /// The active tab. Selecting something in the sidebar opens it as a tab.
    var selection: Selection? {
        didSet {
            if let s = selection, !openTabs.contains(s) { openTabs.append(s) }
            if let s = selection { recency.use(s) }
            if oldValue != selection { persistTabs() }
        }
    }
    var openTabs: [Selection] = [] {
        // Whatever removes the preview tab (close, close others, delete, reload) also ends the preview.
        didSet {
            if let p = previewTab, !openTabs.contains(p) { previewTab = nil }
            recency.sync(open: openTabs)
            // A closed tab (or the preview tab's earlier content) takes its view state with it.
            let open = Set(openTabs)
            if tabViews.keys.contains(where: { !open.contains($0) }) { tabViews = tabViews.filter { open.contains($0.key) } }
        }
    }
    /// What each open tab was showing (sections, filter, folds, scroll positions), for this session only: never saved.
    /// Not observed: views observe the state object itself.
    @ObservationIgnored private(set) var tabViews: [Selection: TabViewState] = [:]

    /// The view state of a tab, made with the defaults the first time the tab is shown.
    func viewState(for s: Selection) -> TabViewState {
        if let v = tabViews[s] { return v }
        let v = TabViewState()
        // A GraphQL operation opens on its query, a module (GraphQL or Business Central) on the connection it gives
        // what it holds.
        if case .item(let id) = s {
            if let r = request(id), GraphQL.isGraphQL(r) { v.requestTab = .body }
            else if folder(id)?.module != nil { v.folderTab = 2 }
        }
        // Kept only for an open tab, so nothing outlives its tab.
        if openTabs.contains(s) { tabViews[s] = v }
        return v
    }
    /// The open tabs in recently used order, for Ctrl-Tab. Not observed: no view draws it.
    @ObservationIgnored private(set) var recency = TabRecency<Selection>()
    /// The reusable tab that a single click in the sidebar shows things in (drawn in italics). A double-click
    /// makes it permanent. Always one of `openTabs`, never a quick request.
    var previewTab: Selection?
    /// The rows selected in the sidebar (several with ⌘-click / ⇧-click), mirrored by `ContentView` for the menu bar's
    /// "Edit N Requests…". The tabs still follow `selection`.
    var sidebarItems: Set<Selection> = []
    /// The collection picker's group filter: the ticked groups' keys (`CollectionGroup.key`; `CollectionGroup.noGroupKey`
    /// for the collections in no group). For this session only, never saved: nothing is hidden at the next launch.
    var collectionGroupFilter: Set<String> = []
    /// Quick requests (not part of any collection), one per open quick tab, by draft id. Every send is also
    /// kept in "Quick Requests". A draft lives as long as its tab.
    var quickDrafts: [String: Request] = [:]
    var responses: [String: [StoredResponse]] = [:]
    var shownResponse: [String: String] = [:]     // requestID → response id
    var sending: Set<String> = []
    /// When each request being sent started, for the time shown while it is awaited.
    var sendStarted: [String: Date] = [:]
    var banner: String?
    var revision = 0                               // bumps on every data change
    var needsSetup = false
    /// A send stopped because it would read a file that has not been allowed yet; the window asks about it.
    var fileApproval: FileApproval?

    let readOnly: Bool
    let oauth = OAuth2Client()
    @ObservationIgnored var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var urlTasks: [String: URLSessionTask] = [:]
    @ObservationIgnored private var pendingSave: [String: DispatchWorkItem] = [:]
    /// Each request's stored history as read from disk (`HistoryFiles`). Not observed: reading it must not change what views watch.
    @ObservationIgnored private var diskResponses: [String: [StoredResponse]] = [:]
    /// Bumps when `preloadHistory` has read a stored response, so the views showing it look again.
    private(set) var diskLoads = 0
    /// Writes the stored responses and the collection files off the main actor, each in the order asked for
    /// (DiskWriter.swift). Two queues, so a large response never holds up the save of a collection.
    let responseStore = DiskQueue()
    let collectionWriter = DiskQueue()
    /// Saves asked for per collection, and those the writer has not reported back yet.
    @ObservationIgnored private(set) var collectionGeneration: [String: Int] = [:]
    @ObservationIgnored private(set) var collectionWritesInFlight = 0

    nonisolated static let legacyQuickDraftID = "q0"
    /// Request ids of quick drafts are "quick-<draft id>" (used for responses, sending, bindings).
    static func quickRequestID(_ draftID: String) -> String { "quick-" + draftID }
    static func isQuick(_ requestID: String) -> Bool { requestID.hasPrefix("quick-") }
    static func draftID(_ requestID: String) -> String { String(requestID.dropFirst(6)) }
    static let quickCollectionName = "Quick Requests"

    init(readOnly: Bool) {
        self.readOnly = readOnly
        self.settings = SettingsStore.load()
        HistoryFiles.configure(folder: settings.historyFolder, maxDays: settings.historyMaxDays)
        SecretStore.separate = settings.separateSecrets
        if !readOnly {
            SecretStore.config.withLock { $0.legacy = Paths.support.appendingPathComponent("secrets", isDirectory: true) }
            SecretStore.use(key: SecretKey.load())
        }
        quickDrafts = Self.loadQuickDrafts()
        FileTrust.picked = { [weak self] path in self?.trustFile(path) }
        if let folder = settings.dataFolder {
            // load() picks a default selection; keep that from overwriting the saved tabs before they are restored.
            restoring = true
            load(folder: URL(fileURLWithPath: folder))
            restoring = false
            restoreTabs()
            // The collection shown at launch is opened too (the choices made while restoring were not).
            if let id = selectedCollectionID { followSourceOnOpen(id) }
        } else if readOnly {
            docs = [CollectionDoc(file: SampleData.collection(), url: URL(fileURLWithPath: "/dev/null"))]
            selectedCollectionID = docs.first?.id
            if let first = (docs.first?.file.collection ?? []).allRequests.first {
                openTabs = [.item(first.id)]
                selection = .item(first.id)
            }
        } else {
            needsSetup = true
        }
        // What the collection writer reports, in the order its jobs ran.
        Task { [weak self, results = collectionWriter.results] in
            for await r in results { self?.collectionWritten(r) }
        }
    }

    // MARK: tabs

    @ObservationIgnored private var restoring = false
    func persistTabs() {
        guard !restoring, !readOnly else { return }
        settings.openTabs = openTabs.map { $0.key }
        settings.activeTab = selection?.key
        settings.previewTab = previewTab?.key
        saveSettings()
    }

    private func restoreTabs() {
        restoring = true
        defer { restoring = false }
        let tabs = settings.openTabs.compactMap { Selection(key: $0) }.filter { exists($0) }
        openTabs = tabs
        if let p = settings.previewTab.flatMap({ Selection(key: $0) }), !p.isQuick, tabs.contains(p) { previewTab = p }
        // A draft without a tab cannot be reached any more.
        let open = Set(tabs.compactMap { t -> String? in if case .quick(let i) = t { return i }; return nil })
        if quickDrafts.keys.contains(where: { !open.contains($0) }) {
            quickDrafts = quickDrafts.filter { open.contains($0.key) }
            saveQuickDrafts()
        }
        if let a = settings.activeTab.flatMap({ Selection(key: $0) }), exists(a) { selection = a }
        else if let s = selection, !openTabs.contains(s) { openTabs.append(s) }
        // The sidebar shows the collection of the active tab.
        switch selection {
        case .item(let id)?: if let d = doc(containing: id) { selectedCollectionID = d.id }
        case .collection(let id)?: selectedCollectionID = id
        default: break
        }
    }

    func exists(_ s: Selection) -> Bool {
        switch s {
        case .quick(let id): return quickDrafts[id] != nil
        case .collection(let id): return docs.contains { $0.id == id }
        case .item(let id): return doc(containing: id) != nil
        }
    }

    func closeTab(_ s: Selection) {
        guard let i = openTabs.firstIndex(of: s) else { return }
        openTabs.remove(at: i)
        if case .quick(let id) = s { dropQuickDraft(id) }
        if selection == s {
            let next = openTabs[safe: i] ?? openTabs[safe: i - 1]
            selection = next
            if let n = next, case .item(let id) = n, let d = doc(containing: id) { selectedCollectionID = d.id }
        }
        persistTabs()
    }

    func closeOtherTabs(_ s: Selection) {
        for case .quick(let id) in openTabs where Selection.quick(id) != s { dropQuickDraft(id) }
        openTabs = [s]
        selection = s
        persistTabs()
    }

    /// Activates a tab and points the sidebar at its collection.
    func activate(_ s: Selection) {
        switch s {
        case .item(let id): if let d = doc(containing: id), selectedCollectionID != d.id { selectedCollectionID = d.id }
        case .collection(let id): if selectedCollectionID != id { selectedCollectionID = id }
        case .quick: break
        }
        rememberSelection(s)
        if selection != s { selection = s }
    }

    // MARK: recently used order (Ctrl-Tab)

    var isWalkingTabs: Bool { recency.isWalking }

    /// Ctrl-Tab (`back`) or Ctrl-Shift-Tab with Ctrl held: shows the next tab of the walk. The tab is activated at
    /// once, so the window follows; the order only changes when the walk ends.
    func stepTab(back: Bool) {
        // A tab whose request was deleted elsewhere may still be listed; it is skipped.
        for _ in 0..<max(1, recency.order.count) {
            guard let t = recency.step(back: back, from: selection) else { return }
            if exists(t) {
                if t != selection { activate(t) }
                return
            }
        }
    }

    /// Ctrl released (or the window lost focus): the tab now shown goes to the front of the order.
    func endTabWalk() {
        guard recency.isWalking else { return }
        recency.endWalk(on: selection)
    }

    // MARK: sidebar memory

    /// Remembers, per collection, the last thing that was active in it.
    private func rememberSelection(_ s: Selection) {
        let cid: String?
        switch s {
        case .item(let id): cid = doc(containing: id)?.id
        case .collection(let id): cid = id
        case .quick: cid = nil
        }
        guard let cid, settings.lastSelection[cid] != s.key else { return }
        settings.lastSelection[cid] = s.key
        if !restoring { saveSettings() }
    }

    /// The collection picker: shows the collection and goes back to what was last selected in it.
    func switchCollection(_ id: String) {
        guard docs.contains(where: { $0.id == id }) else { return }
        selectedCollectionID = id
        if let last = settings.lastSelection[id].flatMap({ Selection(key: $0) }), exists(last) { openPreview(last) }
    }

    func isExpanded(_ folderID: String) -> Bool { settings.expandedFolders.contains(folderID) }

    func setExpanded(_ folderID: String, _ on: Bool) {
        guard isExpanded(folderID) != on else { return }
        if on { settings.expandedFolders.append(folderID) } else { settings.expandedFolders.removeAll { $0 == folderID } }
        saveSettings()
    }

    /// Every folder of the current collection is open (false when it has none).
    var allFoldersExpanded: Bool {
        let ids = (currentDoc?.file.collection ?? []).folderIDs
        return !ids.isEmpty && Set(ids).isSubset(of: Set(settings.expandedFolders))
    }

    /// Opens or closes every folder of the current collection, at any depth; the other collections' folders stay.
    func setAllFoldersExpanded(_ on: Bool) {
        let ids = (currentDoc?.file.collection ?? []).folderIDs
        guard !ids.isEmpty else { return }
        let all = Set(ids)
        var open = settings.expandedFolders.filter { !all.contains($0) }
        if on { open.append(contentsOf: ids) }
        guard open != settings.expandedFolders else { return }
        settings.expandedFolders = open
        saveSettings()
    }

    /// Opens the folders above an item, so a restored or searched selection is visible in the tree.
    func reveal(_ itemID: String) {
        guard let d = doc(containing: itemID), let anc = (d.file.collection ?? []).ancestors(of: itemID) else { return }
        let missing = anc.map { $0.id }.filter { !settings.expandedFolders.contains($0) }
        guard !missing.isEmpty else { return }
        settings.expandedFolders.append(contentsOf: missing)
        saveSettings()
    }

    /// Single click / arrow keys in the sidebar: show `s` in the preview tab, replacing what the preview tab
    /// showed before (in place). Something that already has a permanent tab just activates it, and the quick
    /// request is always permanent.
    func openPreview(_ s: Selection) {
        if s.isQuick || openTabs.contains(s) { activate(s); return }
        if let p = previewTab, let i = openTabs.firstIndex(of: p) {
            previewTab = s          // first, so openTabs' didSet keeps it
            openTabs[i] = s
        } else {
            openTabs.append(s)
            previewTab = s
        }
        activate(s)
        persistTabs()
    }

    /// Double-click in the sidebar: open `s` as a permanent tab (promoting it if it is the preview tab).
    func openPermanent(_ s: Selection) {
        if previewTab == s { previewTab = nil }
        activate(s)
        persistTabs()
    }

    /// Makes the preview tab permanent (double-click on its chip, or "Mantener abierta").
    func promote(_ s: Selection) {
        guard previewTab == s else { return }
        previewTab = nil
        persistTabs()
    }

    func tabTitle(_ s: Selection) -> String {
        switch s {
        case .quick(let id):
            let u = shortURL(quickDrafts[id]?.url ?? "", max: 40)
            return u.isEmpty ? L("Petición rápida") : u
        case .collection(let id): return docs.first { $0.id == id }?.file.displayName ?? "—"
        case .item(let id):
            if let r = request(id) { return r.name }
            if let f = folder(id) { return f.name }
            return "—"
        }
    }

    // MARK: quick request

    private static var quickFile: URL { Paths.support.appendingPathComponent("quick-requests.json") }
    private static var legacyQuickFile: URL { Paths.support.appendingPathComponent("quick-request.json") }

    private static func loadQuickDrafts() -> [String: Request] {
        if let d = try? Data(contentsOf: quickFile), let r = try? JSONDecoder().decode([String: Request].self, from: d) { return r }
        // Before 1.3 there was a single quick request.
        if let d = try? Data(contentsOf: legacyQuickFile), let r = try? JSONDecoder().decode(Request.self, from: d) { return [legacyQuickDraftID: r] }
        return [:]
    }

    private func saveQuickDrafts() {
        guard !readOnly else { return }
        if let d = try? JSONEncoder().encode(quickDrafts) { try? d.write(to: Self.quickFile, options: .atomic) }
    }

    private func dropQuickDraft(_ id: String) {
        guard quickDrafts[id] != nil else { return }
        quickDrafts[id] = nil
        saveQuickDrafts()
        let rid = Self.quickRequestID(id)
        // Queued after any write of the same file, so a write still pending cannot bring it back.
        if !readOnly { responseStore.submit(.run { HistoryFiles.remove(rid) }) }
        diskResponses[rid] = []
        responses[rid] = nil
        shownResponse[rid] = nil
    }

    /// A new, blank quick request in its own tab. Returns the tab.
    @discardableResult
    func newQuick(from template: Request? = nil) -> Selection {
        var r = template ?? Request()
        r.meta = Meta.new("req")
        r.name = L("Petición rápida")
        if template == nil { r.authentication = .object([]) }
        let id = UUID().uuidString.lowercased()
        quickDrafts[id] = r
        saveQuickDrafts()
        let s = Selection.quick(id)
        selection = s           // appends the tab
        revision += 1
        return s
    }

    private func shortURL(_ url: String, max: Int) -> String {
        var u = url
        for p in ["https://", "http://"] where u.hasPrefix(p) { u.removeFirst(p.count) }
        if u.count > max { u = String(u.prefix(max)) + "…" }
        return u
    }

    var quickDoc: CollectionDoc? { docs.first { $0.file.name == Self.quickCollectionName } }

    /// The "Quick Requests" collection that keeps the history of quick requests (created on first use).
    @discardableResult
    func ensureQuickDoc() -> CollectionDoc? {
        if let d = quickDoc { return d }
        guard let folder = dataFolderURL, !readOnly else { return nil }
        var c = CollectionFile()
        c.name = Self.quickCollectionName
        let d = CollectionDoc(file: c, url: FolderStore.uniqueURL(folder: folder, name: Self.quickCollectionName, taken: docs.map(\.url)))
        docs.append(d)
        docs.sort { $0.file.displayName.localizedCaseInsensitiveCompare($1.file.displayName) == .orderedAscending }
        persist(d)
        revision += 1
        return d
    }

    private func historyName(_ r: Request) -> String {
        let u = shortURL(r.url, max: 80)
        return "\(r.method.uppercased()) \(u.isEmpty ? "/" : u)"
    }

    /// Keeps a copy of what was just sent at the top of "Quick Requests", with its response.
    private func keepQuickHistory(_ res: StoredResponse) {
        guard let d = ensureQuickDoc(), let draft = quickDrafts[Self.draftID(res.requestID)] else { return }
        var h = draft
        h.meta = Meta.new("req")
        h.name = historyName(draft)
        h.meta.description = res.date.formatted(date: .abbreviated, time: .standard)
        var items = d.file.collection ?? []
        h.meta.sortKey = topSortKey(items)
        items.insert(.request(h), into: nil)
        d.file.collection = items
        // A GraphQL quick request goes into a module of the collection, like any GraphQL request (GraphQLModules.swift).
        Modules.convert(&d.file, foldersBecomeModules: false)
        changed(d)
        var copy = res
        copy.requestID = h.id
        record(copy, show: false)
    }

    /// Copies a saved request into a new quick request tab.
    func openInQuick(_ id: String) {
        guard let r = request(id) else { return }
        let res = currentResponse(id)
        guard case .quick(let draft) = newQuick(from: r) else { return }
        if let res {
            var copy = res; copy.requestID = Self.quickRequestID(draft); record(copy, show: true)
        }
    }

    /// Saves a quick request as a new request at the root of a collection.
    func saveQuick(_ requestID: String, to collectionID: String) {
        guard let d = docs.first(where: { $0.id == collectionID }), let draft = quickDrafts[Self.draftID(requestID)] else { return }
        var r = draft
        r.meta = Meta.new("req")
        r.name = historyName(draft)
        var items = d.file.collection ?? []
        r.meta.sortKey = topSortKey(items)
        items.insert(.request(r), into: nil)
        d.file.collection = items
        Modules.convert(&d.file, foldersBecomeModules: false)
        changed(d)
        banner = String(format: L("Guardada en «%@»."), d.file.displayName)
    }

    // MARK: export

    enum ExportFormat: String, CaseIterable, Identifiable {
        case vola, insomnia, postman
        var id: String { rawValue }
        var fileExtension: String { self == .postman ? "json" : "yaml" }
    }

    /// Insomnia v5 YAML (converted from Vola's format, see InsomniaFormat) or Postman v2.1 JSON (Postman and RapidAPI import it).
    /// Postman keeps environments apart, so each sub-environment goes to its own file beside the collection.
    @discardableResult
    private func write(_ d: CollectionDoc, to url: URL, format: ExportFormat, password: String? = nil) throws -> (environments: Int, dropped: [String: Int]) {
        if format == .vola {
            // Vola's own format never carries a secret in the clear: either encrypted with the password or left out.
            var f = Secrets.stripped(d.file)
            f.secrets = nil
            // The address it follows stays home: an import never takes one (`SourceSync.unfollowed`).
            f.source = nil
            let values = Secrets.extract(d.file)
            if let password, !password.isEmpty, !values.isEmpty { f.secrets = try SealedSecrets.seal(values, password: password) }
            try YAMLIO.encode(f).write(to: url, atomically: true, encoding: .utf8)
            return (0, [:])
        }
        guard format == .postman else {
            // Insomnia knows no modules: each one is a plain folder, its operations with the module's URL (already
            // theirs, `Modules.syncURLs`), its authentication and headers inherited as Insomnia's folders do.
            try InsomniaFormat.yaml(Modules.flattened(d.file).compactedValues()).write(to: url, atomically: true, encoding: .utf8)
            return (0, [:])
        }
        // Postman keeps no folder variables: a Business Central module's are written into its requests (BusinessCentral.swift).
        let e = Postman.export(BusinessCentral.inlined(d.file).compactedValues())
        try (e.collection.prettyJSON() + "\n").write(to: url, atomically: true, encoding: .utf8)
        let base = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: ".postman_collection", with: "")
        for env in e.environments {
            let u = url.deletingLastPathComponent().appendingPathComponent("\(base).\(FolderStore.slug(env.name)).postman_environment.json")
            try (env.json.prettyJSON() + "\n").write(to: u, atomically: true, encoding: .utf8)
        }
        return (e.environments.count, e.dropped)
    }

    private func exportNote(_ environments: Int, _ dropped: [String: Int]) -> String {
        var msg = ""
        if environments > 0 { msg += String(format: L(" %d entorno(s) en archivos aparte, junto a la colección."), environments) }
        if !dropped.isEmpty {
            msg += L(" Sin equivalente en Postman, no exportado: ") + dropped.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ") + "."
        }
        return msg
    }

    /// One file per collection in `folder`.
    func export(_ ids: [String], to folder: URL, format: ExportFormat = .vola, password: String? = nil) -> Int {
        var n = 0, envs = 0, dropped: [String: Int] = [:]
        for d in docs where ids.contains(d.id) {
            var u = FolderStore.uniqueURL(folder: folder, name: d.file.displayName)
            if format == .postman {
                u = u.deletingPathExtension().appendingPathExtension("postman_collection.json")
            }
            if let r = try? write(d, to: u, format: format, password: password) {
                n += 1; envs += r.environments
                for (k, v) in r.dropped { dropped[k, default: 0] += v }
            }
        }
        exportedNote = exportNote(envs, dropped)
        return n
    }
    /// What the last folder export has to add to its banner.
    var exportedNote = ""

    func export(_ id: String, toFile url: URL, format: ExportFormat = .vola, password: String? = nil) {
        guard let d = docs.first(where: { $0.id == id }) else { return }
        do {
            let r = try write(d, to: url, format: format, password: password)
            switch format {
            case .vola:
                banner = String(format: (password ?? "").isEmpty ? L("Exportada a %@, sin secretos.") : L("Exportada a %@, con los secretos cifrados."), url.lastPathComponent)
            case .insomnia:
                banner = String(format: L("Exportada a %@. En Insomnia: Importar → archivo."), url.lastPathComponent)
            case .postman:
                banner = String(format: L("Exportada a %@ (Postman v2.1)."), url.lastPathComponent) + exportNote(r.environments, r.dropped)
            }
        }
        catch { banner = error.localizedDescription }
    }

    // MARK: folder

    var dataFolderURL: URL? { settings.dataFolder.map { URL(fileURLWithPath: $0) } }

    func load(folder: URL) {
        let r = FolderStore.load(folder: folder)
        docs = r.docs.sorted { $0.file.displayName.localizedCaseInsensitiveCompare($1.file.displayName) == .orderedAscending }
        // Files written before the current mode (secrets in the clear, or in the other mode) are brought to it now
        // (by the collection writer; a failure shows in the banner when it is reported).
        if !readOnly { for d in docs { persist(d) } }
        // A `.gitignore` the app wrote earlier gets the current comment (see `SecretStore.refreshIgnoreHeader`). In the
        // writer's queue: the saves above may add `.secrets/` to the same file, and both read it before writing it.
        if !readOnly { collectionWriter.submit(.run { SecretStore.refreshIgnoreHeader(in: folder) }) }
        let locked = docs.reduce(0) { $0 + $1.lockedSecrets }
        if !r.errors.isEmpty { banner = L("Algunos archivos no se pudieron leer: ") + r.errors.joined(separator: "; ") }
        else if locked > 0 {
            banner = String(format: L("%d secreto(s) no se pueden abrir con la clave de este Mac. Pon la misma clave que en el otro equipo en Configuración › General."), locked)
        }
        if selectedCollectionID == nil || !docs.contains(where: { $0.id == selectedCollectionID }) {
            if let last = settings.lastSelectedRequest, let d = docs.first(where: { ($0.file.collection ?? []).find(last) != nil }) {
                selectedCollectionID = d.id
                selection = .item(last)
            } else {
                selectedCollectionID = docs.first?.id
                if let first = (docs.first?.file.collection ?? []).allRequests.first { selection = .item(first.id) }
            }
        }
        revision += 1
    }

    func chooseFolder(_ url: URL, importInsomnia: Bool) {
        settings.dataFolder = url.path
        saveSettings()
        needsSetup = false
        load(folder: url)
        if importInsomnia { importFromInstalledInsomnia() }
        if docs.isEmpty { newCollection(name: L("Mi colección")) }
    }

    /// Picks up changes made outside (git pull, Drive sync) when nothing is pending locally.
    func reloadIfChangedOnDisk() {
        guard let folder = dataFolderURL, pendingSave.isEmpty, collectionWritesInFlight == 0, !readOnly else { return }
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .filter { ["yaml", "yml"].contains($0.pathExtension.lowercased()) }
        let known = Set(docs.map { $0.url.standardizedFileURL.path })
        var changed = Set(files.map { $0.standardizedFileURL.path }) != known
        if !changed {
            for d in docs where (try? String(contentsOf: d.url, encoding: .utf8)) != d.lastWritten { changed = true; break }
        }
        if changed { load(folder: folder); banner = L("Se recargaron cambios hechos fuera de la app.") }
    }

    func saveSettings() { if !readOnly { SettingsStore.save(settings) } }

    // MARK: lookup

    var currentDoc: CollectionDoc? { docs.first { $0.id == selectedCollectionID } }

    private func locate(_ id: String) -> (doc: CollectionDoc, item: Item)? {
        for doc in docs {
            if let item = doc.item(id) { return (doc, item) }
        }
        return nil
    }

    func doc(containing itemID: String) -> CollectionDoc? {
        locate(itemID)?.doc
    }

    func request(_ id: String) -> Request? {
        if Self.isQuick(id) { return quickDrafts[Self.draftID(id)] }
        guard case .request(let r)? = locate(id)?.item else { return nil }
        return r
    }

    func folder(_ id: String) -> Folder? {
        guard case .folder(let f)? = locate(id)?.item else { return nil }
        return f
    }

    var selectedRequestID: String? {
        if case .quick(let id)? = selection { return Self.quickRequestID(id) }
        if case .item(let id)? = selection, request(id) != nil { return id }
        return nil
    }

    // MARK: editing

    func changed(_ doc: CollectionDoc) {
        // The module's URL is the operations' URL (a module's URL edited, an operation moved to another module).
        var items = doc.file.collection ?? []
        // A Business Central module's variables follow its settings (BusinessCentral.swift).
        let bc = BusinessCentral.sync(&items)
        if Modules.syncURLs(&items) || bc { doc.file.collection = items }
        revision += 1
        guard !readOnly else { return }
        pendingSave[doc.id]?.cancel()
        let work = DispatchWorkItem { [weak self, weak doc] in
            guard let self = self, let doc = doc else { return }
            self.pendingSave[doc.id] = nil
            self.persist(doc)
        }
        pendingSave[doc.id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// Hands a snapshot of the collection to the collection writer (encoded, encrypted and written off the main actor).
    private func persist(_ d: CollectionDoc) {
        guard !readOnly else { return }
        let generation = (collectionGeneration[d.id] ?? 0) + 1
        collectionGeneration[d.id] = generation
        collectionWritesInFlight += 1
        collectionWriter.submit(.collection(CollectionSnapshot(id: d.id, url: d.url, file: d.file,
                                                               keepUnreadable: d.lockedSecrets > 0, generation: generation)))
    }

    /// The writer saved a collection (or failed to): `lastWritten` follows the newest save only, of the same file.
    private func collectionWritten(_ r: DiskResult) {
        switch r {
        case .collection(let id, let url, let generation, let text, let error):
            collectionWritesInFlight = max(0, collectionWritesInFlight - 1)
            if let error { banner = error }
            guard let text, collectionGeneration[id] == generation,
                  let d = docs.first(where: { $0.id == id }), d.url == url else { return }
            d.lastWritten = text
        }
    }

    /// Everything still to be saved, on disk before this returns: the debounced saves are handed over now, then the
    /// calling thread waits for both writers. Synchronous on purpose (quit, a new key, a new data folder).
    func flushSaves() {
        for (_, w) in pendingSave { w.perform(); w.cancel() }   // cancel: the scheduled run must not save again
        pendingSave.removeAll()
        collectionWriter.drainSync()
        responseStore.drainSync()
    }

    func updateCollection(_ id: String, _ body: (inout CollectionFile) -> Void) {
        guard let d = docs.first(where: { $0.id == id }) else { return }
        let before = d.file
        body(&d.file)
        if d.file != before { changed(d) }
    }

    func updateItem(_ id: String, _ body: (inout Item) -> Void) {
        guard let d = doc(containing: id) else { return }
        var items = d.file.collection ?? []
        let before = items
        items.mutate(id) { it in
            body(&it)
        }
        if items != before { d.file.collection = items; changed(d) }
    }

    func updateRequest(_ id: String, _ body: @escaping (inout Request) -> Void) {
        if Self.isQuick(id) {
            let key = Self.draftID(id)
            guard let before = quickDrafts[key] else { return }
            var r = before; body(&r)
            if r != before { quickDrafts[key] = r; saveQuickDrafts(); revision += 1 }
            return
        }
        updateItem(id) { it in if case .request(var r) = it { body(&r); it = .request(r) } }
    }

    func updateFolder(_ id: String, _ body: @escaping (inout Folder) -> Void) {
        updateItem(id) { it in if case .folder(var f) = it { body(&f); it = .folder(f) } }
    }

    func requestBinding(_ id: String) -> Binding<Request> {
        Binding(get: { [weak self] in self?.request(id) ?? Request() },
                set: { [weak self] nv in self?.updateRequest(id) { $0 = nv } })
    }

    func folderBinding(_ id: String) -> Binding<Folder> {
        Binding(get: { [weak self] in self?.folder(id) ?? Folder() },
                set: { [weak self] nv in self?.updateFolder(id) { $0 = nv } })
    }

    func collectionBinding(_ id: String) -> Binding<CollectionFile> {
        Binding(get: { [weak self] in self?.docs.first(where: { $0.id == id })?.file ?? CollectionFile() },
                set: { [weak self] nv in self?.updateCollection(id) { $0 = nv } })
    }

    private func topSortKey(_ items: [Item]) -> Num {
        Num(((items.map { $0.sortKey }.min() ?? 0) - 100).rounded())
    }

    /// parent: a folder id, or nil for the collection root. Returns the new request's id.
    @discardableResult
    func addRequest(in collectionID: String, parent: String?) -> String? {
        guard let d = docs.first(where: { $0.id == collectionID }) else { return nil }
        var r = Request()
        r.name = L("Nueva petición")
        r.authentication = .object([])
        var items = d.file.collection ?? []
        // Inside a GraphQL module a new request is one of its operations (sent to the module's URL).
        if let m = Modules.context(of: parent, in: items) { Self.makeOperation(&r, url: m.module?.url ?? "") }
        // Inside a Business Central module it starts at the module's root (BusinessCentral.swift).
        else if BusinessCentral.context(of: parent, in: items) != nil { r.url = "{{ _.\(BusinessCentral.Var.root) }}/" }
        let siblings = parent.flatMap { p -> [Item]? in if case .folder(let f)? = items.find(p) { return f.children ?? [] }; return nil } ?? items
        r.meta.sortKey = topSortKey(siblings)
        items.insert(.request(r), into: parent)
        d.file.collection = items
        changed(d)
        selectedCollectionID = collectionID
        selection = .item(r.id)
        return r.id
    }

    /// Adds a ready-made request (MCP `create_request`) without moving the user's selection.
    @discardableResult
    func insertRequest(_ request: Request, in collectionID: String, parent: String?) -> Bool {
        guard !readOnly, let d = docs.first(where: { $0.id == collectionID }) else { return false }
        var r = request
        var items = d.file.collection ?? []
        let siblings = parent.flatMap { p -> [Item]? in if case .folder(let f)? = items.find(p) { return f.children ?? [] }; return nil } ?? items
        r.meta.sortKey = topSortKey(siblings)
        items.insert(.request(r), into: parent)
        guard items.find(r.id) != nil else { return false }
        d.file.collection = items
        // A GraphQL request made outside a module goes into one (GraphQLModules.swift).
        Modules.convert(&d.file, foldersBecomeModules: false)
        changed(d)
        return true
    }

    /// A GraphQL operation as a module holds it: a POST with a GraphQL body (an empty one when it had none), the
    /// module's URL. Its own headers are left as they are (the body type sends `Content-Type: application/json`).
    static func makeOperation(_ r: inout Request, url: String) {
        r.method = "POST"
        var b = r.body ?? RequestBody()
        if b.mimeType != GraphQL.mime { b.mimeType = GraphQL.mime }
        if (b.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { b.text = GraphQL.emptyBody }
        r.body = b
        r.url = url
    }

    /// "GraphQL" chosen in a request's method menu (or its body type): the request becomes GraphQL and goes into a
    /// module, one of the same level with its URL that it fits into without a change to what it sends, else a new one
    /// in its place (`Modules.convert`; the person's folder stays a folder). Quick requests belong to no collection and
    /// stay as they are. Returns the module's id.
    @discardableResult
    func makeGraphQLOperation(_ requestID: String) -> String? {
        updateRequest(requestID) { GraphQL.makeGraphQL(&$0) }
        guard !Self.isQuick(requestID), let d = doc(containing: requestID) else { return nil }
        if Modules.module(holding: requestID, in: d.file.collection ?? []) == nil { adoptLooseGraphQL(d.id) }
        return Modules.module(holding: requestID, in: d.file.collection ?? [])?.id
    }

    /// The loose GraphQL requests of a collection go into modules (`Modules.convert`; a folder stays a folder).
    func adoptLooseGraphQL(_ collectionID: String) {
        guard let d = docs.first(where: { $0.id == collectionID }) else { return }
        guard Modules.convert(&d.file, foldersBecomeModules: false) > 0 else { return }
        changed(d)
    }

    func addFolder(in collectionID: String, parent: String?) {
        guard let d = docs.first(where: { $0.id == collectionID }) else { return }
        var f = Folder()
        f.name = L("Nueva carpeta")
        var items = d.file.collection ?? []
        let siblings = parent.flatMap { p -> [Item]? in if case .folder(let x)? = items.find(p) { return x.children ?? [] }; return nil } ?? items
        f.meta.sortKey = topSortKey(siblings)
        items.insert(.folder(f), into: parent)
        d.file.collection = items
        changed(d)
        selection = .item(f.id)
    }

    func duplicate(_ id: String) {
        guard let (d, it) = locate(id) else { return }
        var copy = reidentify(it)
        switch copy {
        case .request(var r): r.name += L(" (copia)"); copy = .request(r)
        case .folder(var f): f.name += L(" (copia)"); copy = .folder(f)
        default: return
        }
        var items = d.file.collection ?? []
        let parent = items.ancestors(of: id)?.last?.id
        items.insert(copy, into: parent)
        d.file.collection = items
        changed(d)
        selection = .item(copy.id)
    }

    /// Deletes a request or a folder. The tabs of what is gone close (a folder's: its own and those of everything in
    /// it). When the active tab was one of them, the sidebar stays on this collection and shows the folder the item was
    /// in (or the collection), instead of the neighbouring tab, which may be of another collection.
    func delete(_ id: String) {
        guard let d = doc(containing: id) else { return }
        var items = d.file.collection ?? []
        let parent = items.ancestors(of: id)?.last?.id
        let gone = Set(items.find(id).map { [$0].allItemIDs } ?? [id])
        items.remove(id)
        d.file.collection = items
        changed(d)
        let wasActive: Bool = { if case .item(let s)? = selection { return gone.contains(s) }; return false }()
        openTabs.removeAll { if case .item(let s) = $0 { return gone.contains(s) }; return false }
        if wasActive {
            selectedCollectionID = d.id
            openPreview(parent.map { .item($0) } ?? .collection(d.id))
        }
        persistTabs()
        for g in gone { responses[g] = nil }
    }

    func move(_ id: String, toFolder target: String?) {
        guard let d = doc(containing: id), id != target else { return }
        var items = d.file.collection ?? []
        if let t = target, case .folder(let f)? = items.find(id), (f.children ?? []).find(t) != nil { return } // into itself
        // GraphQL modules: an operation stays in a module, nothing else goes into one, no module inside another.
        guard Modules.canMove(id, into: target, in: items) else { banner = Self.moveRefusal(id, items); return }
        guard var it = items.remove(id) else { return }
        switch it {
        case .request(var r): r.meta.sortKey = Num(((items.map { $0.sortKey }.max() ?? 0) + 100).rounded()); it = .request(r)
        case .folder(var f): f.meta.sortKey = Num(((items.map { $0.sortKey }.max() ?? 0) + 100).rounded()); it = .folder(f)
        default: break
        }
        items.insert(it, into: target)
        d.file.collection = items
        changed(d)
    }

    func rename(_ id: String, to name: String) {
        if let d = docs.first(where: { $0.id == id }) { renameCollection(d, to: name); return }
        updateItem(id) { it in
            switch it {
            case .request(var r): r.name = name; it = .request(r)
            case .folder(var f): f.name = name; it = .folder(f)
            default: break
            }
        }
    }

    /// Why a move was refused (GraphQL modules).
    static func moveRefusal(_ id: String, _ items: [Item]) -> String {
        switch items.find(id) {
        case .request(let r)? where GraphQL.isGraphQL(r):
            return L("Una operación GraphQL solo puede ir a un módulo GraphQL.")
        case .folder(let f)? where f.isGraphQLModule:
            return L("Un módulo GraphQL no puede ir dentro de otro.")
        case .folder(let f)? where f.module != nil:
            return L("Un módulo no puede ir dentro de otro módulo.")
        case .folder(let f)? where BusinessCentral.holdsModule(f.children ?? []):
            return L("Una carpeta con módulos no puede ir dentro de otro módulo.")
        default:
            return L("En un módulo GraphQL solo caben operaciones GraphQL y carpetas suyas.")
        }
    }

    // MARK: collections

    @discardableResult
    func newCollection(name: String) -> CollectionDoc? {
        guard let folder = dataFolderURL, !readOnly else { return nil }
        var c = CollectionFile()
        c.name = name
        let url = FolderStore.uniqueURL(folder: folder, name: name, taken: docs.map(\.url))
        let d = CollectionDoc(file: c, url: url)
        docs.append(d)
        docs.sort { $0.file.displayName.localizedCaseInsensitiveCompare($1.file.displayName) == .orderedAscending }
        persist(d)
        selectedCollectionID = d.id
        selection = .collection(d.id)
        revision += 1
        return d
    }

    func renameCollection(_ d: CollectionDoc, to name: String) {
        d.file.name = name
        if let folder = dataFolderURL, !readOnly {
            let newURL = FolderStore.uniqueURL(folder: folder, name: name, except: d.url, taken: docs.filter { $0 !== d }.map(\.url))
            if newURL.standardizedFileURL != d.url.standardizedFileURL {
                // A save of the old name still in the writer's queue would bring the old file back after the move.
                collectionWriter.drainSync()
                do { try FileManager.default.moveItem(at: d.url, to: newURL); d.url = newURL } catch { banner = L("No se pudo renombrar el archivo: ") + error.localizedDescription }
            }
        }
        changed(d)
    }

    func deleteCollection(_ d: CollectionDoc) {
        guard !readOnly else { return }
        pendingSave[d.id]?.cancel(); pendingSave[d.id] = nil
        collectionWriter.drainSync()   // nothing queued may write the file again once it is in the Trash
        NSWorkspace.shared.recycle([d.url]) { _, _ in }
        docs.removeAll { $0 === d }
        openTabs.removeAll { !exists($0) }
        selectedCollectionID = docs.first?.id
        selection = openTabs.first
        revision += 1
    }

    // MARK: environments

    func activeSubEnvironment(for d: CollectionDoc) -> SubEnvironment? {
        guard let key = settings.activeEnvironment[d.id], !key.isEmpty else { return nil }
        return d.file.environments?.subEnvironments?.first { $0.meta?.id == key || $0.name == key }
    }

    func setActiveEnvironment(_ envID: String?, for d: CollectionDoc) {
        settings.activeEnvironment[d.id] = envID ?? ""
        saveSettings()
        revision += 1
    }

    // MARK: import

    func importFromInstalledInsomnia() {
        do { apply(try Importer.fromInstalledInsomnia(), source: L("Insomnia instalado")) }
        catch { banner = error.localizedDescription }
    }

    func importFile(_ url: URL) {
        do { received(SourceSync.unfollowed(try Importer.fromFile(url)), source: url.lastPathComponent) }
        catch { banner = L("No se pudo importar: ") + error.localizedDescription }
    }

    /// Text pasted in the import sheet (cURL commands, or any format Import reads from a file).
    func importText(_ text: String) {
        do { received(SourceSync.unfollowed(try Importer.fromText(text, name: nil)), source: L("texto pegado")) }
        catch { banner = L("No se pudo importar: ") + error.localizedDescription }
    }

    /// "Import from a URL": downloads the document and imports it as a file's text would be. The result (or why it
    /// failed) shows in the banner, as for a file. `name`, when typed, names the collection (else the document's
    /// title does). An OpenAPI or Swagger document's collection follows the address (SourceSync.swift); it becomes
    /// the current collection, so its name shows at once in the picker. Returns the download's task (for the self-test).
    @discardableResult
    func importURL(_ typed: String, name: String? = nil) -> Task<Void, Never>? {
        guard let url = Importer.documentURL(typed) else {
            banner = L("No se pudo importar: ") + L("La dirección no es una URL http o https.")
            return nil
        }
        let host = url.host ?? url.absoluteString
        banner = String(format: L("Descargando de %@…"), host)
        return Task { @MainActor in
            do {
                let text = try await Importer.download(url)
                let rep = SourceSync.followed(try Importer.fromText(text, name: host, documentURL: url), url: url, name: name)
                // Just downloaded: not again when it is opened in this run (`apply` may already make it the current one).
                for c in rep.collections where c.source != nil { sourceChecked.insert(c.id) }
                received(rep, source: host)
                if rep.collections.count == 1, let id = rep.collections.first?.id, docs.contains(where: { $0.id == id }) {
                    switchCollection(id)
                }
            } catch {
                banner = L("No se pudo importar: ") + error.localizedDescription
            }
        }
    }

    private func received(_ rep: Importer.Report, source: String) {
        // A Vola export with encrypted secrets: the person types the password, or imports without them.
        if rep.collections.contains(where: { $0.secrets != nil }) {
            secretImports.append(SecretImport(report: rep, source: source))
        } else {
            apply(rep, source: source)
        }
    }

    /// An import waiting for the password of its `secrets` section.
    struct SecretImport: Identifiable {
        let id = UUID()
        var report: Importer.Report
        let source: String
    }
    var secretImports: [SecretImport] = []

    /// `password` nil imports without the secrets. Returns the error to show when the password does not open them.
    @discardableResult
    func finishSecretImport(_ p: SecretImport, password: String?) -> String? {
        var rep = p.report
        if let password {
            do {
                rep.collections = try rep.collections.map { c in
                    guard let sealed = c.secrets else { return c }
                    return Secrets.filled(c, from: try SealedSecrets.open(sealed, password: password))
                }
            } catch { return error.localizedDescription }
        }
        secretImports.removeAll { $0.id == p.id }
        apply(rep, source: p.source)
        return nil
    }

    func cancelSecretImport(_ p: SecretImport) { secretImports.removeAll { $0.id == p.id } }

    /// The key that encrypts the secrets on disk. Everything this Mac could read is written again with the new key,
    /// then the folder is read again: what another Mac wrote with that key opens now. Returns the error to show.
    @discardableResult
    func setSecretKey(_ key: String) -> String? {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if let p = SecretKey.problem(k) { return p }
        guard !readOnly else { return nil }
        flushSaves()
        do { try SecretKey.save(k) } catch { return error.localizedDescription }
        SecretStore.use(key: k)
        for d in docs { persist(d) }
        // The folder is read again below: everything must be written with the new key first.
        collectionWriter.drainSync()
        if let folder = dataFolderURL { load(folder: folder) }
        return nil
    }

    /// Team or personal: whether collection files are written without their secrets. Every file is saved again.
    func setSeparateSecrets(_ on: Bool) {
        flushSaves()
        settings.separateSecrets = on
        saveSettings()
        SecretStore.separate = on
        guard !readOnly else { return }
        for d in docs { persist(d) }
    }

    private func apply(_ rep: Importer.Report, source: String) {
        guard let folder = dataFolderURL, !readOnly else { return }
        if !rep.environments.isEmpty, rep.collections.isEmpty {
            guard let d = currentDoc else { banner = L("Selecciona una colección antes de importar un entorno."); return }
            var env = d.file.environments ?? Environments()
            var subs = env.subEnvironments ?? []
            for e in rep.environments {
                if let i = subs.firstIndex(where: { $0.name == e.name }) {
                    subs[i].data = e.data
                    // Variables the file marks secret stay secret here (Hoppscotch); marks already set are kept.
                    if let k = e.confidentialKeys { subs[i].confidentialKeys = Array(Set(subs[i].confidentialKeys ?? []).union(k)).sorted() }
                } else { subs.append(e) }
            }
            env.subEnvironments = subs
            d.file.environments = env
            persist(d); revision += 1
            banner = String(format: L("Entorno «%@» añadido a «%@»."), rep.environments.map { $0.name }.joined(separator: ", "), d.file.displayName)
                + rep.notes.map { " " + $0 }.joined()
            return
        }
        var added = 0, replaced = 0, notCarried = 0, notOpened = 0
        for imported in rep.collections {
            var c = imported
            c.secrets = nil
            // Loose GraphQL requests go into modules (GraphQLModules.swift); a Vola file's modules stay as they are.
            Modules.convert(&c)
            // A Business Central module a build without them saved gets its settings back (BusinessCentral.swift).
            c = BusinessCentral.synced(c)
            // Values sealed with a Vola key are never opened on the way in: they are emptied and counted, like the
            // stored secrets below (`Secrets.withoutSealed`).
            let cleaned = Secrets.withoutSealed(c)
            c = cleaned.file; notOpened += cleaned.emptied
            // The secrets this Mac keeps for a collection id are never given to an imported file with that id: the
            // id is only text in the file, and its requests (URLs, headers) are whatever the file says, so the
            // stored token of one collection could leave for the server of another. The imported collection has
            // the secrets its own file carries (or its password opens); the others are typed again. Cookies stay:
            // they only ever go to their own domain.
            if let existing = docs.first(where: { $0.id == c.id }) {
                let carried = Secrets.extract(c)
                notCarried += Secrets.extract(existing.file).keys.filter { carried[$0] == nil }.count
                if (c.cookieJar?.cookies ?? []).isEmpty { c.cookieJar = existing.file.cookieJar }
                existing.file = c; persist(existing); replaced += 1
            } else {
                notCarried += SecretStore.read(SecretStore.url(c.id, in: folder))?.values.count ?? 0
                let d = CollectionDoc(file: c, url: FolderStore.uniqueURL(folder: folder, name: c.displayName, taken: docs.map(\.url)))
                docs.append(d); persist(d); added += 1
            }
        }
        docs.sort { $0.file.displayName.localizedCaseInsensitiveCompare($1.file.displayName) == .orderedAscending }
        if selectedCollectionID == nil { selectedCollectionID = docs.first?.id }
        revision += 1
        var msg = String(format: L("Importado de %@: %d colección(es) nuevas, %d actualizadas, %d peticiones."), source, added, replaced, rep.requests)
        if notOpened > 0 {
            msg += String(format: L(" %d valor(es) cifrados con la clave de este Mac no se abren al importar: escríbelos de nuevo si hacen falta."), notOpened)
        }
        if notCarried > 0 {
            msg += String(format: L(" %d secreto(s) guardados en este Mac para una colección con el mismo id no pasan a la importada: escríbelos de nuevo si hacen falta."), notCarried)
        }
        if !rep.skippedKinds.isEmpty {
            msg += L(" Se conservan en el archivo pero no se pueden enviar desde aquí: ") + rep.skippedKinds.map { "\($0.value) \($0.key)" }.joined(separator: ", ") + "."
        }
        if !rep.unsupportedAuth.isEmpty {
            msg += L(" Autenticación sin equivalente (la petición hereda): ") + rep.unsupportedAuth.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ") + "."
        }
        if !rep.unsupportedValues.isEmpty {
            msg += L(" Valores dinámicos de RapidAPI sin equivalente (quedan vacíos): ") + rep.unsupportedValues.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ") + "."
        }
        if rep.skippedRefs > 0 {
            msg += String(format: L(" %d referencia(s) a otros archivos, a URLs o a sitios que no existen no se han seguido (nunca se descargan)."), rep.skippedRefs)
        }
        if rep.credentialsMoved > 0 {
            msg += String(format: L(" %d credencial(es) (cookies, Authorization, claves) se guardan como secretos: variables confidenciales del entorno base y cookies de la colección."), rep.credentialsMoved)
        }
        if rep.credentialsDropped > 0 {
            msg += String(format: L(" %d credencial(es) parecen una plantilla o un valor cifrado y no se importan: escríbelas de nuevo si hacen falta."), rep.credentialsDropped)
        }
        if rep.ignoredCommands > 0 {
            msg += String(format: L(" %d comando(s) que no son curl se han ignorado (no se ejecuta nada)."), rep.ignoredCommands)
        }
        if rep.shellExpansions > 0 {
            msg += String(format: L(" %d expansión(es) de shell ($(…), `…`, $VAR) quedan como texto: no se ejecutan; revisa esos valores."), rep.shellExpansions)
        }
        if !rep.ignoredOptions.isEmpty {
            msg += L(" Opciones de curl sin uso aquí (ignoradas): ") + rep.ignoredOptions.sorted { $0.key < $1.key }.map { "\($0.key) ×\($0.value)" }.joined(separator: ", ") + "."
        }
        if rep.skippedEntries > 0 {
            msg += String(format: L(" %d entrada(s) del HAR sin URL o por encima del límite no se han importado."), rep.skippedEntries)
        }
        for note in rep.notes { msg += " " + note }
        let encrypted = rep.collections.reduce(0) { $0 + ((try? YAMLIO.encode($1))?.components(separatedBy: EncryptedValue.importedPrefix).count ?? 1) - 1 }
        if encrypted > 0 {
            msg += String(format: L(" Atención: %d valor(es) secretos vienen cifrados por la aplicación de origen y no se pueden usar: vuelve a escribirlos o usa variables de entorno."), encrypted)
        }
        if rep.privateEnvironments > 0 {
            msg += String(format: L(" Atención: %d entorno(s) privados también se han guardado en la carpeta; revísalos antes de subirla a git."), rep.privateEnvironments)
        }
        banner = msg
    }

    // MARK: sending

    func builder(for requestID: String) -> RequestBuilder? {
        if Self.isQuick(requestID) {
            guard let draft = quickDrafts[Self.draftID(requestID)] else { return nil }
            let q = quickDoc
            return RequestBuilder(file: q?.file ?? CollectionFile(), request: draft, ancestors: [], subEnvironment: q.flatMap { activeSubEnvironment(for: $0) }, settings: settings, provider: self)
        }
        guard let d = doc(containing: requestID), let r = request(requestID) else { return nil }
        let anc = (d.file.collection ?? []).ancestors(of: requestID) ?? []
        return RequestBuilder(file: d.file, request: r, ancestors: anc, subEnvironment: activeSubEnvironment(for: d), settings: settings, provider: self)
    }

    // MARK: local files

    /// Rule for the local files a send may read. A request can carry `{% file '…' %}` or a file body, and an
    /// imported collection or an MCP client could point those at any file and at any server. So: a send started
    /// in the app reads only files picked in the app or allowed when asked; one started by an MCP client reads
    /// none unless Settings › MCP allows it.
    func fileGate(_ origin: SendOrigin) -> (@Sendable (String) throws -> Void)? {
        switch origin {
        case .mcp:
            if settings.mcpAllowFiles { return nil }
            return { _ in throw RenderError(message: L("Un cliente MCP no puede enviar archivos locales. Se permite en Configuración › MCP.")) }
        case .user:
            let trusted = Set(settings.trustedFiles)
            return { path in if !trusted.contains(path) { throw FileApprovalNeeded(path: path) } }
        }
    }

    func trustFile(_ path: String) {
        let p = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
        guard !settings.trustedFiles.contains(p) else { return }
        settings.trustedFiles.append(p)
        saveSettings()
    }

    /// The answer to the "allow this file?" question: remember the file and send again.
    func approveFile(_ a: FileApproval) {
        fileApproval = nil
        trustFile(a.path)
        if a.schema { Task { await loadGQLSchema(a.requestID) } } else { send(a.requestID) }
    }

    func send(_ requestID: String) {
        guard !sending.contains(requestID) else { return }
        sending.insert(requestID)
        sendStarted[requestID] = Date()
        // The quick request belongs to no collection, so it must not decide which collection opens next time.
        if !Self.isQuick(requestID) { settings.lastSelectedRequest = requestID }
        saveSettings()
        tasks[requestID] = Task { [weak self] in
            guard let self = self else { return }
            let res = await self.perform(requestID)
            self.record(res)
            if Self.isQuick(requestID), !self.readOnly { self.keepQuickHistory(res) }
            self.sending.remove(requestID)
            self.sendStarted[requestID] = nil
            self.tasks[requestID] = nil
        }
    }

    /// Sends like the Send button and returns the response once it is in (MCP `send_request`).
    func sendAndWait(_ requestID: String) async -> StoredResponse {
        // Match Send even when two MCP calls arrive while the first is suspended.
        guard sending.insert(requestID).inserted else {
            var busy = StoredResponse(requestID: requestID)
            busy.method = request(requestID)?.method ?? ""
            busy.error = L("Esta petición ya se está enviando.")
            return busy
        }
        sendStarted[requestID] = Date()
        let res = await perform(requestID, origin: .mcp)
        record(res)
        if Self.isQuick(requestID), !readOnly { keepQuickHistory(res) }
        sending.remove(requestID)
        sendStarted[requestID] = nil
        return res
    }

    // MARK: MCP

    /// Starts or stops the local MCP server to match the settings; creates the access token on first use.
    func applyMCP() {
        mcp.model = self
        if settings.mcpEnabled && settings.mcpToken.isEmpty { settings.mcpToken = MCPServer.newToken(); saveSettings() }
        mcp.apply(enabled: settings.mcpEnabled && !readOnly, port: settings.mcpPort, token: settings.mcpToken)
    }

    /// A binding to one preference that saves on every change (Settings window).
    func settingBinding<T>(_ kp: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(get: { self.settings[keyPath: kp] }, set: { self.settings[keyPath: kp] = $0; self.saveSettings() })
    }

    var mcpURL: String { "http://127.0.0.1:\(settings.mcpPort)/mcp" }

    /// Bytes of the answer that have arrived for a request being sent (0 before the first one): asked every second by
    /// the waiting view, so a slow server (nothing arrives) can be told from a large answer (it keeps growing).
    func bytesReceived(_ requestID: String) -> Int64 { urlTasks[requestID]?.countOfBytesReceived ?? 0 }

    func cancel(_ requestID: String) {
        urlTasks[requestID]?.cancel()
        tasks[requestID]?.cancel()
    }

    /// Builds and sends a request. With `target` (a page of a paged answer, `ODataPaging`) the request is built the
    /// same way and sent to that URL instead, without following redirects; `target` must keep the request's origin.
    func perform(_ requestID: String, origin: SendOrigin = .user, target: URL? = nil) async -> StoredResponse {
        guard var b = builder(for: requestID), let d = (Self.isQuick(requestID) ? ensureQuickDoc() : doc(containing: requestID)) else {
            var r = StoredResponse(requestID: requestID); r.error = L("Petición no encontrada"); return r
        }
        b.fileGate = fileGate(origin)
        b.origin = origin
        do {
            var p = try await b.build(oauth: oauth)
            if let target {
                guard p.urlRequest.httpMethod == "GET", let o = PreparedRequest.Origin(target), p.origin == o else {
                    throw RenderError(message: L("La página siguiente está en otro servidor o la petición no es GET: no se envía."))
                }
                p.urlRequest.url = target
                p.followRedirects = false
                p.timeline.append(String(format: L("* Página siguiente: %@"), target.absoluteString))
            }
            let (res, cookies) = await HTTPClient.send(p, requestID: requestID) { [weak self] t in
                Task { @MainActor in self?.urlTasks[requestID] = t }
            }
            urlTasks[requestID] = nil
            var out = res
            out.environmentName = activeSubEnvironment(for: d)?.name
            if !cookies.isEmpty {
                updateCollection(d.id) { f in
                    var jar = f.cookieJar ?? CookieJar()
                    jar.cookies = CookieMatcher.merge(jar.cookies ?? [], with: cookies)
                    f.cookieJar = jar
                }
            }
            return out
        } catch {
            if let e = error as? FileApprovalNeeded, origin == .user { fileApproval = FileApproval(requestID: requestID, path: e.path) }
            var r = StoredResponse(requestID: requestID)
            r.error = error.localizedDescription
            r.timeline = [String(format: L("* No se pudo preparar la petición: %@"), error.localizedDescription)]
            return r
        }
    }

    func record(_ res: StoredResponse, show: Bool = true) {
        var list = history(res.requestID)
        list.insert(res, at: 0)
        if list.count > max(1, settings.maxHistoryResponses) { list = Array(list.prefix(settings.maxHistoryResponses)) }
        responses[res.requestID] = list
        if show { shownResponse[res.requestID] = res.id }
        if !readOnly {
            // The whole history, each body whole, written by the response store off the main actor, after any earlier
            // write of this request's files.
            let rid = res.requestID, kept = list, limit = max(0, settings.historyMaxMB) * 1_048_576
            responseStore.submit(.run { HistoryFiles.write(kept, requestID: rid, limit: limit) })
        }
    }

    nonisolated static func readStoredResponse(_ url: URL) -> StoredResponse? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(StoredResponse.self, from: d)
    }

    /// The history, read from disk here if it has not been yet. Not for a view's body: views use `loadedHistory`.
    func history(_ requestID: String) -> [StoredResponse] {
        if let r = responses[requestID] { return r }
        if let known = diskResponses[requestID] { return known }
        let disk = HistoryFiles.read(requestID)
        diskResponses[requestID] = disk
        return disk
    }

    func currentResponse(_ requestID: String) -> StoredResponse? {
        pick(history(requestID), requestID)
    }

    /// The history a view can show without touching the disk: this session's responses, or the stored one that
    /// `preloadHistory` has read. nil while the disk has not been read for this request.
    func loadedHistory(_ requestID: String) -> [StoredResponse]? {
        _ = diskLoads   // observed: a view asking for an unread history is drawn again once it has been read
        if let r = responses[requestID] { return r }
        if let known = diskResponses[requestID] { return known }
        return nil
    }

    /// Something kept beside a response, which is not observed, is known now: the views that show one are drawn again.
    func redrawResponses() { diskLoads += 1 }

    func loadedResponse(_ requestID: String) -> StoredResponse? {
        loadedHistory(requestID).flatMap { pick($0, requestID) }
    }

    private func pick(_ h: [StoredResponse], _ requestID: String) -> StoredResponse? {
        if let id = shownResponse[requestID], let r = h.first(where: { $0.id == id }) { return r }
        return h.first
    }

    /// Reads the stored response of `requestID` off the main actor, once (a view's `.task`).
    func preloadHistory(_ requestID: String) async {
        guard responses[requestID] == nil, diskResponses[requestID] == nil else { return }
        let disk = await Task.detached(priority: .userInitiated) { HistoryFiles.read(requestID) }.value
        guard responses[requestID] == nil, diskResponses[requestID] == nil else { return }
        diskResponses[requestID] = disk
        diskLoads += 1
    }

    func clearHistory(_ requestID: String) {
        responses[requestID] = []
        diskResponses[requestID] = []
        shownResponse[requestID] = nil
        // Queued after any write of the same files, so a write still pending cannot bring them back.
        if !readOnly { responseStore.submit(.run { HistoryFiles.remove(requestID) }) }
    }

    /// Settings › Network › History: every request's history, in memory and on disk.
    func clearAllHistory() {
        responses = [:]
        diskResponses = [:]
        shownResponse = [:]
        diskLoads += 1
        if !readOnly { responseStore.submit(.run { HistoryFiles.removeAll() }) }
    }

    /// The history brought within the limit just set (Settings), after the writes already asked for.
    func trimHistory() {
        guard !readOnly else { return }
        let limit = max(0, settings.historyMaxMB) * 1_048_576, days = settings.historyMaxDays
        responseStore.submit(.run { HistoryFiles.setMaxDays(days); HistoryFiles.trim(limit) })
    }

    /// Settings › History › Location: the history moves to `folder` (nil: the default place), after the writes
    /// already asked for; what this session has read stays in memory.
    func moveHistory(to folder: String?) {
        settings.historyFolder = folder
        saveSettings()
        diskResponses = [:]
        guard !readOnly else { return }
        responseStore.submit(.run { HistoryFiles.move(to: folder) })
    }

    /// What the history takes on disk, read after the writes already asked for.
    func historyUsage() async -> (bytes: Int, requests: Int) {
        await responseStore.drain()
        return await Task.detached(priority: .userInitiated) { HistoryFiles.usage() }.value
    }

    // ResponseProvider
    nonisolated func storedResponse(for requestID: String) async -> StoredResponse? {
        await MainActor.run { self.history(requestID).first { $0.error == nil } }
    }

    /// Awaited in place, not in a task of its own: cancelling the send that needs this response (Cancel, a closed
    /// tab, an MCP client going away) cancels this send too, and its connection with it. Sent with the origin of the
    /// send that needs it: a chain an MCP client started keeps the MCP rules (no local files unless allowed).
    nonisolated func sendForChaining(requestID: String, origin: SendOrigin) async throws -> StoredResponse {
        let res = await perform(requestID, origin: origin)
        await record(res)
        if let e = res.error { throw RenderError(message: String(format: L("La petición enlazada falló: %@"), e)) }
        return res
    }

    func curl(_ requestID: String) async -> String? {
        guard let b = builder(for: requestID) else { return nil }
        do { return CurlExport.command(try await b.build(oauth: oauth)) }
        catch { banner = error.localizedDescription; return nil }
    }
}

enum SampleData {
    static func collection() -> CollectionFile {
        var c = CollectionFile()
        c.name = "Ejemplo"
        var env = Environments()
        env.data = .object([KeyVal(key: "base_url", value: .string("https://httpbin.org"))])
        env.subEnvironments = [SubEnvironment(name: "Producción", meta: Meta.new("env"), data: .object([KeyVal(key: "token", value: .string("abc123"))]))]
        c.environments = env
        var get = Request(); get.name = "Listar usuarios"; get.url = "{{ _.base_url }}/get"; get.meta.sortKey = Num(1)
        get.parameters = [KV(name: "page", value: "1"), KV(name: "limit", value: "20")]
        get.headers = [KV(name: "Accept", value: "application/json")]
        get.authentication = .object([KeyVal(key: "type", value: .string("bearer")), KeyVal(key: "token", value: .string("{{ _.token }}"))])
        var post = Request(); post.name = "Crear usuario"; post.method = "POST"; post.url = "{{ _.base_url }}/post"; post.meta.sortKey = Num(2)
        post.body = RequestBody(mimeType: "application/json", text: "{\n  \"name\": \"Ana\",\n  \"email\": \"ana@example.com\"\n}")
        post.headers = [KV(name: "Content-Type", value: "application/json")]
        var del = Request(); del.name = "Borrar usuario"; del.method = "DELETE"; del.url = "{{ _.base_url }}/delete"; del.meta.sortKey = Num(3)
        var folder = Folder(); folder.name = "Usuarios"; folder.meta.sortKey = Num(1)
        folder.children = [.request(get), .request(post), .request(del)]
        var health = Request(); health.name = "Estado del servicio"; health.url = "{{ _.base_url }}/status/200"; health.meta.sortKey = Num(2)
        c.collection = [.folder(folder), .request(health)]
        return c
    }
}
