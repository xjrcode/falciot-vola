import SwiftUI
import AppKit

// MARK: - Tab strip (horizontal) and tab column (vertical)

/// The first row of the detail, at the very top of the window (there is no system toolbar).
struct TabStrip: View {
    @Environment(AppModel.self) var model
    @State private var position = ScrollPosition(edge: .leading)
    @State private var offset: CGFloat = 0
    @State private var maxOffset: CGFloat = 0

    var body: some View {
        let tabs = model.openTabs.filter { model.exists($0) }
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                // The scroll view takes every click inside it, so the strip's empty space after the tabs is marked
                // inside it too, at least as wide as the strip (TitleBarDoubleClick).
                ZStack(alignment: .leading) {
                    TitleBarArea().containerRelativeFrame(.horizontal)
                    HStack(spacing: 6) {
                        ForEach(tabs, id: \.self) { t in TabChip(tab: t, vertical: false).id(t) }
                    }
                    .padding(.horizontal, 10)
                }
                .frame(maxHeight: .infinity)
            }
            .scrollPosition($position)
            .onScrollGeometryChange(for: [CGFloat].self) { g in
                // The detail's scroll views run under the sidebar, so the offset at rest is minus that inset.
                [g.contentOffset.x + g.contentInsets.leading, max(0, g.contentSize.width - g.containerSize.width)]
            } action: { _, v in
                offset = v[0]; maxOffset = v[1]
            }
            // A mouse wheel only moves up and down, and a horizontal scroll view ignores that.
            .background { VerticalWheelCatcher { d in position.scrollTo(x: min(max(0, offset - d), maxOffset)) } }
            .onChange(of: model.selection) { _, new in
                if let new { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(new) } }
            }
            // Also at launch, once the strip has been laid out.
            .task {
                try? await Task.sleep(nanoseconds: 150_000_000)
                if let sel = model.selection { proxy.scrollTo(sel) }
            }
        }
    }
}

/// Reports vertical wheel movement over the view it backs (points, positive = wheel up) and consumes it.
/// Horizontal movement (trackpad) is left to the scroll view. It only reads events; how the scroll view is
/// built underneath does not matter to it.
struct VerticalWheelCatcher: NSViewRepresentable {
    let onWheel: (CGFloat) -> Void

    func makeNSView(context: Context) -> WheelView { let v = WheelView(); v.onWheel = onWheel; return v }
    func updateNSView(_ v: WheelView, context: Context) { v.onWheel = onWheel }

    final class WheelView: NSView {
        var onWheel: ((CGFloat) -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
                self?.handle(e) == true ? nil : e
            }
        }

        /// True when the event was used.
        private func handle(_ e: NSEvent) -> Bool {
            guard e.window === window, bounds.contains(convert(e.locationInWindow, from: nil)) else { return false }
            guard abs(e.scrollingDeltaY) > abs(e.scrollingDeltaX) else { return false }
            onWheel?(e.hasPreciseScrollingDeltas ? e.scrollingDeltaY : e.scrollingDeltaY * 12)
            return true
        }
    }
}

/// The tabs as a fixed-width column between the sidebar and the detail (Settings › "Pestañas en vertical").
struct VerticalTabList: View {
    @Environment(AppModel.self) var model

    var body: some View {
        let groups = grouped(model.openTabs)
        ScrollView(.vertical) {
            // The scroll view takes every click inside it, so the column's top is marked inside it too, at least as
            // tall as the title bar area (TitleBarDoubleClick; only its part inside the title bar area counts).
            ZStack(alignment: .top) {
                TitleBarArea(titleBarOnly: true).frame(height: 60)
                VStack(spacing: 2) {
                    ForEach(Array(groups.enumerated()), id: \.element.id) { i, g in
                        // Named only when the tabs come from more than one place.
                        if groups.count > 1 {
                            if i > 0 { Divider().padding(.top, 6) }
                            Text(g.title).font(.caption2.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8).padding(.top, i > 0 ? 4 : 0).padding(.bottom, 2)
                        }
                        ForEach(g.tabs, id: \.self) { t in TabChip(tab: t, vertical: true) }
                    }
                }
                .padding(8)
            }
        }
    }

