import AppKit
import SwiftUI

/// The pages of the Utilities window that are not one text into another: hashes, HMAC, Unix time, UUID and random
/// secrets. What they work out is in Digests.swift and Generators.swift.

// MARK: - What each page holds

struct HashForm: Equatable {
    var isFile = false
    var text = ""
    var file: URL?
    /// Counts the times a file was chosen: the same one again is read again.
    var chosen = 0
    var encoding = ByteEncoding.hex
    var expected = ""

    /// What the hashes are of.
    enum Source: Equatable, Sendable { case text(String), file(URL, Int) }
    var source: Source? { isFile ? file.map { .file($0, chosen) } : .text(text) }

    var digests: Digests?
    /// What `digests` or `problem` are of; not `source` while the new ones are being worked out.
    var done: Source?
    var problem: String?

    /// nil until the hashes are those of what is on screen.
    var current: Digests? { done == source ? digests : nil }

    mutating func choose(_ url: URL) { isFile = true; file = url; chosen += 1 }

    /// A text as short as those one types is hashed on the spot, so its hashes are never blank between two keys; what is
    /// longer, and any file, waits for the page's task.
    mutating func hashIfShort() {
        guard !isFile, done != source, text.utf8.count <= shortText else { return }
        digests = Digests.hashes(of: Data(text.utf8))
        problem = nil
        done = source
    }
}

/// UTF-8 bytes worked out under every algorithm in less time than a frame takes.
private let shortText = 64 * 1024

struct HMACForm: Equatable {
    enum KeyEncoding: String, CaseIterable { case text = "Texto", hex = "Hexadecimal", base64 = "Base64" }

    var algorithm = DigestAlgorithm.sha256
    var message = ""
    var key = ""
    var keyEncoding = KeyEncoding.text
    var signature = ""

    struct Work: Equatable, Sendable { var message: String, key: Data }
    var digests: Digests?
    var done: Work?

    /// The bytes of the key, or why there are none.
    var keyBytes: Result<Data, ConversionError> {
        do throws(ConversionError) {
            switch keyEncoding {
            case .text: return .success(Data(key.utf8))
            case .hex: return .success(try HexText.decode(key))
            case .base64: return .success(try Base64Text.decode(key))
            }
        } catch { return .failure(error) }
    }
    var keyProblem: String? { if case .failure(let e) = keyBytes { e.message } else { nil } }
    /// nil without a key: an HMAC with none says nothing.
    var work: Work? {
        guard case .success(let k) = keyBytes, !k.isEmpty else { return nil }
        return Work(message: message, key: k)
    }

    var current: Digests? { work != nil && done == work ? digests : nil }

    /// As `HashForm.hashIfShort`.
    mutating func signIfShort() {
        guard let work, done != work, work.message.utf8.count <= shortText else { return }
        digests = Digests.macs(of: Data(work.message.utf8), key: work.key)
        done = work
    }

    enum Check: Equatable {
        case notChecked, valid, invalid, unreadable
        /// It is right, but with another algorithm.
        case other(DigestAlgorithm)
    }
    var check: Check {
        guard let current else { return .notChecked }
        switch current.compare(signature) {
        case .none: return .notChecked
        case .unreadable: return .unreadable
        case .differs: return .invalid
        case .matches(let a): return a == algorithm ? .valid : .other(a)
        }
    }
}

struct TimeForm: Equatable {
    var text = ""
    /// nil: told from the length of the number.
    var unit: MomentText.Unit?
    var isLocal = false
}

struct UUIDForm: Equatable {
    var version = 4
    var count = 1
    var uppercase = false
    var made: [String] = []
    var problem: String?
    var reading = ""

    var shown: [String] { uppercase ? made.map { $0.uppercased() } : made }

    mutating func make() {
        do {
            made = version == 7 ? try UUIDText.v7(count) : try (0..<count).map { _ in try UUIDText.v4() }
            problem = nil
        } catch { made = []; problem = error.localizedDescription }
    }
}

struct SecretForm: Equatable {
    var recipe = SecretRecipe()
    var made = ""
    var problem: String?

    mutating func make() {
        do { made = try recipe.make(); problem = nil } catch { made = ""; problem = error.localizedDescription }
    }
}

// MARK: - Shared parts

/// A named value with its copy button.
private struct ValueRow: View {
    let name: String
    let value: String
    var matches = false

