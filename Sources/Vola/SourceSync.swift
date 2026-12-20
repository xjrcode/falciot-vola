import FalciotOpenAPI
import SwiftUI

/// Keeping a collection imported from a URL up to date (`CollectionFile.source`). When such a collection is opened
/// (once per run), or on "Update from URL", the document is downloaded again, imported to a collection in memory and
/// compared with the stored one by operation: `key` = HTTP method + the request's URL as the importer writes it
/// (`GET {{ _.base_url }}/items/:id`). Nothing the person has is changed; what changes is decided here, without the
/// network, from the stored tree, the operations remembered at the last read and the fresh tree:
///
/// - Added: an operation of the document that was not in it last time (not among the remembered keys) and that no
///   request of the collection has. It goes into the root folder of the same name as the importer's (its tag),
///   created at the end of the root when missing, after what is there. So an operation the person deleted, or a
///   request whose method or URL they changed, is not brought back: it was in the document before.
/// - Gone: an operation remembered with the request it made, no longer in the document, whose request is still
///   there with the same method and URL. Only those are offered for deletion, and only after the person says so.
///   A request made by hand, a duplicate, or one the person changed is never offered.
/// - Without remembered operations (a hand-edited file) nothing is gone, and what the collection already has is
///   not added again.
enum SourceSync {
    static func key(_ r: Request) -> String { r.method.uppercased() + " " + r.url }

    /// The base environment's base_url is missing or empty, and no sub-environment gives one: the only value an
    /// update may set, since nobody chose it.
    static func emptyBaseURL(_ c: CollectionFile) -> Bool {
        let base = c.environments?.data?["base_url"]?.string ?? ""
        let subs = (c.environments?.subEnvironments ?? []).compactMap { $0.data?["base_url"]?.string }.filter { !$0.isEmpty }
        return base.isEmpty && subs.isEmpty
    }

    /// A request of the document to add, and the root folder the importer put it in (nil: the root).
    struct Addition: Equatable {
        var request: Request
        var folder: String?
        var folderDescription: String?
    }

    /// A request whose operation left the document.
    struct Gone: Equatable, Sendable {
        let id: String
        let name: String
        let key: String
        var method: String { String(key.prefix { $0 != " " }) }
    }

    struct Diff: Equatable {
        var added: [Addition] = []
        var gone: [Gone] = []
        /// What `source.operations` becomes once `added` is in the collection: the document's operations in its
        /// order, then the gone ones, which stay until the person deletes their requests.
        var operations: [CollectionSource.Operation] = []
        var isEmpty: Bool { added.isEmpty && gone.isEmpty }
    }

    /// The requests of a tree with the root folder each is in, in the tree's order (nested folders count as their
    /// root folder: the importer makes only one level).
    private static func walk(_ items: [Item]) -> [(request: Request, folder: Folder?)] {
        var out: [(request: Request, folder: Folder?)] = []
        for it in items.sortedForDisplay {
            switch it {
            case .request(let r): out.append((r, nil))
            case .folder(let f): out += (f.children ?? []).allRequestsInOrder.map { ($0, f) }
            case .other: break
            }
        }
        return out
    }

    /// The operations of a collection just imported, each with the request it made (a key twice: the first).
    static func operations(_ items: [Item]) -> [CollectionSource.Operation] {
        var seen = Set<String>()
        return walk(items).compactMap { e in
            let k = key(e.request)
            return seen.insert(k).inserted ? CollectionSource.Operation(key: k, request: e.request.id) : nil
        }
    }

    static func diff(stored: [Item], remembered: [CollectionSource.Operation]?, fresh: [Item]) -> Diff {
        let mine = stored.allRequests
        var byID: [String: Request] = [:]
        for r in mine { byID[r.id] = r }
        let entries = walk(fresh)
        let plan = OpenAPISync.reconcile(
            local: byID.mapValues(key),
            remembered: (remembered ?? []).map { .init($0.key, $0.request) },
            fresh: entries.map { .init(key($0.request), $0.request.id) })
        var out = Diff()
        out.operations = plan.operations.map { .init(key: $0.key, request: $0.id) }
        out.added = plan.added.map { index in
            let e = entries[index]
            return Addition(request: e.request, folder: e.folder?.name, folderDescription: e.folder?.meta.description)
        }
        out.gone = plan.gone.compactMap { op in
            guard let id = op.id, let request = byID[id] else { return nil }
            return Gone(id: id, name: request.name, key: op.key)
        }
        return out
    }

