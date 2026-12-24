import AppKit
import SwiftUI

/// `--screenshot <file.png>`: open without taking focus, draw ~120 frames, save the window as PNG, quit.
let screenshotPath: String? = {
    let args = CommandLine.arguments
    if let i = args.firstIndex(of: "--screenshot"), i + 1 < args.count { return args[i + 1] }
    return nil
}()

/// `--ui-demo text:<caret>:<text> | help:<caret>:<text> | settings:<tab> | about`: test aid for pictures of the
/// autocomplete list, its help popover, Settings and the About window. Puts `<text>` in the first template field with
/// the caret at `<caret>` (UTF-16) and opens the list (or the help), or opens the window; prints the window numbers
/// (for `screencapture -l`) and quits 6 s later. Nothing is stored (the model is read-only, as in `--screenshot`).
/// One argument: AppKit takes loose arguments for files to open, and then opens no window.
/// Also `settings-scroll`, `ctrltab`, `titlezoom` (the title bar's double-click, TitleZoomScene.swift) and
/// `sidebar-scroll` (frame times while the sidebar scrolls, SidebarScrollScene.swift),
/// and `open:environments | open:collections | open:graphql | open:graphql-assistant | open:bc-module | open:bc-assistant`:
/// the main window with that sheet or popover open, a GraphQL request on its query, or the first Business Central module
/// on its page (with invented findings; `bc-assistant` also opens its assistant) (`UIDemoOpen`), for the website's pictures.
let uiDemo: [String]? = {
    let args = CommandLine.arguments
    guard let i = args.firstIndex(of: "--ui-demo"), i + 1 < args.count else { return nil }
    return args[i + 1].split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
}()

/// What `--ui-demo open:<what>` asks the main window to open. Only a read-only run (`--ui-demo`) sets it.
enum UIDemoOpen {
    static let target: String? = uiDemo?.first == "open" && (uiDemo?.count ?? 0) >= 2 ? uiDemo?[1] : nil
    static func wants(_ what: String) -> Bool { target == what }
}

