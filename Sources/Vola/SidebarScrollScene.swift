import AppKit
import QuartzCore

/// `--ui-demo sidebar-scroll` (test aid): scrolls the main window's sidebar and times the frames.
///
/// The read-only model is given an invented collection (10 folders of 29 requests, "Folder 01" / "Request 001"…,
/// every folder open: 300 rows plus the header and the collection; nothing is read or written). The main window is
/// moved to the space shown now without activating the app. One continuous 24 pt scroll-wheel event a frame is sent
/// straight to the window (`NSWindow.sendEvent`) at the middle of the sidebar. A display link on the window records
/// when each frame is shown. Four passes of one second each, down and up in turn, half a second
/// apart. One line per pass: frames, median and 95th percentile of the frame interval, intervals over 16.7 ms and
/// over 33 ms, and over 1.5 times the display's own frame time; how far the list moved; events sent.
///
/// Used to decide on making the window unmovable while it scrolls (as the sibling app does, so AppKit has no drag
/// region under the hidden title bar to work out on each frame): on a 60 Hz display, with and without it, every pass
/// had its median and 95th percentile at one frame and no frame over 33 ms, so Vola does not do it (MECHANICS.md).
///
/// The numbers only mean something for a window that is on screen: with the screen locked or the window covered,
/// the scene prints `SIDEBAR-SCROLL INVALID …` instead of them, and exits 2.
@MainActor
enum SidebarScrollScene {
    static func run(_ main: NSWindow?) async {
        guard let w = main else { print("SIDEBAR-SCROLL INVALID no main window"); fflush(stdout); exit(2) }
        let model = AppDelegate.model
        let (doc, folders) = inventedCollection()
        model.openTabs = []
        model.selection = nil
        model.docs = [doc]
        model.selectedCollectionID = doc.id
        model.settings.expandedFolders = folders
        w.setContentSize(NSSize(width: 1280, height: 800))
        w.center()
        // The window SwiftUI opens for an app started in the background can sit on another space (`isOnActiveSpace`
        // false): AppKit has it ordered in, the window server does not draw it, and `.canJoinAllSpaces` does not bring
        // it over. Moved to the space shown now and ordered in again, it is drawn without activating the app. If not,
        // for this scene only (the owner accepts a brief focus change): a regular app, then activated. For this run only.
        func state(_ step: String) {
            print("SIDEBAR-SCROLL step=\(step) visible=\(w.isVisible) occlusionVisible=\(w.occlusionState.contains(.visible)) "
                  + "activeSpace=\(w.isOnActiveSpace) active=\(NSApp.isActive) ownOnScreen=\(ownWindowsOnScreen())")
            fflush(stdout)
        }
        func waitVisible(_ ms: Int) async -> Bool {
            for _ in 0..<(ms / 100) {
                if w.occlusionState.contains(.visible) { return true }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return w.occlusionState.contains(.visible)
        }
        state("found")
        w.orderOut(nil)
        w.collectionBehavior = w.collectionBehavior.subtracting([.canJoinAllSpaces, .stationary]).union(.moveToActiveSpace)
        w.orderFrontRegardless()
        var shown = await waitVisible(1500)
        state("moveToActiveSpace")
        if !shown {
            NSApp.setActivationPolicy(.regular)
            w.orderFrontRegardless()
            shown = await waitVisible(1500)
            state("regular")
        }
        if !shown {
            NSApp.activate()
            w.makeKeyAndOrderFront(nil)
            shown = await waitVisible(2000)
            state("activated")
        }
        try? await Task.sleep(for: .milliseconds(700))

        func invalid() -> String? {
            if let s = CGSessionCopyCurrentDictionary() as? [String: Any], (s["CGSSessionScreenIsLocked"] as? Bool) == true { return "screen locked" }
            if !w.isVisible { return "window not visible" }
            if !w.occlusionState.contains(.visible) {
                // Only this window's own entry: whether the window server has it on screen.
                let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(w.windowNumber)) as? [[String: Any]])?.first
                return "window covered or off screen (occlusionState \(w.occlusionState.rawValue), on active space \(w.isOnActiveSpace), "
                    + "on screen per window server \(info?[kCGWindowIsOnscreen as String].map { "\($0)" } ?? "?"), app active \(NSApp.isActive), "
                    + "frame \(NSStringFromRect(w.frame)), level \(w.level.rawValue), this app's windows on screen \(ownWindowsOnScreen()))"
            }
            return nil
        }
        if let why = invalid() { print("SIDEBAR-SCROLL INVALID \(why): no numbers"); fflush(stdout); exit(2) }
        guard let table = sidebarTable(in: w), let scroll = table.enclosingScrollView else {
            print("SIDEBAR-SCROLL INVALID sidebar list not found"); fflush(stdout); exit(2)
        }
        let rows = table.numberOfRows
        let center = table.visibleRect.isEmpty ? NSPoint(x: table.bounds.midX, y: table.bounds.midY)
            : NSPoint(x: table.visibleRect.midX, y: table.visibleRect.midY)
        // The event goes straight to the window and carries no window of its own, so its location is read as a point
        // in the window: given as a display point (top-left origin) that converts back to it.
        let inWindow = table.convert(center, to: nil)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let driver = ScrollDriver(window: w, point: CGPoint(x: inWindow.x, y: primaryHeight - inWindow.y))
        let link = w.displayLink(target: driver, selector: #selector(ScrollDriver.tick(_:)))
        link.add(to: .main, forMode: .common)
        defer { link.invalidate() }
        let hz = w.screen?.maximumFramesPerSecond ?? 0
        print("SIDEBAR-SCROLL setup rows=\(rows) refresh=\(hz)Hz "
              + "fullSizeContentView=\(w.styleMask.contains(.fullSizeContentView)) titlebarAppearsTransparent=\(w.titlebarAppearsTransparent) "
              + "movable=\(w.isMovable) window=\(Int(w.frame.width))x\(Int(w.frame.height))")
        fflush(stdout)

        var anyInvalid: String?
        for pass in 1...4 {
            let startOffset = scroll.contentView.bounds.origin.y
            driver.start(delta: pass % 2 == 1 ? -24 : 24)
            try? await Task.sleep(for: .seconds(1))
            let sample = driver.stop()
            let moved = abs(scroll.contentView.bounds.origin.y - startOffset)
            if let why = invalid() { anyInvalid = why; break }
            let iv = sample.intervals.sorted()
            func pct(_ p: Double) -> Double { iv.isEmpty ? 0 : iv[min(iv.count - 1, Int((Double(iv.count - 1) * p).rounded()))] }
            let period = hz > 0 ? 1000 / Double(hz) : 16.7
            print(String(format: "SIDEBAR-SCROLL pass=%d frames=%d median=%.2fms p95=%.2fms over16.7=%d over33=%d late=%d scrolled=%.0fpt events=%d",
                         pass, sample.intervals.count + 1, pct(0.5), pct(0.95), iv.filter { $0 > 16.7 }.count, iv.filter { $0 > 33 }.count,
                         iv.filter { $0 > period * 1.5 }.count, moved, sample.sent))
            fflush(stdout)
            try? await Task.sleep(for: .milliseconds(500))
        }
        if let why = anyInvalid { print("SIDEBAR-SCROLL INVALID \(why) during the run: no numbers"); fflush(stdout); exit(2) }
        print("SIDEBAR-SCROLL done movableAfter=\(w.isMovable)"); fflush(stdout)
        exit(0)
    }