    private struct Group { var id: String; var title: String; var tabs: [Selection] }

    /// The tabs under their collection, collections in the order their first tab was opened; quick requests apart.
    private func grouped(_ tabs: [Selection]) -> [Group] {
        var out: [Group] = []
        var positions: [String: Int] = [:]
        for t in tabs {
            // Validate and group in the same pass, so an item only needs one document lookup.
            let doc: CollectionDoc?
            switch t {
            case .quick:
                guard model.exists(t) else { continue }
                doc = nil
            case .collection(let id):
                guard let owner = model.docs.first(where: { $0.id == id }) else { continue }
                doc = owner
            case .item(let id):
                guard let owner = model.doc(containing: id) else { continue }
                doc = owner
            }
            let id = doc?.id ?? ""
            if let k = positions[id] { out[k].tabs.append(t) }
            else {
                positions[id] = out.count
                out.append(Group(id: id, title: doc?.file.displayName ?? L("Peticiones rápidas"), tabs: [t]))
            }
        }
        return out
    }
}

/// One tab, drawn as a capsule chip in the strip or as a full-width row in the column.
/// Click activates, double-click makes a preview tab permanent, middle-click closes.
struct TabChip: View {
    @Environment(AppModel.self) var model
    let tab: Selection
    let vertical: Bool
    @State private var hovering = false

    var body: some View {
        let active = model.selection == tab
        let preview = model.previewTab == tab
        HStack(spacing: 6) {
            icon
                .frame(minWidth: vertical ? 30 : nil, alignment: .trailing)
            Text(model.tabTitle(tab))
                .italic(preview)
                .lineLimit(1)
                .font(.callout.weight(active ? .medium : .regular))
                .foregroundStyle(Color.paletteText)
                .frame(maxWidth: vertical ? .infinity : 170, alignment: .leading)
            Button { model.closeTab(tab) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Color.paletteIcon) }
                .buttonStyle(.borderless)
                .opacity(active || hovering ? 1 : 0.6)
                .iconControl(L("Cerrar pestaña"))
        }
        .padding(.horizontal, vertical ? 8 : 10).padding(.vertical, 5)
        .modifier(TabBackground(active: active, hovering: hovering, vertical: vertical))
        .onHover { hovering = $0 }
        // Only receives middle-clicks (through a local event monitor); never takes left or right clicks.
        .background(MiddleClickCatcher { model.closeTab(tab) })
        .contentShape(vertical ? AnyShape(RoundedRectangle(cornerRadius: 6)) : AnyShape(Capsule()))
        .onTapGesture { model.activate(tab) }
        .simultaneousGesture(TapGesture(count: 2).onEnded { model.promote(tab) })
        .contextMenu {
            if preview { Button("Mantener abierta") { model.promote(tab) } }
            Button("Cerrar pestaña") { model.closeTab(tab) }
            Button("Cerrar las demás") { model.closeOtherTabs(tab) }
            Divider()
            // The same setting as Settings › Appearance › Tabs, for whoever never opens Settings.
            Picker("Disposición de las pestañas", selection: model.settingBinding(\.verticalTabs)) {
                Text("Pestañas en horizontal").tag(false)
                Text("Pestañas en vertical").tag(true)
            }
            .pickerStyle(.inline)
        }
    }

    @ViewBuilder
    private var icon: some View {
        switch tab {
        case .quick: Image(systemName: "bolt.fill").foregroundStyle(.orange).font(.caption)
        case .collection: Image(systemName: "shippingbox").font(.caption).foregroundStyle(model.selection == tab ? Color.paletteText : Color.paletteIcon)
        case .item(let id):
            if let r = model.request(id) {
                let method = GraphQL.displayMethod(r)
                Text(shortMethod(method)).font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(methodColor(method))
            } else {
                Image(systemName: "folder").font(.caption).foregroundStyle(model.selection == tab ? Color.paletteText : Color.paletteIcon)
            }
        }
    }
}

