import SwiftUI
import AppKit
import os

/// Each open tab keeps what it was showing (`TabViewState`): the life of the state as data (made with the defaults,
/// dropped with its tab, a preview tab's new content starts afresh, a collection switch keeps it, quick tabs too, the
/// remembered choices go to a private defaults suite only), the fold and line memory of the code view, and then the
/// real `ContentView` on a read-only model with demo data, in a window that is never shown: sections picked in one tab
/// are found again after visiting another, in both tab layouts, and a body editor and a response body scrolled down
/// come back where they were.
enum SelfTestTabs {
    struct Result: Sendable { let ok: Bool; let what: String }

    /// VOLA_TAB_BENCHMARK=1 compares the first and second pass over the same tab labels after an edit.
    @MainActor private static func benchmark() {
        let model = AppModel(readOnly: true)
        var file = CollectionFile()
        var tabs: [String] = []
        file.collection = (0..<30).map { j in
            var f = Folder()
            f.children = (0..<100).map { i in
                var r = Request()
                r.name = "request \(j) \(i)"
                if j == 29 && i >= 60 { tabs.append(r.id) }
                return .request(r)
            }
            return .folder(f)
        }
        let doc = CollectionDoc(file: file, url: URL(fileURLWithPath: "/dev/null"))
        model.docs = [doc]
        for i in 0..<6 {
            doc.file.name = "Collection \(i)"
            var count = 0
            let t0 = CACurrentMediaTime()
            for id in tabs where model.exists(.item(id)) {
                count += model.tabTitle(.item(id)).count + (model.request(id)?.method.count ?? 0)
            }
            let t1 = CACurrentMediaTime()
            for id in tabs where model.exists(.item(id)) {
                count += model.tabTitle(.item(id)).count + (model.request(id)?.method.count ?? 0)
            }
            let t2 = CACurrentMediaTime()
            print("PERF 3000 requests, 40 tabs, after edit, warm (ms)", (t1 - t0) * 1000, (t2 - t1) * 1000, count)
        }
    }

    @MainActor private static func lookups() -> [(Bool, String)] {
        var out: [(Bool, String)] = []
        // A lookup can stop on a folder, resume inside it, then find a sibling after it.
        let indexed = AppModel(readOnly: true)
        var file = CollectionFile(), outer = Folder(), inner = Folder()
        var first = Request(), last = Request()
        first.name = "First"; last.name = "Last"
        var duplicate = first
        duplicate.name = "Duplicate"
        inner.children = [.request(first)]
        outer.children = [.folder(inner)]
        file.collection = [.folder(outer), .request(duplicate), .request(last)]
        let doc = CollectionDoc(file: file, url: URL(fileURLWithPath: "/dev/null"))
        indexed.docs = [doc]
        out.append((indexed.folder(outer.id)?.id == outer.id && indexed.request(last.id)?.name == "Last"
                    && indexed.tabTitle(.item(first.id)) == "First" && indexed.folder(inner.id)?.id == inner.id,
                    "tab lookup: nested requests, folder tabs and the first duplicate match the collection order"))
        let notified = OSAllocatedUnfairLock(initialState: false)
        _ = withObservationTracking {
            indexed.tabTitle(.item(first.id))
        } onChange: {
            notified.withLock { $0 = true }
        }
        indexed.updateRequest(first.id) { $0.name = "Renamed" }
        out.append((notified.withLock { $0 }, "tab lookup: cached titles still observe changes to their collection"))
        out.append((indexed.tabTitle(.item(first.id)) == "Renamed", "tab lookup: editing a nested request updates its tab"))
        let other = CollectionDoc(file: CollectionFile(), url: URL(fileURLWithPath: "/dev/null"))
        indexed.docs.append(other)
        _ = indexed.exists(.item("absent"))
        doc.file.collection = [.request(last)]
        other.file.collection = [.request(first)]
        out.append((indexed.doc(containing: first.id) === other && !indexed.exists(.item(inner.id))
                    && indexed.tabTitle(.item(first.id)) == "First", "tab lookup: moving an item invalidates hits and misses in both collections"))
        other.file.collection = nil
        out.append((!indexed.exists(.item(first.id)) && indexed.request(last.id)?.name == "Last",
                    "tab lookup: removing an item drops its tab without losing other matches"))
        return out
    }

