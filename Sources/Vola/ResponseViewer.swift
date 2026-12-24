import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum ResponseTab: String, CaseIterable, Identifiable {
    case preview = "Vista previa", headers = "Cabeceras", cookies = "Cookies", timeline = "Línea de tiempo"
    var id: String { rawValue }
}

/// Three ways to look at a body.
enum PreviewMode: String, CaseIterable, Identifiable {
    case visual = "Vista previa visual", source = "Código fuente", raw = "Datos sin procesar"
    var id: String { rawValue }
}

struct ResponseViewer: View {
    @Environment(AppModel.self) var model
    let requestID: String
    /// The tab's view state: section, preview mode, headers as text and the filter are kept per open tab, and so are
    /// the folds and the first visible line of the body (`TabViewState`).
    @Environment(\.tabViewState) private var tabState
    /// Text shown for the current response/mode/filter, computed off the main thread.
    @State private var shown: ResponseFilter.Outcome = .text("")
    @State private var shownKey = ""
    /// `shown` analysed for the code view (colours, line numbers, folds), built off the main thread with it.
    @State private var doc: CodeDocument?
    /// Collapsed folds of the code view; kept here so they survive section switches and the buttons can drive them.
    @State private var folds = CodeFoldController()
    @State private var filterWords = ResponseFilterWords()
    /// The find bar: the last search that finished, the match it is on, and a count that gives its field the keyboard.
    /// Whether it is open and what it looks for are the tab's (`TabViewState`).
    @State private var findResult: FindResult?
    @State private var findCurrent: Int?
    @State private var findFocus = 0
    @State private var findSerial = 0
    /// The find bar's hold on the rendered page and on the PDF, and the text of the PDF's pages once read.
    @State private var pageFind = PageFindController()
    @State private var pdfFind = PDFFindController()
    /// The reading of the PDF's pages: one per response, which typing in the bar does not start again.
    @State private var pdfReading: (id: String, pages: Task<[String], Never>)?
    @State private var findLedger = FindFocusLedger()
    @State private var decodedPage = DecodedPage()

    private var view: TabViewState { tabState ?? .detached }
    private var mode: PreviewMode { view.previewMode }
    /// The filter text, and the kind of body it was typed for: a jq program is not an XPath, so it is dropped when
    /// the next response is of another kind.
    private var filter: String { view.filter }
    /// Headers tab: plain "Name: value" text instead of the table. A new tab starts with the last choice.
    private var headersRaw: Bool { view.headersRaw }