    var body: some View {
        GridRow(alignment: .firstTextBaseline) {
            HStack(spacing: 4) {
                Text(verbatim: name).font(.callout).foregroundStyle(matches ? .primary : .secondary)
                if matches { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.caption) }
            }
            .gridColumnAlignment(.leading)
            Text(verbatim: value).font(MonoFont.ui(-1)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { ResponseExport.copy(value) } label: { Image(systemName: "doc.on.doc") }
                .iconControl(String(format: L("Copiar %@"), name)).disabled(value.isEmpty)
        }
    }
}

private struct ValueGrid<Rows: View>: View {
    @ViewBuilder var rows: () -> Rows
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) { rows() }
            .controlSize(.small)
            .padding(.horizontal, 12).padding(.top, 2).padding(.bottom, 10)
    }
}

private struct ProblemLabel: View {
    let text: String
    var body: some View { VerdictLabel(symbol: "exclamationmark.triangle", text: text, color: .orange) }
}

/// The band of choices at the top of a page.
private struct OptionsBand<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) { content() }
                .controlSize(.small)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
        }
    }
}

/// The band at the foot of a page, where what was given is checked.
private struct CheckBand<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0) {
            Divider().bandDivider()
            VStack(alignment: .leading, spacing: 7) { content() }
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .chromeSurface()
        }
    }
}

@MainActor private func paste(_ use: (String) -> Void) { if let s = NSPasteboard.general.string(forType: .string) { use(s) } }

/// The UTF-8 bytes of a text: a line break too many is seen in the number.
@MainActor private func byteNote(_ text: String) -> some View {
    Text(verbatim: "UTF-8 · \(text.utf8.count) bytes").font(.caption).foregroundStyle(.secondary)
}

/// `work` off the main actor, in the task that asks for it: when that is cancelled, so is the work.
@concurrent private func offMain<T: Sendable>(_ work: @Sendable () throws -> T) async throws -> T {
    try Task.checkCancellation()
    return try work()
}

// MARK: - Hash

struct HashPage: View {
    @Binding var form: HashForm
    @State private var read: Int64 = 0
    @State private var size: Int64 = 0
    @State private var dropping = false