    static func run() async -> (results: [Result], info: [String]) {
        var results: [Result] = [], info: [String] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: what)) }

        if ProcessInfo.processInfo.environment["VOLA_TAB_BENCHMARK"] == "1" { await benchmark() }
        for (ok, what) in await lookups() { check(ok, what) }

        // The state as data.
        let data: [(Bool, String)] = await MainActor.run {
            var out: [(Bool, String)] = []
            let m = AppModel(readOnly: true)
            m.docs = [CollectionDoc(file: SampleData.collection(), url: URL(fileURLWithPath: "/dev/null"))]
            m.selectedCollectionID = m.docs.first?.id
            let reqs = (m.docs.first?.file.collection ?? []).allRequests.map(\.id)
            guard reqs.count >= 3 else { return [(false, "tab view state: sample collection")] }
            let a = Selection.item(reqs[0]), b = Selection.item(reqs[1]), c = Selection.item(reqs[2])
            m.openTabs = []; m.selection = nil; m.previewTab = nil
            m.openPermanent(a); m.openPermanent(b)
            let va = m.viewState(for: a), vb = m.viewState(for: b)
            va.requestTab = .headers; va.responseTab = .cookies; va.filter = ".id"; va.bulkEditing = ["params"]
            out.append((va !== vb && vb.requestTab == .params && vb.responseTab == .preview && vb.filter.isEmpty && vb.bulkEditing.isEmpty,
                        "tab view state: each open tab has its own, a new one with the first sections"))
            m.activate(b); m.activate(a)
            out.append((m.viewState(for: a) === va && va.requestTab == .headers && va.responseTab == .cookies && va.filter == ".id",
                        "tab view state: going back to a tab finds what it was showing"))
            m.switchCollection(m.docs[0].id)
            out.append((m.viewState(for: a) === va, "tab view state: switching collections keeps the state of a tab that stays open"))
            m.closeTab(a)
            out.append((m.tabViews[a] == nil && m.tabViews[b] != nil, "tab view state: closing a tab drops its state, the others stay"))
            m.openPermanent(a)
            out.append((m.viewState(for: a).requestTab == .params && m.viewState(for: a).filter.isEmpty,
                        "tab view state: a tab opened again starts with the defaults"))
            // The preview tab given something else to show is a new tab.
            m.openPreview(c)
            m.viewState(for: c).requestTab = .auth
            if let d = m.docs.first, case .folder(let f)? = d.file.collection?.first {
                m.openPreview(.item(f.id))
                out.append((m.tabViews[c] == nil && m.viewState(for: .item(f.id)).folderTab == 0,
                            "tab view state: the preview tab's earlier content takes its state with it"))
            }
            // Quick request tabs.
            let q = m.newQuick()
            m.viewState(for: q).requestTab = .body
            m.activate(a); m.activate(q)
            let kept = m.viewState(for: q).requestTab == .body
            m.closeTab(q)
            out.append((kept && m.tabViews[q] == nil, "tab view state: a quick request tab keeps its own and drops it when closed"))
            // Asking for a tab that is not open keeps nothing.
            _ = m.viewState(for: .item("req_not_open"))
            out.append((m.tabViews[.item("req_not_open")] == nil, "tab view state: nothing is kept for a tab that is not open"))
            // The choices remembered across launches: a new tab starts with the last one chosen, the others keep theirs.
            // A private suite, removed at the end: the person's preferences are never read or written here.
            let suiteName = "vola.selftest.tabs.\(UUID().uuidString)"
            if let suite = UserDefaults(suiteName: suiteName) {
                let first = TabViewState(defaults: suite)
                let defaults = first.previewMode == .visual && !first.headersRaw && !first.graphQLRaw
                first.setPreviewMode(.raw, defaults: suite); first.setHeadersRaw(true, defaults: suite); first.setGraphQLRaw(true, defaults: suite)
                let second = TabViewState(defaults: suite)
                second.setPreviewMode(.source, defaults: suite)
                out.append((defaults && second.headersRaw && second.graphQLRaw && second.previewMode == .source && first.previewMode == .raw
                            && TabViewState(defaults: suite).previewMode == .source,
                            "tab view state: a new tab starts with the preview mode, headers view and GraphQL view chosen last; a tab keeps its own"))
                suite.removePersistentDomain(forName: suiteName)
            }
            return out
        }
        for (ok, what) in data { check(ok, what) }

        // The code view's memory: folds and first line come back for the same text only.
        let code: [(Bool, String)] = await MainActor.run {
            var out: [(Bool, String)] = []
            let lines = (0..<40).map { "  \"k\($0)\": [1, 2]," }.joined(separator: "\n")
            let text = "{\n  \"list\": [\n" + lines + "\n  ],\n  \"end\": true\n}"
            let memory = CodeViewMemory()
            let first = CodeFoldController()
            _ = first.makeScrollView(lineNumbers: true)
            first.memory = memory; first.memoryKey = "res1|source|"
            first.show(CodeDocument.make(text: text, language: .json))
            first.toggle(line: 1)
            first.remember(scrolledTo: 0)
            let second = CodeFoldController()
            _ = second.makeScrollView(lineNumbers: true)
            second.memory = memory; second.memoryKey = "res1|source|"
            second.show(CodeDocument.make(text: text, language: .json))
            out.append((memory.key == "res1|source|" && memory.collapsed == [1] && second.collapsed == [1],
                        "code view memory: the folds come back in a new view of the same text"))
            let other = CodeFoldController()
            _ = other.makeScrollView(lineNumbers: true)
            other.memory = memory; other.memoryKey = "res2|source|"
            other.show(CodeDocument.make(text: text, language: .json))
            out.append((other.collapsed.isEmpty, "code view memory: another response starts unfolded"))
            return out
        }
        for (ok, what) in code { check(ok, what) }

        // The real window.
        let longBody = "{\n" + (0..<300).map { "  \"field\($0)\": \"value \($0)\"," }.joined(separator: "\n") + "\n  \"last\": 0\n}"
        let longJSON = "[\n" + (0..<400).map { "  {\"id\": \($0), \"name\": \"item \($0)\"}," }.joined(separator: "\n") + "\n  {\"id\": -1}\n]"
        let (model, a, b, window): (AppModel, String, String, NSWindow) = await MainActor.run {
            let m = AppModel(readOnly: true)
            var c = SampleData.collection()
            var ids: [String] = []
            if case .folder(var f)? = c.collection?.first, var kids = f.children {
                for (i, k) in kids.enumerated() {
                    guard case .request(var r) = k else { continue }
                    if r.method == "POST" { r.body = RequestBody(mimeType: "application/json", text: longBody); kids[i] = .request(r) }
                    ids.append(r.id)
                }
                f.children = kids
                c.collection?[0] = .folder(f)
            }
            m.docs = [CollectionDoc(file: c, url: URL(fileURLWithPath: "/dev/null"))]
            m.selectedCollectionID = m.docs.first?.id
            m.settings.verticalTabs = false
            for id in ids.prefix(2) {
                var res = StoredResponse(requestID: id)
                res.statusCode = 200; res.statusMessage = "OK"; res.url = "https://example.com/"
                res.headers = [HeaderPair(name: "Content-Type", value: "application/json")]
                res.body = Data(longJSON.utf8); res.bytesRead = res.body.count
                res.timeline = (0..<200).map { "* line \($0)" }
                m.responses[id] = [res]
            }
            m.openTabs = []; m.selection = nil
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 800),
                             styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: ContentView().environment(m))
            return (m, ids.first ?? "", ids.dropFirst().first ?? "", w)
        }

        @MainActor func all<T: NSView>(_ type: T.Type) -> [T] {
            func walk(_ v: NSView) -> [T] { ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap(walk) }
            guard let root = window.contentView else { return [] }
            root.layoutSubtreeIfNeeded()
            return walk(root)
        }
        /// The request editor's section picker (six segments: Params … Notes) and the response's (four).
        @MainActor func picker(segments: Int) -> NSSegmentedControl? { all(NSSegmentedControl.self).first { $0.segmentCount == segments } }
        @MainActor func selected() -> (request: Int?, response: Int?) {
            (picker(segments: 6)?.selectedSegment, picker(segments: 4)?.selectedSegment)
        }
        @MainActor func pick(_ segments: Int, _ index: Int) {
            guard let p = picker(segments: segments) else { return }
            p.selectedSegment = index
            if let action = p.action { NSApp.sendAction(action, to: p.target, from: p) }
        }
        func settle(_ ms: UInt64 = 400) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
        func show(_ id: String) async { await MainActor.run { model.openPermanent(.item(id)) }; await settle() }

        guard !a.isEmpty, !b.isEmpty else {
            check(false, "tab view state in the window: sample requests")
            return (results, info)
        }
        await show(a)
        let startA = await MainActor.run { selected() }
        await MainActor.run { pick(6, 3); pick(4, 2) }          // Headers, Cookies
        await settle()
        let pickedA = await MainActor.run { (selected(), model.viewState(for: .item(a)).requestTab, model.viewState(for: .item(a)).responseTab) }
        await show(b)
        let startB = await MainActor.run { selected() }
        await MainActor.run { pick(6, 1) }                       // Body
        await settle()
        await show(a)
        let backA = await MainActor.run { selected() }
        await show(b)
        let backB = await MainActor.run { selected() }
        info.append("INFO tabs: A starts \(startA), picked \(pickedA.0) (\(pickedA.1.rawValue), \(pickedA.2.rawValue)); B starts \(startB); back on A \(backA), on B \(backB)")
        check(startA.request == 0 && startA.response == 0 && pickedA.1 == .headers && pickedA.2 == .cookies,
              "tab view state in the window: a section picked in the editor and in the response goes to the tab's state")
        check(startB.request == 0 && startB.response == 0, "tab view state in the window: another tab opens on the first sections")
        check(backA.request == 3 && backA.response == 2 && backB.request == 1 && backB.response == 0,
              "tab view state in the window: each tab shows the sections it was left on (tabs on top)")

        // The same with the tabs on the side.
        await MainActor.run { model.settings.verticalTabs = true }
        await settle()
        await show(a)
        let sideA = await MainActor.run { selected() }
        await show(b)
        let sideB = await MainActor.run { selected() }
        info.append("INFO tabs on the side: A \(sideA), B \(sideB)")
        check(sideA.request == 3 && sideA.response == 2 && sideB.request == 1 && sideB.response == 0,
              "tab view state in the window: the same with the tabs on the side")

        // Scroll positions: B's body editor and B's response body (source code), scrolled down, come back after A.
        @MainActor func bodyScroll() -> NSScrollView? {
            all(NSTextView.self).first { $0.isEditable && $0.string.hasPrefix("{\n  \"field0\"") }?.enclosingScrollView
        }
        @MainActor func responseScroll() -> NSScrollView? { all(FoldingTextView.self).first?.enclosingScrollView }
        await settle(800)
        let scrolled: (CGFloat?, CGFloat?) = await MainActor.run {
            var out: (CGFloat?, CGFloat?) = (nil, nil)
            for (i, s) in [bodyScroll(), responseScroll()].enumerated() {
                guard let s else { continue }
                s.contentView.scroll(to: NSPoint(x: 0, y: 1200))
                s.reflectScrolledClipView(s.contentView)
                if i == 0 { out.0 = s.contentView.bounds.minY } else { out.1 = s.contentView.bounds.minY }
            }
            return out
        }
        await show(a)
        await show(b)
        await settle(800)
        let restored: (CGFloat?, CGFloat?) = await MainActor.run { (bodyScroll()?.contentView.bounds.minY, responseScroll()?.contentView.bounds.minY) }
        info.append("INFO tabs: body editor scrolled to \(scrolled.0.map { "\($0)" } ?? "-"), back at \(restored.0.map { "\($0)" } ?? "-"); response body \(scrolled.1.map { "\($0)" } ?? "-"), back at \(restored.1.map { "\($0)" } ?? "-")")
        if let s = scrolled.0, let r = restored.0 {
            check(s > 600 && abs(s - r) < 2, "tab view state in the window: the body editor opens where it was scrolled to (\(s) → \(r))")
        } else {
            check(false, "tab view state in the window: body editor found (\(scrolled.0 != nil), \(restored.0 != nil))")
        }
        if let s = scrolled.1, let r = restored.1 {
            // The first visible line comes back, so the offset is the same within a line's height.
            check(s > 600 && abs(s - r) < 20, "tab view state in the window: the response body opens at the line it was scrolled to (\(s) → \(r))")
        } else {
            check(false, "tab view state in the window: response body found (\(scrolled.1 != nil), \(restored.1 != nil))")
        }

        // Closing a tab and opening it again: the defaults.
        await MainActor.run { model.closeTab(.item(b)) }
        await settle()
        await show(b)
        let reopened = await MainActor.run { selected() }
        check(reopened.request == 0 && reopened.response == 0, "tab view state in the window: a closed tab opened again starts with the first sections (\(reopened))")
        await MainActor.run { window.close() }
        return (results, info)
    }
}
