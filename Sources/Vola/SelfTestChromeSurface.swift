import SwiftUI
import AppKit

/// The chrome surface (`ChromeSurface`, `chromeSurface()`), light and dark:
/// - as colours: the surface apart from the content; text, push buttons and pop-ups drawn as keys (text at least 4.5:1
///   at rest and pressed, the fill a step apart from the surface and the hairline edge apart from both, the same under
///   the pointer and darker pressed, disabled a slot of the surface's colour with fainter text); the coloured texts
///   that sit on it (methods, variables, the response's warning) and the secondary captions keeping at least 90% of
///   their contrast on the content; the bare glyphs at least 3:1;
/// - as drawn, off screen: a view under `chromeSurface()` told it is on the surface and one elsewhere not; a push button
///   and a `SurfacePicker` on the surface drawn as keys, disabled as a slot, and the same controls elsewhere left to the
///   system; then the real `ContentView` on a read-only model with invented data (one request with an XML response):
///   the request's header block, the response's status line and its tabs row, the response's bottom bar and (tabs on
///   the side) the tab column painted with the surface, the request's and the response's content not, and apart from it.
enum SelfTestChromeSurface {
    struct Result: Sendable { let ok: Bool; let what: String }

    static func run() async -> (results: [Result], info: [String]) {
        var results: [Result] = [], info: [String] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: what)) }

        let colourChecks: (checks: [(Bool, String)], info: [String]) = await MainActor.run { colours() }
        info += colourChecks.info
        for (ok, what) in colourChecks.checks { check(ok, what) }
        let controlChecks: [(Bool, String)] = await MainActor.run { controls() }
        for (ok, what) in controlChecks { check(ok, what) }
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let window = await windowChecks(name)
            info.append(contentsOf: window.info)
            for (ok, what) in window.checks { check(ok, what) }
        }
        return (results, info)
    }

    // MARK: colours

    /// `c` as `name` draws it, opaque: a translucent colour is laid over `under` (itself already resolved).
    @MainActor
    static func resolved(_ c: NSColor, _ name: NSAppearance.Name, over under: NSColor = .white) -> NSColor {
        var out = NSColor.black
        NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
            guard let s = c.usingColorSpace(.sRGB) else { return }
            let opaque = NSColor(srgbRed: s.redComponent, green: s.greenComponent, blue: s.blueComponent, alpha: 1)
            out = s.alphaComponent < 1 ? SelfTestGroups.over(opaque, s.alphaComponent, under) : opaque
        }
        return out
    }

    static func hex(_ c: NSColor) -> String {
        guard let s = c.usingColorSpace(.sRGB) else { return "?" }
        return String(format: "%02X%02X%02X", Int((s.redComponent * 255).rounded()), Int((s.greenComponent * 255).rounded()), Int((s.blueComponent * 255).rounded()))
    }

    static func f(_ v: CGFloat) -> String { String(format: "%.2f", v) }

    @MainActor
    static func colours() -> (checks: [(Bool, String)], info: [String]) {
        var out: [(Bool, String)] = [], info: [String] = []
        func check(_ ok: Bool, _ what: String) { out.append((ok, what)) }
        let ratio = SelfTestGroups.ratio
        typealias C = ChromeSurface
        let looks: [(NSAppearance.Name, String, UInt32)] = [(.aqua, "light", C.surfaceHex.light), (.darkAqua, "dark", C.surfaceHex.dark)]
        for (name, label, want) in looks {
            let surface = resolved(C.surface, name)
            check(hex(surface) == String(format: "%06X", want), "chrome surface \(label): \(hex(surface))")
            // The content around the bands: the response (controlBackgroundColor), text fields and editors
            // (textBackgroundColor), the request editor (the window's background). The drawn window is checked below too.
            let contents: [(String, NSColor)] = [("control background", resolved(.controlBackgroundColor, name)),
                                                 ("text background", resolved(.textBackgroundColor, name)),
                                                 ("window background", resolved(.windowBackgroundColor, name))]
            for (what, c) in contents {
                let r = ratio(surface, c)
                info.append("INFO chrome surface \(label): \(what) \(hex(c)), \(f(r)):1 from the surface")
                if what != "window background" || label == "dark" {
                    check(r >= 1.08, "chrome surface \(label): apart from the \(what) \(hex(c)) (\(f(r)):1, at least 1.08)")
                }
            }
            let white = resolved(.controlBackgroundColor, name)
            let text = resolved(.labelColor, name, over: surface)
            check(ratio(text, surface) >= 4.5, "chrome surface \(label): text on it \(f(ratio(text, surface))):1")

            // Keys. White on #F5F5F7 is only 1.09:1, so the hairline edge carries the shape (at least 1.3:1 from the
            // surface, 1.15:1 from the key's fill); the fill only has to be a step apart.
            let key = resolved(C.keyFill(enabled: true, pressed: false, hovering: false), name)
            let pressed = resolved(C.keyFill(enabled: true, pressed: true, hovering: false), name)
            let hover = resolved(C.keyFill(enabled: true, pressed: false, hovering: true), name)
            let edge = resolved(C.keyEdge, name)
            let ktext = resolved(C.keyTextColor(enabled: true, destructive: false), name)
            let red = resolved(C.keyTextColor(enabled: true, destructive: true), name)
            let states: [(String, NSColor)] = [("at rest", key), ("pressed", pressed)]
            for (what, c) in states {
                check(ratio(ktext, c) >= 4.5 && ratio(red, c) >= 4.5,
                      "chrome surface \(label): a key's text \(what) \(f(ratio(ktext, c))):1, destructive \(f(ratio(red, c))):1")
                check(ratio(edge, c) >= 1.15, "chrome surface \(label): a key's hairline apart from its fill \(what) (\(f(ratio(edge, c))):1)")
            }
            check(ratio(key, surface) >= 1.08, "chrome surface \(label): a key at rest apart from the surface (\(f(ratio(key, surface))):1, at least 1.08)")
            check(ratio(edge, surface) >= 1.3, "chrome surface \(label): a key's hairline apart from the surface (\(f(ratio(edge, surface))):1, at least 1.3)")
            check(hex(hover) == hex(key) && ratio(pressed, key) >= 1.1 && luminance(pressed) < luminance(key),
                  "chrome surface \(label): a key is the same under the pointer and darker pressed (\(f(ratio(pressed, key))):1)")
            let slot = resolved(C.keyFill(enabled: false, pressed: false, hovering: false), name)
            let dim = resolved(C.keyTextColor(enabled: false, destructive: false), name)
            check(hex(slot) == hex(surface), "chrome surface \(label): a disabled key is a slot of the surface's colour")
            check(ratio(key, slot) >= 1.08, "chrome surface \(label): enabled and disabled keys apart (\(f(ratio(key, slot))):1)")
            check(ratio(dim, slot) < 3 && ratio(ktext, key) - ratio(dim, slot) >= 4,
                  "chrome surface \(label): a disabled key's text \(f(ratio(dim, slot))):1, clearly fainter than enabled (\(f(ratio(ktext, key))):1)")

            // Texts with a colour of their own that sit on the surface keep at least 90% of their contrast on the content.
            var coloured: [(String, NSColor)] = [("secondary caption", .secondaryLabelColor), ("variable", ValueColors.variable),
                                                 ("warning orange", .systemOrange)]
            for m in httpMethods + ["GQL", "GQLM", "GQLS"] { coloured.append((m, NSColor(methodColor(m)))) }
            var lowest = CGFloat.infinity, bad: [String] = []
            for (what, c) in coloured {
                let on = ratio(resolved(c, name, over: surface), surface), off = ratio(resolved(c, name, over: white), white)
                lowest = min(lowest, on / off)
                if on < 0.9 * off { bad.append("\(what) \(f(on)) vs \(f(off))") }
                info.append("INFO chrome surface \(label): \(what) \(f(on)):1 on it, \(f(off)):1 on the content")
            }
            check(bad.isEmpty, "chrome surface \(label): captions, method names, variables and the warning keep at least 90% of their contrast on the content (lowest \(Int((lowest * 100).rounded()))%; \(bad))")
            // Bare glyphs (the request's … menu, the resolved URL's copy button, the history, the filter's icon).
            let glyphs: [(String, NSColor)] = [("sidebar", Palette.sidebarGlyph), ("secondary", .secondaryLabelColor), ("icon button", SecondaryButtonStyle.glyph)]
            for (what, c) in glyphs {
                let r = ratio(resolved(c, name, over: surface), surface)
                check(r >= 3, "chrome surface \(label): a bare \(what) glyph \(f(r)):1")
            }
        }
        return (out, info)
    }

    static func luminance(_ c: NSColor) -> CGFloat { SelfTestGroups.luminance(c) }

    // MARK: controls, drawn

    private struct Probe: View {
        let seen: (Bool) -> Void
        @Environment(\.onChromeSurface) private var on
        var body: some View { Color.clear.frame(width: 4, height: 4).onAppear { seen(on) } }
    }

    @MainActor
    static func controls() -> [(Bool, String)] {
        var out: [(Bool, String)] = []
        func check(_ ok: Bool, _ what: String) { out.append((ok, what)) }
        var flag: Bool?
        _ = host(AnyView(Probe { flag = $0 }.chromeSurface()), .aqua, NSSize(width: 20, height: 20))
        check(flag == true, "chrome surface: a view under chromeSurface() is told it is on the surface")
        flag = nil
        _ = host(AnyView(Probe { flag = $0 }), .aqua, NSSize(width: 20, height: 20))
        check(flag == false, "chrome surface: a view elsewhere is not")

        let size = NSSize(width: 220, height: 40)
        let looks: [(NSAppearance.Name, String)] = [(.aqua, "light"), (.darkAqua, "dark")]
        for (name, label) in looks {
            func block(_ c: NSColor) -> UInt32? {
                let s = NSSize(width: 20, height: 20)
                return host(AnyView(Color(nsColor: c)), name, s).flatMap { pixel($0, 10, 10, s) }
            }
            let key = block(ChromeSurface.key), surface = block(ChromeSurface.surface)
            // An empty label, so the middle of the control is its fill.
            func button(_ enabled: Bool) -> some View {
                HStack { Button {} label: { Color.clear.frame(width: 120, height: 14) }.disabled(!enabled); Spacer() }.padding(8).buttonStyle(SecondaryButtonStyle())   // as `appChrome()` sets it
            }
            func picker() -> some View {
                HStack {
                    SurfacePicker(selection: .constant("a")) { Text(verbatim: "a").tag("a") } label: { Color.clear.frame(width: 120, height: 14) }
                        .fixedSize()
                    Spacer()
                }
                .padding(8)
            }
            let cases: [(String, AnyView, UInt32?, Bool)] = [
                ("a push button on the surface is a key", AnyView(button(true).chromeSurface()), key, true),
                ("a disabled push button on the surface is a slot of the surface", AnyView(button(false).chromeSurface()), surface, true),
                ("a pop-up on the surface is a key", AnyView(picker().chromeSurface()), key, true),
                ("a push button elsewhere is not drawn with the key's fill", AnyView(button(true)), key, false),
                ("a pop-up elsewhere is not drawn with the key's fill", AnyView(picker()), key, false),
            ]
            for (what, view, want, same) in cases {
                // Only in light, and only that the key's fill is not used: the system's own control does not draw into
                // the cached display (it reads as black), so its look is not measured here.
                if !same && label == "dark" { continue }
                let got = host(view, name, size).flatMap { pixel($0, 68, 20, size) }
                let near = got != nil && want != nil && close(got!, want!)
                check(near == same, "chrome surface \(label): \(what) (\(got.map { String(format: "%06X", $0) } ?? "none"))")
            }
        }
        return out
    }

    // MARK: the real window

    @MainActor
    static func makeWindow(_ name: NSAppearance.Name) -> (NSWindow, AppModel) {
        let m = AppModel(readOnly: true)
        var c = CollectionFile()
        c.name = "Surface test"
        var r = Request(); r.name = "List items"; r.url = "https://api.example.com/items.xml"; r.meta.sortKey = Num(1)
        r.parameters = [KV(name: "limit", value: "3")]
        c.collection = [.request(r)]
        m.docs = [CollectionDoc(file: c, url: URL(fileURLWithPath: "/dev/null"))]
        m.selectedCollectionID = m.docs.first?.id
        m.settings.verticalTabs = false
        var res = StoredResponse(requestID: r.id)
        res.statusCode = 200; res.statusMessage = "OK"; res.url = r.url
        res.headers = [HeaderPair(name: "Content-Type", value: "application/xml")]
        res.body = Data("<items>\n  <item id=\"1\"/>\n  <item id=\"2\"/>\n</items>\n".utf8); res.bytesRead = res.body.count
        m.responses[r.id] = [res]
        m.openTabs = []; m.selection = nil
        let w = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 1400, height: 800),
                         styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.appearance = NSAppearance(named: name)
        w.contentView = NSHostingView(rootView: ContentView().environment(m))
        w.setFrameOrigin(NSPoint(x: -6000, y: -6000))
        w.orderBack(nil)
        m.openPermanent(.item(r.id))
        return (w, m)
    }

    static func windowChecks(_ name: NSAppearance.Name) async -> (checks: [(Bool, String)], info: [String]) {
        let label = name == .aqua ? "light" : "dark"
        let (window, model) = await MainActor.run { makeWindow(name) }
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        var result = await MainActor.run { measure(window, name, label, vertical: false) }
        // The tabs as a column on the side: the column is painted too.
        await MainActor.run { model.settings.verticalTabs = true }
        try? await Task.sleep(nanoseconds: 800_000_000)
        let side = await MainActor.run { measure(window, name, label, vertical: true) }
        result.checks += side.checks
        result.info += side.info
        await MainActor.run { window.orderOut(nil); window.close() }
        return result
    }

    /// The window's bands and content, sampled from its own drawing (`cacheDisplay`), against the surface drawn the
    /// same way in a window of the same kind (the cached display is not exactly sRGB, and differs by kind of window).
    @MainActor
    static func measure(_ window: NSWindow, _ name: NSAppearance.Name, _ label: String, vertical: Bool) -> (checks: [(Bool, String)], info: [String]) {
        var out: [(Bool, String)] = [], info: [String] = []
        func check(_ ok: Bool, _ what: String) { out.append((ok, what)) }
        guard let content = window.contentView else { return ([(false, "chrome surface \(label): the window drawn")], []) }
        let root = content.superview ?? content
        root.layoutSubtreeIfNeeded()
        func all<T: NSView>(_ type: T.Type) -> [T] {
            func walk(_ v: NSView) -> [T] { ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap(walk) }
            return walk(root)
        }
        let segments = all(SegmentAnchorView.self)
        let fields = all(NSTextField.self)
        guard let request = segments.first(where: { $0.count == 6 && $0.index == 0 }), let response = segments.first(where: { $0.count == 4 && $0.index == 0 }),
              let filter = fields.first(where: { ($0.placeholderString ?? $0.placeholderAttributedString?.string ?? "").contains("XPath") }),
              let body = all(FoldingTextView.self).first?.enclosingScrollView,
              let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) else {
            return ([(false, "chrome surface \(label): the window's request tabs, response tabs, filter field and response body found")], [])
        }
        root.cacheDisplay(in: root.bounds, to: rep)
        /// A view's frame in `root`, from the top left.
        func frame(_ v: NSView) -> CGRect {
            let r = v.convert(v.bounds, to: root)
            return root.isFlipped ? r : CGRect(x: r.minX, y: root.bounds.height - r.maxY, width: r.width, height: r.height)
        }
        let rq = frame(request), rs = frame(response), fl = frame(filter), pane = frame(body).minX
        let swatch = NSSize(width: 200, height: 200)
        guard let ref = host(AnyView(Color.chromeSurface), name, swatch, titled: true).flatMap({ pixel($0, 100, 150, swatch) }) else {
            return ([(false, "chrome surface \(label): the reference drawn")], [])
        }
        var points: [(String, CGFloat, CGFloat, Bool)] = []
        if vertical {
            // The column ends 1 pt (its divider) before the detail, whose header block starts 12 pt before its tabs.
            points = [("tab column", rq.minX - 13 - 100, root.bounds.height - 40, true)]
        } else {
            points = [
                ("request header block, beside its tabs", rq.minX - 6, rq.midY, true),
                ("request content", rq.minX - 6, rq.maxY + 60, false),
                ("response status line", pane + 4, rs.minY - 4, true),
                ("response tabs row", pane + 4, rs.midY, true),
                ("response body", rs.maxX - 4, rs.maxY + 150, false),
                ("response bottom bar, filter row", pane + 4, fl.midY, true),
                ("response bottom bar, below the filter", fl.minX + 4, fl.maxY + 3, true),
            ]
        }
        var samples: [String: UInt32] = [:]
        for (what, x, y, on) in points {
            let got = pixel(rep, x, y, root.bounds.size)
            samples[what] = got
            let isSurface = got.map { close($0, ref) } ?? false
            check(got != nil && isSurface == on,
                  "chrome surface \(label), the real window: \(what) at (\(Int(x)), \(Int(y))) \(on ? "on" : "off") the surface (\(got.map { String(format: "%06X", $0) } ?? "none"), surface \(String(format: "%06X", ref)))")
        }
        for what in ["request content", "response body"] {
            guard let c = samples[what] else { continue }
            let r = SelfTestGroups.ratio(SelfTestGroups.rgb(c), SelfTestGroups.rgb(ref))
            info.append("INFO chrome surface \(label), the real window: \(what) \(String(format: "%06X", c)), \(f(r)):1 from the surface as drawn")
            // As drawn here the colours are not exact sRGB (the exact ones are checked above): a step apart is enough.
            check(r >= 1.05, "chrome surface \(label), the real window: \(what) apart from the surface (\(f(r)):1 as drawn)")
        }
        return (out, info)
    }

    // MARK: drawing helpers

    /// The view drawn in an off-screen window in `appearance`, as a bitmap of the window's content.
    @MainActor
    static func host(_ view: AnyView, _ appearance: NSAppearance.Name, _ size: NSSize, titled: Bool = false) -> NSBitmapImageRep? {
        let style: NSWindow.StyleMask = titled ? [.titled, .resizable, .fullSizeContentView] : [.borderless]
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: style, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.appearance = NSAppearance(named: appearance)
        w.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        let h = NSHostingView(rootView: view.frame(width: size.width, height: size.height, alignment: .topLeading))
        w.contentView = h
        w.orderBack(nil)
        defer { w.orderOut(nil); w.close() }
        let end = Date().addingTimeInterval(0.4)
        while Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
        // A titled window is captured as the real one is: its frame view, content and title bar together.
        let root: NSView = titled ? (h.superview ?? h) : h
        root.layoutSubtreeIfNeeded()
        root.displayIfNeeded()
        guard let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { return nil }
        root.cacheDisplay(in: root.bounds, to: rep)
        return rep
    }

    /// The pixel at (x, y) in points from the top left of a bitmap of `size` points, as sRGB 0xRRGGBB.
    static func pixel(_ rep: NSBitmapImageRep, _ x: CGFloat, _ y: CGFloat, _ size: NSSize) -> UInt32? {
        let sx = CGFloat(rep.pixelsWide) / size.width, sy = CGFloat(rep.pixelsHigh) / size.height
        let px = Int(x * sx), py = Int(y * sy)
        guard px >= 0, py >= 0, px < rep.pixelsWide, py < rep.pixelsHigh,
              let c = rep.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) else { return nil }
        func b(_ v: CGFloat) -> UInt32 { UInt32(max(0, min(255, (v * 255).rounded()))) }
        return b(c.redComponent) << 16 | b(c.greenComponent) << 8 | b(c.blueComponent)
    }

    static func close(_ a: UInt32, _ b: UInt32) -> Bool {
        [UInt32(16), 8, 0].allSatisfy { s in abs(Int(a >> s & 255) - Int(b >> s & 255)) <= 3 }
    }
}
