import FalciotBusinessCentral
import Foundation
import Yams
import CryptoKit
import os

/// App preferences. Kept outside the data folder: they are personal, not shared.
struct AppSettings: Codable, Equatable, Sendable {
    var dataFolder: String?
    var timeoutMs: Int = 30_000
    var followRedirects: Bool = true
    var maxRedirects: Int = 10
    var validateSSL: Bool = true
    var sendUserAgent: Bool = true
    var maxHistoryResponses: Int = 20
    /// The most the response history may take on disk, in MB, all requests together (0: no limit): past it the oldest
    /// responses go first (`HistoryFiles.trim`).
    var historyMaxMB: Int = 1024
    /// Days a stored response is kept (nil, the default: no limit).
    var historyMaxDays: Int?
    /// Folder chosen for the response history (nil: `responses` in the support folder). The history goes in
    /// `<folder>/Vola History`, so clearing it never touches anything else there.
    var historyFolder: String?
    /// Active sub-environment per collection id ("" = base only). Not shared through git.
    var activeEnvironment: [String: String] = [:]
    var lastSelectedRequest: String?
    var expandedFolders: [String] = []
    /// Last active item per collection id (a `Selection.key`), restored when the collection is shown again.
    var lastSelection: [String: String] = [:]
    var openTabs: [String] = []
    var activeTab: String?
    /// Key of the reusable "preview" tab (single click in the sidebar), if any.
    var previewTab: String?
    /// Show the open tabs as a vertical column instead of the horizontal strip.
    var verticalTabs: Bool = false
    /// Let the desktop show through the sidebar (blurred). Off by default: see `SidebarSurface`.
    var translucentSidebar: Bool = false
    /// Appearance › Liquid Glass: the sidebar and the bands of the window (request, response, tab column) drawn as floating glass
    /// panels with glass buttons, instead of the flat chrome surface. Off by default.
    var liquidGlass: Bool = false
    /// The sidebar's rows: "comfortable" (the default, the system's row size), "cosy" or "compact" (`SidebarDensity`).
    var sidebarDensity = "comfortable"
    /// Local MCP server for AI clients: off by default, loopback only, bearer token required.
    var mcpEnabled: Bool = false
    var mcpPort: Int = 7397
    var mcpToken: String = ""
    /// Sends started by an MCP client may read local files (`{% file %}`, file bodies). Off by default.
    var mcpAllowFiles: Bool = false
    /// Absolute paths a request may read and send: the ones picked in the app or allowed when asked.
    var trustedFiles: [String] = []
    /// On ("team", the default): collection files are saved without their secrets, which stay encrypted in
    /// `.secrets` of the data folder (ignored by git). Off ("personal"): each file carries them, encrypted.
    var separateSecrets: Bool = true
    /// When each collection (by id) was last opened on this Mac, as seconds since 1970, and how the collection
    /// picker lists them: "name" (the default: by group, then name) or "recent" (last opened first).
    var collectionLastUsed: [String: Double] = [:]
    var collectionSort = "name"

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        dataFolder = try? c.decodeIfPresent(String.self, forKey: .dataFolder)
        timeoutMs = (try? c.decodeIfPresent(Int.self, forKey: .timeoutMs)) ?? d.timeoutMs
        followRedirects = (try? c.decodeIfPresent(Bool.self, forKey: .followRedirects)) ?? d.followRedirects
        maxRedirects = (try? c.decodeIfPresent(Int.self, forKey: .maxRedirects)) ?? d.maxRedirects
        validateSSL = (try? c.decodeIfPresent(Bool.self, forKey: .validateSSL)) ?? d.validateSSL
        sendUserAgent = (try? c.decodeIfPresent(Bool.self, forKey: .sendUserAgent)) ?? d.sendUserAgent
        maxHistoryResponses = (try? c.decodeIfPresent(Int.self, forKey: .maxHistoryResponses)) ?? d.maxHistoryResponses
        historyMaxMB = (try? c.decodeIfPresent(Int.self, forKey: .historyMaxMB)) ?? d.historyMaxMB
        historyMaxDays = (try? c.decodeIfPresent(Int.self, forKey: .historyMaxDays)).flatMap { $0 }
        historyFolder = (try? c.decodeIfPresent(String.self, forKey: .historyFolder)).flatMap { $0 }
        activeEnvironment = (try? c.decodeIfPresent([String: String].self, forKey: .activeEnvironment)) ?? [:]
        lastSelectedRequest = try? c.decodeIfPresent(String.self, forKey: .lastSelectedRequest)
        expandedFolders = (try? c.decodeIfPresent([String].self, forKey: .expandedFolders)) ?? []
        lastSelection = (try? c.decodeIfPresent([String: String].self, forKey: .lastSelection)) ?? [:]
        openTabs = (try? c.decodeIfPresent([String].self, forKey: .openTabs)) ?? []
        activeTab = try? c.decodeIfPresent(String.self, forKey: .activeTab)
        previewTab = try? c.decodeIfPresent(String.self, forKey: .previewTab)
        verticalTabs = (try? c.decodeIfPresent(Bool.self, forKey: .verticalTabs)) ?? d.verticalTabs
        translucentSidebar = (try? c.decodeIfPresent(Bool.self, forKey: .translucentSidebar)) ?? false
        liquidGlass = (try? c.decodeIfPresent(Bool.self, forKey: .liquidGlass)) ?? false
        sidebarDensity = (try? c.decodeIfPresent(String.self, forKey: .sidebarDensity)) ?? d.sidebarDensity
        mcpEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .mcpEnabled)) ?? false
        mcpPort = (try? c.decodeIfPresent(Int.self, forKey: .mcpPort)) ?? d.mcpPort
        mcpToken = (try? c.decodeIfPresent(String.self, forKey: .mcpToken)) ?? ""
        mcpAllowFiles = (try? c.decodeIfPresent(Bool.self, forKey: .mcpAllowFiles)) ?? false
        trustedFiles = (try? c.decodeIfPresent([String].self, forKey: .trustedFiles)) ?? []
        separateSecrets = (try? c.decodeIfPresent(Bool.self, forKey: .separateSecrets)) ?? d.separateSecrets
        collectionLastUsed = (try? c.decodeIfPresent([String: Double].self, forKey: .collectionLastUsed)) ?? [:]
        collectionSort = (try? c.decodeIfPresent(String.self, forKey: .collectionSort)) ?? d.collectionSort
    }
}

