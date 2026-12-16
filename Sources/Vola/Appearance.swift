import SwiftUI
import AppKit

/// The font of every code-like surface (template fields, editors, response body, headers, cookies, resolved URL).
/// Family, face and size are a personal preference kept in UserDefaults. The family is "" for the system's monospaced
/// font (SF Mono) or an installed family; the face is "" for the family's regular face (the font as it was before faces
/// existed, so values stored before keep working), the PostScript name of one of an installed family's members, or for
/// SF Mono a weight token ("medium", "bold-italic"…, `SystemFace`). Fonts are made once per value and kept (`Cache`).
enum MonoFont {
    static let familyKey = "monoFontFamily"
    static let sizeKey = "monoFontSize"
    static let faceKey = "monoFontFace"
    static let defaultSize: Double = 13
    static let sizeRange: ClosedRange<Double> = 9...24

    static var family: String { UserDefaults.standard.string(forKey: familyKey) ?? "" }
    static var face: String { UserDefaults.standard.string(forKey: faceKey) ?? "" }
    static var size: CGFloat {
        let v = UserDefaults.standard.double(forKey: sizeKey)
        return sizeRange.contains(v) ? CGFloat(v) : CGFloat(defaultSize)
    }
    /// Changes whenever the preference does: views built from the old font are rebuilt (`.id`).
    static var revision: String { "\(family)|\(face)|\(size)" }

    /// `delta` is relative to the chosen size (fields use 0, code bodies -1, captions -2).
    static func ns(_ delta: CGFloat = 0, bold: Bool = false) -> NSFont { fixed(size + delta, bold: bold) }

    /// The chosen family and face at an explicit size (for small fixed-layout labels). Made once per setting and size.
    static func fixed(_ size: CGFloat, bold: Bool = false) -> NSFont {
        let (fam, fc) = (family, face)
        // Keyed by the stored values: checking them (installed families, the family's faces) happens once, here.
        return Cache.shared.font("\(fam)|\(fc)|\(size)|\(bold)") {
            let v = normalized(family: fam, face: fc)
            return font(family: v.family, face: v.face, size: size, bold: bold)
        }
    }

    static func ui(_ delta: CGFloat = 0, bold: Bool = false) -> Font { Font(ns(delta, bold: bold) as CTFont) }

    /// Fonts already made, by family, face, size and boldness. The settings are few, so it only grows by what is used.
    final class Cache: @unchecked Sendable {   // NSFont values are immutable; the dictionary is behind the lock
        static let shared = Cache()
        private let lock = NSLock()
        private var fonts: [String: NSFont] = [:]
        func font(_ key: String, make: () -> NSFont) -> NSFont {
            lock.lock(); defer { lock.unlock() }
            if let f = fonts[key] { return f }
            let f = make()
            fonts[key] = f
            return f
        }
    }

    /// What the settings say, made valid: a family that is not installed falls back to SF Mono, and a face the family
    /// does not have to its regular face ("").
    static func normalized(family: String, face: String) -> (family: String, face: String) {
        let known = family.isEmpty || NSFontManager.shared.availableFontFamilies.contains(family)
        // An unknown family's face named one of its own faces, so it says nothing about SF Mono's.
        return known ? (family, hasFace(face, family: family) ? face : "") : ("", "")
    }

    /// Whether `face` is one of `family`'s faces ("" always is).
    static func hasFace(_ face: String, family: String) -> Bool {
        if face.isEmpty { return true }
        if family.isEmpty { return SystemFace(token: face) != nil }
        return NSFont(name: face, size: 12)?.familyName == family
    }