    var body: some View {
        // Only what is already in memory: the stored response is read off the main actor by the task below.
        let res = model.loadedResponse(requestID)
        let sending = model.sending.contains(requestID)
        VStack(spacing: 0) {
            // The status line and, with a response, its section tabs: one band of the chrome surface, as the request
            // editor's header block with its own tabs.
            VStack(spacing: 0) {
                // While a request is being sent the last answer's status, time and size are not shown: they are not its.
                header(sending ? nil : res)
                    .padding(.horizontal, 12).frame(height: 44)
                    .titleBarRow(margin: 0, below: 0)
                if !sending, let r = res {
                    ScrollingSegments(selection: Bindable(view).responseTab, options: ResponseTab.allCases.map { ($0, tabLabel($0, r)) })
                    .padding(.horizontal, 12).padding(.bottom, 8)
                }
            }
            .chromeSurface()
            Divider().bandDivider()
            if sending {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Enviando…").foregroundStyle(.secondary)
                    // The time so far and what has arrived, every second.
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let s = max(0, Int(context.date.timeIntervalSince(model.sendStarted[requestID] ?? context.date)))
                        let n = model.bytesReceived(requestID)
                        VStack(spacing: 2) {
                            Text(verbatim: s < 60 ? "\(s) s" : String(format: "%d min %02d s", s / 60, s % 60))
                            if n > 0 { Text(verbatim: String(format: L("%@ recibidos"), formatBytes(Int(n)))).font(.caption) }
                        }
                        .monospacedDigit().foregroundStyle(.secondary)
                    }
                    Button("Cancelar") { model.cancel(requestID) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let r = res {
                content(r)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // The find keys, whatever the section shows.
                    .background(FindKeys { handleFind($0, r) })
                    .task(id: FindKey(open: view.findOpen, query: view.find, source: findSource(r))) { await runFind(r) }
            } else if model.loadedHistory(requestID) == nil {
                // The stored response is being read (a moment): no "press Send" hint that would flash and go.
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.doc").font(.system(size: 34)).foregroundStyle(.tertiary)
                    Text("Pulsa Enviar (⌘↩) para ver la respuesta").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .task(id: requestID) { await model.preloadHistory(requestID) }
    }

    private func tabLabel(_ t: ResponseTab, _ r: StoredResponse) -> String {
        let name = L(t.rawValue)
        switch t {
        case .headers: return r.headers.isEmpty ? name : "\(name) (\(r.headers.count))"
        case .cookies:
            let n = r.headers.filter { $0.name.lowercased() == "set-cookie" }.count
            return n > 0 ? "\(name) (\(n))" : name
        default: return name
        }
    }

    @ViewBuilder
    private func header(_ res: StoredResponse?) -> some View {
        HStack(spacing: 10) {
            if let r = res {
                if let e = r.error, r.statusCode == 0 {
                    Text("Error").font(.callout.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.red, in: RoundedRectangle(cornerRadius: 4))
                    Text(e).lineLimit(1).foregroundStyle(.secondary).help(e)
                } else {
                    Text("\(r.statusCode) \(r.statusMessage)").font(.callout.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(statusColor(r.statusCode), in: RoundedRectangle(cornerRadius: 4))
                    Text(formatMs(r.elapsedMs)).foregroundStyle(.secondary).monospacedDigit()
                    Text(formatBytes(r.bytesRead)).foregroundStyle(.secondary).monospacedDigit()
                    if let e = r.error { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).help(e) }
                    if let env = r.environmentName {
                        Label(env, systemImage: "circle.fill").font(.caption).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
                            .lineLimit(1)
                    }
                }
                Spacer()
                // An OData answer with more pages (`@odata.nextLink`): read the next one, or every one into one answer.
                if model.nextPageLink(requestID) != nil, !model.sending.contains(requestID) {
                    Button { model.sendNextPage(requestID) } label: {
                        Label("Página siguiente", systemImage: "chevron.right")
                    }
                    .help("Envía la petición al enlace @odata.nextLink de esta respuesta")
                    Button { model.sendAllPages(requestID) } label: {
                        Label("Todas las páginas", systemImage: "square.stack.3d.down.right")
                    }
                    .help("Sigue los enlaces @odata.nextLink hasta el final y junta todas las filas en una respuesta")
                }
                let hist = model.loadedHistory(requestID) ?? []
                Menu {
                    ForEach(hist) { h in
                        Button("\(h.statusCode == 0 ? L("Error") : String(h.statusCode)) · \(h.date.formatted(date: .omitted, time: .standard)) · \(formatBytes(max(h.bytesRead, h.body.count)))\(h.environmentName.map { " · " + $0 } ?? "")") {
                            model.shownResponse[requestID] = h.id
                        }
                    }
                    Divider()
                    Button("Borrar historial", role: .destructive) { model.clearHistory(requestID) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "clock").foregroundStyle(Color.paletteIcon)
                        Text(verbatim: r.date.formatted(date: .omitted, time: .shortened)).foregroundStyle(Color.paletteText)
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(Color.paletteIcon)
                    }
                    .contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Historial de respuestas (\(hist.count))")
            } else {
                Text("Respuesta").foregroundStyle(.secondary)
                Spacer()
            }
        }
    }

    @ViewBuilder
    private func content(_ r: StoredResponse) -> some View {
        switch view.responseTab {
        case .preview: preview(r)
        case .headers:
            let found = findShown(r)
            VStack(spacing: 0) {
                findBar(r)
                if headersRaw {
                    RawHeadersView(text: ResponseExport.rawHeaders(r), arrived: r.arrived, find: codeFind(r), onFind: { handleFind($0, r) })
                } else {
                    // The same header can come twice with the same value, so the position is the identity.
                    ScrollViewReader { proxy in
                        List(Array(r.headers.enumerated()), id: \.offset) { i, h in
                            HStack(alignment: .top) {
                                foundText(h.name, part: 2 * i, found).font(MonoFont.ui(bold: true)).frame(width: 180, alignment: .leading)
                                foundValue(h.value, of: h.name, r, part: 2 * i + 1, found).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .onChange(of: currentRow(found, cellsPerRow: 2), initial: true) { _, row in
                            if let row = row?.last { proxy.scrollTo(row) }
                        }
                    }
                }
                Divider().bandDivider()
                HStack(spacing: 8) {
                    SegmentedPicker(selection: Binding(get: { view.headersRaw }, set: { view.setHeadersRaw($0) }),
                                    options: [(false, L("Tabla")), (true, L("Texto"))])
                    .help("Ver las cabeceras como tabla o como texto")
                    Spacer()
                    findButton(r)
                    Button("Copiar") { ResponseExport.copy(ResponseExport.rawHeaders(r)) }
                        .help("Copia las cabeceras como texto, una por línea")
                }
                .controlSize(.small)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .chromeSurface()
            }
        case .cookies:
            let cookies = Self.cookies(r)
            if cookies.isEmpty {
                Text("La respuesta no envió cookies").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let found = findShown(r)
                VStack(spacing: 0) {
                    findBar(r)
                    ScrollViewReader { proxy in
                        List(Array(cookies.enumerated()), id: \.offset) { i, c in
                            foundValue(c, of: "Set-Cookie", r, part: i, found).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .onChange(of: currentRow(found, cellsPerRow: 1), initial: true) { _, row in
                            if let row = row?.last { proxy.scrollTo(row) }
                        }
                    }
                    findFooter(r)
                }
            }
        case .timeline:
            VStack(spacing: 0) {
                findBar(r)
                CodeTextView(text: .constant(r.timeline.joined(separator: "\n")), editable: false, wrap: false, timelineOf: r.arrived, scrollSlot: "timeline",
                             find: codeFind(r))
                findFooter(r)
            }
        }
    }

    /// The values of the cookies the response set, as the Cookies section lists them.
    private static func cookies(_ r: StoredResponse) -> [String] {
        r.headers.filter { $0.name.lowercased() == "set-cookie" }.map(\.value)
    }

    // MARK: body preview

    private var filterActive: Bool { !filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func renderKey(_ r: StoredResponse) -> String { "\(r.id)|\(mode.rawValue)|\(filter)" }

    @ViewBuilder
    private func preview(_ r: StoredResponse) -> some View {
        let kind = r.kind
        let filterable = kind.filterHint != nil && mode != .raw
        VStack(spacing: 0) {
            // What is shown is not the whole body: said first, where it is seen before anything is copied (the note at
            // the end of the text is far below). Markup and YAML too big to show are cut (`BodyFormatter.limit`); JSON
            // and text never, but a copy an older version left in the history may have only its start.
            let cut = BodyFormatter.isCut(r), partial = BodyFormatter.isPartialCopy(r)
            if cut || partial, !(filterable && filterActive) && !(mode == .visual && [.html, .image, .pdf, .binary].contains(kind)) {
                HStack(spacing: 8) {
                    Image(systemName: "scissors").foregroundStyle(.orange)
                    let total = formatBytes(max(r.bytesRead, r.body.count))
                    Text(partial
                         ? String(format: L("Respuesta recortada: se muestran %@ de %@. El historial guarda solo %@: envía la petición otra vez para tenerla entera."),
                                  formatBytes(min(BodyFormatter.limit(kind), r.body.count)), total, formatBytes(r.body.count))
                         : String(format: L("Respuesta recortada: se muestran %@ de %@. Copiar copia la respuesta entera."),
                                  formatBytes(BodyFormatter.displayLimit), total))
                        .font(.caption).lineLimit(2)
                    Spacer(minLength: 8)
                    Button("Guardar cuerpo tal cual…") { ResponseExport.saveBody(r) }.controlSize(.small)
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .modifier(CutBanner())
            }
            findBar(r)
            Group {
                if r.body.isEmpty {
                    Text(r.error ?? L("(sin cuerpo)")).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if filterable && filterActive {
                    outcomeView
                } else if mode == .visual {
                    visual(r, kind)
                } else {
                    outcomeView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().bandDivider()
            // The bottom bar (filter row and the row of view controls): chrome, on the grey surface with keys.
            VStack(spacing: 0) {
                if filterable {
                    HStack(spacing: 6) {
                        Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.secondary)
                        let text = Binding(get: { view.filter }, set: { view.filter = $0; view.filterKind = kind })
                        if kind == .json {
                            // The fields and paths of this body, and jq's functions, offered while the filter is typed.
                            TemplateField(kind.filterHint ?? "", text: text).words(filterWords.words(for: r))
                        } else {
                            TextField(kind.filterHint ?? "", text: text).textFieldStyle(.roundedBorder).font(MonoFont.ui())
                        }
                        if filterActive {
                            Button { view.filter = "" } label: { Image(systemName: "xmark.circle.fill") }
                                .iconControl(L("Quitar filtro"))
                        }
                    }
                    .padding(.horizontal, 12).padding(.top, 8)
                    // A cut body: the filter reads all of it, which is not what is seen above; an old copy from the
                    // history has only its first 5 MB, which a filter cannot read as JSON.
                    if cut || partial {
                        Text(partial
                             ? String(format: L("El filtro lee la respuesta guardada, que se cortó en %@: envía la petición otra vez para filtrarla entera."), formatBytes(r.body.count))
                             : String(format: L("El filtro lee la respuesta entera (%@), no solo lo que se ve."), formatBytes(r.body.count)))
                            .font(.caption).foregroundStyle(partial ? Color.orange : Color.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10).padding(.top, 2)
                    }
                    if kind == .json && ResponseFilter.jqPath == nil && filterActive && !filter.hasPrefix("$") {
                        Text("jq no está instalado: usa JSONPath ($…) o instala jq con Homebrew.")
                            .font(.caption).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                    }
                }

                HStack(spacing: 8) {
                    SurfacePicker(selection: Binding(get: { view.previewMode }, set: { view.setPreviewMode($0) })) {
                        ForEach(PreviewMode.allCases) { m in Text(L(m.rawValue)).tag(m) }
                    } label: {
                        Text(L(mode.rawValue))
                    }
                    .fixedSize()
                    .help("Cómo mostrar el cuerpo")
                    Text(kind.label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                    Spacer()
                    if showsCode(r), doc?.hasFolds == true {
                        Button { folds.collapseAll() } label: { Image(systemName: "rectangle.compress.vertical") }
                            .iconControl(L("Contraer todo"))
                        Button { folds.expandAll() } label: { Image(systemName: "rectangle.expand.vertical") }
                            .iconControl(L("Expandir todo"))
                    }
                    findButton(r)
                    Button("Copiar") { ResponseExport.copy(copyText(r)) }
                        .help("Copia lo que se ve (con el filtro aplicado); una respuesta recortada, entera")
                    exportMenu(r)
                }
                .controlSize(.small)
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
            .chromeSurface()
        }
        .task(id: renderKey(r)) { await render(r) }
    }

    @ViewBuilder
    private var outcomeView: some View {
        switch shown {
        case .text:
            CodeBodyView(document: doc, controller: folds, memory: view.responseCode, memoryKey: shownKey,
                         find: findPaneNow == .body ? codeFindNow : nil, onFind: { handleFindNow($0) })
        case .error(let e):
            VStack(alignment: .leading, spacing: 6) {
                Label("Error en el filtro", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Text(e).font(MonoFont.ui(-1)).textSelection(.enabled)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder
    private func visual(_ r: StoredResponse, _ kind: BodyKind) -> some View {
        switch kind {
        case .html:
            HTMLPreview(html: decodedPage.html(r), baseURL: URL(string: r.url), finder: pageFind)
        case .image:
            if let img = NSImage(data: r.body) {
                ScrollView([.horizontal, .vertical]) { Image(nsImage: img).padding() }
            } else { outcomeView }
        case .pdf:
            // A view of its own per response: PDFKit goes on working on a page change for a moment (measured: an
            // exception when a shorter document replaced the one in view right after going to a match on a later page).
            PDFPreview(data: r.body, finder: pdfFind).id(r.id)
        case .binary:
            VStack(spacing: 8) {
                Image(systemName: "doc.zipper").font(.system(size: 30)).foregroundStyle(.tertiary)
                Text(String(format: L("Contenido binario (%@)."), formatBytes(r.body.count))).foregroundStyle(.secondary)
                Button("Guardar cuerpo…") { ResponseExport.saveBody(r) }
            }
        default:
            outcomeView
        }
    }

    /// Fills `shown` for the current response, mode and filter. Filters wait a moment so typing stays smooth.
    private func render(_ r: StoredResponse) async {
        let key = renderKey(r)
        let kind = r.kind
        if filterActive, view.filterKind != kind { view.filter = ""; return }      // re-runs through .task(id:)
        let q = filter
        let m = mode
        if kind.filterHint != nil && m != .raw && filterActive {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if Task.isCancelled { return }
            let out = await ResponseFilter.apply(q, to: r)
            if Task.isCancelled { return }
            if case .text(let t) = out {
                // jq and JSONPath print JSON; XPath prints XML nodes (also for HTML).
                let lang: CodeLanguage = kind == .json ? .json : .xml
                let built = await Task.detached(priority: .userInitiated) { CodeDocument.make(text: t, language: lang) }.value
                if Task.isCancelled { return }
                doc = built
            }
            shown = out; shownKey = key
            return
        }
        let built = await Task.detached(priority: .userInitiated) { () -> (String, CodeDocument) in
            let note = BodyFormatter.truncationNote(r)
            let text: String, lang: CodeLanguage
            switch m {
            case .raw: text = BodyFormatter.shownText(r); lang = .plain
            case .visual, .source: text = BodyFormatter.source(r); lang = CodeLanguage(kind)
            }
            return (text + note, CodeDocument.make(text: text, note: note, language: lang))
        }.value
        if Task.isCancelled { return }
        shown = .text(built.0); doc = built.1; shownKey = key
    }

    /// Whether the body area currently shows the code view (and so the fold buttons make sense).
    private func showsCode(_ r: StoredResponse) -> Bool {
        guard !r.body.isEmpty, case .text = shown else { return false }
        let kind = r.kind
        if mode == .raw || (kind.filterHint != nil && filterActive) || mode == .source { return true }
        return ![.html, .image, .pdf, .binary].contains(kind)
    }

    // MARK: find

    /// What starts a search again: the bar, what it looks for, and the text on screen (another section, response,
    /// mode, filter or page load).
    private struct FindKey: Equatable {
        var open: Bool
        var query: FindQuery
        var source: FindSourceID?
    }

    /// What the section in view gives to search; nil when it shows no text (an image, a binary body, a filter's
    /// error, no body, no cookies).
    private func findPane(_ r: StoredResponse) -> FindPane? {
        switch view.responseTab {
        case .preview:
            if showsCode(r) { return .body }
            guard !r.body.isEmpty, mode == .visual, !(r.kind.filterHint != nil && filterActive) else { return nil }
            switch r.kind {
            case .html: return .page
            case .pdf: return .pdf
            default: return nil
            }
        case .headers: return headersRaw ? .headersText : .headers
        case .cookies: return Self.cookies(r).isEmpty ? nil : .cookies
        case .timeline: return .timeline
        }
    }

    /// The text on screen, named; nil while there is none to search yet (a page still loading).
    private func findSource(_ r: StoredResponse) -> FindSourceID? {
        guard let pane = findPane(r) else { return nil }
        switch pane {
        case .body: return doc.map { FindSourceID(pane: pane, key: shownKey, document: ObjectIdentifier($0)) }
        case .page: return FindSourceID(pane: pane, key: "\(r.id)|\(pageFind.epoch)")
        case .pdf: return pdfFind.views > 0 ? FindSourceID(pane: pane, key: "\(r.id)|\(pdfFind.views)") : nil
        case .headers, .headersText, .cookies, .timeline: return FindSourceID(pane: pane, key: r.id)
        }
    }

    /// The last search, when it was made over the text on screen.
    private func findShown(_ r: StoredResponse) -> FindResult? {
        guard view.findOpen, let res = findResult, res.source == findSource(r) else { return nil }
        return res
    }

    /// What a text view paints: the matches of a search over one text.
    private func codeFind(_ r: StoredResponse) -> CodeFind? {
        guard let res = findShown(r), !res.ranges.isEmpty else { return nil }
        return CodeFind(id: res.id, ranges: res.ranges, current: findCurrent)
    }

    /// The same for the body's code view, which is built without the response at hand.
    private var findPaneNow: FindPane? { model.loadedResponse(requestID).flatMap { findPane($0) } }
    private var codeFindNow: CodeFind? { model.loadedResponse(requestID).flatMap { codeFind($0) } }
    private func handleFindNow(_ command: FindCommand) -> Bool {
        model.loadedResponse(requestID).map { handleFind(command, $0) } ?? false
    }

    private func findStatus(_ r: StoredResponse) -> ResponseFindBar.Status {
        guard let res = findShown(r) else { return .none }
        if let note = res.note { return .note(note) }
        // Nothing is said while a search for what is typed now has not finished.
        guard res.query == view.find, !res.query.text.isEmpty else { return .none }
        if let problem = res.problem { return .problem(problem) }
        return .count(current: findCurrent, total: res.hits.count, capped: res.capped)
    }

    /// The bar, above what it searches, while it is open and the section in view has text.
    @ViewBuilder
    private func findBar(_ r: StoredResponse) -> some View {
        if view.findOpen, let pane = findPane(r) {
            ResponseFindBar(query: Bindable(view).find, placeholder: pane.placeholder, focus: findFocus, ledger: findLedger, status: findStatus(r),
                            step: { stepFind(forward: $0, r) }, close: { view.findOpen = false })
                .chromeSurface()
            Divider().bandDivider()
        }
    }

    /// The magnifying glass that opens and closes the bar; off where the section shows no text.
    private func findButton(_ r: StoredResponse) -> some View {
        let pane = findPane(r)
        return Button { _ = handleFind(view.findOpen ? .close : .open, r) } label: { Image(systemName: "magnifyingglass") }
            .iconControl(pane?.placeholder ?? FindPane.body.placeholder,
                         help: pane != nil ? L("Buscar por texto o expresión regular (⌘F)") : L("Aquí no hay texto en el que buscar"))
            .disabled(pane == nil)
    }

    /// The bottom band of a section that has nothing else to put there.
    private func findFooter(_ r: StoredResponse) -> some View {
        VStack(spacing: 0) {
            Divider().bandDivider()
            HStack(spacing: 8) {
                Spacer()
                findButton(r)
            }
            .controlSize(.small)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .chromeSurface()
        }
    }

    /// A table cell with what was found in it painted (`part`: which of the texts searched it is).
    private func foundText(_ text: String, part: Int, _ found: FindResult?) -> Text {
        guard let found, found.source.pane == .headers || found.source.pane == .cookies else { return Text(text) }
        let hits = found.hits(inPart: part)
        return hits.isEmpty ? Text(text) : Text(FoundText.marked(text, hits: hits, current: findCurrent))
    }

    /// The same for the value of a header, which says what is encoded in it and explains its dates (`HintTextView`).
    private func foundValue(_ text: String, of header: String, _ r: StoredResponse, part: Int, _ found: FindResult?) -> ValueText {
        guard let found, found.source.pane == .headers || found.source.pane == .cookies else { return ValueText(header: header, text: text, arrived: r.arrived) }
        return ValueText(header: header, text: text, arrived: r.arrived, hits: found.hits(inPart: part), current: findCurrent)
    }

    /// The search and the table row of the match the bar is on, so the list scrolls to it when either is another.
    private func currentRow(_ found: FindResult?, cellsPerRow: Int) -> [Int]? {
        guard let found, let i = findCurrent, i >= 0, i < found.hits.count else { return nil }
        return [found.id, found.hits[i].part / cellsPerRow]
    }

    /// The find keys and buttons. False when there is nothing for the key to do, so it goes on to whoever wants it.
    private func handleFind(_ command: FindCommand, _ r: StoredResponse) -> Bool {
        switch command {
        case .open:
            guard findPane(r) != nil else { return false }
            view.findOpen = true
            findFocus += 1
            return true
        case .next, .previous:
            guard view.findOpen, findPane(r) != nil else { return false }
            stepFind(forward: command == .next, r)
            return true
        case .close:
            guard view.findOpen, findPane(r) != nil else { return false }
            view.findOpen = false
            return true
        }
    }

    /// The next or the previous match, going round at the ends.
    private func stepFind(forward: Bool, _ r: StoredResponse) {
        // Not while what is typed now is still being searched: the matches on screen are the previous query's.
        guard let res = findShown(r), res.query == view.find, !res.hits.isEmpty else { return }
        let n = res.hits.count
        let from = findCurrent ?? (forward ? -1 : 0)
        let current = (from + (forward ? 1 : -1) + n) % n
        findCurrent = current
        paintFind(res, current: current)
    }

    /// The page and the PDF are painted by hand; the text views and the tables read the result as they are drawn.
    private func paintFind(_ res: FindResult?, current: Int?) {
        FindProbe.last = res.map { ($0.source.pane, $0.hits.count, current, $0.note) }
        if let res, res.source.pane == .page { pageFind.paint(id: res.id, ranges: res.ranges, current: current) } else { pageFind.clear() }
        if let res, res.source.pane == .pdf { pdfFind.paint(id: res.id, hits: res.hits, current: current) } else { pdfFind.clear() }
    }

    /// Looks for the tab's query in what the section in view shows, off the main actor. Typing waits a moment; a
    /// search made again because the text changed does not. A newer search cancels this one (`.task(id:)`).
    private func runFind(_ r: StoredResponse) async {
        guard view.findOpen, let source = findSource(r) else {
            findResult = nil; findCurrent = nil
            paintFind(nil, current: nil)
            return
        }
        let query = view.find
        if !query.text.isEmpty, findResult?.query != query {
            try? await Task.sleep(nanoseconds: 150_000_000)
            if Task.isCancelled { return }
        }
        var texts: [String] = []
        var note: String?
        var held: CodeDocument?
        switch source.pane {
        case .body:
            guard let d = doc else { return }
            held = d
            texts = [d.text as String]
        case .headersText: texts = [ResponseExport.rawHeaders(r)]
        case .headers: texts = r.headers.flatMap { [$0.name, $0.value] }
        case .cookies: texts = Self.cookies(r)
        case .timeline: texts = [r.timeline.joined(separator: "\n")]
        case .page:
            switch pageFind.phase {
            case .none, .loading: note = L("La página se está cargando…")      // searched when it is there (`epoch`)
            case .failed: note = L("No se ha podido leer el texto de la página")
            case .ready:
                if let text = await pageFind.text() {
                    texts = [text]
                    if text.allSatisfy(\.isWhitespace) { note = L("Esta página no tiene texto en el que buscar") }
                } else {
                    note = L("No se ha podido leer el texto de la página")
                }
            }
        case .pdf:
            let reading: Task<[String], Never>
            if let kept = pdfReading, kept.id == r.id {
                reading = kept.pages
            } else {
                pdfReading?.pages.cancel()
                let data = r.body
                reading = Task { await PDFText.pages(of: data) }
                pdfReading = (r.id, reading)
            }
            texts = await reading.value
            // A scan has pages and no text: said as it is, not as a search that found nothing.
            if texts.allSatisfy({ $0.allSatisfy(\.isWhitespace) }) { note = L("Este PDF no tiene texto en el que buscar") }
        }
        if Task.isCancelled { return }
        var hits: [FindHit] = [], capped = false
        var problem: FindProblem?               // said beside the field; what was painted before goes
        switch await FindMatcher.search(query, inParts: texts) {
        case .cancelled: return
        case .invalid: problem = .invalid
        case .tooSlow: problem = .tooSlow
        case .failed: problem = .failed
        case .hits(let found, let more): hits = found; capped = more
        }
        if Task.isCancelled { return }
        findSerial += 1
        let res = FindResult(source: source, document: held, query: query, id: findSerial, hits: hits, capped: capped, problem: problem, note: note)
        findResult = res
        // In the body, the first match from the top of what is in view, so typing does not jump back to the start; in
        // a PDF, the first from the page in view.
        var current: Int? = hits.isEmpty ? nil : 0
        if source.pane == .body, !hits.isEmpty {
            let top = folds.topOffset
            current = hits.firstIndex { $0.range.location >= top } ?? 0
        } else if source.pane == .pdf, !hits.isEmpty {
            let page = pdfFind.pageIndex
            current = hits.firstIndex { $0.part >= page } ?? 0
        }
        findCurrent = current
        paintFind(res, current: current)
    }

    private func copyText(_ r: StoredResponse) -> String {
        // What is shown of a body too big to show is cut: the whole body instead. A filter's result is read from the
        // whole body, so it is copied as shown.
        if BodyFormatter.isCut(r) && !filterActive { return r.decodedText() }
        if shownKey == renderKey(r), case .text(let t) = shown, !t.isEmpty { return t }
        return r.decodedText()
    }

    private func exportMenu(_ r: StoredResponse) -> some View {
        Menu {
            Button("Guardar cuerpo tal cual…") { ResponseExport.saveBody(r) }
            Button("Guardar cuerpo formateado…") { ResponseExport.saveFormatted(r) }
            Divider()
            Button("Exportar depuración HTTP…") { ResponseExport.saveHTTPDebug(r) }
            Button("Exportar como HAR…") { ResponseExport.saveHAR(r) }
            Divider()
            Button("Copiar cuerpo original") { ResponseExport.copy(r.decodedText()) }
            Button("Copiar depuración HTTP") { ResponseExport.copy(ResponseExport.httpDebug(r)) }
        } label: {
            Label("Exportar", systemImage: "square.and.arrow.up")
        }
        .menuStyle(.button).surfaceMenu(.pullDown).fixedSize()
        .help("Guardar o exportar la respuesta")
    }
}

// MARK: - Environments

/// A sheet that can be resized by its edges like any window. SwiftUI's `.sheet` has no edge to pull, so this
/// presents an AppKit sheet (a resizable `NSWindow` hosting the content) on the window the view is in.
/// The size is remembered under `sizeKey`.
struct ResizableSheet<SheetContent: View>: NSViewRepresentable {
    var isPresented: Bool
    var sizeKey: String
    var defaultSize = NSSize(width: 760, height: 480)
    var minSize = NSSize(width: 620, height: 380)
    @ViewBuilder var content: () -> SheetContent

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let c = context.coordinator
        let root = AnyView(content())
        let wanted = isPresented
        let key = sizeKey, initial = defaultSize, smallest = minSize
        // After the update pass: the view may not be in its window yet, and showing a sheet re-enters SwiftUI.
        DispatchQueue.main.async { [weak view] in
            if wanted { c.present(root, on: view?.window, sizeKey: key, defaultSize: initial, minSize: smallest) } else { c.dismiss() }
        }
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) { coordinator.dismiss() }

    @MainActor
    final class Coordinator {
        private var sheet: NSWindow?
        private var host: NSHostingController<AnyView>?
        private var sizeKey = ""

        func present(_ root: AnyView, on parent: NSWindow?, sizeKey: String, defaultSize: NSSize, minSize: NSSize) {
            if let h = host { h.rootView = AnyView(root.appChrome()); return }
            guard let parent = parent else { return }
            let h = NSHostingController(rootView: AnyView(root.appChrome()))
            h.sizingOptions = []                      // the window decides the size, not the content
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: defaultSize), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
            w.contentViewController = h
            w.isReleasedWhenClosed = false
            w.contentMinSize = minSize
            var size = defaultSize
            if let saved = UserDefaults.standard.string(forKey: sizeKey) {
                let p = NSSizeFromString(saved)
                if p.width >= minSize.width, p.height >= minSize.height { size = p }
            }
            if let screen = parent.screen?.visibleFrame.size {
                size = NSSize(width: min(size.width, screen.width - 40), height: min(size.height, screen.height - 60))
            }
            w.setContentSize(size)
            self.sizeKey = sizeKey
            sheet = w; host = h
            parent.beginSheet(w)
        }

        func dismiss() {
            guard let w = sheet else { return }
            if let size = w.contentView?.frame.size { UserDefaults.standard.set(NSStringFromSize(size), forKey: sizeKey) }
            sheet = nil; host = nil
            if let p = w.sheetParent { p.endSheet(w) } else { w.orderOut(nil) }
        }
    }
}

struct EnvironmentEditor: View {
    @Environment(AppModel.self) var model
    @Environment(\.liquidGlass) private var liquidGlass
    let collectionID: String
    let onClose: () -> Void
    @State private var selected: Int = -1      // -1 = base
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        let c = model.collectionBinding(collectionID)
        let subs = c.wrappedValue.environments?.subEnvironments ?? []
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    List(selection: Binding(get: { selected }, set: { if let v = $0 { select(v) } })) {
                        Label { Text(L("Entorno base")) } icon: { Image(systemName: "globe").foregroundStyle(Color.paletteIcon) }
                            .neutralRow(selected: selected == -1).tag(-1)
                        Section("Entornos") {
                            ForEach(EnvRow.rows(subs)) { row in
                                let i = row.index, e = row.env
                                HStack {
                                    Circle().fill(e.color.flatMap { Color(hex: $0) } ?? .secondary.opacity(0.4)).frame(width: 8, height: 8)
                                    Text(e.name)
                                    Spacer(minLength: 0)
                                }
                                .neutralRow(selected: selected == i).tag(i)
                            }
                        }
                    }
                    .listStyle(.sidebar)
                    HStack {
                        Button { addSub() } label: { Image(systemName: "plus") }.iconControl(L("Añadir"))
                        Button { removeSub() } label: { Image(systemName: "minus") }.iconControl(L("Quitar")).disabled(selected < 0)
                        Spacer(minLength: 0)
                        Button("Duplicar") { duplicateSub() }.disabled(selected < 0)
                    }
                    .controlSize(.small).padding(8)
                }
                .frame(width: 220)
                .glassPanel(padding: 0).padding(liquidGlass ? 8 : 0)
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    if selected >= 0, selected < subs.count {
                        HStack {
                            TextField("Nombre", text: Binding(get: { subs[selected].name }, set: { v in mutateSub { $0.name = v } }))
                                .textFieldStyle(.roundedBorder)
                            ColorPicker("", selection: Binding(get: { subs[selected].color.flatMap { Color(hex: $0) } ?? .gray },
                                                               set: { col in mutateSub { $0.color = col.hex } }))
                                .labelsHidden()
                        }
                    } else {
                        Text("El entorno base se aplica siempre; el entorno activo lo sobrescribe.").font(.caption).foregroundStyle(.secondary)
                    }
                    CodeTextView(text: Binding(get: { text }, set: { t in text = t; commit(t) }), highlightTemplates: true, json: true)
                    SecretKeysBar(keys: envData(selected).topLevelKeys, marked: Binding(
                        get: { selected < 0 ? c.wrappedValue.environments?.confidentialKeys : subs[safe: selected]?.confidentialKeys },
                        set: { keys in
                            if selected < 0 {
                                model.updateCollection(collectionID) { f in var e = f.environments ?? Environments(); e.confidentialKeys = keys; f.environments = e }
                            } else { mutateSub { $0.confidentialKeys = keys } }
                        }))
                    if let e = error { Text(e).font(.caption).foregroundStyle(.red) }
                    else { Text("JSON. Úsalas como {{ _.nombre }} en URL, cabeceras, cuerpo y autenticación.").font(.caption).foregroundStyle(.secondary) }
                }
                .padding(12)
            }
            Divider()
            HStack {
                Spacer()
                Button("Listo", action: onClose).primaryAction()
            }
            .padding(10)
        }
        .frame(minWidth: 620, maxWidth: .infinity, minHeight: 380, maxHeight: .infinity)
        .glassSheet()
        .onAppear { select(-1) }
    }

    private func envData(_ i: Int) -> JSONValue {
        let e = model.docs.first { $0.id == collectionID }?.file.environments
        if i < 0 { return e?.data ?? .object([]) }
        return e?.subEnvironments?[safe: i]?.data ?? .object([])
    }

    private func select(_ i: Int) { selected = i; text = envData(i).prettyJSON(); error = nil }

    private func commit(_ t: String) {
        do {
            let v = try OrderedJSON.parse(t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}" : t)
            guard case .object = v else { error = L("Debe ser un objeto JSON { }"); return }
            error = nil
            model.updateCollection(collectionID) { f in
                var e = f.environments ?? Environments()
                if selected < 0 { e.data = v }
                else if var subs = e.subEnvironments, selected < subs.count { subs[selected].data = v; e.subEnvironments = subs }
                f.environments = e
            }
        } catch { self.error = error.localizedDescription }
    }

    private func mutateSub(_ body: @escaping (inout SubEnvironment) -> Void) {
        let i = selected
        model.updateCollection(collectionID) { f in
            var e = f.environments ?? Environments()
            if var subs = e.subEnvironments, i >= 0, i < subs.count { body(&subs[i]); e.subEnvironments = subs }
            f.environments = e
        }
    }

    private func addSub() {
        model.updateCollection(collectionID) { f in
            var e = f.environments ?? Environments()
            var m = Meta.new("env"); m.sortKey = Num(Date().timeIntervalSince1970 * 1000)
            e.subEnvironments = (e.subEnvironments ?? []) + [SubEnvironment(name: L("Nuevo entorno"), meta: m, data: .object([]))]
            f.environments = e
        }
        select((model.docs.first { $0.id == collectionID }?.file.environments?.subEnvironments?.count ?? 1) - 1)
    }

    private func duplicateSub() {
        let i = selected
        model.updateCollection(collectionID) { f in
            var e = f.environments ?? Environments()
            guard var subs = e.subEnvironments, i >= 0, i < subs.count else { return }
            var copy = subs[i]; copy.name += L(" (copia)"); copy.meta = Meta.new("env")
            subs.insert(copy, at: i + 1); e.subEnvironments = subs; f.environments = e
        }
        select(i + 1)
    }

    private func removeSub() {
        let i = selected
        model.updateCollection(collectionID) { f in
            var e = f.environments ?? Environments()
            guard var subs = e.subEnvironments, i >= 0, i < subs.count else { return }
            subs.remove(at: i); e.subEnvironments = subs.isEmpty ? nil : subs; f.environments = e
        }
        select(-1)
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { (i >= 0 && i < count) ? self[i] : nil }
}

extension Color {
    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self = Color(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }
    var hex: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .gray
        return String(format: "#%02x%02x%02x", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
}

// MARK: - Cookies

struct CookieEditor: View {
    @Environment(AppModel.self) var model
    let collectionID: String
    let onClose: () -> Void
    @State private var newKey = ""
    @State private var newValue = ""
    @State private var newDomain = ""

    var body: some View {
        let cookies = model.docs.first { $0.id == collectionID }?.file.cookieJar?.cookies ?? []
        VStack(alignment: .leading, spacing: 10) {
            Text("Cookies de la colección").font(.headline)
            Table(cookies) {
                TableColumn("Dominio") { c in Text(c.domain ?? "") }
                TableColumn("Nombre") { c in Text(c.key).font(MonoFont.ui()) }
                TableColumn("Valor") { c in Text(c.value).font(MonoFont.ui()).lineLimit(1).textSelection(.enabled) }
                TableColumn("Caduca") { c in Text(c.expiryDate.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? L("Sesión")) }
                TableColumn("") { c in
                    Button { remove(c) } label: { Image(systemName: "trash") }.controlSize(.small).iconControl(L("Eliminar"))
                }
                .width(30)
            }
            HStack {
                TextField("dominio", text: $newDomain).frame(width: 160)
                TextField("nombre", text: $newKey).frame(width: 140)
                TextField("valor", text: $newValue)
                Button("Añadir") {
                    var c = Cookie(key: newKey, value: newValue)
                    c.domain = newDomain; c.path = "/"; c.expires = .string("Infinity"); c.hostOnly = false
                    model.updateCollection(collectionID) { f in
                        var j = f.cookieJar ?? CookieJar(); j.cookies = CookieMatcher.merge(j.cookies ?? [], with: [c]); f.cookieJar = j
                    }
                    newKey = ""; newValue = ""
                }
                .disabled(newKey.isEmpty || newDomain.isEmpty)
            }
            .textFieldStyle(.roundedBorder)
            HStack {
                Button("Borrar todas", role: .destructive) {
                    model.updateCollection(collectionID) { f in var j = f.cookieJar ?? CookieJar(); j.cookies = []; f.cookieJar = j }
                }
                .disabled(cookies.isEmpty)
                Spacer()
                Button("Listo", action: onClose).primaryAction()
            }
        }
        .padding(16)
        .frame(width: 760, height: 420)
    }

    private func remove(_ c: Cookie) {
        model.updateCollection(collectionID) { f in
            var j = f.cookieJar ?? CookieJar(); j.cookies?.removeAll { $0 == c }; f.cookieJar = j
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @Environment(AppModel.self) var model
    let onClose: (() -> Void)?
    /// Tab shown when the window opens (`--ui-demo settings <tab>` sets it for a picture).
    @MainActor static var initialTab = "general"
    @State private var tab = SettingsView.initialTab
    @State private var generalHeight: CGFloat?

    /// General's own height as drawn now: its rows laid out off screen at the window's width.
    private func measureGeneral() -> CGFloat? {
        let probe = NSHostingView(rootView: GeneralSettings(bare: true).environment(model).frame(width: 680))
        let h = probe.fittingSize.height
        return h > 0 ? h.rounded(.up) : nil
    }

    var body: some View {
        TabView(selection: $tab) {
            Tab("General", systemImage: "gearshape", value: "general") { GeneralSettings() }
            Tab("Apariencia", systemImage: "paintbrush", value: "appearance") { AppearanceSettings() }
            Tab("Red", systemImage: "network", value: "network") { NetworkSettings() }
            Tab("Historial", systemImage: "clock.arrow.circlepath", value: "history") { HistorySettings() }
            Tab("MCP", systemImage: "sparkles", value: "mcp") { MCPSettings(mcp: model.mcp) }
        }
        .frame(width: 680)
        // The window keeps General's height on every tab: a longer page (Appearance) scrolls inside it.
        .environment(\.settingsPageCap, generalHeight)
        .onAppear { generalHeight = measureGeneral() }
        // Test aid (`--ui-demo settings-scroll:…`): switch tabs from outside.
        .onReceive(NotificationCenter.default.publisher(for: SettingsDemo.showTab)) { n in
            if let t = n.object as? String { tab = t }
        }
    }
}

/// Test aids for the Settings pages (`--ui-demo settings-scroll:…`): switch the tab, scroll the page, and what the
/// page's scroll view last reported. Nothing here is used outside that test.
@MainActor
enum SettingsDemo {
    static let showTab = Notification.Name("vola.settingsDemo.showTab")
    /// Object: "top" or "bottom".
    static let scroll = Notification.Name("vola.settingsDemo.scroll")
    /// Content height, visible height and offset of the shown page's scroll view, and the height the page may
    /// take so its window fits the screen.
    static var geometry: (content: CGFloat, visible: CGFloat, offset: CGFloat) = (0, 0, 0)
    static var screenLimit: CGFloat?
    /// Pretends the screen leaves only this much height for the page (a small screen on a large one).
    static var screenLimitOverride: CGFloat?
}

/// Makes the Settings window as tall as the page shown, as far as the screen it is on allows (its visible height
/// minus the window's title bar and toolbar), keeping the window's top edge where it is. Runs when a page appears
/// (opening, another tab), when the page's height changes and when the window changes screen. SwiftUI sizes the
/// window before the page has been measured and does not follow the measurement, so this is done here, with public
/// AppKit API on the hosting window (`frame`, `contentLayoutRect`, `screen`, `setFrame`).
private struct SettingsWindowFit: NSViewRepresentable {
    /// The page's content height; 0 until it has been measured.
    let pageHeight: CGFloat
    let minHeight: CGFloat

    func makeNSView(context: Context) -> FitView { FitView() }
    func updateNSView(_ v: FitView, context: Context) { v.want(pageHeight, min: minHeight) }

    final class FitView: NSView {
        private var page: CGFloat = 0
        private var minHeight: CGFloat = 0
        private var observer: NSObjectProtocol?
        /// The first fit of a page (opening, another tab) is not animated; later changes of its height are.
        private var fitted = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func want(_ height: CGFloat, min: CGFloat) {
            guard abs(height - page) > 0.5 || min != minHeight else { return }
            page = height; minHeight = min
            scheduleFit()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let o = observer { NotificationCenter.default.removeObserver(o); observer = nil }
            guard let w = window else { return }
            observer = NotificationCenter.default.addObserver(forName: NSWindow.didChangeScreenNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleFit() }
            }
            scheduleFit()
        }

        /// After the current layout pass, never inside it.
        private func scheduleFit() { DispatchQueue.main.async { [weak self] in self?.fit() } }

        private func fit() {
            guard page > 0, let w = window, let screen = w.screen ?? NSScreen.main else { return }
            let visible = screen.visibleFrame
            let chrome = max(0, w.frame.height - w.contentLayoutRect.height)
            var limit = visible.height - chrome
            if uiDemo != nil { limit = SettingsDemo.screenLimitOverride ?? limit; SettingsDemo.screenLimit = limit }
            let target = max(Swift.min(page, minHeight), Swift.min(page, limit)).rounded()
            let animate = fitted && w.isVisible && uiDemo == nil
            fitted = true
            guard abs(w.contentLayoutRect.height - target) > 0.5 else { return }
            var f = w.frame
            let height = target + chrome
            f.origin.y += f.height - height          // the top edge stays put
            f.size.height = height
            if f.minY < visible.minY { f.origin.y = visible.minY }
            if f.maxY > visible.maxY { f.origin.y = visible.maxY - f.height }
            w.setFrame(f, display: true, animate: animate)
        }
    }
}

/// One setting: its name, one sentence on what it does, and the control; optionally more content under them (`below`,
/// e.g. the encryption key). The row owns its vertical padding, around everything it shows, so whatever sits under the
/// control keeps the same distance from the divider as any other row.
struct SettingRow<Control: View, Below: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder var control: () -> Control
    @ViewBuilder var below: () -> Below

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.body.weight(.medium))
                    if let d = detail, !d.isEmpty {
                        Text(d).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 12)
                control().labelsHidden().fixedSize()
            }
            below()
        }
        .padding(.vertical, 10)
    }
}

extension SettingRow where Below == EmptyView {
    init(title: String, detail: String? = nil, @ViewBuilder control: @escaping () -> Control) {
        self.init(title: title, detail: detail, control: control, below: { EmptyView() })
    }
}

/// A titled card of setting rows, separated by hairlines.
struct SettingCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary).padding(.leading, 4)
            VStack(spacing: 0) {
                _VariadicView.Tree(Rows()) { content() }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 2)
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator.opacity(0.6)))
        }
    }

    private struct Rows: _VariadicView_MultiViewRoot {
        func body(children: _VariadicView.Children) -> some View {
            ForEach(children) { child in
                child
                if child.id != children.last?.id { Divider() }
            }
        }
    }
}

/// Where the open requests go, chosen from two small pictures of the window (a picture says it faster than a sentence).
struct TabLayoutPicker: View {
    @Binding var vertical: Bool

