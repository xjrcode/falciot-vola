import SwiftUI

// The magic wand of a GraphQL module's row in the sidebar: the GraphQL assistant on the module's schema (loaded first
// when it is not there yet), and what it builds becomes a new operation of the module, named after it. Cancelled, or
// with nothing ticked, nothing is added.

extension AppModel {
    /// A new operation in the module with the assistant's query and variables. Returns its id.
    @discardableResult
    func addGraphQLOperation(module moduleID: String, _ out: GQLBuilder.Output) -> String? {
        guard !out.query.isEmpty, let d = doc(containing: moduleID), folder(moduleID)?.isGraphQLModule == true,
              let id = addRequest(in: d.id, parent: moduleID) else { return nil }
        var v = JSONValue.object([])
        v["query"] = .string(out.query)
        v["variables"] = out.variables
        let text = Renderer.compactJSON(v)
        let name = GQLOperationName.of(out.query) ?? L("Nueva petición")
        updateRequest(id) { r in
            r.name = name
            r.body?.text = text
        }
        return id
    }
}

enum GQLOperationName {
    /// The operation's own name (`query orders(...)`), else its first root field (`{ orders { … } }` → `orders`).
    static func of(_ query: String) -> String? {
        let scalars = Array(query.unicodeScalars)
        func isName(_ c: Unicode.Scalar) -> Bool { c == "_" || CharacterSet.alphanumerics.contains(c) }
        var i = 0
        func skipSpace() { while i < scalars.count, CharacterSet.whitespacesAndNewlines.contains(scalars[i]) || scalars[i] == "," { i += 1 } }
        func word() -> String {
            let start = i
            while i < scalars.count, isName(scalars[i]) { i += 1 }
            return String(String.UnicodeScalarView(scalars[start..<i]))
        }
        skipSpace()
        let first = word()
        if ["query", "mutation", "subscription"].contains(first) {
            skipSpace()
            let own = word()
            if !own.isEmpty { return own }
        }
        guard let brace = scalars[i...].firstIndex(of: "{") else { return nil }
        i = brace + 1
        skipSpace()
        // An alias (`a: orders`) is the name the answer uses.
        let field = word()
        return field.isEmpty ? nil : field
    }
}

/// The assistant of a module: waits for its schema (asking for it when there is none) and adds what it builds.
struct ModuleGQLAssistant: View {
    @Environment(AppModel.self) var model
    let moduleID: String
    let done: () -> Void
    /// The module's schema key, taken once the sheet is open (`moduleSchemaKey` may adopt an older key).
    @State private var key: String?

    var body: some View {
        let m = model.folder(moduleID)
        if let key, let schema = model.gqlSchemas.schema(key) {
            GQLAssistant(schema: schema) { out in
                if let out { model.addGraphQLOperation(module: moduleID, out) }
                done()
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text("Asistente GraphQL").font(.headline)
                if (m?.module?.url ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
                    Text("El módulo no tiene URL: escríbela en su página para poder leer el esquema.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else if let key, model.gqlSchemas.loading.contains(key) {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Cargando el esquema…").foregroundStyle(.secondary) }
                } else if let key, let e = model.gqlSchemas.errors[key] {
                    Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    Button("Recargar esquema") { Task { await model.loadModuleSchema(moduleID) } }
                } else {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Cargando el esquema…").foregroundStyle(.secondary) }
                }
                HStack { Spacer(); Button("Cancelar", role: .cancel) { done() }.keyboardShortcut(.cancelAction) }
            }
            .padding(20)
            .frame(width: 420)
            .task {
                if key == nil, let d = model.doc(containing: moduleID), let m { key = model.moduleSchemaKey(d, m) }
                // Asked for once when the sheet opens without a schema (a failed load is retried with the button).
                guard let key, model.gqlSchemas.schema(key) == nil, !model.gqlSchemas.loading.contains(key),
                      !(m?.module?.url ?? "").trimmingCharacters(in: .whitespaces).isEmpty else { return }
                await model.loadModuleSchema(moduleID)
            }
        }
    }
}