    /// `family` in `face` at `size`; `bold` (keys, highlighted names) makes it at least semibold, heavier when the
    /// face is. The regular face ("") is the font as it was before faces existed.
    static func font(family: String, face: String, size: CGFloat, bold: Bool = false) -> NSFont {
        let size = max(6, size)
        if family.isEmpty {
            let f = SystemFace(token: face) ?? SystemFace()
            let w: NSFont.Weight = bold ? NSFont.Weight(max(f.weight.rawValue, NSFont.Weight.bold.rawValue)) : f.weight
            let base = NSFont.monospacedSystemFont(ofSize: size, weight: w)
            return f.italic ? italic(base) : base
        }
        if !face.isEmpty, let base = NSFont(name: face, size: size), base.familyName == family {
            return bold ? NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask) : base
        }
        let system = NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
        guard let f = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size) else { return system }
        return bold ? NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) : f
    }

    /// The italic of `f`, or `f` when it has none.
    static func italic(_ f: NSFont) -> NSFont {
        let d = f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(.italic))
        return NSFont(descriptor: d, size: f.pointSize) ?? f
    }

    /// A face offered in Settings: `id` is what the face setting stores ("" for the regular face).
    struct Face: Identifiable, Equatable, Sendable {
        var id: String
        /// The face's own name (installed families) or its weight's name (SF Mono), for the menu.
        var name: String
        /// NSFontManager's weight scale (0–15, 5 regular) and whether it is italic: the menu's order, and how a face is
        /// matched in another family.
        var weight: Int
        var italic: Bool
    }

    /// `family`'s faces, lightest first, upright before italic; the regular one's id is "".
    static func faces(family: String) -> [Face] {
        if family.isEmpty {
            var out: [Face] = []
            for (i, w) in SystemFace.weights.enumerated() {
                for it in [false, true] {
                    let f = SystemFace(weight: w.weight, italic: it)
                    out.append(Face(id: f.token, name: SystemFace.name(f), weight: [2, 3, 4, 5, 6, 8, 9, 10, 12][i], italic: it))
                }
            }
            return out
        }
        let regular = font(family: family, face: "", size: 12).fontName
        let members = NSFontManager.shared.availableMembers(ofFontFamily: family) ?? []
        let out = members.compactMap { m -> Face? in
            guard m.count >= 4, let ps = m[0] as? String, let name = m[1] as? String else { return nil }
            let weight = (m[2] as? Int) ?? (m[2] as? NSNumber)?.intValue ?? 5
            let traits = NSFontTraitMask(rawValue: (m[3] as? UInt) ?? (m[3] as? NSNumber)?.uintValue ?? 0)
            return Face(id: ps == regular ? "" : ps, name: name, weight: weight, italic: traits.contains(.italicFontMask))
        }
        return out.sorted { ($0.weight, $0.italic ? 1 : 0, $0.name) < ($1.weight, $1.italic ? 1 : 0, $1.name) }
    }

    /// The face of `family` closest to `face` of `from`: the same italic and the nearest weight, else regular ("").
    static func closestFace(_ face: String, from: String, in family: String) -> String {
        guard !face.isEmpty, let old = faces(family: from).first(where: { $0.id == face }) else { return "" }
        let candidates = faces(family: family).filter { $0.italic == old.italic }
        return candidates.min { abs($0.weight - old.weight) < abs($1.weight - old.weight) }?.id ?? ""
    }

    /// Installed monospaced families, sorted: those the system flags as fixed pitch plus those whose "i", "M" and
    /// space are equally wide (some fonts, such as patched Nerd Fonts, lack the flag). Hidden families are left out.
    static let families: [String] = {
        let fm = NSFontManager.shared
        var set = Set<String>()
        for n in fm.availableFontNames(with: .fixedPitchFontMask) ?? [] {
            if let fam = NSFont(name: n, size: 12)?.familyName, !fam.hasPrefix(".") { set.insert(fam) }
        }
        for fam in fm.availableFontFamilies where !set.contains(fam) && !fam.hasPrefix(".") {
            guard let f = fm.font(withFamily: fam, traits: [], weight: 5, size: 12) else { continue }
            let w = ["i", "M", " "].map { ($0 as NSString).size(withAttributes: [.font: f]).width }
            if w[0] > 0, abs(w[0] - w[1]) < 0.01, abs(w[0] - w[2]) < 0.01 { set.insert(fam) }
        }
        return set.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }()
}

