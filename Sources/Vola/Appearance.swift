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
