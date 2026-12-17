import AppKit

/// `--ui-demo titlezoom` (test aid): a double-click on the empty top band does the title bar's action
/// (`TitleBarDoubleClick`), checked with mouse events posted to the app's own queue (`NSApp.postEvent`, so they pass
/// through the same local monitor a click does) on the read-only model with a few tabs. Run it with the system setting
/// injected for this run only, never written: `-AppleActionOnDoubleClick Maximize|Fill|Minimize|None` (argument
/// domain). Prints `TITLEZOOM OK|FAIL <what>` per check and exits 0 when all pass.
///
/// 1. The reference: what `performZoom` does to this window. AppKit's own title-bar double-click cannot be one:
///    posted events never start it, and the window's top-left corner, the one point where the frame view gets the
///    click, is the resize corner (its double-click moves the edges; the monitor must leave it alone).
/// 2. Horizontal tabs, sidebar shown: empty strip after the tabs, the band beside the traffic lights and the
///    sidebar's top do it; a preview tab does not, and its double-click still makes it permanent; the last tab's close
///    button, the sidebar button, the search field and the content below the band do not.
/// 3. Vertical tabs: the top of the tab column and the empty parts of the request's and the response's first rows (and
///    of a folder's) do it; a preview tab of the column (still made permanent), the request's name, its URL row and the
///    response's section tabs do not.
/// 4. Sidebar hidden, both layouts: the room beside the traffic lights does it.
/// At every step a grid over the band checks that an ordinary hit test never reaches a `TitleBarAreaView`.
@MainActor
enum TitleZoomScene {
    /// Failed checks of the run (a static: kept in a local, the compiler took the final count for always 0).
    private static var fails = 0

    static func run(_ main: NSWindow?) async {
        setvbuf(stdout, nil, _IOLBF, 0)
        func check(_ ok: Bool, _ what: String) { print("TITLEZOOM \(ok ? "OK  " : "FAIL") \(what)"); if !ok { fails += 1 } }
        guard let w = main, let frameView = w.contentView?.superview else { print("TITLEZOOM FAIL no window"); exit(1) }
        let key = TitleBarAction.preferenceKey
        guard let value = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[key] as? String else {
            print("TITLEZOOM FAIL run it with -\(key) <value> (the setting is never read from the system here)")
            exit(1)
        }
        let action = TitleBarAction.from(preference: value)
        print("TITLEZOOM injected \(key)=\(value) → \(action)")
        let model = AppDelegate.model
        let handler = TitleBarDoubleClick.shared
        let requests: [Selection] = model.docs.flatMap { d in (d.file.collection ?? []).allRequests.map { Selection.item($0.id) } }
        guard requests.count >= 3 else { check(false, "the sample collection has 3 requests (\(requests.count))"); exit(1) }
        model.settings.verticalTabs = false
        model.openTabs = []
        model.openPreview(requests[0])
        model.promote(requests[0])
        w.setContentSize(NSSize(width: 1280, height: 800))
        w.center()
        w.orderFrontRegardless()
        try? await Task.sleep(for: .seconds(1.5))
        let h = { w.frame.height }

        func post(_ type: NSEvent.EventType, _ p: NSPoint, _ clicks: Int) {
            if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: clicks,
                                          pressure: type == .leftMouseDown ? 1 : 0) { NSApp.postEvent(e, atStart: false) }
        }
        typealias Outcome = (frame: NSRect, minimized: Bool, before: NSRect)
        func describe(_ o: Outcome) -> String { o.minimized ? "minimised" : o.frame == o.before ? "unchanged" : "frame \(NSStringFromRect(o.frame))" }
        /// A double-click at `p` (points from the window's top left); the window is put back as it was afterwards.
        func outcome(_ p: NSPoint) async -> Outcome {
            let before = w.frame
            let q = NSPoint(x: p.x, y: h() - p.y)
            post(.leftMouseDown, q, 1); post(.leftMouseUp, q, 1)
            try? await Task.sleep(for: .milliseconds(150))
            post(.leftMouseDown, q, 2); post(.leftMouseUp, q, 2)
            try? await Task.sleep(for: .seconds(1.1))
            let o = (w.frame, w.isMiniaturized, before)
            if w.isMiniaturized { w.deminiaturize(nil); try? await Task.sleep(for: .seconds(1.2)) }
            if w.frame != before { w.setFrame(before, display: true); try? await Task.sleep(for: .seconds(0.4)) }
            return o
        }
        func hitName(_ p: NSPoint) -> String {
            " [hit \(frameView.hitTest(NSPoint(x: p.x, y: h() - p.y)).map { String(describing: type(of: $0)).prefix(30) } ?? "nil")]"
        }
        func gridCheck(_ step: String) {
            var reached = 0
            for y in stride(from: 2.0, through: 60, by: 4) {
                for x in stride(from: 2.0, to: w.frame.width, by: 12)
                where frameView.hitTest(NSPoint(x: x, y: h() - y)) is TitleBarAreaView { reached += 1 }
            }
            check(reached == 0, "\(step): an ordinary hit test never reaches the band markers (\(reached) points did)")
        }