/// A face of SF Mono as the face setting names it: "medium", "bold-italic"…; "" is regular. Made with
/// `monospacedSystemFont(ofSize:weight:)` plus the italic trait.
struct SystemFace: Equatable, Sendable {
    var weight: NSFont.Weight = .regular
    var italic = false

    /// The weights offered, lightest first, with the token word of each.
    static let weights: [(word: String, weight: NSFont.Weight)] = [
        ("ultralight", .ultraLight), ("thin", .thin), ("light", .light), ("regular", .regular), ("medium", .medium),
        ("semibold", .semibold), ("bold", .bold), ("heavy", .heavy), ("black", .black),
    ]

    init() {}
    init(weight: NSFont.Weight, italic: Bool) { self.weight = weight; self.italic = italic }

    /// The face a token names; nil for a token that names none (it falls back to regular).
    init?(token: String) {
        if token.isEmpty { return }
        var word = token
        if word.hasSuffix("-italic") { italic = true; word.removeLast("-italic".count) }
        guard let w = Self.weights.first(where: { $0.word == word }) else { return nil }
        weight = w.weight
    }

    /// The token ("" for regular).
    var token: String {
        let word = Self.weights.first { $0.weight == weight }?.word ?? "regular"
        if word == "regular" && !italic { return "" }
        return italic ? word + "-italic" : word
    }

    /// "Medium", "Bold Italic"…, in the app's language. "Media" alone is the sidebar density (Cosy), so the medium
    /// weight has its own key, with a Spanish entry.
    static func name(_ f: SystemFace) -> String {
        let names: [(NSFont.Weight, String)] = [
            (.ultraLight, L("Ultrafina")), (.thin, L("Fina")), (.light, L("Ligera")),
            (.regular, L("Normal")), (.medium, L("Media (grosor de letra)")), (.semibold, L("Seminegrita")),
            (.bold, L("Negrita")), (.heavy, L("Gruesa")), (.black, L("Negra")),
        ]
        let w = names.first { $0.0 == f.weight }?.1 ?? L("Normal")
        if !f.italic { return w }
        return f.weight == .regular ? L("Cursiva") : String(format: L("%@ cursiva"), w)
    }
}

extension NSColor {
    private static func isDark(_ a: NSAppearance) -> Bool {
        a.bestMatch(from: [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua, .accessibilityHighContrastVibrantDark]) != nil
    }
    private static func hex(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
    /// Trial switch (`VOLA_SYSTEM_ACCENT=1` in the environment): Vola's own accent becomes the system's
    /// (`controlAccentColor`) everywhere the code uses `brand` / `brandText`, including the windows' tint. The default is
    /// unchanged. The asset catalog's AccentColor (Info.plist `NSAccentColorName`, build-app.sh), which macOS gives the
    /// native controls while the system accent is Multicolour, cannot be switched from here: a build without that key
    /// is needed for that part.
    static let usesSystemAccent = ProcessInfo.processInfo.environment["VOLA_SYSTEM_ACCENT"] == "1"
    /// Vola's accent for filled shapes (buttons, selection, switches): the blue of the icon.
    /// #296B9E on light backgrounds (5.7:1 against white), #317FA5 in dark mode.
    static let brand: NSColor = usesSystemAccent ? .controlAccentColor : NSColor(name: nil) { isDark($0) ? hex(0x317FA5) : hex(0x296B9E) }
    /// The accent as text or a thin glyph (pills, check marks, badges): lighter in dark mode, where #317FA5 is too dim to read.
    static let brandText: NSColor = usesSystemAccent ? .controlAccentColor : NSColor(name: nil) { isDark($0) ? hex(0x5AA7CC) : hex(0x296B9E) }
}

extension Color {
    static let brand = Color(nsColor: .brand)
    static let brandText = Color(nsColor: .brandText)
}

// MARK: - Chrome surface

/// The chrome surface: the bands of controls around the content (the request editor's header block, the response's
/// status line with its section tabs, the response's bottom bars, the tab strip or tab column) on one grey a step
/// apart from the content (editors, lists, the response body, text fields), which keeps the window's white (dark: its
/// near black), with the hairline the bands already have where they meet it. Solid, not a material: a material inside
/// the window has only the content under it, so it would show nothing through, and it goes flat in a background window
/// and with Reduce Transparency; one colour is the same in all of them. Applied with `chromeSurface()`.
///
/// Push buttons and pop-ups on it are drawn as light keys (`SurfaceKeyButtonStyle`): the system's grey push button
/// would sink into the grey. Everything else keeps its own look, and the same controls elsewhere (the content, sheets,
/// popovers, Settings) keep the system's.
enum ChromeSurface {
    /// Light: a cool grey 1.09:1 from the content's white. Dark: a step lighter than the content, #1E1E1E
    /// (`controlBackgroundColor`, under the request editor and the response): 1.10:1. Not lighter: coloured text on the
    /// surface (method names, the accent) would keep less than 90% of its contrast on the content (#2A2A2C kept 86%).
    /// Checked by `SelfTestChromeSurface`.
    static let surfaceHex: (light: UInt32, dark: UInt32) = (0xF5F5F7, 0x262628)
    /// A key: white (dark: a step lighter than the surface), a hairline edge and a very faint shadow; darker while
    /// pressed and never different under the pointer. Disabled: a slot of the surface's own colour inside the hairline,
    /// with fainter text, so enabled and disabled never look alike.
    static let keyHex: (light: UInt32, dark: UInt32) = (0xFFFFFF, 0x3A3A3D)
    static let keyPressedHex: (light: UInt32, dark: UInt32) = (0xE4E4E8, 0x303033)
    static let keyEdgeHex: (light: UInt32, dark: UInt32) = (0xD2D2D7, 0x505054)
    static let keyTextHex: (light: UInt32, dark: UInt32) = (0x1D1D1F, 0xF2F2F4)
    static let keyDestructiveTextHex: (light: UInt32, dark: UInt32) = (0xA3221B, 0xFF9A91)
    static let keyDisabledTextHex: (light: UInt32, dark: UInt32) = (0xA1A1A6, 0x6E6E73)

