import SwiftUI
import AppKit

// The pages of a GraphQL module (GraphQLModules.swift): the module's own page (its URL, the schema, then the folder's
// authentication, headers, variables and notes) and the parts of an operation's editor that show the module.

extension AppModel {
    /// The module an operation belongs to: the innermost GraphQL module above a GraphQL request; nil for any other
    /// request (a quick request, a request outside every module, a request that is not GraphQL).
    func operationModule(_ requestID: String) -> Folder? {
        guard let d = doc(containing: requestID), let r = request(requestID), GraphQL.isGraphQL(r) else { return nil }
        return Modules.module(holding: requestID, in: d.file.collection ?? [])
    }
}

/// An operation's method: the kind of operation it runs, not a control (an operation is always a GraphQL POST).
struct OperationKindLabel: View {
    let request: Request

    var body: some View {
        let kind = GraphQL.operationKind(request)
        let text: String = {
            switch kind {
            case .query?: return "Query"
            case .mutation?: return "Mutation"
            case .subscription?: return "Subscription"
            case nil: return GraphQL.label
            }
        }()
        Text(text)
            .foregroundStyle(methodColor(GraphQL.badge(kind)))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: TemplateField.height, alignment: .leading)
            .help("Operación GraphQL: se envía con POST a la URL de su módulo")
    }
}

/// The module's URL in an operation's editor: read only, with a button to the module's page, where it is changed.
struct ModuleURLBox: View {
    let module: Folder
    let open: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let url = module.module?.url ?? ""
        HStack(spacing: 6) {
            Text(url.isEmpty ? L("El módulo no tiene URL") : url)
                .font(Font(TemplateFieldView.font))
                .foregroundStyle(url.isEmpty ? .tertiary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: open) {
                Label(module.name, systemImage: SidebarSymbol.graphQLModule.rawValue)
                    .lineLimit(1)
                    .font(.caption)
            }
            .buttonStyle(LinkButtonStyle())
            .help("Abrir el módulo, donde se cambia la URL")
        }
        .padding(.horizontal, 7)
        .frame(height: TemplateField.height)
        .background(shape.fill(Color(nsColor: .textBackgroundColor).opacity(0.5)))
        .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1).allowsHitTesting(false))
    }
}

/// A GraphQL module's own row of the page: its URL, then the schema's state and "Load Schema".
struct ModuleHeader: View {
    @Environment(AppModel.self) var model
    let folderID: String
    @Binding var folder: Folder

    var body: some View {
        let url = Binding(get: { folder.module?.url ?? "" }, set: { v in folder.module?.url = v })
        let operations = (folder.children ?? []).allRequests.count
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: SidebarSymbol.graphQLModule.rawValue).foregroundStyle(methodColor("GQL"))
                Text("Módulo GraphQL").font(.callout.weight(.semibold))
                Text(String(format: L("%d operaciones"), operations)).font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            HStack(alignment: .top, spacing: 6) {
                Text("URL").foregroundStyle(.secondary).frame(height: TemplateField.height)
                TemplateField(L("https://api.ejemplo.com/graphql  ·  usa {{ _.variable }}"), text: url, multiline: true, newlines: false)
            }
            Text("Todas las operaciones del módulo se envían a esta URL, con su autenticación y sus cabeceras.")
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                if let d = model.doc(containing: folderID) {
                    SchemaStatus(store: model.gqlSchemas, schemaKey: model.moduleSchemaKey(d, folder))
                }
                Spacer()
                Button("Cargar esquema") { Task { await model.loadModuleSchema(folderID) } }
                    .disabled(url.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty
                              || (model.doc(containing: folderID).map { model.gqlSchemas.loading.contains(model.moduleSchemaKey($0, folder)) } ?? false))
                    .help("Pide el esquema al servidor con la URL, la autenticación y las cabeceras del módulo")
            }
        }
    }
}
