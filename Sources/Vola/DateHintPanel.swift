import AppKit
import SwiftUI

/// The card a date shows when the pointer rests on it (`DateHint`): how long ago or in how long, the moment in UTC,
/// in the Mac's time zone and as a timestamp, each on a line that is copied with a click. It is a small panel of its
/// own, not a tooltip, so the pointer can go into it; it leaves when the pointer leaves both the date and the card,
/// and on a scroll, a key or a click elsewhere.
@MainActor
final class DateHintPanel {
    static let shared = DateHintPanel()

    private var panel: NSPanel?
    private var host: FirstMouseHost?
    private var inside: InsideTracker?
    private weak var owner: AnyObject?
    private var showWork: DispatchWorkItem?
    private var hideWork: DispatchWorkItem?
    private var monitor: Any?

    private var visible: Bool { panel?.isVisible == true }

    /// The pointer is on a date: `rect` is the date's place on screen (the card goes under it).
    func enter(_ who: AnyObject, _ moment: DateHint.Moment, at rect: NSRect) {
        hideWork?.cancel()
        if visible, owner === who { return }
        owner = who
        showWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.show(moment, rect) }
        showWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (visible ? 0.12 : 0.5), execute: work)
    }

    /// The pointer left the date: the card stays a moment, for the pointer to reach it.
    func leave(_ who: AnyObject) {
        guard owner === who else { return }
        showWork?.cancel()
        scheduleHide()
    }

    fileprivate func pointerInside(_ on: Bool) {
        if on { hideWork?.cancel() } else { scheduleHide() }
    }

    private func scheduleHide() {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func hide() {
        showWork?.cancel()
        hideWork?.cancel()
        panel?.orderOut(nil)
        owner = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Development aid (a picture scene): the card at once under `rect`, near its left edge, as a child of `window`
    /// so that a capture of the window has it, and shown also when the app is not the active one.
    func showForPicture(_ moment: DateHint.Moment, at rect: NSRect, in window: NSWindow) {
        show(moment, rect, at: NSPoint(x: rect.minX + 40, y: rect.midY))
        if let panel {
            window.addChildWindow(panel, ordered: .above)
            print("screenshot: date card at \(panel.frame), visible \(panel.isVisible), window \(window.frame)")
        }
    }

    /// `at`: where the pointer is taken to be (nil: where it is).
    private func show(_ moment: DateHint.Moment, _ rect: NSRect, at point: NSPoint? = nil) {
        let p = panel ?? {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.level = .popUpMenu
            p.isReleasedWhenClosed = false
            panel = p
            return p
        }()
        p.hidesOnDeactivate = point == nil
        let card = DateHintCard(moment: moment)
        let h = FirstMouseHost(rootView: AnyView(card))
        host = h
        p.contentView = h
        let tracker = InsideTracker()
        h.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                         owner: tracker, userInfo: nil))
        inside = tracker
        let size = h.fittingSize
        let mouse = point ?? NSEvent.mouseLocation
        let screen = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame ?? .zero
        var x = mouse.x - 28, y = rect.minY - size.height + 2
        if y < screen.minY { y = rect.maxY - 2 }   // no room under the date: over it
        x = max(screen.minX + 4, min(x, screen.maxX - size.width - 4))
        p.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        p.orderFront(nil)
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] e in
                if let self, e.window !== self.panel { self.hide() }
                return e
            }
        }
    }

    /// The card answers the first click: its panel is never the key window.
    private final class FirstMouseHost: NSHostingView<AnyView> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    @MainActor
    private final class InsideTracker: NSObject {
        @objc(mouseEntered:) func mouseEntered(with event: NSEvent) { DateHintPanel.shared.pointerInside(true) }
        @objc(mouseExited:) func mouseExited(with event: NSEvent) { DateHintPanel.shared.pointerInside(false) }
    }
}