private struct TabBackground: ViewModifier {
    let active: Bool
    let hovering: Bool
    let vertical: Bool

    func body(content: Content) -> some View {
        if vertical {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(active ? Color.paletteSelection : hovering ? Color.paletteHoverTab : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        } else {
            content.tabChip(active: active, hovering: hovering)
        }
    }
}

// MARK: - What each open tab was showing (this session only)

/// The view state of one open tab, so that going back to a tab shows it as it was left: the section of the request
/// editor and of the response, how the body is shown, the response filter, the folds and the scroll positions.
/// `AppModel.tabViews` keeps one per open tab, keyed by the tab (`Selection`), in memory only: it is dropped when the
/// tab closes and never written anywhere. A tab gets a new one when it opens (a preview tab that is given something
/// else to show is a new tab): the first section of each picker, and for the three choices that are remembered across
/// launches (preview mode, headers as text, GraphQL RAW) the value last chosen in any tab, as before.
@MainActor
@Observable
final class TabViewState {
    static let previewModeKey = "responsePreviewMode"
    static let headersRawKey = "responseHeadersRaw"
    static let graphQLRawKey = "graphqlRaw"

    var requestTab: RequestTab = .params
    var responseTab: ResponseTab = .preview
    /// The section of a folder or collection tab (their pickers are numbered).
    var folderTab = 0
    var collectionTab = 0
    /// Visual Preview / Source Code / Raw Data of the response body.
    var previewMode: PreviewMode
    /// The response's headers as text instead of the table.
    var headersRaw: Bool
    /// The GraphQL body as the JSON that is sent instead of "Query and Variables".
    var graphQLRaw: Bool
    /// jq / JSONPath / XPath filter of the response body, and the kind of body it was typed for.
    var filter = ""
    var filterKind: BodyKind?
    /// The name/value editors (parameters, headers, form body) that are in bulk text mode, by slot.
    var bulkEditing: Set<String> = []
    /// Folds and first visible line of the response body.
    @ObservationIgnored let responseCode = CodeViewMemory()
    /// Scroll positions of the text editors (body, GraphQL panes, notes, timeline), by slot.
    @ObservationIgnored private var scrolls: [String: ScrollMemory] = [:]

    init(defaults: UserDefaults = .standard) {
        previewMode = defaults.string(forKey: Self.previewModeKey).flatMap(PreviewMode.init(rawValue:)) ?? .visual
        headersRaw = defaults.bool(forKey: Self.headersRawKey)
        graphQLRaw = defaults.bool(forKey: Self.graphQLRawKey)
    }

    func scrollMemory(_ slot: String) -> ScrollMemory {
        if let m = scrolls[slot] { return m }
        let m = ScrollMemory()
        scrolls[slot] = m
        return m
    }

    /// Bulk mode of one name/value editor.
    func setBulk(_ slot: String, _ on: Bool) {
        if on { bulkEditing.insert(slot) } else { bulkEditing.remove(slot) }
    }

    /// The three choices that new tabs start with are still remembered across launches: the tab keeps its own value
    /// and the preference follows the last one chosen.
    func setPreviewMode(_ m: PreviewMode, defaults: UserDefaults = .standard) {
        previewMode = m
        defaults.set(m.rawValue, forKey: Self.previewModeKey)
    }
    func setHeadersRaw(_ on: Bool, defaults: UserDefaults = .standard) {
        headersRaw = on
        defaults.set(on, forKey: Self.headersRawKey)
    }
    func setGraphQLRaw(_ on: Bool, defaults: UserDefaults = .standard) {
        graphQLRaw = on
        defaults.set(on, forKey: Self.graphQLRawKey)
    }