/// The one way an id (of a request, a collection…) becomes a file name. Ids come from files other people may have
/// written (imports, shared folders), so an id never chooses the path: letters, digits, "_" and "-", 1 to 80 of them
/// (every id the app makes, and the usual imported ones), are kept as they are; anything else (a "/", "..", a NUL,
/// an absolute path, an empty or very long id) becomes its SHA-256 in hex.
enum SafeFileName {
    static func of(_ id: String) -> String {
        let plain = id.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "_" || $0 == "-" }
        return plain && !id.isEmpty && id.count <= 80 ? id : hashed(id)
    }

    static func hashed(_ id: String) -> String { SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined() }

    /// `folder/<of(id)><suffix>`, checked to be a file directly inside `folder`; nil otherwise.
    static func url(_ id: String, suffix: String, in folder: URL) -> URL? {
        let name = of(id) + suffix
        guard !name.contains("/"), !name.contains("\0"), name != ".", name != ".." else { return nil }
        let u = folder.appendingPathComponent(name, isDirectory: false)
        // Folder against folder: `standardizedFileURL` drops a leading /private only from paths that exist, so the
        // file itself (not written yet) and its folder would not compare equal.
        guard u.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path else { return nil }
        return u
    }
}

enum Paths {
    /// `--profile <folder>`: this run keeps its settings, history and caches in that folder instead of the
    /// person's own, so a demo or a test never touches their data (the data folder is named in those settings).
    static let profile: URL? = {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--profile"), i + 1 < args.count else { return nil }
        return URL(fileURLWithPath: args[i + 1], isDirectory: true)
    }()