    var body: some View {
        // Once for every row: a whole list of checksums may have been pasted.
        let comparison = form.current?.compare(form.expected) ?? .none
        VStack(spacing: 0) {
            OptionsBand {
                SegmentedPicker(selection: $form.isFile, options: [(false, L("Texto")), (true, L("Archivo"))])
                SegmentedPicker(selection: $form.encoding, options: [(.hex, L("Hexadecimal")), (.base64, "Base64")])
            }
            if form.isFile { filePane } else { textPane }
            Divider()
            PaneCaption(title: L("Resultado")) {
                if let p = form.problem, form.done == form.source { ProblemLabel(text: p) }
                Spacer()
            }
            ValueGrid {
                ForEach(DigestAlgorithm.allCases, id: \.self) { a in
                    ValueRow(name: a.rawValue, value: form.current?.values[a].map(form.encoding.encode) ?? "", matches: comparison == .matches(a))
                }
            }
            Text("MD5 y SHA-1 sirven para comprobar que algo llegó entero, no para seguridad: se pueden fabricar dos contenidos con el mismo hash.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.bottom, 10)
            CheckBand {
                TextField("Comparar con un hash, solo o con su prefijo", text: $form.expected)
                    .textFieldStyle(.roundedBorder).font(MonoFont.ui(-1))
                verdict(comparison)
            }
        }
        .onChange(of: form.source, initial: true) { form.hashIfShort() }
        .task(id: form.source) { await work() }
    }

    @ViewBuilder private func verdict(_ comparison: Digests.Comparison) -> some View {
        switch comparison {
        case .none: EmptyView()
        case .matches(let a): VerdictLabel(symbol: "checkmark.seal.fill", text: String(format: L("Coincide con el %@"), a.rawValue), color: .green)
        case .differs(let a): VerdictLabel(symbol: "xmark.seal.fill", text: String(format: L("No coincide: tiene el tamaño de un %@, pero es otro"), a.rawValue), color: .red)
        case .unreadable: ProblemLabel(text: L("No parece un hash: ni en hexadecimal ni en Base64 tiene el tamaño de uno"))
        }
    }

    private var textPane: some View {
        VStack(spacing: 0) {
            PaneCaption(title: L("Entrada")) {
                byteNote(form.text)
                Spacer()
                Button("Pegar") { paste { form.text = $0 } }
                Button("Vaciar") { form.text = "" }.disabled(form.text.isEmpty)
            }
            CodeTextView(text: $form.text).frame(minHeight: 70, maxHeight: .infinity)
        }
    }

    private var filePane: some View {
        VStack(spacing: 10) {
            Image(systemName: form.file == nil ? "arrow.down.doc" : "doc").font(.system(size: 26)).foregroundStyle(Color.paletteIcon)
            if let f = form.file {
                Text(verbatim: f.lastPathComponent).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle).help(f.path)
                if form.done != form.source {
                    HStack(spacing: 8) {
                        ProgressView(value: size > 0 ? min(1, Double(read) / Double(size)) : 0).frame(width: 180)
                        Text(verbatim: "\(formatBytes(Int(read))) / \(formatBytes(Int(size)))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                } else if let d = form.digests { Text(verbatim: formatBytes(Int(d.count))).font(.caption).foregroundStyle(.secondary) }
            } else {
                Text("Arrastra aquí un archivo o elígelo").font(.callout).foregroundStyle(.secondary)
            }
            Button("Elegir archivo…") { choose() }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 130, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(dropping ? Color.paletteText : Color(nsColor: .separatorColor), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                .padding(12)
        }
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in
            guard let u = urls.first, u.isFileURL else { return false }
            form.choose(u)
            return true
        } isTargeted: { dropping = $0 }
    }

    private func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = false
        p.allowsMultipleSelection = false
        guard p.runModal() == .OK, let u = p.url else { return }
        form.choose(u)
    }

    private func work() async {
        guard let source = form.source, form.done != source else { return }
        read = 0
        size = 0
        do {
            let d: Digests
            switch source {
            case .text(let s): d = try await offMain { Digests.hashes(of: Data(s.utf8)) }
            case .file(let url, _):
                let (steps, step) = AsyncStream.makeStream(of: (read: Int64, size: Int64).self, bufferingPolicy: .bufferingNewest(1))
                let shown = Task { for await s in steps { (read, size) = s } }
                defer { step.finish(); shown.cancel() }
                d = try await offMain { try Digests.hashes(ofFile: url) { step.yield((read: $0, size: $1)) } }
            }
            guard !Task.isCancelled else { return }
            form.digests = d
            form.problem = nil
        } catch {
            // Another source, or another page: what was being read is not wanted any more.
            if Task.isCancelled || error is CancellationError { return }
            form.digests = nil
            form.problem = error.localizedDescription
        }
        form.done = source
    }
}

// MARK: - HMAC

struct HMACPage: View {
    @Binding var form: HMACForm

    var body: some View {
        VStack(spacing: 0) {
            OptionsBand {
                SegmentedPicker(selection: $form.algorithm, options: DigestAlgorithm.allCases.map { ($0, $0.rawValue) })
                if form.algorithm == .md5 || form.algorithm == .sha1 {
                    Text("Solo para servicios que aún lo piden").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            PaneCaption(title: L("Mensaje")) {
                byteNote(form.message)
                Spacer()
                Button("Pegar") { paste { form.message = $0 } }
                Button("Vaciar") { form.message = "" }.disabled(form.message.isEmpty)
            }
            CodeTextView(text: $form.message).frame(minHeight: 90, maxHeight: .infinity)
            Divider()
            HStack(spacing: 8) {
                Text("Clave").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                SecretField(title: L("Clave"), text: $form.key)
                SegmentedPicker(selection: $form.keyEncoding, options: HMACForm.KeyEncoding.allCases.map { ($0, L($0.rawValue)) })
            }
            .controlSize(.small)
            .padding(.horizontal, 12).padding(.vertical, 9)
            Divider()
            PaneCaption(title: L("Resultado")) {
                if let p = form.keyProblem {
                    ProblemLabel(text: L("Clave") + ": " + p)
                } else if form.work == nil {
                    Text("Escribe la clave").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            ValueGrid {
                ForEach(ByteEncoding.allCases, id: \.self) { e in
                    ValueRow(name: L(e.rawValue), value: form.current?.values[form.algorithm].map(e.encode) ?? "")
                }
            }
            CheckBand {
                TextField("Comprobar una firma, sola o con su prefijo (sha256=)", text: $form.signature)
                    .textFieldStyle(.roundedBorder).font(MonoFont.ui(-1))
                verdict
            }
        }
        .onChange(of: form.work, initial: true) { form.signIfShort() }
        .task(id: form.work) {
            guard let work = form.work, form.done != work else { return }
            guard let d = try? await offMain({ Digests.macs(of: Data(work.message.utf8), key: work.key) }), !Task.isCancelled else { return }
            form.digests = d
            form.done = work
        }
    }

    @ViewBuilder private var verdict: some View {
        switch form.check {
        case .notChecked:
            Text("Un HMAC no se puede descodificar: se comprueba volviéndolo a calcular con la misma clave.").font(.caption).foregroundStyle(.secondary)
        case .valid: VerdictLabel(symbol: "checkmark.seal.fill", text: String(format: L("Firma correcta (%@)"), form.algorithm.rawValue), color: .green)
        case .other(let a):
            HStack(spacing: 8) {
                VerdictLabel(symbol: "exclamationmark.triangle", text: String(format: L("Es correcta con %@, no con %@"), a.rawValue, form.algorithm.rawValue), color: .orange)
                Button(String(format: L("Usar %@"), a.rawValue)) { form.algorithm = a }.buttonStyle(LinkButtonStyle()).font(.caption)
            }
        case .invalid: VerdictLabel(symbol: "xmark.seal.fill", text: L("La firma no es de este mensaje con esta clave. El mensaje tiene que ser el original, byte a byte"), color: .red)
        case .unreadable: ProblemLabel(text: L("No parece una firma: ni en hexadecimal ni en Base64 tiene el tamaño de una"))
        }
    }
}

// MARK: - Unix time

struct TimePage: View {
    @Binding var form: TimeForm

    var body: some View {
        let reading = MomentText.read(form.text, unit: form.unit, zone: form.isLocal ? .current : .gmt)
        VStack(alignment: .leading, spacing: 0) {
            OptionsBand {
                TextField("Un número o una fecha: 1792567680, 2026-10-21 09:28", text: $form.text)
                    .textFieldStyle(.roundedBorder).font(MonoFont.ui(-1))
                Button("Ahora") { form.text = String(Int64(Date().timeIntervalSince1970)) }
                Button("Pegar") { paste { form.text = $0 } }
            }
            PaneCaption(title: L("Resultado")) {
                note(reading)
                Spacer()
            }
            if let ms = reading.ms {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let l = DateHint.lines(ms)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: l.local).font(.title3.weight(.semibold)).textSelection(.enabled)
                        Text(verbatim: l.zone + " · " + DateHint.ago(ms, now: context.date)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12).padding(.top, 2).padding(.bottom, 12)
                ValueGrid {
                    ValueRow(name: L("Segundos"), value: String(DateHint.seconds(ms)))
                    ValueRow(name: L("Milisegundos"), value: String(ms))
                    ValueRow(name: "ISO 8601, UTC", value: MomentText.iso(ms, zone: .gmt))
                    ValueRow(name: "ISO 8601, " + L("hora del Mac"), value: MomentText.iso(ms, zone: .current))
                    ValueRow(name: "HTTP", value: MomentText.http(ms))
                }
            }
            Spacer(minLength: 0)
        }
        // A unit is said of one number: the next is told from its own length.
        .onChange(of: form.text) { form.unit = nil }
    }

    @ViewBuilder private func note(_ reading: MomentText.Reading) -> some View {
        switch reading {
        case .empty: EmptyView()
        case .problem(let p): ProblemLabel(text: p)
        case .number(_, let unit):
            // The unit is a guess from the length: it can be said.
            Text("Leído como").font(.caption).foregroundStyle(.secondary)
            SegmentedPicker(selection: Binding(get: { unit }, set: { form.unit = $0 }), options: MomentText.Unit.allCases.map { ($0, L($0.rawValue)) })
        case .date(let m):
            if !m.zoned {
                Text("Sin zona: se lee como").font(.caption).foregroundStyle(.secondary)
                SegmentedPicker(selection: $form.isLocal, options: [(false, "UTC"), (true, L("hora del Mac"))])
            }
        }
    }
}

// MARK: - UUID

struct UUIDPage: View {
    @Binding var form: UUIDForm

    var body: some View {
        VStack(spacing: 0) {
            OptionsBand {
                SegmentedPicker(selection: $form.version, options: [(4, "v4"), (7, "v7")])
                SegmentedPicker(selection: $form.count, options: [1, 10, 100].map { ($0, String($0)) })
                Toggle("Mayúsculas", isOn: $form.uppercase)
                Spacer()
                Button("Generar") { form.make() }.primaryButton()
            }
            PaneCaption(title: "UUID") {
                Text(form.version == 7 ? L("Empieza por la hora: se ordenan por cuándo se crearon") : L("Todo al azar"))
                    .font(.caption).foregroundStyle(.secondary)
                if let p = form.problem { ProblemLabel(text: p) }
                Spacer()
                Button("Copiar") { ResponseExport.copy(form.shown.joined(separator: "\n")) }.disabled(form.made.isEmpty)
            }
            CodeTextView(text: .constant(form.shown.joined(separator: "\n")), editable: false).frame(maxHeight: .infinity)
            CheckBand {
                TextField("Leer un UUID: su versión y, si la lleva, su fecha", text: $form.reading)
                    .textFieldStyle(.roundedBorder).font(MonoFont.ui(-1))
                reading
            }
        }
        .onAppear { if form.made.isEmpty { form.make() } }
        .onChange(of: form.version) { form.make() }
        .onChange(of: form.count) { form.make() }
    }

    @ViewBuilder private var reading: some View {
        if !form.reading.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let r = UUIDText.read(form.reading) {
                HStack(spacing: 8) {
                    Text(verbatim: r.version == 0 ? L("Un UUID sin versión") : String(format: L("Versión %d"), r.version))
                    if let ms = r.ms {
                        Text(verbatim: DateHint.lines(ms).local).font(MonoFont.ui(-1)).dateHint(DateHint.Moment(ms: ms, zoned: true))
                        Text(verbatim: DateHint.ago(ms)).foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
            } else {
                ProblemLabel(text: L("No es un UUID"))
            }
        }
    }
}

// MARK: - Random secret

struct SecretPage: View {
    @Binding var form: SecretForm

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OptionsBand {
                SegmentedPicker(selection: $form.recipe.isBytes, options: [(false, L("Caracteres")), (true, "Bytes")])
                if form.recipe.isBytes {
                    number($form.recipe.byteCount)
                    SegmentedPicker(selection: $form.recipe.encoding, options: ByteEncoding.allCases.map { ($0, L($0.rawValue)) })
                } else {
                    number($form.recipe.length)
                }
                Spacer()
                Button("Generar") { form.make() }.primaryButton()
            }
            if !form.recipe.isBytes {
                OptionsBand {
                    Toggle(isOn: $form.recipe.lowercase) { Text(verbatim: "a-z") }
                    Toggle(isOn: $form.recipe.uppercase) { Text(verbatim: "A-Z") }
                    Toggle(isOn: $form.recipe.digits) { Text(verbatim: "0-9") }
                    Toggle(isOn: $form.recipe.symbols) { Text(verbatim: "!#$%…") }
                    Toggle("Sin los que se confunden (0 O 1 l I)", isOn: $form.recipe.noLookalikes)
                }
            }
            PaneCaption(title: L("Secreto")) {
                Text(verbatim: String(format: L("%d bits al azar"), form.recipe.bits)).font(.caption).foregroundStyle(.secondary)
                if form.recipe.bits > 0, form.recipe.bits < 80 { ProblemLabel(text: L("Corto para una clave")) }
                if let p = form.problem { ProblemLabel(text: p) }
                Spacer()
                Button("Copiar") { ResponseExport.copy(form.made) }.disabled(form.made.isEmpty)
            }
            CodeTextView(text: .constant(form.made), editable: false).frame(maxHeight: .infinity)
            Text("Sale del generador seguro del Mac y no se guarda en ningún sitio.")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 12).padding(.vertical, 9)
        }
        .onAppear { if form.made.isEmpty { form.make() } }
        .onChange(of: form.recipe) { form.make() }
    }

    private func number(_ value: Binding<Int>) -> some View {
        let kept = Binding(get: { value.wrappedValue }, set: { value.wrappedValue = min(max($0, SecretRecipe.lengths.lowerBound), SecretRecipe.lengths.upperBound) })
        return HStack(spacing: 4) {
            TextField("Longitud", value: kept, format: .number.grouping(.never)).textFieldStyle(.roundedBorder).labelsHidden().frame(width: 52)
            Stepper("Longitud", value: kept, in: SecretRecipe.lengths).labelsHidden()
        }
    }
}