    /// For a view shown outside any tab (none today): one shared state, as the views behaved before.
    static let detached = TabViewState()
}

/// Where a text editor was scrolled to when it was taken down (another tab, another section).
@MainActor
final class ScrollMemory {
    var origin: CGPoint?
}

/// The folds and the first visible line of a code view, for the text it was showing (`key`): they come back only
/// when the same text is shown again.
@MainActor
final class CodeViewMemory {
    var key = ""
    var collapsed: Set<Int> = []
    var topLine = 0
}

extension EnvironmentValues {
    /// The state of the tab the views belong to (`ContentView.detail` sets it).
    @Entry var tabViewState: TabViewState? = nil
}

// MARK: - Middle click

/// SwiftUI has no middle-click gesture. This view sits behind a tab chip with the chip's frame. It returns nil
/// from hitTest, so left clicks, right clicks (context menu) and the close button reach SwiftUI as before; a
/// single app-wide local monitor for `.otherMouseUp` finds the catcher under the pointer instead.
struct MiddleClickCatcher: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> MiddleClickView {
        let v = MiddleClickView()
        v.action = action
        return v
    }

    func updateNSView(_ v: MiddleClickView, context: Context) { v.action = action }
}

final class MiddleClickView: NSView {
    var action: (() -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { MiddleClickMonitor.shared.register(self) }
    }
}

@MainActor
final class MiddleClickMonitor {
    static let shared = MiddleClickMonitor()
    private let views = NSHashTable<MiddleClickView>.weakObjects()
    private var monitor: Any?

    func register(_ v: MiddleClickView) {
        views.add(v)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .otherMouseUp) { event in
            // Local monitors run on the main thread, inside the app's event dispatch.
            let consumed = MainActor.assumeIsolated { MiddleClickMonitor.shared.handle(event) }
            return consumed ? nil : event
        }
    }

    /// True when the event was a middle click on a catcher (and its action ran).
    private func handle(_ event: NSEvent) -> Bool {
        guard event.buttonNumber == 2, let window = event.window else { return false }
        for v in views.allObjects where v.window === window && !v.isHiddenOrHasHiddenAncestor {
            let p = v.convert(event.locationInWindow, from: nil)
            // visibleRect, not bounds: a chip scrolled out of the strip must not catch clicks.
            // Belt and braces for the same thing, in case a superview does not clip: the point must also be
            // inside the scroll view that holds the strip.
            if let sv = v.enclosingScrollView, !sv.bounds.contains(sv.convert(event.locationInWindow, from: nil)) { continue }
            // bounds as well: inside a toolbar item the catcher is not clipped by its ancestors, and visibleRect
            // then comes back as the whole strip, so every chip matched and an arbitrary tab was closed.
            if v.bounds.contains(p) && v.visibleRect.contains(p) {
                v.action?()
                return true
            }
        }
        return false
    }
}

// MARK: - Recently used order (Ctrl-Tab)

/// The open tabs from the most recently used to the least, and the walk Ctrl-Tab makes through them.
/// A plain value with no AppKit and no model: `AppModel` feeds it, `TabSwitchKeys` drives the walk, the self-test
/// checks it on its own.
///
/// While a walk is in progress (Ctrl held after Ctrl-Tab) the order is frozen, so each further Tab goes one step
/// further back; `endWalk` (Ctrl released) moves the tab landed on to the front.
struct TabRecency<Tab: Hashable> {
    /// Most recently used first.
    private(set) var order: [Tab] = []
    /// During a walk, the index in `order` of the tab landed on.
    private(set) var walkIndex: Int?

    init(_ order: [Tab] = []) {
        for t in order where !self.order.contains(t) { self.order.append(t) }
    }

    var isWalking: Bool { walkIndex != nil }
    /// The tab the walk has landed on.
    var target: Tab? { walkIndex.map { order[$0] } }

    /// `t` became the active tab: it moves to the front. Ignored during a walk.
    mutating func use(_ t: Tab) {
        guard walkIndex == nil else { return }
        order.removeAll { $0 == t }
        order.insert(t, at: 0)
    }

    /// Makes the order hold exactly the open tabs: closed tabs drop out, tabs it has not seen enter at the front
    /// (in the order given). Safe during a walk: the tab landed on keeps its place.
    mutating func sync(open: [Tab]) {
        let openSet = Set(open)
        for i in order.indices.reversed() where !openSet.contains(order[i]) { remove(at: i) }
        var seen = Set(order)
        var added: [Tab] = []
        for t in open where !seen.contains(t) { added.append(t); seen.insert(t) }
        guard !added.isEmpty else { return }
        order.insert(contentsOf: added, at: 0)
        if let w = walkIndex { walkIndex = w + added.count }
    }