    /// Name of the support folder inside Application Support.
    static let supportFolderName = "Vola"

    static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let u = profile ?? base.appendingPathComponent(supportFolderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static var settingsFile: URL { support.appendingPathComponent("settings.json") }
    /// The stored response of a request, or nil for an id that could not name a file in `responsesDir`.
    static func responseFile(_ requestID: String) -> URL? { SafeFileName.url(requestID, suffix: ".json", in: responsesDir) }
    static var responsesDir: URL {
        let u = HistoryFiles.folder.map { HistoryFiles.dir(in: $0) } ?? support.appendingPathComponent("responses", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    /// The body of a stored response (`HistoryFiles`), by the response's id.
    static func responseBodyFile(_ responseID: String) -> URL? { SafeFileName.url(responseID, suffix: ".body", in: responseBodiesDir) }
    static var responseBodiesDir: URL {
        let u = responsesDir.appendingPathComponent("bodies", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static var defaultDataFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Vola", isDirectory: true)
    }
}

enum SettingsStore {
    static func load() -> AppSettings {
        guard let d = try? Data(contentsOf: Paths.settingsFile),
              let s = try? JSONDecoder().decode(AppSettings.self, from: d) else { return AppSettings() }
        return s
    }
    static func save(_ s: AppSettings) {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? e.encode(s) { try? d.write(to: Paths.settingsFile, options: .atomic) }
    }
}

/// One collection = one YAML file in the data folder (Vola format, see Model.swift).
/// Observable: a view that shows something of a collection is redrawn when that collection changes, and only then.
@Observable
final class CollectionDoc: Identifiable {
    var file: CollectionFile {
        didSet {
            itemIndex = nil
            revision &+= 1
        }
    }

    /// The tabs and the request editor repeatedly look up the same IDs. Walk only as far as the
    /// requested item, then resume there on the next miss. Slices share the file's arrays, keeping
    /// a position for each ID without copying requests or their bodies.
    private final class ItemIndex {
        private var pending: [ArraySlice<Item>]
        private var found: [String: ArraySlice<Item>] = [:]

        init(_ items: [Item]) { pending = [items[...]] }

        func find(_ id: String) -> Item? {
            if let hit = found[id] { return hit.first }
            while let siblings = pending.popLast() {
                guard let item = siblings.first else { continue }
                if siblings.count > 1 { pending.append(siblings.dropFirst()) }
                if case .folder(let f) = item, let children = f.children, !children.isEmpty {
                    pending.append(children[...])
                }
                // Match Array.find: depth first, first occurrence wins even for malformed imports.
                let key = item.id
                if found[key] == nil { found[key] = siblings.prefix(1) }
                if key == id { return item }
            }
            return nil
        }
    }

    @ObservationIgnored private var itemIndex: ItemIndex?

    @MainActor func item(_ id: String) -> Item? {
        // Read file even on a hit so SwiftUI still observes changes to this collection.
        let items = file.collection ?? []
        if itemIndex == nil { itemIndex = ItemIndex(items) }
        return itemIndex?.find(id)
    }

    /// Bumps on every change of `file`: what the sidebar keys its cached tree on (`SidebarCache`).
    private(set) var revision = 0
    var url: URL
    @ObservationIgnored var lastWritten: String = ""
    /// Secrets of this collection that the key of this Mac did not open when it was loaded.
    @ObservationIgnored var lockedSecrets = 0
    var id: String { file.id }
    init(file: CollectionFile, url: URL) { self.file = file; self.url = url }
}

enum YAMLIO {
    static func encode(_ c: CollectionFile) throws -> String {
        let enc = YAMLEncoder()
        enc.options.allowUnicode = true
        enc.options.width = -1
        return try enc.encode(c)
    }

    static func decode(_ text: String) throws -> CollectionFile {
        try YAMLDecoder().decode(CollectionFile.self, from: text)
    }

    /// Only YAML files that say they are a collection are ours to edit.
    static func peekType(_ text: String) -> String? {
        for line in text.split(separator: "\n", maxSplits: 40, omittingEmptySubsequences: true) {
            if line.hasPrefix("type:") {
                return line.dropFirst(5).trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            }
        }
        return nil
    }
}

enum FolderStore {
    struct LoadResult {
        var docs: [CollectionDoc] = []
        var skipped: [String] = []
        var errors: [String] = []
    }

    static func load(folder: URL) -> LoadResult {
        var r = LoadResult()
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return r }
        for f in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let ext = f.pathExtension.lowercased()
            guard ext == "yaml" || ext == "yml" else { continue }
            guard let text = try? String(contentsOf: f, encoding: .utf8) else { r.errors.append(String(format: L("%@: no se puede leer"), f.lastPathComponent)); continue }
            let t = YAMLIO.peekType(text) ?? ""
            // Files in any other format (other apps' exports included) are left alone: they come in through Import.
            guard t == CollectionFile.fileType else {
                r.skipped.append(f.lastPathComponent); continue
            }
            do {
                let restored = SecretStore.restore(try YAMLIO.decode(text), dataFolder: folder)
                // Loose GraphQL requests go into modules, in memory (GraphQLModules.swift). After the secrets are filled in,
                // so an authentication that moves into a module takes its value with it; the app saves the result like
                // any file loaded in an older shape (`AppModel.load`), and a read-only run writes nothing.
                let doc = CollectionDoc(file: BusinessCentral.synced(Modules.converted(restored.file)), url: f)
                doc.lockedSecrets = restored.locked
                doc.lastWritten = text
                r.docs.append(doc)
            } catch {
                r.errors.append("\(f.lastPathComponent): \(error)")
            }
        }
        return r
    }

    static func slug(_ name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
        var out = ""
        var lastDash = false
        for ch in folded {
            if ch.isLetter || ch.isNumber { out.append(ch); lastDash = false }
            else if !lastDash && !out.isEmpty { out.append("-"); lastDash = true }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "coleccion" : String(out.prefix(60))
    }

    /// `taken`: files of collections that may not be on disk yet (the collection writer saves them a moment later).
    static func uniqueURL(folder: URL, name: String, except: URL? = nil, taken: [URL] = []) -> URL {
        let base = slug(name)
        let takenPaths = Set(taken.map { $0.standardizedFileURL.path })
        var candidate = folder.appendingPathComponent(base + ".yaml")
        var n = 2
        while (FileManager.default.fileExists(atPath: candidate.path) || takenPaths.contains(candidate.standardizedFileURL.path))
                && candidate.standardizedFileURL != except?.standardizedFileURL {
            candidate = folder.appendingPathComponent("\(base)-\(n).yaml"); n += 1
        }
        return candidate
    }

    /// Writes only when the content changed. Returns an error text on failure.
    /// The secrets go, encrypted, to `.secrets` in the same folder first (see `SecretStore`); the file is written
    /// without them, or with them encrypted, depending on the mode.
    /// Synchronous, on the calling thread. The app saves through `AppModel`'s collection writer (`DiskQueue`); this
    /// stays for the self-test.
    @discardableResult
    static func save(_ doc: CollectionDoc) -> String? {
        do {
            try SecretStore.write(SecretStore.entry(of: doc.file), id: doc.id, dataFolder: doc.url.deletingLastPathComponent(),
                                  keepUnreadable: doc.lockedSecrets > 0)
            let text = try YAMLIO.encode(SecretStore.prepared(doc.file))
            if text == doc.lastWritten { return nil }
            try text.write(to: doc.url, atomically: true, encoding: .utf8)
            doc.lastWritten = text
            return nil
        } catch {
            return String(format: L("No se pudo guardar %@: %@"), doc.url.lastPathComponent, error.localizedDescription)
        }
    }

    /// The collection writer's save (`DiskWriter`, off the main actor): the secrets first, then the file, which is
    /// written only when its text on disk differs. Compared with the disk itself, not with a remembered text, so a
    /// file changed by anything else is never left as it is by mistake. Returns the file's text and whether it was
    /// written.
    static func write(_ file: CollectionFile, id: String, url: URL, keepUnreadable: Bool) throws -> (text: String, changed: Bool) {
        try SecretStore.write(SecretStore.entry(of: file), id: id, dataFolder: url.deletingLastPathComponent(), keepUnreadable: keepUnreadable)
        let text = try YAMLIO.encode(SecretStore.prepared(file))
        if (try? String(contentsOf: url, encoding: .utf8)) == text { return (text, false) }
        try text.write(to: url, atomically: true, encoding: .utf8)
        return (text, true)
    }
}

/// The response history on disk, in `Paths.responsesDir`: for each request `<id>.json`, its responses newest first
/// without their bodies, and each body whole in `bodies/<response id>.body`, written once. A file written before 1.6.6
/// holds only the last response, its body inside (cut at 5 MB), and is still read. Run on the response store's queue
/// (`AppModel.responseStore`) or off the main actor.
enum HistoryFiles {
    /// How much of a body a version before 1.6.6 wrote at most.
    static let oldBodyLimit = 5_000_000
    /// Where the history lives and how long it is kept, set from the settings (`configure`): read off the main actor.
    private struct Config { var folder: URL?; var maxDays: Int? }
    private static let config = OSAllocatedUnfairLock(initialState: Config())
    static var folder: URL? { config.withLock { $0.folder } }
    static func dir(in folder: URL) -> URL { folder.appendingPathComponent("Vola History", isDirectory: true) }
    static func configure(folder: String?, maxDays: Int?) {
        config.withLock { $0 = Config(folder: folder.map { URL(fileURLWithPath: $0, isDirectory: true) }, maxDays: maxDays) }
    }
    static func setMaxDays(_ days: Int?) { config.withLock { $0.maxDays = days } }
    /// Responses older than this are not kept (nil: no limit).
    static var cutoff: Date? {
        config.withLock { $0.maxDays }.flatMap { $0 > 0 ? Date().addingTimeInterval(-Double($0) * 86_400) : nil }
    }

    /// Moves the history to `folder` (nil: the support folder) and uses it from then on. A file already there is kept.
    static func move(to folder: String?) {
        let fm = FileManager.default
        let from = Paths.responsesDir, fromBodies = Paths.responseBodiesDir
        config.withLock { $0.folder = folder.map { URL(fileURLWithPath: $0, isDirectory: true) } }
        let to = Paths.responsesDir, toBodies = Paths.responseBodiesDir
        guard from.standardizedFileURL.path != to.standardizedFileURL.path else { return }
        for u in (try? fm.contentsOfDirectory(at: from, includingPropertiesForKeys: nil)) ?? [] where u.pathExtension == "json" {
            let d = to.appendingPathComponent(u.lastPathComponent)
            if !fm.fileExists(atPath: d.path) { try? fm.moveItem(at: u, to: d) }
        }
        for u in (try? fm.contentsOfDirectory(at: fromBodies, includingPropertiesForKeys: nil)) ?? [] where u.pathExtension == "body" {
            let d = toBodies.appendingPathComponent(u.lastPathComponent)
            if !fm.fileExists(atPath: d.path) { try? fm.moveItem(at: u, to: d) }
        }
    }

    /// A request's stored responses, newest first, with their bodies. A response whose body is gone (taken by `trim`)
    /// is left out.
    static func read(_ requestID: String) -> [StoredResponse] {
        guard let url = Paths.responseFile(requestID), let d = try? Data(contentsOf: url) else { return [] }
        if let list = try? JSONDecoder().decode([StoredResponse].self, from: d) {
            let cutoff = Self.cutoff
            return list.compactMap { e in
                if let cutoff, e.date < cutoff { return nil }
                // An empty body has no file; a missing file of a response that received bytes was taken by `trim`.
                guard e.body.isEmpty else { return e }
                guard let f = Paths.responseBodyFile(e.id), let body = try? Data(contentsOf: f) else { return e.bytesRead > 0 ? nil : e }
                var e = e
                e.body = body
                return e
            }
        }
        return (try? JSONDecoder().decode(StoredResponse.self, from: d)).map { [$0] }?.filter { e in cutoff.map { e.date >= $0 } ?? true } ?? []
    }

    /// The ids of the responses a request's file lists (without reading their bodies).
    private static func ids(_ url: URL) -> [String] {
        guard let d = try? Data(contentsOf: url) else { return [] }
        if let list = try? JSONDecoder().decode([StoredResponse].self, from: d) { return list.map(\.id) }
        return []
    }

    /// Writes a request's history: the bodies not on disk yet, then the list; the bodies of responses it no longer
    /// lists go, and the history is brought within `limit` bytes (0: no limit).
    static func write(_ list: [StoredResponse], requestID: String, limit: Int) {
        guard let url = Paths.responseFile(requestID) else { return }
        let fm = FileManager.default
        let before = ids(url)
        var meta: [StoredResponse] = []
        for e in list {
            if !e.body.isEmpty, let f = Paths.responseBodyFile(e.id), !fm.fileExists(atPath: f.path) {
                try? e.body.write(to: f, options: .atomic)
            }
            var m = e
            m.body = Data()
            meta.append(m)
        }
        if let d = try? JSONEncoder().encode(meta) { try? d.write(to: url, options: .atomic) }
        let kept = Set(list.map(\.id))
        for id in before where !kept.contains(id) {
            if let f = Paths.responseBodyFile(id) { try? fm.removeItem(at: f) }
        }
        trim(limit)
    }

    /// A request's whole history.
    static func remove(_ requestID: String) {
        guard let url = Paths.responseFile(requestID) else { return }
        for id in ids(url) {
            if let f = Paths.responseBodyFile(id) { try? FileManager.default.removeItem(at: f) }
        }
        try? FileManager.default.removeItem(at: url)
    }

    /// Every request's history: the lists and the bodies, nothing else that may be in the folder.
    static func removeAll() {
        let fm = FileManager.default
        for u in (try? fm.contentsOfDirectory(at: Paths.responsesDir, includingPropertiesForKeys: nil)) ?? [] where u.pathExtension == "json" {
            try? fm.removeItem(at: u)
        }
        for u in (try? fm.contentsOfDirectory(at: Paths.responseBodiesDir, includingPropertiesForKeys: nil)) ?? [] where u.pathExtension == "body" {
            try? fm.removeItem(at: u)
        }
    }

    /// Takes the oldest bodies until the history is within `limit` bytes (0: no limit). The newest body always stays,
    /// however big. A request's list keeps naming a body taken here; `read` leaves that response out.
    static func trim(_ limit: Int) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let all = ((try? FileManager.default.contentsOfDirectory(at: Paths.responseBodiesDir, includingPropertiesForKeys: keys)) ?? [])
            .compactMap { u -> (url: URL, size: Int, date: Date)? in
                guard let v = try? u.resourceValues(forKeys: Set(keys)) else { return nil }
                return (u, v.fileSize ?? 0, v.contentModificationDate ?? .distantPast)
            }
            .sorted { $0.date < $1.date }
        var files = all
        if let cutoff {
            for f in all where f.date < cutoff { try? FileManager.default.removeItem(at: f.url) }
            files = all.filter { $0.date >= cutoff }
        }
        guard limit > 0 else { return }
        var total = usage().bytes
        for f in files.dropLast() where total > limit {
            try? FileManager.default.removeItem(at: f.url)
            total -= f.size
        }
    }

    /// What the history takes on disk, and for how many requests.
    static func usage() -> (bytes: Int, requests: Int) {
        let fm = FileManager.default
        var bytes = 0, requests = 0
        if let e = fm.enumerator(at: Paths.responsesDir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) {
            for case let u as URL in e {
                guard let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true else { continue }
                bytes += v.fileSize ?? 0
                if u.pathExtension == "json", u.deletingLastPathComponent().lastPathComponent == "responses" { requests += 1 }
            }
        }
        return (bytes, requests)
    }
}