@main
enum Entry {
    static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--selftest"), i + 2 < args.count {
            let folder = URL(fileURLWithPath: args[i + 1])
            let base = args[i + 2]
            // The main run loop keeps running on the main thread, so checks that need the main actor (the model, the
            // MCP server) can run, and so can the ones that build AppKit views (`dispatchMain` gives up the main thread).
            Task.detached { exit(await SelfTest.run(folder: folder, baseURL: base)) }
            while true { RunLoop.main.run(until: .distantFuture) }
        }
        // `--import-report <file>`: what importing that file would bring, as counts and the banner's notes; nothing is
        // stored and no name or value of the file is printed (MECHANICS.md › Hoppscotch).
        if let i = args.firstIndex(of: "--import-report"), i + 1 < args.count {
            do {
                let r = try Importer.fromFile(URL(fileURLWithPath: args[i + 1]))
                let subs = r.collections.map { $0.environments?.subEnvironments?.count ?? 0 }
                print("collections \(r.collections.count) folders \(r.folders) requests \(r.requests) environments \(r.environments.count) sub-environments \(subs)")
                for n in r.notes { print("note: " + n) }
                exit(0)
            } catch {
                print("refused: " + error.localizedDescription)
                exit(1)
            }
        }
        DefaultsMigration.run()
        VolaApp.main()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let model = AppModel(readOnly: screenshotPath != nil || uiDemo != nil)

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Shown without activating the app, so a check never steals focus (unless `--active` asks for it, below).
        if screenshotPath != nil || uiDemo != nil, !CommandLine.arguments.contains("--active") { NSApp.setActivationPolicy(.accessory) }
        AppTheme.apply()
        // Test aid: `--appearance dark|light` forces the appearance of this run only (nothing is stored).
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--appearance"), i + 1 < args.count {
            NSApp.appearance = NSAppearance(named: args[i + 1] == "dark" ? .darkAqua : .aqua)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ctrl-Tab / Ctrl-Shift-Tab: tabs in recently used order (Tabs.swift).
        TabSwitchKeys.shared.install(Self.model)
        // Test aid: `--window-size 1440 900` (or `--window-size 1440x900`, the form to use with `--ui-demo`: AppKit takes a
        // loose argument for a file to open, and then opens no window) gives this run's main window that content size.
        let args = CommandLine.arguments
        let size: (Double, Double)? = {
            guard let i = args.firstIndex(of: "--window-size"), i + 1 < args.count else { return nil }
            let one = args[i + 1].split(separator: "x").compactMap { Double($0) }
            if one.count == 2 { return (one[0], one[1]) }
            if i + 2 < args.count, let w = Double(args[i + 1]), let h = Double(args[i + 2]) { return (w, h) }
            return nil
        }()
        if let (w, h) = size {
            // The window may open late (an app started in the background has none until it is asked for one).
            Task { @MainActor in
                for _ in 0..<100 {
                    try? await Task.sleep(for: .milliseconds(300))
                    if let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.identifier?.rawValue.contains("main") == true }) {
                        window.setContentSize(NSSize(width: w, height: h))
                        window.center()
                        // `--window-past-left <pt>` (website pictures): the window starts that far past the screen's left
                        // edge, so a popover near its left side is kept on the screen, and so inside the window.
                        if let k = args.firstIndex(of: "--window-past-left"), k + 1 < args.count, let past = Double(args[k + 1]),
                           let screen = window.screen ?? NSScreen.main {
                            window.setFrameOrigin(NSPoint(x: screen.frame.minX - past, y: window.frame.minY))
                        }
                        return
                    }
                }
            }
        }
        // The Finder's "Show Hash in Vola" (FinderService.swift).
        if screenshotPath == nil, uiDemo == nil || uiDemo?.first == "service" {
            NSApp.servicesProvider = FinderService.shared
            // macOS looks for new services when it sees fit: asked now, the menu item is there without logging out.
            NSUpdateDynamicServices()
        }
        if let demo = uiDemo { Task { @MainActor in await Self.runUIDemo(demo) }; return }
        guard let path = screenshotPath else {
            Self.model.applyMCP()
            // Automatic updates (Updates.swift): never in the runs above, nor in a test or a separate profile.
            AppUpdater.shared.start()
            return
        }
        Task { @MainActor in
            var window: NSWindow?
            for frame in 0..<120 {
                try? await Task.sleep(for: .milliseconds(16))
                // A locked session shows no window; the content can still be drawn off screen.
                window = NSApp.windows.first { $0.isVisible && $0.contentView != nil }
                    ?? NSApp.windows.first { $0.contentView != nil && $0.canBecomeMain }
                if frame == 0 { window?.setContentSize(NSSize(width: 1280, height: 800)) }
                window?.contentView?.needsDisplay = true
            }
            if let w = window { Self.saveWindowPNG(w, to: path) }
            NSApp.terminate(nil)
        }
    }

    private static func runUIDemo(_ demo: [String]) async {
        TemplateCompletionController.keepsListWhenInactive = true
        var main: NSWindow?
        for _ in 0..<50 where main == nil {
            try? await Task.sleep(for: .milliseconds(200))
            main = NSApp.windows.first { $0.identifier?.rawValue.contains("main") == true }
        }
        // An app that is never activated may keep its window ordered out.
        // The test scenes (`settings-scroll`, `ctrltab`) put it behind every other window instead.
        let behind = ["settings-scroll", "ctrltab", "tabs"].contains(demo.first ?? "")
        if let w = main, behind { w.orderBack(nil) } else if let w = main, !w.isVisible { w.orderFrontRegardless() }
        // `--active` (website pictures only): the app comes to the front and the window is key, so it is drawn as in
        // use (coloured window buttons, accent-coloured default buttons). Without it a run never takes the focus.
        if CommandLine.arguments.contains("--active"), !behind, let w = main {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
            w.makeKeyAndOrderFront(nil)
        }
        try? await Task.sleep(for: .milliseconds(800))
        func firstField(_ v: NSView) -> TemplateTextView? {
            if let t = v as? TemplateTextView, !t.visibleRect.isEmpty { return t }
            for s in v.subviews { if let t = firstField(s) { return t } }
            return nil
        }
        switch demo.first {
        case "text", "help":
            guard demo.count >= 3, let caret = Int(demo[1]), let root = main?.contentView, let tv = firstField(root) else { break }
            main?.makeFirstResponder(tv)
            tv.insertText(demo[2], replacementRange: NSRange(location: 0, length: (tv.string as NSString).length))
            tv.setSelectedRange(NSRange(location: min(caret, (tv.string as NSString).length), length: 0))
            try? await Task.sleep(for: .milliseconds(300))
            if demo[0] == "help" { tv.completion?.showHelp() } else { tv.completion?.openManually() }
        case "settings":
            if demo.count >= 2 { SettingsView.initialTab = demo[1] }
            // `settings:general:shown`, `:edit` or `:edit+shown`: the encryption key revealed and/or being changed (demo key).
            if demo.count >= 3 { SecretKeyRow.demoShown = demo[2].contains("shown"); SecretKeyRow.demoEditing = demo[2].contains("edit") }
            // The app menu's Settings… item (⌘,): the action alone finds no responder in an app that is not active.
            if let appMenu = NSApp.mainMenu?.items.first?.submenu,
               let k = appMenu.items.firstIndex(where: { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command }) {
                appMenu.performActionForItem(at: k)
            } else {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }
        case "settings-scroll":
            // `settings-scroll:<tab|all>:<height>:<folder>`: every page at a small height, top and bottom.
            await runSettingsScroll(demo)
            return
        case "tabs":
            // Read-only screenshot fixture with multiple requests and a selected tab in the middle.
            let requests = model.docs.flatMap { ($0.file.collection ?? []).allRequests }.prefix(4)
            for request in requests { model.openPermanent(.item(request.id)) }
            if model.openTabs.count > 1 { model.activate(model.openTabs[1]) }
        case "ctrltab":
            // `ctrltab`: Ctrl-Tab with real key events posted to the main window; exits 0 when all checks pass.
            await runCtrlTabTest(main)
            return
        case "titlezoom":
            // `titlezoom`: the title bar's double-click on the empty top band (TitleZoomScene.swift); exits 0 when all pass.
            await TitleZoomScene.run(main)
            return
        case "sidebar-scroll":
            // `sidebar-scroll`: frame times while the sidebar scrolls (SidebarScrollScene.swift); in front, on screen.
            await SidebarScrollScene.run(main)
            return
        case "date-card":
            // `date-card[:headers|headers-text|cookies|timeline[:max-age]]`: that section of the response (the body without
            // one) and the card of its first date, or of its first `Max-Age`, as the pointer resting on it shows it.
            let section = demo.count >= 2 ? demo[1] : "", maxAge = demo.count >= 3
            if !section.isEmpty, let s = model.selection {
                let view = model.viewState(for: s)
                if section.hasPrefix("headers") { view.setHeadersRaw(section == "headers-text") }
                view.responseTab = section == "cookies" ? .cookies : section == "timeline" ? .timeline : .headers
                try? await Task.sleep(for: .milliseconds(700))
            }
            func texts(_ v: NSView) -> [NSTextView] { (v is FoldingTextView || v is HintTextView ? [v as! NSTextView] : []) + v.subviews.flatMap(texts) }
            func hover(_ v: NSTextView) -> CodeDateHover? { (v as? FoldingTextView)?.dates ?? (v as? HintTextView)?.dates }
            if let w = main, let root = w.contentView {
                find: for tv in texts(root) {
                    for k in 0..<min((tv.string as NSString).length, 20_000) {
                        guard let d = hover(tv)?.date(atCharacter: k), d.isMaxAge == maxAge else { continue }
                        (maxAge ? DateHintPanel.maxAge : .shared).showForPicture(d.moment, at: w.convertToScreen(tv.convert(d.rect, to: nil)), in: w)
                        break find
                    }
                }
            }
        case "utilities":
            // `utilities:<page>` (`UtilitiesModel.loadDemo`): the Utilities window on that page, with invented values.
            // Through its menu item (⇧⌘U), as a person opens it; a value of a response asks with the notification.
            UtilitiesModel.shared.loadDemo(demo.count >= 2 ? demo[1] : "jwt")
            if let menu = NSApp.mainMenu?.items.compactMap(\.submenu).first(where: { $0.title == L("Utilidades") }),
               let k = menu.items.firstIndex(where: { $0.keyEquivalent.lowercased() == "u" && $0.keyEquivalentModifierMask.contains(.command) }) {
                print("utilities: opened by the menu, items \(menu.items.filter { !$0.isSeparatorItem }.map(\.title))")
                menu.performActionForItem(at: k)
            } else {
                NotificationCenter.default.post(name: .volaOpenUtilities, object: nil)
            }
            // `utilities:<page>:<width>x<height>`: at another size, as if a person had resized it (never under its smallest).
            let size = demo.count >= 3 ? demo[2].split(separator: "x").compactMap { Double($0) } : []
            if size.count == 2 {
                try? await Task.sleep(for: .milliseconds(600))
                if let w = NSApp.windows.first(where: { $0.isVisible && $0.title == L("Utilidades") }) {
                    w.setContentSize(NSSize(width: max(size[0], w.contentMinSize.width), height: max(size[1], w.contentMinSize.height)))
                }
            }
        case "service":
            // `service`: waits up to a minute for a file from the Finder's service, and shows it without taking focus.
            for _ in 0..<300 where FinderService.shared.taken == 0 { try? await Task.sleep(for: .milliseconds(200)) }
            print("service: taken \(FinderService.shared.taken) file=\(UtilitiesModel.shared.hash.file?.lastPathComponent ?? "-")")
        case "about":
            // `about`: the standard About window.
            Self.showAbout()
        default:
            break
        }
        try? await Task.sleep(for: .milliseconds(1500))
        // `--ui-demo-shots <folder>`: each visible window (a sheet is a window of its own) also drawn by the app itself to
        // `<folder>/window-<number>.png`, where `screencapture -l` cannot be used (no screen recording permission).
        let args = CommandLine.arguments
        let shots = args.firstIndex(of: "--ui-demo-shots").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        for w in NSApp.windows where w.isVisible {
            print("UIDEMO window=\(w.windowNumber) class=\(type(of: w)) frame=\(NSStringFromRect(w.frame)) key=\(w.isKeyWindow) active=\(NSApp.isActive)")
            if let shots { saveWindowPNG(w, to: shots + "/window-\(w.windowNumber).png") }
        }
        fflush(stdout)
        // Time for the pictures, then quit (no one has to stop the process).
        try? await Task.sleep(for: .seconds(6))
        NSApp.terminate(nil)
        // An open sheet cancels `terminate`; a demo run has a read-only model and nothing to save.
        exit(0)
    }

    /// Opens Settings, then for each page: its natural size; then a screen that leaves only `<height>` pt for the
    /// page (`SettingsDemo.screenLimitOverride`), so the window fits itself to it, with a picture at the top and one
    /// scrolled to the bottom (`<folder>/<tab>-natural|top|bottom.png`), and one line of numbers per state. At the end
    /// the window is asked for 100 pt (as a person resizing it would) to show the minimum it keeps. The windows are
    /// put behind every other window, so the run never covers anything; the pictures are drawn by the app itself.
    private static func runSettingsScroll(_ demo: [String]) async {
        let rest = demo.count >= 3 ? demo[2].split(separator: ":", maxSplits: 1).map(String.init) : []
        let tabs = demo.count >= 2 && demo[1] != "all" ? [demo[1]] : ["general", "appearance", "network", "mcp"]
        let height = Double(rest.first ?? "") ?? 360
        let folder = rest.count > 1 ? rest[1] : NSTemporaryDirectory()
        SettingsView.initialTab = tabs[0]
        if let appMenu = NSApp.mainMenu?.items.first?.submenu,
           let k = appMenu.items.firstIndex(where: { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command }) {
            appMenu.performActionForItem(at: k)
        }
        var settings: NSWindow?
        for _ in 0..<50 where settings == nil {
            try? await Task.sleep(for: .milliseconds(100))
            settings = NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true }
        }
        guard let w = settings else { print("SETTINGS FAIL no window"); fflush(stdout); exit(1) }
        for win in NSApp.windows where win.isVisible { win.orderBack(nil) }
        func pause() async { try? await Task.sleep(for: .milliseconds(700)) }
        func report(_ tab: String, _ state: String) {
            let g = SettingsDemo.geometry
            let content = w.contentLayoutRect.size
            let bottomReached = g.offset + g.visible >= g.content - 1
            print("SETTINGS tab=\(tab) state=\(state) number=\(w.windowNumber) window=\(Int(w.frame.width))x\(Int(w.frame.height)) layout=\(Int(content.width))x\(Int(content.height)) "
                  + "page=\(Int(g.content)) visible=\(Int(g.visible)) offset=\(Int(g.offset)) bottomReached=\(bottomReached) "
                  + "screenLimit=\(SettingsDemo.screenLimit.map { String(Int($0)) } ?? "-") resizable=\(w.styleMask.contains(.resizable)) "
                  + "minContent=\(Int(w.contentMinSize.height)) maxContent=\(w.contentMaxSize.height > 10_000 ? "∞" : String(Int(w.contentMaxSize.height)))")
            fflush(stdout)
        }
        // Time after each state for an outside `screencapture -l <number>`: it draws the toolbar's glass and the
        // scroll edge effect, which the app's own picture (`cacheDisplay`) cannot.
        func hold() async { try? await Task.sleep(for: .milliseconds(1500)) }
        for tab in tabs {
            SettingsDemo.screenLimitOverride = nil
            NotificationCenter.default.post(name: SettingsDemo.showTab, object: tab)
            await pause()
            NotificationCenter.default.post(name: NSWindow.didChangeScreenNotification, object: w)   // fit again
            await pause()
            report(tab, "natural")
            saveWindowPNG(w, to: folder + "/\(tab)-natural.png")
            await hold()
            SettingsDemo.screenLimitOverride = height
            NotificationCenter.default.post(name: NSWindow.didChangeScreenNotification, object: w)
            await pause()
            NotificationCenter.default.post(name: SettingsDemo.scroll, object: "top")
            await pause()
            report(tab, "top")
            saveWindowPNG(w, to: folder + "/\(tab)-top.png")
            await hold()
            NotificationCenter.default.post(name: SettingsDemo.scroll, object: "bottom")
            await pause()
            report(tab, "bottom")
            saveWindowPNG(w, to: folder + "/\(tab)-bottom.png")
            await hold()
        }
        // Asked for less than the minimum: the line shows what the window keeps (`contentMinSize` from the page).
        w.setContentSize(NSSize(width: w.contentRect(forFrameRect: w.frame).width, height: 100))
        await pause()
        report(tabs.last ?? "", "asked-100")
        print("SETTINGS done"); fflush(stdout)
        exit(0)
    }

    /// Real key events, posted to the app's own queue for the main window (`NSApp.postEvent`), so they pass through
    /// the same local monitor a key press does. Tabs 1…5 are opened, then 1, 3 and 5 are visited; the checks follow
    /// the example of MECHANICS.md. Prints one line per check and exits 0 when all pass.
    private static func runCtrlTabTest(_ main: NSWindow?) async {
        guard let w = main else { print("CTRLTAB FAIL no main window"); fflush(stdout); exit(1) }
        w.orderBack(nil)
        let model = Self.model
        // Five tabs from whatever the read-only model shows (the sample collection without a data folder).
        var items: [Selection] = model.docs.flatMap { d in
            (d.file.collection ?? []).allRequests.map { Selection.item($0.id) }
        }
        if let d = model.docs.first { items.append(.collection(d.id)) }
        while items.count < 5 { items.append(model.newQuick()) }
        let t = Array(items.prefix(5))
        model.openTabs = []
        for s in t { model.openPermanent(s) }
        for i in [0, 2, 4] { model.activate(t[i]) }

        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            print("CTRLTAB " + (ok ? "OK   " : "FAIL ") + what); fflush(stdout)
            if !ok { failures += 1 }
        }
        func name(_ s: Selection?) -> String { s.flatMap { t.firstIndex(of: $0) }.map { String($0 + 1) } ?? "?" }
        func post(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags, _ keyCode: UInt16, _ chars: String) async {
            guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: w.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                           isARepeat: false, keyCode: keyCode) else { check(false, "event not created"); return }
            NSApp.postEvent(e, atStart: false)
            try? await Task.sleep(for: .milliseconds(120))
        }
        let ctrlKey: UInt16 = 59, shiftKey: UInt16 = 56
        func ctrlDown() async { await post(.flagsChanged, .control, ctrlKey, "") }
        func ctrlUp() async { await post(.flagsChanged, [], ctrlKey, "") }
        func tab(shift: Bool = false) async {
            await post(.keyDown, shift ? [.control, .shift] : .control, TabSwitchKeys.tabKeyCode, shift ? "\u{19}" : "\t")
            await post(.keyUp, shift ? [.control, .shift] : .control, TabSwitchKeys.tabKeyCode, shift ? "\u{19}" : "\t")
        }

        check(model.selection == t[4], "start on tab 5 (visited 1, 3, 5): \(name(model.selection))")
        await ctrlDown(); await tab()
        check(model.selection == t[2] && model.isWalkingTabs, "Ctrl-Tab → 3, walk in progress: \(name(model.selection))")
        await tab()
        check(model.selection == t[0], "Tab again with Ctrl held → 1: \(name(model.selection))")
        await ctrlUp()
        check(model.selection == t[0] && !model.isWalkingTabs, "Ctrl released → stays on 1, walk ended")
        await ctrlDown(); await tab(); await ctrlUp()
        check(model.selection == t[4], "Ctrl-Tab again → 5: \(name(model.selection))")
        // Order now 5, 1, 3, 4, 2: Ctrl-Shift-Tab walks the other way, wrapping to the least recent.
        await ctrlDown(); await post(.flagsChanged, [.control, .shift], shiftKey, ""); await tab(shift: true)
        check(model.selection == t[1], "Ctrl-Shift-Tab → 2 (least recently used): \(name(model.selection))")
        await tab(shift: true)
        check(model.selection == t[3], "Shift-Tab again → 4: \(name(model.selection))")
        await post(.flagsChanged, .control, shiftKey, ""); await tab()
        check(model.selection == t[1], "Tab without Shift, Ctrl still held → back to 2: \(name(model.selection))")
        await ctrlUp()
        check(!model.isWalkingTabs, "released")
        // Order 2, 5, 1, 3, 4. Closing 5 drops it out of the order.
        model.closeTab(t[4])
        await ctrlDown(); await tab(); await ctrlUp()
        check(model.selection == t[0], "after closing 5, Ctrl-Tab → 1: \(name(model.selection))")
        // A new tab enters at the front.
        let fresh = model.newQuick()
        await ctrlDown(); await tab(); await ctrlUp()
        check(model.selection == t[0], "after opening a new tab, Ctrl-Tab → 1: \(name(model.selection))")
        model.closeTab(fresh)
        // Releasing Ctrl outside the app also ends the walk (the window loses key / the app resigns).
        await ctrlDown(); await tab()
        let walking = model.isWalkingTabs
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        check(walking && !model.isWalkingTabs, "the app going inactive ends the walk")
        await ctrlUp()
        // Other keys are not taken: Command-Tab-like combinations and plain Tab pass.
        let before = model.selection
        await post(.keyDown, [.control, .option], TabSwitchKeys.tabKeyCode, "\t")
        await post(.keyDown, [], TabSwitchKeys.tabKeyCode, "\t")
        check(model.selection == before && !model.isWalkingTabs, "Ctrl-Option-Tab and plain Tab do not switch tabs")
        print(failures == 0 ? "CTRLTAB all passed" : "CTRLTAB \(failures) failed"); fflush(stdout)
        exit(failures == 0 ? 0 : 1)
    }

    /// The standard About window, with the build number in brackets after the version (CFBundleVersion holds the
    /// version itself: see Updates.swift).
    static func showAbout() {
        let build = Bundle.main.infoDictionary?["VolaBuildNumber"] as? String
        NSApp.orderFrontStandardAboutPanel(options: build.map { [.version: $0] } ?? [:])
    }

    private static func saveWindowPNG(_ window: NSWindow, to path: String) {
        guard let view = window.contentView?.superview ?? window.contentView else { return }
        let bounds = view.bounds
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        view.cacheDisplay(in: bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? png.write(to: url)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { Self.model.flushSaves() }
    func applicationDidBecomeActive(_ notification: Notification) { Self.model.reloadIfChangedOnDisk() }
}

struct VolaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var model = AppDelegate.model
    @AppStorage(MonoFont.familyKey) private var monoFamily = ""
    @AppStorage(MonoFont.sizeKey) private var monoSize = MonoFont.defaultSize
    @AppStorage(MonoFont.faceKey) private var monoFace = ""

    var body: some Scene {
        Window("Vola", id: "main") {
            ContentView()
                .environment(model)
                .environment(\.liquidGlass, model.settings.liquidGlass)
                .frame(minWidth: 960, minHeight: 560)
                .id(monoFamily + "|" + monoFace + "|" + String(monoSize))   // code font changed: rebuild the views that cached it
                .appChrome()
        }
        .defaultSize(width: 1280, height: 800)
        // The detail draws the horizontal tabs and actions beside the sidebar toggle.
        .windowStyle(.hiddenTitleBar)
        .commands { VolaCommands(model: model) }

        // Conversions made on the Mac (UtilitiesView.swift); opened from its menu and from a value of a response.
        Window("Utilidades", id: "utilities") {
            UtilitiesView(model: .shared)
                .environment(\.liquidGlass, model.settings.liquidGlass)
                .id(monoFamily + "|" + monoFace + "|" + String(monoSize))
                .appChrome()
        }
        .defaultSize(width: 920, height: 640)
        // It never opens by itself, and has its own menu instead of the Window menu's item.
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Settings {
            SettingsView(onClose: nil).environment(model).appChrome()
        }
    }
}