    static let surface = CodeTheme.dynamic(surfaceHex.light, surfaceHex.dark)
    static let key = CodeTheme.dynamic(keyHex.light, keyHex.dark)
    static let keyPressed = CodeTheme.dynamic(keyPressedHex.light, keyPressedHex.dark)
    static let keyEdge = CodeTheme.dynamic(keyEdgeHex.light, keyEdgeHex.dark)
    static let keyText = CodeTheme.dynamic(keyTextHex.light, keyTextHex.dark)
    static let keyDestructiveText = CodeTheme.dynamic(keyDestructiveTextHex.light, keyDestructiveTextHex.dark)
    static let keyDisabledText = CodeTheme.dynamic(keyDisabledTextHex.light, keyDisabledTextHex.dark)

    /// A key's fill. The pointer is taken only to say, here and in the self-test, that it changes nothing: only a
    /// press darkens a key (the owner's rule: no change under the pointer).
    static func keyFill(enabled: Bool, pressed: Bool, hovering: Bool) -> NSColor {
        guard enabled else { return surface }
        return pressed ? keyPressed : key
    }

    /// A key's text: the label colour of the key, red for a destructive one, fainter when disabled.
    static func keyTextColor(enabled: Bool, destructive: Bool) -> NSColor {
        guard enabled else { return keyDisabledText }
        return destructive ? keyDestructiveText : keyText
    }
}

extension Color {
    static let chromeSurface = Color(nsColor: ChromeSurface.surface)
}

extension EnvironmentValues {
    /// Set by `chromeSurface()`: the view is on the chrome surface, where push buttons and pop-ups are keys.
    @Entry var onChromeSurface: Bool = false
    /// Appearance › Liquid Glass is on (set once for the main window's views): the bands are glass panels.
    @Entry var liquidGlass: Bool = false
}

/// `chromeSurface()`: the flat chrome surface with its keys, or with Liquid Glass on a floating glass panel whose
/// buttons are the system's glass ones.
private struct ChromeSurfaceModifier: ViewModifier {
    @Environment(\.liquidGlass) private var glass
    func body(content: Content) -> some View {
        if glass {
            content.buttonStyle(SurfaceKeyButtonStyle(glass: true))
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 8).padding(.vertical, 6)
        } else {
            content.buttonStyle(SurfaceKeyButtonStyle())
                .environment(\.onChromeSurface, true)
                .background(Color.chromeSurface, ignoresSafeAreaEdges: [])
        }
    }
}