    /// Puts the additions into `items`: in the root folder of their folder's name (the first, if several), else in a
    /// new one at the end of the root; at the root when they have none. Each after what is already there.
    static func insert(_ added: [Addition], into items: inout [Item]) {
        func after(_ list: [Item]) -> Num { Num(((list.map(\.sortKey).max() ?? 0) + 1).rounded(.down)) }
        for a in added {
            var r = a.request
            guard let name = a.folder else {
                r.meta.sortKey = after(items)
                items.append(.request(r))
                continue
            }
            let i = items.firstIndex { if case .folder(let f) = $0 { return f.name == name }; return false }
            if let i, case .folder(var f) = items[i] {
                r.meta.sortKey = after(f.children ?? [])
                f.children = (f.children ?? []) + [.request(r)]
                items[i] = .folder(f)
            } else {
                var f = Folder()
                f.name = name
                f.meta = Meta.new("fld")
                f.meta.description = a.folderDescription
                f.meta.sortKey = after(items)
                r.meta.sortKey = Num(0)
                f.children = [.request(r)]
                items.append(.folder(f))
            }
        }
    }

    /// The report of "Import from a URL": the one collection named as typed (when a name was typed) and, for an
    /// OpenAPI or Swagger document, following the address with the operations it has now. Nothing else follows a URL.
    static func followed(_ rep: Importer.Report, url: URL, name: String?) -> Importer.Report {
        var out = rep
        guard out.collections.count == 1 else { return unfollowed(out) }
        let typed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { out.collections[0].name = typed }
        out.collections[0].source = rep.openAPI
            ? CollectionSource(url: url.absoluteString, operations: operations(out.collections[0].collection ?? []))
            : nil
        return out
    }

    /// A file's import never brings a source with it (a Vola file may carry one): a collection follows an address
    /// only when the person imported it from that address.
    static func unfollowed(_ rep: Importer.Report) -> Importer.Report {
        var out = rep
        for i in out.collections.indices { out.collections[i].source = nil }
        return out
    }

    /// The document downloaded again, imported to a collection in memory (off the main actor). Anything but an
    /// OpenAPI or Swagger document is an error.
    static func document(_ text: String, url: URL) throws -> CollectionFile {
        let rep = try Importer.fromText(text, name: url.host, documentURL: url)
        guard rep.openAPI, rep.collections.count == 1, let c = rep.collections.first else {
            throw RenderError(message: L("La dirección ya no devuelve una especificación OpenAPI o Swagger."))
        }
        return c
    }

    /// Up to three names, then how many more.
    static func summary(_ names: [String]) -> String {
        let shown = names.prefix(3).map { "«\($0)»" }.joined(separator: ", ")
        return names.count > 3 ? shown + " " + String(format: L("y %d más"), names.count - 3) : shown
    }
}

extension Array where Element == Item {
    /// Every request at any depth, in the order the sidebar shows them.
    var allRequestsInOrder: [Request] {
        sortedForDisplay.flatMap { it -> [Request] in
            switch it {
            case .request(let r): return [r]
            case .folder(let f): return (f.children ?? []).allRequestsInOrder
            case .other: return []
            }
        }
    }
}

/// What the last download of a collection's source found, for this run only (shown beside the address).
enum SourceStatus: Equatable {
    case checking
    case upToDate
    case failed(String)
}

/// Requests whose operations left the document: the person deletes them or keeps them.
struct SourceRemoval: Identifiable {
    let id = UUID()
    let collectionID: String
    let collectionName: String
    let gone: [SourceSync.Gone]
}

extension AppModel {
    /// A collection was opened (made the current one): its document is downloaded again, once per run, in the
    /// background. Never in a read-only model (pictures, demos).
    func followSourceOnOpen(_ id: String) {
        guard !readOnly, !sourceChecked.contains(id), docs.first(where: { $0.id == id })?.file.source != nil else { return }
        updateFromSource(id, manual: false)
    }