        // 1. The reference, and the frame view's corner left to AppKit.
        let start = w.frame
        w.performZoom(nil)
        try? await Task.sleep(for: .seconds(1.1))
        let zoomed = w.frame
        w.setFrame(start, display: true)
        try? await Task.sleep(for: .seconds(0.4))
        check(zoomed != start, "performZoom changes the frame (\(NSStringFromRect(zoomed)))")
        let corner = NSPoint(x: 6, y: 4)
        let cornerHit = frameView.hitTest(NSPoint(x: corner.x, y: h() - corner.y))
        check(cornerHit === frameView, "the top-left corner is the frame view's\(hitName(corner))")
        var n = handler.handled
        let c = await outcome(corner)
        check(handler.handled == n, "the monitor leaves the frame view's corner to AppKit (it did: \(describe(c)))")

        func expected(_ o: Outcome) -> Bool {
            switch action {
            case .zoom: return !o.minimized && o.frame == zoomed
            case .minimize: return o.minimized
            case .none: return !o.minimized && o.frame == o.before
            }
        }
        func yes(_ p: NSPoint, _ what: String) async {
            let n = handler.handled
            let o = await outcome(p)
            check(handler.handled == n + 1 && expected(o), "\(what) at \(Int(p.x)),\(Int(p.y)) does the title bar's action: \(describe(o)), taken \(handler.handled - n)×\(hitName(p))")
        }
        func no(_ p: NSPoint, _ what: String) async {
            let n = handler.handled
            let o = await outcome(p)
            check(handler.handled == n && !o.minimized && o.frame == o.before, "\(what) at \(Int(p.x)),\(Int(p.y)) does not: \(describe(o))\(hitName(p))")
        }
        /// The middle of the first control (button) found along a row, from `x0` rightwards.
        func controls(atY y: CGFloat, from x0: CGFloat, to x1: CGFloat) -> [CGFloat] {
            var out: [CGFloat] = []
            var x = x0
            while x < x1 {
                if let v = frameView.hitTest(NSPoint(x: x, y: h() - y)), let ctl = v as? NSControl ?? v.superview as? NSControl {
                    let r = ctl.convert(ctl.bounds, to: nil)
                    out.append(r.midX)
                    x = r.maxX + 1
                } else {
                    x += 2
                }
            }
            return out
        }
        /// Where the detail starts (the sidebar's right edge, or 0 with the sidebar hidden).
        func sidebarSplit() -> NSSplitView? {
            func find(_ v: NSView) -> NSSplitView? {
                if let s = v as? NSSplitView, s.subviews.count >= 2 { return s }
                for sub in v.subviews { if let s = find(sub) { return s } }
                return nil
            }
            return w.contentView.flatMap(find)
        }
        func detailStart() -> CGFloat {
            guard let s = sidebarSplit() else { return 0 }
            let shown = s.subviews.filter { !$0.isHidden && $0.frame.width > 1 }
            return shown.count >= 2 ? shown[1].convert(shown[1].bounds, to: nil).minX : 0
        }
        func setSidebar(_ shown: Bool) async {
            guard (detailStart() > 1) != shown else { return }
            if let s = sidebarSplit(), let vc = s.delegate as? NSSplitViewController { vc.toggleSidebar(nil) }
            try? await Task.sleep(for: .seconds(1.5))
        }
        /// A request opened as the preview tab; true when it is.
        func preview(_ s: Selection) async -> Bool {
            model.openPreview(s)
            try? await Task.sleep(for: .seconds(1))
            return model.previewTab == s
        }