/// `glassSheet()`: with Liquid Glass on, the push buttons of a sheet are glass ones.
private struct GlassSheetModifier: ViewModifier {
    @Environment(\.liquidGlass) private var glass
    func body(content: Content) -> some View {
        if glass { content.buttonStyle(SurfaceKeyButtonStyle(glass: true)) } else { content }
    }
}

/// `glassPanel()`: with Liquid Glass on, a list or a column of a sheet is a glass panel (its own background hidden).
private struct GlassPanelModifier: ViewModifier {
    let padding: CGFloat
    @Environment(\.liquidGlass) private var glass
    func body(content: Content) -> some View {
        if glass {
            content.scrollContentBackground(.hidden).padding(padding)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12))
        } else {
            content
        }
    }
}

extension View {
    /// With Liquid Glass on, glass push buttons in a sheet; nothing otherwise.
    func glassSheet() -> some View { modifier(GlassSheetModifier()) }
    /// With Liquid Glass on, the view as a glass panel; nothing otherwise.
    func glassPanel(padding: CGFloat = 4) -> some View { modifier(GlassPanelModifier(padding: padding)) }

    /// The chrome surface behind the view, full width, and its push buttons drawn as keys (a button that asks for
    /// another style, such as Send's or a borderless glyph, keeps it). The hairline where it meets the content is the
    /// `Divider` each band has. The colour stays within the view: a background reaches into the safe areas by default.
    func chromeSurface() -> some View {
        modifier(ChromeSurfaceModifier())
    }

    /// A `Menu` on the chrome surface drawn as a key with the menu's indicator (a `Menu` given a button style draws no
    /// indicator of its own). Elsewhere the menu is left as it is.
    func surfaceMenu(_ indicator: SurfaceKeyButtonStyle.Indicator = .pullDown) -> some View {
        modifier(SurfaceMenuModifier(indicator: indicator))
    }
}

private struct SurfaceMenuModifier: ViewModifier {
    let indicator: SurfaceKeyButtonStyle.Indicator
    @Environment(\.onChromeSurface) private var onSurface
    @Environment(\.liquidGlass) private var glass
    func body(content: Content) -> some View {
        if onSurface {
            content.menuStyle(.button).menuIndicator(.hidden).buttonStyle(SurfaceKeyButtonStyle(indicator: indicator))
        } else if glass {
            content.menuStyle(.button).menuIndicator(.hidden).buttonStyle(SurfaceKeyButtonStyle(indicator: indicator, glass: true))
        } else {
            content
        }
    }
}

/// A push button on the chrome surface, drawn as a light key (`ChromeSurface`). Set by `chromeSurface()` for the
/// buttons inside it; a `Menu` takes it too (`surfaceMenu`), and `SurfacePicker` draws its pop-up with it. No hover
/// state and no focus ring of its own (macOS draws its ring when keyboard navigation is on).
struct SurfaceKeyButtonStyle: ButtonStyle {
    /// The arrows of a pop-up (a value to pick) or the chevron of a pull-down menu, after the label.
    enum Indicator { case none, popUp, pullDown }
    var indicator: Indicator = .none
    /// On a glass panel (Liquid Glass on): a quiet translucent key with the text's own colour. The system's glass
    /// button takes the accent colour there, as text or as fill, and reads badly on the dark glass.
    var glass = false

    func makeBody(configuration: Configuration) -> some View { SurfaceKeyBody(configuration: configuration, indicator: indicator, glass: glass) }
}

private struct SurfaceKeyBody: View {
    let configuration: ButtonStyleConfiguration
    let indicator: SurfaceKeyButtonStyle.Indicator
    var glass = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var controlSize