    /// A tab was closed.
    mutating func remove(_ t: Tab) {
        if let i = order.firstIndex(of: t) { remove(at: i) }
    }

    private mutating func remove(at i: Int) {
        order.remove(at: i)
        guard let w = walkIndex else { return }
        if order.isEmpty { walkIndex = nil }
        else if i < w { walkIndex = w - 1 }
        else if i == w { walkIndex = w % order.count }     // the tab landed on went away: the next one back, wrapping
    }

    /// One Tab press with Ctrl held. `back` (Ctrl-Tab) goes one step further back in use, `!back` (Ctrl-Shift-Tab)
    /// one step the other way; both wrap around. The first press starts the walk at `current` (moved to the front
    /// first, in case it was not there). Returns the tab to show, nil when there are no tabs.
    mutating func step(back: Bool, from current: Tab?) -> Tab? {
        if walkIndex == nil {
            if let c = current { use(c) }
            guard !order.isEmpty else { return nil }
            walkIndex = 0
        }
        let n = order.count, w = walkIndex ?? 0
        let next = ((w + (back ? 1 : -1)) % n + n) % n
        walkIndex = next
        return order[next]
    }

    /// Ctrl released: the walk ends and the tab really shown (`landed`, normally `target`) moves to the front.
    mutating func endWalk(on landed: Tab?) {
        let t = landed ?? target
        walkIndex = nil
        if let t, order.contains(t) { use(t) }
    }
}

/// Ctrl-Tab and Ctrl-Shift-Tab in the main window: walk the tabs in recently used order while Ctrl is held, and
/// commit when it is released. One app-wide local monitor for `.keyDown` and `.flagsChanged`; it only takes
/// Ctrl-(Shift-)Tab aimed at the main window (a sheet, Settings or a panel keep theirs) and never swallows a
/// modifier change. The walk also ends when the app or the window stops being active (Ctrl may be released
/// elsewhere) and on any other key.
@MainActor
final class TabSwitchKeys {
    static let shared = TabSwitchKeys()
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private weak var model: AppModel?

    /// Virtual key code of Tab (kVK_Tab).
    nonisolated static let tabKeyCode: UInt16 = 48

    /// Whether a key-down is Ctrl-Tab (`back` = true) or Ctrl-Shift-Tab (`back` = false). Any other modifier
    /// (Command, Option) means it is something else.
    nonisolated static func classify(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> (isSwitch: Bool, back: Bool) {
        let f = flags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .function, .numericPad])
        guard keyCode == tabKeyCode, f.subtracting(.shift) == .control else { return (false, true) }
        return (true, !f.contains(.shift))
    }

    /// The window the tabs live in (the SwiftUI `Window` scene with id "main").
    static func isMainWindow(_ w: NSWindow?) -> Bool { w?.identifier?.rawValue.contains("main") == true }

    func install(_ model: AppModel) {
        self.model = model
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            // Local monitors run on the main thread, inside the app's event dispatch.
            let used = MainActor.assumeIsolated { TabSwitchKeys.shared.handle(event) }
            return used ? nil : event
        }
        let nc = NotificationCenter.default
        for name in [NSApplication.didResignActiveNotification, NSWindow.didResignKeyNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { TabSwitchKeys.shared.model?.endTabWalk() }
            })
        }
    }

    /// True when the event was used (and must not go further).
    func handle(_ e: NSEvent) -> Bool {
        guard let model else { return false }
        switch e.type {
        case .flagsChanged:
            if model.isWalkingTabs && !e.modifierFlags.contains(.control) { model.endTabWalk() }
            return false
        case .keyDown:
            let k = Self.classify(keyCode: e.keyCode, flags: e.modifierFlags)
            if k.isSwitch && Self.isMainWindow(e.window) {
                model.stepTab(back: k.back)
                return true
            }
            if model.isWalkingTabs { model.endTabWalk() }
            return false
        default:
            return false
        }
    }
}