        // 2. Horizontal tabs, sidebar shown: [request 0] [preview of request 1].
        await setSidebar(true)
        check(await preview(requests[1]), "a preview tab is open (\(model.openTabs.count) tabs)")
        gridCheck("horizontal, sidebar shown")
        var x0 = detailStart()
        let closes = controls(atY: 23, from: x0, to: w.frame.width)
        print("TITLEZOOM strip from \(Int(x0)), close buttons at \(closes.map { Int($0) })")
        if closes.count == model.openTabs.count, closes.count == 2, let last = closes.last {
            await yes(NSPoint(x: last + 150, y: 23), "empty strip after the tabs")
            await yes(NSPoint(x: last + 150, y: 42), "the strip's bottom edge")
            // The preview tab is the last chip; its title sits left of its close button.
            n = handler.handled
            let o = await outcome(NSPoint(x: last - 60, y: 23))
            check(handler.handled == n && o.frame == o.before && !o.minimized && model.previewTab == nil && model.openTabs.contains(requests[1]),
                  "a double-click on the preview tab makes it permanent and does not zoom: \(describe(o)), preview \(model.previewTab.map { "\($0)" } ?? "none")\(hitName(NSPoint(x: last - 60, y: 23)))")
            let tabs = model.openTabs.count
            await no(NSPoint(x: last, y: 23), "the last tab's close button (its first click closes the tab)")
            check(model.openTabs.count == tabs - 1, "…which closed the tab (\(tabs) → \(model.openTabs.count))")
        } else {
            check(false, "the strip's two close buttons were found (\(closes), \(model.openTabs.count) tabs)")
        }
        await yes(NSPoint(x: 160, y: 26), "the band beside the traffic lights")
        await yes(NSPoint(x: 40, y: 46), "the sidebar's top under the traffic lights")
        if let button = controls(atY: 26, from: 200, to: x0).first {
            await no(NSPoint(x: button, y: 26), "the sidebar button")
        } else {
            await no(NSPoint(x: x0 - 40, y: 26), "the sidebar button")
        }
        await setSidebar(true)
        await no(NSPoint(x: 140, y: 72), "the sidebar's search field")
        await no(NSPoint(x: x0 + 300, y: 300), "the content below the band")

        // 3. Vertical tabs, sidebar shown, the preview tab alone: one row at the top of the column (no group names).
        model.settings.verticalTabs = true
        model.openTabs = []
        check(await preview(requests[2]), "vertical: a preview tab is open, alone")
        try? await Task.sleep(for: .seconds(1))
        gridCheck("vertical, sidebar shown")
        x0 = detailStart()
        await yes(NSPoint(x: x0 + 100, y: 46), "the top of the tab column, under its one row")
        // The detail's top in this layout is the first row of the request editor and of the response pane.
        let editor = x0 + CGFloat(UserDefaults.standard.object(forKey: "verticalTabsWidth") as? Double ?? TabColumnDivider.standard)
        await yes(NSPoint(x: w.frame.width - 200, y: 22), "the response's status row")
        await yes(NSPoint(x: w.frame.width - 80, y: 9), "the top edge of the response pane")
        await yes(NSPoint(x: editor + 330, y: 22), "the row of the request's name, after the name")
        if let name = controls(atY: 26, from: editor, to: editor + 360).first {
            await no(NSPoint(x: name, y: 26), "the request's name")
        } else {
            check(false, "the request's name was found")
        }
        await no(NSPoint(x: editor + 250, y: 60), "the request's URL")
        await no(NSPoint(x: w.frame.width - 200, y: 58), "the response's section tabs")
        if let folder = model.docs.lazy.flatMap({ $0.file.collection ?? [] }).compactMap({ i -> String? in
            if case .folder(let f) = i { return f.id } else { return nil } }).first {
            model.openPreview(.item(folder))
            try? await Task.sleep(for: .seconds(1))
            await yes(NSPoint(x: w.frame.width - 200, y: 24), "the row of a folder's name, after the name")
            await no(NSPoint(x: w.frame.width - 200, y: 64), "a folder's section tabs")
            model.openTabs = []
            check(await preview(requests[2]), "vertical: the preview tab is the request's again")
        }
        n = handler.handled
        let row = NSPoint(x: x0 + 70, y: 21)
        let o = await outcome(row)
        check(handler.handled == n && o.frame == o.before && !o.minimized && model.previewTab == nil && model.openTabs.contains(requests[2]),
              "vertical: a double-click on the preview tab makes it permanent and does not zoom: \(describe(o)), preview \(model.previewTab.map { "\($0)" } ?? "none")\(hitName(row))")

        // 4. Sidebar hidden, both layouts.
        await setSidebar(false)
        gridCheck("vertical, sidebar hidden")
        await yes(NSPoint(x: 160, y: 30), "the room above the tab column, beside the traffic lights (vertical)")
        model.settings.verticalTabs = false
        try? await Task.sleep(for: .seconds(1.5))
        gridCheck("horizontal, sidebar hidden")
        await yes(NSPoint(x: 140, y: 44), "the strip's room beside the traffic lights")
        await yes(NSPoint(x: w.frame.width - 60, y: 23), "empty strip after the tabs (sidebar hidden)")
        await setSidebar(true)

        print("TITLEZOOM " + (fails == 0 ? "all passed" : "\(fails) failed"))
        exit(fails == 0 ? 0 : 1)
    }
}