    var body: some View {
        let small = controlSize == .small || controlSize == .mini
        let pressed = enabled && configuration.isPressed
        let destructive = configuration.role == .destructive
        let fill: Color = glass ? Color.primary.opacity(!enabled ? 0.04 : (pressed ? 0.18 : 0.10))
                                : Color(nsColor: ChromeSurface.keyFill(enabled: enabled, pressed: pressed, hovering: false))
        let text: Color = glass ? (destructive ? Color.red : Color.primary).opacity(enabled ? 1 : 0.4)
                                : Color(nsColor: ChromeSurface.keyTextColor(enabled: enabled, destructive: destructive))
        let edge: Color = glass ? Color.primary.opacity(0.10) : Color(nsColor: ChromeSurface.keyEdge)
        let shape = RoundedRectangle(cornerRadius: small ? 6 : 7, style: .continuous)
        return HStack(spacing: 4) {
            // Never narrower than its label, as the system's push button: in a pane too narrow for the bar the
            // label must not shrink away and leave an empty key.
            configuration.label
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            if indicator != .none {
                Spacer(minLength: 2)
                Image(systemName: indicator == .popUp ? "chevron.up.chevron.down" : "chevron.down")
                    .font(.system(size: small ? 8 : 9, weight: .semibold))
                    .foregroundStyle(text)
            }
        }
        .font(.system(size: small ? 11 : 13))
        // The label's own colour where it sets one (the method's colour in its pop-up); the key's text otherwise.
        .foregroundStyle(text)
        .padding(.horizontal, small ? 8 : 10)
        .frame(minHeight: small ? 20 : 24)
        .background {
            shape.fill(fill)
                .overlay(shape.strokeBorder(edge, lineWidth: 0.5))
                .shadow(color: .black.opacity(enabled && !pressed && !glass ? 0.08 : 0), radius: 0.5, y: 0.5)
        }
        .contentShape(shape)
    }
}

/// A pop-up that picks a value: on the chrome surface a key that opens the choices as a menu (a `Picker` draws the
/// system's grey pop-up whatever button style it is given), elsewhere the system's pop-up as before. `options` are the
/// picker's items (`Text(…).tag(value)`, dividers); `label` is what the key shows for the current value.
struct SurfacePicker<Value: Hashable, Options: View, KeyLabel: View>: View {
    @Binding var selection: Value
    @ViewBuilder var options: () -> Options
    @ViewBuilder var label: () -> KeyLabel
    @Environment(\.onChromeSurface) private var onSurface
    @Environment(\.liquidGlass) private var glass

    var body: some View {
        if onSurface {
            Menu {
                Picker("", selection: $selection) { options() }
                    .pickerStyle(.inline).labelsHidden()
            } label: {
                label()
            }
            .menuStyle(.button).menuIndicator(.hidden)
            .buttonStyle(SurfaceKeyButtonStyle(indicator: .popUp))
        } else if glass {
            // A glass key as wide as its current value (the system's pop-up is as wide as its widest choice).
            Menu {
                Picker("", selection: $selection) { options() }
                    .pickerStyle(.inline).labelsHidden()
            } label: {
                label()
            }
            .menuStyle(.button).menuIndicator(.hidden)
            .buttonStyle(SurfaceKeyButtonStyle(indicator: .popUp, glass: true))
        } else {
            Picker("", selection: $selection) { options() }
                .labelsHidden()
        }
    }
}

extension CollectionFile {
    /// A copy for export: multi-line query and header values on one line.
    func compactedValues() -> CollectionFile {
        var f = self
        f.headers = f.headers?.map(Self.compact)
        f.collection = f.collection?.map(Self.compact)
        return f
    }

    private static func compact(_ kv: KV) -> KV { var k = kv; k.value = QueryFormat.compact(k.value); return k }

    private static func compact(_ item: Item) -> Item {
        switch item {
        case .folder(var fo):
            fo.headers = fo.headers?.map(compact)
            fo.children = fo.children?.map(compact)
            return .folder(fo)
        case .request(var r):
            r.parameters = r.parameters?.map(compact)
            r.headers = r.headers?.map(compact)
            return .request(r)
        case .other: return item
        }
    }
}
