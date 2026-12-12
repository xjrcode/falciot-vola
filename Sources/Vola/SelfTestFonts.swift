import AppKit
import SwiftUI

/// The code font (Settings › Appearance › Code): faces of SF Mono and of an installed family, values stored before
/// faces existed, and the pop-up buttons that choose family and face (MECHANICS.md › Self-test notes). Writes no
/// preference: the pop-ups are hosted with bindings of their own.
enum SelfTestFonts {
    typealias Result = SelfTestSidebar.Result

    @MainActor static func run() async -> (results: [Result], info: [String]) {
        var results: [Result] = [], info: [String] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: what)) }
        let fm = NSFontManager.shared
        func weight(_ f: NSFont) -> Int { fm.weight(of: f) }
        func isItalic(_ f: NSFont) -> Bool { f.fontDescriptor.symbolicTraits.contains(.italic) }

        // SF Mono: nine weights, upright and italic; "" is regular, tokens such as "bold-italic".
        let sys = MonoFont.faces(family: "")
        check(sys.count == 18 && sys.first?.id == "ultralight" && sys.contains { $0.id == "" } && sys.contains { $0.id == "bold-italic" }
              && Set(sys.map(\.id)).count == sys.count, "fonts: SF Mono offers its nine weights, upright and italic, regular as \"\"")
        let regular = MonoFont.font(family: "", face: "", size: 13), bold = MonoFont.font(family: "", face: "bold", size: 13)
        let lightItalic = MonoFont.font(family: "", face: "light-italic", size: 13)
        check(weight(bold) > weight(regular) && weight(lightItalic) < weight(regular) && isItalic(lightItalic) && !isItalic(regular),
              "fonts: SF Mono's bold is heavier, its light italic lighter and italic")
        check(regular.fontName == NSFont.monospacedSystemFont(ofSize: 13, weight: .regular).fontName,
              "fonts: no face stored is the font as before (SF Mono regular)")

        // An installed family: its members by PostScript name (Menlo ships with macOS).
        if fm.availableFontFamilies.contains("Menlo") {
            let menlo = MonoFont.faces(family: "Menlo")
            let before = fm.font(withFamily: "Menlo", traits: [], weight: 5, size: 13)
            check(menlo.contains { $0.id == "" } && menlo.contains { $0.id == "Menlo-Bold" } && menlo.contains { $0.id == "Menlo-Italic" },
                  "fonts: Menlo's faces are its members, regular as \"\"")
            check(MonoFont.font(family: "Menlo", face: "", size: 13).fontName == before?.fontName
                  && MonoFont.font(family: "Menlo", face: "Menlo-Bold", size: 13).fontName == "Menlo-Bold",
                  "fonts: a family stored before faces keeps its regular face; a chosen face is used")
            check(MonoFont.closestFace("Menlo-Bold", from: "Menlo", in: "") == "bold"
                  && MonoFont.closestFace("bold-italic", from: "", in: "Menlo") == "Menlo-BoldItalic"
                  && MonoFont.closestFace("", from: "Menlo", in: "") == "",
                  "fonts: changing family keeps the nearest face (weight and italic)")
            check(MonoFont.normalized(family: "", face: "Menlo-Bold").face == "" && MonoFont.normalized(family: "Menlo", face: "bold").face == "",
                  "fonts: a face the family does not have falls back to regular")
        } else {
            info.append("SKIP fonts: Menlo is not installed")
        }
        check(MonoFont.normalized(family: "No Such Family \(UUID().uuidString.prefix(6))", face: "bold") == (family: "", face: ""),
              "fonts: a family that is not installed falls back to SF Mono regular")
        check(SystemFace(token: "nonsense") == nil && SystemFace(token: "")?.token == "" && SystemFace(token: "semibold-italic")?.token == "semibold-italic",
              "fonts: face tokens read and write back")

        // The pop-ups: AppKit pop-up buttons (not pull-down), the chosen item selected and ticked, also for the
        // default ("" when nothing is stored), and the first item when the value names none.
        func popUp<V: View>(_ view: V) async -> NSPopUpButton? {
            let host = NSHostingView(rootView: view)
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
            w.contentView = host
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            func find(_ v: NSView) -> NSPopUpButton? { (v as? NSPopUpButton) ?? v.subviews.lazy.compactMap(find).first }
            let p = find(host)
            w.contentView = nil
            return p
        }
        func ticked(_ p: NSPopUpButton?, _ id: String) -> Bool {
            guard let p, !p.pullsDown, let item = p.selectedItem else { return false }
            return (item.representedObject as? String) == id && item.state == .on
                && p.itemArray.filter { $0.state == .on }.count == 1
        }
        let family = await popUp(CodeFontFamilyPopUp(family: .constant("")))
        check(ticked(family, "") && family?.titleOfSelectedItem == L("Del sistema (SF Mono)"),
              "fonts: family menu with nothing stored opens on SF Mono, ticked")
        if let other = MonoFont.families.first {
            check(ticked(await popUp(CodeFontFamilyPopUp(family: .constant(other))), other), "fonts: family menu opens on the stored family, ticked")
        }
        check(ticked(await popUp(CodeFontFacePopUp(family: "", face: .constant(""))), ""), "fonts: face menu with nothing stored opens on Regular, ticked")
        check(ticked(await popUp(CodeFontFacePopUp(family: "", face: .constant("bold-italic"))), "bold-italic"), "fonts: face menu opens on the stored face, ticked")
        check(ticked(await popUp(ValuePopUp(items: [.init(id: "a", title: "A"), .init(id: "b", title: "B")], selection: .constant("zz"), identifier: "t")), "a"),
              "fonts: a value that names no item ticks the first one, and only that one")
        return (results, info)
    }
}