    /// Downloads the collection's document and applies what changed (`SourceSync`). `manual` ("Update from URL"):
    /// the banner also says when nothing changed or the download failed; otherwise a failure is only noted beside the
    /// address. Returns the running task (one per collection at a time).
    @discardableResult
    func updateFromSource(_ id: String, manual: Bool) -> Task<Void, Never>? {
        guard !readOnly, let d = docs.first(where: { $0.id == id }), let address = d.file.source?.url else { return nil }
        sourceChecked.insert(id)
        if let running = sourceTasks[id] { return running }
        guard let url = Importer.documentURL(address) else {
            sourceStatus[id] = .failed(L("La dirección no es una URL http o https."))
            if manual { banner = String(format: L("No se pudo actualizar «%@» desde su URL: %@"), d.file.displayName, L("La dirección no es una URL http o https.")) }
            return nil
        }
        sourceStatus[id] = .checking
        let task = Task { @MainActor in
            var result: Result<CollectionFile, Error>
            do {
                let text = try await Importer.download(url)
                let fresh = try await Task.detached { try SourceSync.document(text, url: url) }.value
                result = .success(fresh)
            } catch {
                result = .failure(error)
            }
            self.sourceDownloaded(id, address: address, result, manual: manual)
        }
        sourceTasks[id] = task
        return task
    }

    private func sourceDownloaded(_ id: String, address: String, _ result: Result<CollectionFile, Error>, manual: Bool) {
        sourceTasks[id] = nil
        // The collection may have been deleted, or stopped following (or follow another address) meanwhile.
        guard let d = docs.first(where: { $0.id == id }), d.file.source?.url == address else { sourceStatus[id] = nil; return }
        let fresh: CollectionFile
        switch result {
        case .success(let c): fresh = c
        case .failure(let e):
            sourceStatus[id] = .failed(e.localizedDescription)
            if manual { banner = String(format: L("No se pudo actualizar «%@» desde su URL: %@"), d.file.displayName, e.localizedDescription) }
            return
        }
        // Compared with the collection as it is now, not as it was when the download started.
        let diff = SourceSync.diff(stored: d.file.collection ?? [], remembered: d.file.source?.operations, fresh: fresh.collection ?? [])
        // A base_url left empty (an import that could not tell where the API is) takes the document's server.
        let server = SourceSync.emptyBaseURL(d.file) ? fresh.environments?.data?["base_url"]?.string.flatMap { $0.isEmpty ? nil : $0 } : nil
        updateCollection(id) { c in
            var items = c.collection ?? []
            SourceSync.insert(diff.added, into: &items)
            c.collection = items
            c.source?.operations = diff.operations
            if let server {
                var env = c.environments ?? Environments()
                var data = env.data ?? .object([])
                data["base_url"] = .string(server)
                env.data = data
                c.environments = env
            }
            // A new GraphQL request goes into a GraphQL module, as on import (GraphQLModules.swift).
            Modules.convert(&c, foldersBecomeModules: false)
        }
        sourceStatus[id] = .upToDate
        let name = d.file.displayName
        var msg = ""
        if !diff.added.isEmpty {
            msg = String(format: L("«%@», desde su URL: %d petición(es) nueva(s): %@."), name, diff.added.count,
                         SourceSync.summary(diff.added.map(\.request.name)))
        }
        if let server {
            msg += (msg.isEmpty ? "" : " ") + String(format: L("«%@»: base_url estaba vacía; ahora es %@."), name, server)
        }
        if !diff.gone.isEmpty {
            // Kept once in this run: not asked again for the same requests (a new one gone asks again, for all).
            if Set(diff.gone.map(\.key)).isSubset(of: sourceKept[id] ?? []) {
                if manual { msg += (msg.isEmpty ? "" : " ") + String(format: L("%d petición(es) que ya no están en el documento se conservan."), diff.gone.count) }
            } else {
                sourceRemovals.removeAll { $0.collectionID == id }
                sourceRemovals.append(SourceRemoval(collectionID: id, collectionName: name, gone: diff.gone))
            }
        }
        if msg.isEmpty, manual, diff.gone.isEmpty {
            msg = String(format: L("«%@» está al día con su URL."), name)
        }
        if !msg.isEmpty { banner = msg }
    }