struct VolaCommands: Commands {
    var model: AppModel
    @Environment(\.openWindow) private var openWindow

    private func post(_ n: Notification.Name) { NotificationCenter.default.post(name: n, object: nil) }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button(L("Acerca de Vola")) { AppDelegate.showAbout() }
            Button(L("Buscar actualizaciones…")) { AppUpdater.shared.checkForUpdates() }
                .disabled(AppUpdater.shared.off != nil || !AppUpdater.shared.canCheck)
                .help(AppUpdater.shared.offExplanation ?? "")
        }
        CommandGroup(replacing: .newItem) {
            Button("Nueva petición") { post(.volaNewRequest) }.keyboardShortcut("n")
            Button("Petición rápida") { model.newQuick() }.keyboardShortcut("t")
            Button("Nueva carpeta") { post(.volaNewFolder) }.keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Nuevo módulo GraphQL") { post(.volaNewGraphQLModule) }
            Button("Nuevo módulo Business Central") { post(.volaNewBusinessCentral) }
            Button("Nueva colección…") { post(.volaNewCollection) }
            Button("Nueva colección desde Swagger…") { post(.volaSwaggerCollection) }
        }
        CommandGroup(after: .newItem) {
            Divider()
            Button("Enviar petición") { post(.volaSendRequest) }.keyboardShortcut(.return, modifiers: .command)
            // The sidebar's context menu has it too. Counted only with several rows selected (it walks the tree).
            let bulk = model.sidebarItems.count > 1 ? model.bulkTargets(model.sidebarItems).requestIDs.count : 0
            Button(bulk == 0 ? L("Editar peticiones seleccionadas…") : bulk == 1 ? L("Editar 1 petición…") : String(format: L("Editar %d peticiones…"), bulk)) {
                post(.volaBulkEdit)
            }
            .disabled(bulk == 0)
            Button("Cerrar pestaña") { if let s = model.selection { model.closeTab(s) } }
                .keyboardShortcut("w", modifiers: [.command, .option])
            Divider()
            Button("Importar colecciones…") { post(.volaImportFile) }.keyboardShortcut("o")
            Button("Exportar colecciones…") { post(.volaExportAll) }.keyboardShortcut("e", modifiers: [.command, .shift])
            Divider()
            Button("Abrir carpeta de datos") { if let u = model.dataFolderURL { NSWorkspace.shared.open(u) } }
        }
        CommandMenu("Utilidades") {
            Button("Abrir Utilidades") { openWindow(id: "utilities") }.keyboardShortcut("u", modifiers: [.command, .shift])
            Divider()
            ForEach(UtilitiesModel.Tool.groups, id: \.title) { group in
                Section(L(group.title)) {
                    ForEach(group.tools, id: \.self) { tool in
                        Button(L(tool.rawValue)) { UtilitiesModel.shared.tool = tool; openWindow(id: "utilities") }
                    }
                }
            }
        }
        // View › Sidebar Density, with a tick on the current one (also Settings › Appearance › Sidebar).
        CommandGroup(after: .sidebar) {
            Picker(L("Densidad de la barra lateral"), selection: Binding(get: { SidebarDensity(setting: model.settings.sidebarDensity) },
                                                                      set: { model.settingBinding(\.sidebarDensity).wrappedValue = $0.rawValue })) {
                ForEach(SidebarDensity.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
            }
        }
    }
}