    /// 10 folders of 29 requests, all invented ("Folder 01", "Request 001", example.com).
    static func inventedCollection() -> (CollectionDoc, [String]) {
        var c = CollectionFile(); c.name = "Scroll test"
        let methods = ["GET", "POST", "PUT", "PATCH", "DELETE"]
        var items: [Item] = [], folders: [String] = []
        var n = 0
        for f in 1...10 {
            var folder = Folder(); folder.name = String(format: "Folder %02d", f)
            folder.children = (1...29).map { _ in
                n += 1
                var r = Request(); r.name = String(format: "Request %03d", n); r.method = methods[n % methods.count]
                r.url = "https://example.com/items/\(n)"
                return .request(r)
            }
            folders.append(folder.id)
            items.append(.folder(folder))
        }
        c.collection = items
        return (CollectionDoc(file: c, url: URL(fileURLWithPath: "/dev/null")), folders)
    }

    /// How many of this process's own windows the window server has on screen (no other app's entry is kept).
    static func ownWindowsOnScreen() -> Int {
        let all = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
        return all.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid() }.count
    }

    /// The leftmost table of the window: the sidebar's list.
    static func sidebarTable(in w: NSWindow) -> NSTableView? {
        func all(_ v: NSView) -> [NSTableView] { (v as? NSTableView).map { [$0] } ?? v.subviews.flatMap(all) }
        guard let root = w.contentView else { return nil }
        return all(root).min { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
    }
}

/// Posts one scroll event a frame while running, and keeps the frame times.
@MainActor
final class ScrollDriver: NSObject {
    /// Frame intervals in ms; frames; scroll events sent.
    struct Sample { var intervals: [Double] = []; var ticks = 0; var sent = 0 }
    private let window: NSWindow
    private let point: CGPoint
    private var delta: Int32 = 0
    private var running = false
    private var last: CFTimeInterval?
    private var sample = Sample()

    init(window: NSWindow, point: CGPoint) { self.window = window; self.point = point }

    func start(delta: Int32) { self.delta = delta; sample = Sample(); last = nil; running = true }
    func stop() -> Sample { running = false; return sample }

    @objc func tick(_ link: CADisplayLink) {
        guard running else { return }
        if let l = last { sample.intervals.append((link.timestamp - l) * 1000) }
        last = link.timestamp
        sample.ticks += 1
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0) else { return }
        cg.location = point
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        guard let e = NSEvent(cgEvent: cg) else { return }
        // Straight to the window (`NSWindow.sendEvent`: the view under the point scrolls), as the sibling app's scene does.
        // A synthetic event posted to the app's queue or to this process does not reach the window: `NSApp.postEvent`
        // gets an event with no window, which the app drops, and `postToPid` events did not arrive at all. This route
        // skips the app's event monitors.
        window.sendEvent(e)
        sample.sent += 1
    }
}