    var body: some View {
        HStack(spacing: 28) {
            option(false, L("Arriba"), L("En una fila sobre la petición"))
            option(true, L("Al lado"), L("En una columna junto a la barra lateral"))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
    }

    private func option(_ value: Bool, _ title: String, _ detail: String) -> some View {
        let selected = vertical == value
        return Button { vertical = value } label: {
            VStack(spacing: 6) {
                WindowSketch(verticalTabs: value)
                    .frame(width: 176, height: 116)
                    .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(selected ? Color.primary : .clear, lineWidth: 2).padding(-4))
                    .padding(4)
                Text(title).font(.body.weight(selected ? .semibold : .regular))
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// A window in miniature: sidebar on the left, the tabs drawn darker where they will sit.
    fileprivate struct WindowSketch: View {
        let verticalTabs: Bool

        var body: some View {
            let bar = Color.primary.opacity(0.16)
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 3) {
                        ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0).frame(width: 5, height: 5) }
                    }
                    .padding(.bottom, 4)
                    ForEach(0..<4, id: \.self) { _ in RoundedRectangle(cornerRadius: 2).fill(bar).frame(height: 6) }
                    Spacer(minLength: 0)
                }
                .padding(8)
                .frame(width: 50)
                if verticalTabs {
                    VStack(spacing: 4) {
                        ForEach(0..<3, id: \.self) { i in
                            RoundedRectangle(cornerRadius: 3).fill(Color.paletteTint.opacity(i == 0 ? 1 : 0.4)).frame(height: 9)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 8).padding(.trailing, 6)
                    .frame(width: 36)
                }
                VStack(alignment: .leading, spacing: 6) {
                    if !verticalTabs {
                        HStack(spacing: 4) {
                            ForEach(0..<3, id: \.self) { i in
                                Capsule().fill(Color.paletteTint.opacity(i == 0 ? 1 : 0.4)).frame(width: 26, height: 9)
                            }
                        }
                    }
                    RoundedRectangle(cornerRadius: 2).fill(bar).frame(height: 7)
                    RoundedRectangle(cornerRadius: 2).fill(bar.opacity(0.6)).frame(width: 60, height: 5)
                    Spacer(minLength: 0)
                }
                .padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                .padding([.vertical, .trailing], 4)
            }
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

/// Light, dark or whatever the system uses. Stored in the defaults; applied to the whole app at once.
enum AppTheme: String, CaseIterable {
    case system, light, dark
    static let key = "appTheme"

    static var current: AppTheme { AppTheme(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system }

    @MainActor
    static func apply(_ theme: AppTheme = current) {
        switch theme {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

/// The theme chosen from three small pictures of the window, like the tab layout.
struct ThemePicker: View {
    @AppStorage(AppTheme.key) private var theme = AppTheme.system.rawValue

    var body: some View {
        HStack(spacing: 22) {
            option(.system, L("Como el sistema"), L("Cambia con macOS"))
            option(.light, L("Claro"), L("Siempre claro"))
            option(.dark, L("Oscuro"), L("Siempre oscuro"))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
    }

    private func option(_ value: AppTheme, _ title: String, _ detail: String) -> some View {
        let selected = theme == value.rawValue
        return Button { theme = value.rawValue; AppTheme.apply(value) } label: {
            VStack(spacing: 6) {
                sketch(value)
                    .frame(width: 150, height: 99)
                    .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(selected ? Color.primary : .clear, lineWidth: 2).padding(-4))
                    .padding(4)
                Text(title).font(.body.weight(selected ? .semibold : .regular))
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private func sketch(_ value: AppTheme) -> some View {
        switch value {
        case .light: tinted(.light)
        case .dark: tinted(.dark)
        case .system:
            // Half and half, cut on the diagonal.
            ZStack {
                tinted(.light)
                tinted(.dark).mask(alignment: .topLeading) {
                    GeometryReader { g in
                        Path { p in
                            p.move(to: CGPoint(x: g.size.width, y: 0))
                            p.addLine(to: CGPoint(x: g.size.width, y: g.size.height))
                            p.addLine(to: CGPoint(x: 0, y: g.size.height))
                            p.closeSubpath()
                        }
                    }
                }
            }
        }
    }

    private func tinted(_ scheme: ColorScheme) -> some View {
        TabLayoutPicker.WindowSketch(verticalTabs: false)
            .background(scheme == .dark ? Color(white: 0.13) : Color(white: 0.93), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12)))
            .environment(\.colorScheme, scheme)
    }
}

extension EnvironmentValues {
    /// The tallest a Settings page asks its window to be: General's own height (nil until measured).
    @Entry var settingsPageCap: CGFloat? = nil
}

/// One Settings tab. Every page is inside a vertical scroll view, so all of it can be reached however short the
/// window is (a small screen, or the window made shorter by hand). With room, the window takes the height of the
/// page and nothing scrolls (`SettingsWindowFit`); it never gets taller than the page, nor taller than the screen,
/// and can be made as short as `minHeight`.
private struct SettingsPage<Content: View>: View {
    /// The shortest a page gets (unless its content is shorter still).
    static var minHeight: CGFloat { 240 }
    @ViewBuilder var content: () -> Content
    @State private var contentHeight: CGFloat = 0
    @State private var position = ScrollPosition(edge: .top)
    @Environment(\.settingsPageCap) private var cap
    /// The height the page asks its window for: General's (`settingsPageCap`) on every tab, so the window does not
    /// change size between them: a longer page scrolls, a shorter one leaves room under it. A page within a few
    /// points of it (General itself, measured apart) takes its own height, so it never scrolls by a hair.
    private var wanted: CGFloat {
        guard let cap, cap > Self.minHeight else { return contentHeight }
        return abs(contentHeight - cap) <= 6 ? contentHeight : cap
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) { content() }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollPosition($position)
        // Until the content has been measured the scroll view keeps its own sizing.
        .frame(minHeight: contentHeight > 0 ? min(contentHeight, Self.minHeight) : nil,
               idealHeight: contentHeight > 0 ? wanted : nil,
               maxHeight: contentHeight > 0 ? wanted : nil)
        .background(Color(nsColor: .textBackgroundColor))
        .background(SettingsWindowFit(pageHeight: contentHeight > 0 ? wanted : 0, minHeight: Self.minHeight))
        .onScrollGeometryChange(for: [CGFloat].self) { g in
            [g.contentSize.height, g.containerSize.height, g.contentOffset.y + g.contentInsets.top]
        } action: { _, v in
            if uiDemo != nil { SettingsDemo.geometry = (v[0], v[1], v[2]) }
        }
        .onReceive(NotificationCenter.default.publisher(for: SettingsDemo.scroll)) { n in
            position.scrollTo(edge: (n.object as? String) == "bottom" ? .bottom : .top)
        }
    }
}

private extension View {
    func settingsField(width: CGFloat = 90) -> some View {
        textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: width)
    }
}

struct GeneralSettings: View {
    @Environment(AppModel.self) var model

    /// The sheets open in the main window, so the Settings window steps aside first.
    private func inMainWindow(_ name: Notification.Name) {
        let settings = NSApp.windows.filter { $0.identifier?.rawValue.contains("Settings") ?? false }
        settings.forEach { $0.close() }
        NSApp.windows.first { $0.isVisible && $0.canBecomeMain && !settings.contains($0) }?.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { NotificationCenter.default.post(name: name, object: nil) }
    }

    /// Without the page's scroll view: laid out off screen to measure General's own height (`SettingsView`).
    var bare = false

    var body: some View {
        if bare {
            VStack(alignment: .leading, spacing: 18) { rows }.padding(20).frame(maxWidth: .infinity, alignment: .topLeading)
        } else {
            SettingsPage { rows }
        }
    }

    @ViewBuilder
    private var rows: some View {
            SettingCard(title: L("Colecciones")) {
                SettingRow(title: L("Importar y exportar"),
                           detail: L("Trae colecciones de Vola, Insomnia, Postman, Hoppscotch o RapidAPI, especificaciones OpenAPI y Swagger, comandos cURL, archivos HAR y servicios WSDL; exporta a Vola, Insomnia o Postman. También en el menú Archivo.")) {
                    HStack(spacing: 6) {
                        Button("Importar…") { inMainWindow(.volaImportFile) }
                        Button("Exportar…") { inMainWindow(.volaExportAll) }
                    }
                }
            }
            SettingCard(title: L("Datos")) {
                SettingRow(title: L("Guardar los secretos fuera de los archivos"),
                           detail: L("Activado (trabajo en equipo): contraseñas, tokens, variables secretas y cookies se guardan cifrados en la carpeta .secrets de la carpeta de datos, que git ignora; los archivos de las colecciones no los llevan. Desactivado (uso personal): cada archivo lleva sus secretos, cifrados con tu clave.")) {
                    Toggle("", isOn: Binding(get: { model.settings.separateSecrets }, set: { model.setSeparateSecrets($0) }))
                        .toggleStyle(.switch).labelsHidden()
                }
                SecretKeyRow()
                SettingRow(title: L("Carpeta de datos"), detail: model.settings.dataFolder ?? "—") {
                    Button("Cambiar…") {
                        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
                        if p.runModal() == .OK, let u = p.url {
                            model.flushSaves()
                            model.settings.dataFolder = u.path; model.saveSettings()
                            model.selectedCollectionID = nil; model.openTabs = []; model.selection = nil
                            model.load(folder: u)
                        }
                    }
                }
            }
            UpdateSettingsCard()
            Text("Sin telemetría, sin cuentas y sin servicios en la nube: la app se conecta a las URL de tus peticiones y, si lo permites, a GitHub para buscar una versión nueva. El historial de respuestas se guarda aparte, fuera de la carpeta de datos.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
    }
}

/// Updates: Sparkle's two settings (`AppUpdater`), or why updates are off in this copy or this run.
struct UpdateSettingsCard: View {
    private var updater: AppUpdater { AppUpdater.shared }

    var body: some View {
        SettingCard(title: L("Actualizaciones")) {
            SettingRow(title: L("Buscar actualizaciones automáticamente"),
                       detail: updater.offExplanation ?? L("Una vez al día Vola pregunta a GitHub, donde se publica, si hay una versión nueva. GitHub ve tu dirección IP y la petición lleva la versión de Vola y tu idioma, nada más. También en Vola › Buscar actualizaciones…")) {
                Toggle("", isOn: Binding(get: { updater.automaticChecks }, set: { v in updater.setAutomaticChecks(v) }))
                    .toggleStyle(.switch).labelsHidden()
                    .disabled(updater.off != nil)
            }
            SettingRow(title: L("Descargar e instalar automáticamente"),
                       detail: L("La versión nueva se descarga en segundo plano y se instala al salir de Vola.")) {
                Toggle("", isOn: Binding(get: { updater.automaticDownloads }, set: { v in updater.setAutomaticDownloads(v) }))
                    .toggleStyle(.switch).labelsHidden()
                    .disabled(updater.off != nil || !updater.automaticChecks || !updater.allowsAutomaticDownloads)
            }
        }
    }
}

/// The key that encrypts the secrets: hidden until "Show", copied, replaced by one typed (another Mac's) or by a new
/// random one. Hidden again whenever the view goes away or a window closes, so Settings always opens with it hidden;
/// copying and changing it work either way (while hidden, the edit field masks what is typed or pasted).
struct SecretKeyRow: View {
    @Environment(AppModel.self) var model
    @State private var current = ""
    @State private var draft = ""
    @State private var editing = false
    @State private var shown = false
    @State private var error: String?
    /// Test aid (`--ui-demo settings:general:shown|edit`): start revealed or editing. Read-only model only (demo key).
    @MainActor static var demoShown = false
    @MainActor static var demoEditing = false

    var body: some View {
        SettingRow(title: L("Clave de cifrado"),
                   detail: L("Cifra los secretos guardados en disco. Para abrirlos en otro Mac, pon allí esta misma clave. Si la pierdes, los secretos cifrados con ella no se pueden recuperar.")) {
            HStack(spacing: 6) {
                Button(shown ? L("Ocultar") : L("Mostrar")) { shown.toggle() }
                    .accessibilityLabel(shown ? L("Ocultar la clave de cifrado") : L("Mostrar la clave de cifrado"))
                Button("Copiar") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(current, forType: .string) }
                Button("Cambiar…") { draft = current; error = nil; editing = true }
            }
        } below: {
            if editing {
                HStack(spacing: 6) {
                    Group {
                        if shown { TextField("Clave", text: $draft) } else { SecureField("Clave", text: $draft) }
                    }
                    .textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced))
                    .onSubmit(save)
                    Button("Generar otra") { draft = SecretKey.generate() }
                    Button("Cancelar") { editing = false; error = nil }
                    Button("Guardar", action: save).primaryAction().disabled(draft == current)
                }
                Text(error ?? SecretKey.problem(draft) ?? L("Al guardar, los secretos de este Mac se vuelven a cifrar con la clave nueva, y se abren los que otro Mac haya cifrado con ella."))
                    .font(.caption).foregroundStyle(error != nil || SecretKey.problem(draft) != nil ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(verbatim: shown ? current : SecretKey.masked(current))
                    .font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityLabel(shown ? current : L("Clave de cifrado oculta"))
            }
        }
        .onAppear {
            current = SecretKey.forSettings(readOnly: model.readOnly)
            shown = model.readOnly && Self.demoShown
            if model.readOnly && Self.demoEditing { draft = current; editing = true }
        }
        .onDisappear { shown = false }
        // Whether SwiftUI keeps this view alive while the Settings window is closed is not ours to decide: any window
        // that closes hides the key again (at worst one click more to show it).
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in shown = false }
    }

    private func save() {
        if let e = model.setSecretKey(draft) { error = e; return }
        current = SecretKey.forSettings(readOnly: model.readOnly); editing = false; error = nil
    }
}

struct AppearanceSettings: View {
    @Environment(AppModel.self) var model
    @State private var language = AppLanguage.current
    @State private var languageChanged = false
    @AppStorage(MonoFont.familyKey) private var monoFamily = ""
    @AppStorage(MonoFont.faceKey) private var monoFace = ""
    @AppStorage(MonoFont.sizeKey) private var monoSize = MonoFont.defaultSize

    var body: some View {
        SettingsPage {
            SettingCard(title: L("Interfaz")) {
                SettingRow(title: L("Idioma"),
                           detail: L("El idioma de los menús y los textos. Se aplica al volver a abrir Vola.")) {
                    HStack {
                        if languageChanged { Button("Reiniciar ahora") { AppLanguage.relaunch(model) } }
                        Picker("Idioma", selection: Binding(get: { language }, set: { v in
                            language = v; v.apply(); languageChanged = true
                        })) {
                            Text("Como el sistema").tag(AppLanguage.system)
                            Text("Español").tag(AppLanguage.es)
                            Text("Català").tag(AppLanguage.ca)
                            Text("English").tag(AppLanguage.en)
                        }.valuePopUp()
                    }
                }
            }
            SettingCard(title: L("Tema")) {
                ThemePicker()
            }
            SettingCard(title: L("Liquid Glass")) {
                SettingRow(title: L("Paneles de cristal"), detail: L("Dibuja la barra lateral, las bandas de la petición y de la respuesta y la columna de pestañas como paneles de cristal flotantes, con botones translúcidos.")) {
                    Toggle("", isOn: model.settingBinding(\.liquidGlass)).toggleStyle(.switch).labelsHidden()
                }
            }
            SettingCard(title: L("Pestañas")) {
                TabLayoutPicker(vertical: model.settingBinding(\.verticalTabs))
            }
            SettingCard(title: L("Barra lateral")) {
                SettingRow(title: L("Densidad"),
                           detail: L("Lo juntas que la barra lateral muestra las colecciones, carpetas y peticiones. Amplia sigue el tamaño de la barra lateral del sistema; Media usa sus filas pequeñas; Compacta es la que muestra más. También en Visualización › Densidad de la barra lateral.")) {
                    SegmentedPicker(selection: Binding(get: { SidebarDensity(setting: model.settings.sidebarDensity) },
                                                       set: { model.settingBinding(\.sidebarDensity).wrappedValue = $0.rawValue }),
                                    options: SidebarDensity.allCases.map { ($0, $0.title) })
                }
                SettingRow(title: L("Barra lateral translúcida"), detail: L("Deja ver el escritorio, difuminado, detrás de la barra lateral. Solo con la ventana activa.")) {
                    Toggle("", isOn: model.settingBinding(\.translucentSidebar)).toggleStyle(.switch).labelsHidden()
                }
            }
            SettingCard(title: L("Código")) {
                SettingRow(title: L("Fuente del código"),
                           detail: L("La letra de los campos, el editor del cuerpo, la URL resuelta, la respuesta, las cabeceras y las cookies.")) {
                    CodeFontFamilyPopUp(family: Binding(get: { MonoFont.normalized(family: monoFamily, face: "").family }, set: { f in
                        // The new family's face nearest to the one in use (same italic, nearest weight).
                        let old = MonoFont.normalized(family: monoFamily, face: monoFace)
                        monoFace = MonoFont.closestFace(old.face, from: old.family, in: f)
                        monoFamily = f
                    }))
                }
                SettingRow(title: L("Estilo"),
                           detail: L("Las variantes de la fuente que hay instaladas: grosor y cursiva.")) {
                    let current = MonoFont.normalized(family: monoFamily, face: monoFace)
                    CodeFontFacePopUp(family: current.family, face: Binding(get: { current.face }, set: { monoFace = $0 }))
                }
                SettingRow(title: L("Tamaño de la fuente"),
                           detail: L("De 9 a 24 pt. El tamaño habitual es 13 pt.")) {
                    HStack(spacing: 8) {
                        Text("\(Int(MonoFont.size)) pt").monospacedDigit().foregroundStyle(.secondary)
                        Stepper("", value: Binding(get: { MonoFont.sizeRange.contains(monoSize) ? monoSize : MonoFont.defaultSize }, set: { monoSize = $0 }),
                                in: MonoFont.sizeRange, step: 1)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "GET {{ _.base_url }}/orders?$top=10").font(MonoFont.ui())
                    Text(verbatim: "{ \"id\": 42, \"status\": \"shipped\" }").font(MonoFont.ui(-1)).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 12)
                .id(monoFamily + "|" + monoFace + "|" + String(monoSize))
            }
        }
    }
}

/// A pop-up button of AppKit (not a pull-down menu): the menu opens over the chosen item, which is ticked, also when
/// nothing is stored and the default applies. Items are `(id, title)`; an id of `separator` draws a separator.
/// SwiftUI's own `Picker` draws its control itself on macOS 26 (there is no NSPopUpButton to set the selected item
/// of), so these two keep AppKit's.
struct ValuePopUp: NSViewRepresentable {
    struct Item: Equatable { var id: String; var title: String; var font: NSFont? = nil }
    static let separator = "\u{1}separator"
    let items: [Item]
    @Binding var selection: String
    let identifier: String
    var help: String? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let b = NSPopUpButton(frame: .zero, pullsDown: false)
        b.identifier = NSUserInterfaceItemIdentifier(identifier)
        b.target = context.coordinator
        b.action = #selector(Coordinator.picked(_:))
        b.setContentHuggingPriority(.required, for: .horizontal)
        return b
    }

    func updateNSView(_ b: NSPopUpButton, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.shown != items {
            context.coordinator.shown = items
            b.removeAllItems()
            for it in items {
                if it.id == Self.separator { b.menu?.addItem(.separator()); continue }
                let m = NSMenuItem(title: it.title, action: nil, keyEquivalent: "")
                m.representedObject = it.id
                if let f = it.font { m.attributedTitle = NSAttributedString(string: it.title, attributes: [.font: f]) }
                b.menu?.addItem(m)
            }
        }
        // The chosen item, or the first one when the value names none (it is the default).
        let index = b.itemArray.firstIndex { ($0.representedObject as? String) == selection } ?? b.itemArray.firstIndex { $0.representedObject != nil } ?? 0
        if b.indexOfSelectedItem != index { b.selectItem(at: index) }
        b.isEnabled = items.filter { $0.id != Self.separator }.count > 1
        b.toolTip = help
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context) -> CGSize? { nsView.intrinsicContentSize }

    @MainActor final class Coordinator: NSObject {
        var parent: ValuePopUp
        var shown: [Item] = []
        init(_ p: ValuePopUp) { parent = p }
        @objc func picked(_ sender: NSPopUpButton) {
            guard let id = sender.selectedItem?.representedObject as? String, id != parent.selection else { return }
            parent.selection = id
        }
    }
}

/// The code font's family: SF Mono first, then the installed monospaced families.
struct CodeFontFamilyPopUp: View {
    @Binding var family: String

    /// SF Mono, then the monospaced families; an installed family chosen before that the list does not have (one the
    /// system does not see as monospaced) is listed too, so the menu still opens on it.
    static func items(including family: String) -> [ValuePopUp.Item] {
        let list = family.isEmpty || MonoFont.families.contains(family) ? MonoFont.families
            : (MonoFont.families + [family]).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        return [ValuePopUp.Item(id: "", title: L("Del sistema (SF Mono)")), ValuePopUp.Item(id: ValuePopUp.separator, title: "")]
            + list.map { ValuePopUp.Item(id: $0, title: $0) }
    }

    var body: some View {
        ValuePopUp(items: Self.items(including: family), selection: $family, identifier: "codeFont.family", help: L("Elige la fuente"))
    }
}

/// The face of the code font's family, from those installed (SF Mono: its weights, upright and italic).
struct CodeFontFacePopUp: View {
    let family: String
    @Binding var face: String

    static func items(_ family: String) -> [ValuePopUp.Item] {
        MonoFont.faces(family: family).map { ValuePopUp.Item(id: $0.id, title: $0.name) }
    }

    var body: some View {
        ValuePopUp(items: Self.items(family), selection: $face, identifier: "codeFont.face", help: L("Elige el estilo de la fuente"))
    }
}

struct NetworkSettings: View {
    @Environment(AppModel.self) var model

    var body: some View {
        SettingsPage {
            SettingCard(title: L("Peticiones")) {
                SettingRow(title: L("Tiempo de espera"),
                           detail: L("Milisegundos que se espera la respuesta antes de cancelar. 0 = sin límite.")) {
                    TextField("", value: model.settingBinding(\.timeoutMs), format: .number.grouping(.never)).settingsField()
                }
                SettingRow(title: L("Seguir redirecciones"),
                           detail: L("Ante un 301, 302, 307 o 308 se pide la nueva dirección automáticamente.")) {
                    Toggle("", isOn: model.settingBinding(\.followRedirects)).toggleStyle(.switch)
                }
                SettingRow(title: L("Máximo de redirecciones"),
                           detail: L("Cuántos saltos se siguen antes de dar la petición por fallida.")) {
                    TextField("", value: model.settingBinding(\.maxRedirects), format: .number.grouping(.never)).settingsField(width: 60)
                }
                SettingRow(title: L("Validar certificados SSL"),
                           detail: L("Rechaza servidores con certificado caducado, autofirmado o de otro dominio. Desactívalo solo para entornos de pruebas.")) {
                    Toggle("", isOn: model.settingBinding(\.validateSSL)).toggleStyle(.switch)
                }
                SettingRow(title: L("Enviar cabecera User-Agent"),
                           detail: L("Añade una cabecera User-Agent cuando la petición no define la suya.")) {
                    Toggle("", isOn: model.settingBinding(\.sendUserAgent)).toggleStyle(.switch)
                }
            }
        }
    }
}

/// Settings › History: how many responses, where, how big and how old; the space used, and clearing it all.
struct HistorySettings: View {
    @Environment(AppModel.self) var model
    /// What the history takes on disk (nil while it is being measured), and the question before clearing it all.
    @State private var usage: (bytes: Int, requests: Int)?
    @State private var confirmClear = false

    private var days: Binding<Int?> {
        Binding(get: { model.settings.historyMaxDays },
                set: { model.settings.historyMaxDays = ($0 ?? 0) > 0 ? $0 : nil; model.saveSettings() })
    }

    var body: some View {
        SettingsPage {
            SettingCard(title: L("Respuestas")) {
                SettingRow(title: L("Respuestas guardadas por petición"),
                           detail: L("Cuántas respuestas anteriores conserva el historial de cada petición.")) {
                    TextField("", value: model.settingBinding(\.maxHistoryResponses), format: .number.grouping(.never)).settingsField(width: 60)
                }
                SettingRow(title: L("Tamaño máximo del historial"),
                           detail: L("En MB, entre todas las peticiones. Al pasarlo se borran primero las respuestas más antiguas. 0 = sin límite.")) {
                    TextField("", value: model.settingBinding(\.historyMaxMB), format: .number.grouping(.never)).settingsField(width: 70)
                }
                SettingRow(title: L("Días que se guarda una respuesta"),
                           detail: L("Las respuestas más antiguas se borran. Vacío = sin límite.")) {
                    TextField("", value: days, format: .number.grouping(.never), prompt: Text(verbatim: "—")).settingsField(width: 60)
                }
            }
            SettingCard(title: L("Ubicación")) {
                SettingRow(title: L("Carpeta del historial"), detail: Paths.responsesDir.path) {
                    HStack(spacing: 8) {
                        if model.settings.historyFolder != nil {
                            Button(L("Por defecto")) { model.moveHistory(to: nil); Task { usage = await model.historyUsage() } }
                        }
                        Button("Cambiar…") {
                            let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
                            p.message = L("El historial se guarda en una carpeta «Vola History» dentro de la que elijas, y se mueve allí.")
                            if p.runModal() == .OK, let u = p.url {
                                model.moveHistory(to: u.path)
                                Task { usage = await model.historyUsage() }
                            }
                        }
                    }
                }
                SettingRow(title: L("Espacio ocupado"),
                           detail: usage.map { u in String(format: L("%@ en %d peticiones. Cada respuesta se guarda entera."), formatBytes(u.bytes), u.requests) }
                               ?? L("Calculando…")) {
                    HStack(spacing: 8) {
                        Button(L("Mostrar en el Finder")) { NSWorkspace.shared.activateFileViewerSelecting([Paths.responsesDir]) }
                        Button(L("Borrar todo el historial…"), role: .destructive) { confirmClear = true }
                            .disabled(usage?.bytes == 0)
                    }
                }
            }
            Text(L("El historial se guarda en este Mac, fuera de la carpeta de datos: no se comparte con git."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
        }
        .task(id: "\(model.settings.historyMaxMB)|\(model.settings.historyMaxDays ?? 0)") {
            model.trimHistory()
            usage = await model.historyUsage()
        }
        .confirmationDialog(L("¿Borrar todo el historial?"), isPresented: $confirmClear) {
            Button(L("Borrar todo el historial"), role: .destructive) {
                model.clearAllHistory()
                Task { usage = await model.historyUsage() }
            }
        } message: {
            Text(L("Se borran las respuestas guardadas de todas las peticiones. No se puede deshacer."))
        }
    }
}

/// Settings › MCP: switch, port, state and the line that connects a client.
struct MCPSettings: View {
    @Environment(AppModel.self) var model
    var mcp: MCPServer
    @State private var clients = MCPClientsModel(mode: MCPClientsModel.appMode)

    var body: some View {
        SettingsPage {
            SettingCard(title: L("Servidor")) {
                SettingRow(title: L("Servidor MCP local"),
                           detail: L("Permite que una IA en este Mac (Claude Code u otro cliente MCP) lea las colecciones, envíe peticiones, lea las respuestas y cree o edite peticiones. Solo escucha en 127.0.0.1 y exige el token. Los valores secretos no se muestran al cliente, pero las respuestas sí, y un cliente que crea o edita peticiones puede enviar cualquier variable a cualquier URL: conecta solo clientes de confianza.")) {
                    Toggle("", isOn: Binding(get: { model.settings.mcpEnabled },
                                             set: { model.settings.mcpEnabled = $0; model.saveSettings(); model.applyMCP() })).toggleStyle(.switch)
                }
                SettingRow(title: L("Puerto"), detail: L("El servidor escucha en 127.0.0.1 en este puerto.")) {
                    TextField("", value: Binding(get: { model.settings.mcpPort },
                                                set: { model.settings.mcpPort = $0; model.saveSettings(); model.applyMCP() }),
                              format: .number.grouping(.never)).settingsField(width: 70)
                }
                SettingRow(title: L("Enviar archivos locales"),
                           detail: L("Permite que las peticiones enviadas por un cliente MCP lean archivos de este Mac ({% file %}, cuerpos de archivo). Desactivado, esas peticiones fallan con un aviso.")) {
                    Toggle("", isOn: model.settingBinding(\.mcpAllowFiles)).toggleStyle(.switch).labelsHidden()
                }
                if model.settings.mcpEnabled {
                    SettingRow(title: L("Estado"),
                               detail: mcp.lastActivity.map { L("Última llamada") + ": " + $0 }) {
                        switch mcp.state {
                        case .running: Text(model.mcpURL).font(MonoFont.ui(-2)).foregroundStyle(.green).textSelection(.enabled)
                        case .failed(let e): Text(e).font(.callout).foregroundStyle(.red).multilineTextAlignment(.trailing).frame(width: 260, alignment: .trailing).fixedSize(horizontal: false, vertical: true)
                        case .stopped: Text("Detenido").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            clientSetup
            if model.settings.mcpEnabled {
                SettingCard(title: L("Conexión")) {
                    SettingRow(title: L("Conectar un cliente"),
                               detail: L("Copia la orden para Claude Code o la configuración JSON para otros clientes. Las dos llevan el token de acceso.")) {
                        VStack(alignment: .trailing, spacing: 6) {
                            Button("Copiar comando para Claude Code") {
                                copy("claude mcp add --transport http vola \(model.mcpURL) --header \"Authorization: Bearer \(model.settings.mcpToken)\"")
                            }
                            Button("Copiar configuración JSON") {
                                copy(jsonConfig(token: model.settings.mcpToken))
                            }
                        }
                    }
                    SettingRow(title: L("Token de acceso"),
                               detail: L("Los clientes ya conectados dejan de tener acceso hasta que se les dé el token nuevo.")) {
                        Button("Nuevo token") { model.settings.mcpToken = MCPServer.newToken(); model.saveSettings(); model.applyMCP() }
                    }
                }
            }
        }
    }

    /// Client setup: this server added to Claude Code, Codex… in one click (MCPClientsSection.swift). The JSON it
    /// shows has dots in place of the token (this page never draws it); the copy carries it.
    private var clientSetup: some View {
        MCPClientsSection(model: clients,
                          target: MCPClientTarget(name: "vola", url: model.mcpURL, token: model.settings.mcpToken),
                          serverOn: model.settings.mcpEnabled,
                          turnOn: { model.settings.mcpEnabled = true; model.saveSettings(); model.applyMCP() },
                          manualJSON: jsonConfig(token: "••••••"),
                          copyJSON: { copy(jsonConfig(token: model.settings.mcpToken)) })
    }

    /// The client configuration (JSON) that "Copiar configuración JSON" copies.
    private func jsonConfig(token: String) -> String {
        "{\n  \"mcpServers\": {\n    \"vola\": {\n      \"type\": \"http\",\n      \"url\": \"\(model.mcpURL)\",\n      \"headers\": { \"Authorization\": \"Bearer \(token)\" }\n    }\n  }\n}"
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string)
        model.banner = L("Copiado. Contiene el token de acceso: no lo compartas.")
    }
}

/// The interface language: the app's own AppleLanguages preference, read by macOS at launch.
enum AppLanguage: String, Hashable {
    case system, es, ca, en

    static var current: AppLanguage {
        guard let langs = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["AppleLanguages"] as? [String],
              let first = langs.first else { return .system }
        return first.hasPrefix("en") ? .en : first.hasPrefix("es") ? .es : first.hasPrefix("ca") ? .ca : .system
    }

    func apply() {
        switch self {
        case .system: UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        case .es: UserDefaults.standard.set(["es"], forKey: "AppleLanguages")
        case .ca: UserDefaults.standard.set(["ca"], forKey: "AppleLanguages")
        case .en: UserDefaults.standard.set(["en"], forKey: "AppleLanguages")
        }
        UserDefaults.standard.synchronize()
    }

    @MainActor
    static func relaunch(_ model: AppModel) {
        model.flushSaves()
        let bundle = Bundle.main.bundleURL
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        if bundle.pathExtension == "app" {
            NSWorkspace.shared.openApplication(at: bundle, configuration: cfg) { _, _ in
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
        } else {
            let p = Process(); p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]); try? p.run()
            NSApp.terminate(nil)
        }
    }
}


/// The HTML of the response in view as text, decoded once per response: the viewer is drawn again at every key typed in
/// the find bar, and decoding up to 2 MB each time is not free.
@MainActor
private final class DecodedPage {
    private var kept: (id: String, html: String)?

    func html(_ r: StoredResponse) -> String {
        if let kept, kept.id == r.id { return kept.html }
        let html = r.decodedText(limit: BodyFormatter.displayLimit)
        kept = (r.id, html)
        return html
    }
}

/// Response headers as highlighted text. The document is built once per text, not on every redraw.
private struct RawHeadersView: View {
    let text: String
    let arrived: Date
    /// What the find bar found in `text`, and its keys with the keyboard in the text.
    var find: CodeFind? = nil
    var onFind: ((FindCommand) -> Bool)? = nil
    @State private var built: (text: String, document: CodeDocument)?

    var body: some View {
        Group {
            if let b = built, b.text == text { CodeBodyView(document: b.document, lineNumbers: false, find: find, onFind: onFind, arrived: arrived) }
            else { Color.clear }
        }
        .task(id: text) { built = (text, CodeDocument.make(text: text, language: .httpHeaders)) }
    }
}

/// The band that says a response is cut: a pale orange strip over the body, or with Liquid Glass on a floating glass
/// panel tinted orange, like the other bands (no line under it then).
private struct CutBanner: ViewModifier {
    @Environment(\.liquidGlass) private var glass
    func body(content: Content) -> some View {
        if glass {
            content.environment(\.onGlass, true)
                .glassEffect(.regular.tint(Color.orange.opacity(0.22)), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 6).padding(.top, 4).padding(.bottom, 2)
        } else {
            VStack(spacing: 0) {
                content.background(Color.orange.opacity(0.12))
                Divider()
            }
        }
    }
}