/// The dates of a code view (`FoldingTextView`): the pointer resting on one shows its card. One tracking area for the
/// whole view, put there once; the date is looked for under the pointer as it moves.
@MainActor
final class CodeDateHover: NSObject {
    /// One date under the pointer: what the card belongs to while the pointer is on it.
    private final class Spot { let range: NSRange; init(_ r: NSRange) { range = r } }

    private weak var view: NSTextView?
    private var spot: Spot?

    init(view: NSTextView) {
        self.view = view
        super.init()
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                            owner: self, userInfo: nil))
    }

    /// The date drawn under `point` (the view's coordinates), with its place in the view.
    func date(at point: NSPoint) -> (moment: DateHint.Moment, range: NSRange, rect: NSRect)? {
        guard let view, let lm = view.layoutManager, let tc = view.textContainer, let text = view.textStorage?.mutableString, text.length > 0 else { return nil }
        let o = view.textContainerOrigin
        let p = NSPoint(x: point.x - o.x, y: point.y - o.y)
        let g = lm.glyphIndex(for: p, in: tc)
        // Past the end of a line the nearest glyph is its last one. A point wider: the line between two glyphs is in neither.
        guard g < lm.numberOfGlyphs, lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc).insetBy(dx: -1, dy: 0).contains(p),
              let found = DateHint.date(in: text, at: lm.characterIndexForGlyph(at: g)) else { return nil }
        let glyphs = lm.glyphRange(forCharacterRange: found.range, actualCharacterRange: nil)
        return (found.moment, found.range, lm.boundingRect(forGlyphRange: glyphs, in: tc).offsetBy(dx: o.x, dy: o.y))
    }

    /// The text changes or the view goes: no exit event will come.
    func retire() {
        if let spot { DateHintPanel.shared.leave(spot) }
        spot = nil
    }

    private func look(_ event: NSEvent) {
        // A button is down: text is being selected.
        guard NSEvent.pressedMouseButtons == 0, let view, let window = view.window,
              let d = date(at: view.convert(event.locationInWindow, from: nil)) else { retire(); return }
        if let spot, spot.range == d.range { return }
        retire()
        let s = Spot(d.range)
        spot = s
        DateHintPanel.shared.enter(s, d.moment, at: window.convertToScreen(view.convert(d.rect, to: nil)))
    }

    // A tracking area sends its owner these messages by their Objective-C names, given here since on a class that is
    // not a responder Swift would name them otherwise and they would never be called.
    @objc(mouseMoved:) func mouseMoved(with event: NSEvent) { look(event) }
    @objc(mouseEntered:) func mouseEntered(with event: NSEvent) { look(event) }
    @objc(mouseExited:) func mouseExited(with event: NSEvent) { retire() }
}

private struct DateHintCard: View {
    let moment: DateHint.Moment
    @State private var copied: String?

    var body: some View {
        let l = DateHint.lines(moment.ms)
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 7) {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary).frame(width: 18)
                Text(verbatim: DateHint.ago(moment.ms)).font(.system(size: 12.5, weight: .semibold))
            }
            .padding(.horizontal, 8).padding(.top, 3).padding(.bottom, 5)
            Divider().padding(.horizontal, 6).padding(.bottom, 3)
            line("globe", "UTC", l.utc)
            line("location.fill", l.zone, l.local)
            line("timer", L("Segundos"), l.seconds)
            line("timer", L("Milisegundos"), l.milliseconds)
            if !moment.zoned {
                Text(verbatim: L("El valor no tiene zona horaria: se lee como UTC."))
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.top, 4)
            }
        }
        .padding(8)
        .fixedSize()
        .glassEffect(.regular, in: .rect(cornerRadius: 13))
        .padding(1)
    }

    private func line(_ symbol: String, _ label: String, _ value: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            copied = label
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { if copied == label { copied = nil } }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
                Text(verbatim: label).font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer(minLength: 18)
                Text(verbatim: value).font(.system(size: 12, design: .monospaced))
                Image(systemName: copied == label ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(copied == label ? AnyShapeStyle(.green) : AnyShapeStyle(.tertiary))
                    .frame(width: 14)
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("Copiar"))
    }
}