    /// The person's answer about the requests that left the document. Deleting takes only those still as they were
    /// (same method and URL); keeping them is remembered for this run.
    func resolveSourceRemoval(_ p: SourceRemoval, delete: Bool) {
        sourceRemovals.removeAll { $0.id == p.id }
        guard docs.contains(where: { $0.id == p.collectionID }) else { return }
        guard delete else {
            sourceKept[p.collectionID, default: []].formUnion(p.gone.map(\.key))
            return
        }
        let ids = p.gone.filter { g in request(g.id).map(SourceSync.key) == g.key }.map(\.id)
        if !ids.isEmpty { self.delete(ids) }
        let keys = Set(p.gone.map(\.key))
        updateCollection(p.collectionID) { c in c.source?.operations?.removeAll { keys.contains($0.key) } }
        banner = String(format: L("%d petición(es) eliminadas de «%@»."), ids.count, p.collectionName)
    }

    /// "Stop Following URL": the collection keeps everything and is no longer downloaded again.
    func stopFollowingSource(_ id: String) {
        guard !readOnly else { return }
        updateCollection(id) { $0.source = nil }
        sourceStatus[id] = nil
        sourceRemovals.removeAll { $0.collectionID == id }
    }
}

// MARK: - Views

/// In the collection's editor, under its file name: the address the collection follows, what the last check of this
/// run found (a failure is only this quiet note), "Update from URL" and "Stop Following URL".
struct CollectionSourceRow: View {
    @Environment(AppModel.self) private var model
    let collectionID: String
    let address: String

    var body: some View {
        let status = model.sourceStatus[collectionID]
        HStack(spacing: 6) {
            Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.secondary)
            Text(String(format: L("Se actualiza desde %@"), address))
                .lineLimit(1).truncationMode(.middle)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .help(address)
            switch status {
            case .checking?:
                ProgressView().controlSize(.mini)
                Text("Comprobando…").foregroundStyle(.secondary)
            case .failed(let why)?:
                Label(L("No se pudo comprobar"), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .help(why)
            case .upToDate?:
                Text("Al día").foregroundStyle(.secondary)
            case nil:
                EmptyView()
            }
            Spacer(minLength: 8)
            Group {
                Button("Actualizar desde la URL") { model.updateFromSource(collectionID, manual: true) }
                    .disabled(status == .checking)
                Button("Dejar de seguir la URL") { model.stopFollowingSource(collectionID) }
            }
            // A read-only model cannot run them; the pictures (`--ui-demo`) show them as in use.
            .disabled(model.readOnly && uiDemo == nil)
        }
        .font(.callout)
        .controlSize(.small)
    }
}

/// The question about requests that left a collection's document: delete them, or keep them (not asked again for
/// them in this run). One collection at a time; never over a sheet.
struct SourceRemovalAlert: ViewModifier {
    @Environment(AppModel.self) private var model
    let blocked: Bool

    private var pending: SourceRemoval? { blocked ? nil : model.sourceRemovals.first }

    func body(content: Content) -> some View {
        // Closed only by its buttons, which answer; the setter has nothing to do.
        let shown = Binding(get: { pending != nil }, set: { _ in })
        let title = pending.map { String(format: L("%d petición(es) de «%@» ya no están en el documento de su URL"), $0.gone.count, $0.collectionName) } ?? ""
        return content.alert(title, isPresented: shown, presenting: pending) { p in
            Button(L("Eliminar"), role: .destructive) { model.resolveSourceRemoval(p, delete: true) }
            Button(L("Conservar"), role: .cancel) { model.resolveSourceRemoval(p, delete: false) }
        } message: { p in
            Text(Self.message(p))
        }
    }

    static func message(_ p: SourceRemoval) -> String {
        var lines = p.gone.prefix(10).map { "\($0.method) \($0.name)" }
        if p.gone.count > 10 { lines.append(String(format: L("y %d más"), p.gone.count - 10)) }
        return lines.joined(separator: "\n") + "\n\n"
            + L("¿Eliminarlas de la colección? Si las conservas, no se vuelve a preguntar por ellas hasta que abras Vola de nuevo.")
    }
}
