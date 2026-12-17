import SwiftUI
import AppKit

// MARK: - Palette

/// Vola's chrome is neutral grey, the same as Falciot Niu's (the two apps share one design), and every colour that
/// matters is drawn by the app itself, so it does not depend on the accent chosen in System Settings nor on how a system control would draw it. Colour is kept for what
/// carries meaning: the HTTP methods, the status code, the environments, groups, variables and tags in a template,
/// warnings, errors and destructive actions, and typed values (`ValueColors`, through `CodeTheme`).
///
/// Buttons: the area's default action is the one coloured button (`Palette.action`, a fixed blue, not the system accent,
/// so it is the same in a background window and readable with any accent); every other push button a soft grey fill
/// without an outline; icon-only buttons a bare glyph with a band under the pointer. Focus rings are the system's.
///
/// Public API only: segmented choices are `SegmentedPicker`, primary buttons `PrimaryButtonStyle`, text links
/// `LinkButtonStyle`, and the sidebar draws its own selection band (`neutralRow`). Standard controls that take the system
/// accent and cannot be restyled by public API (checkboxes, switches, focus rings, text selection, the native
/// selection of the other lists, system panels) keep it.
enum Palette {
    /// Glyphs: sidebar and toolbar icons, tab icons, close crosses.
    static var icon: NSColor { .secondaryLabelColor }
    /// Text, including the active / selected item that other apps draw in the accent.
    static var text: NSColor { .labelColor }
    /// The neutral tint of every root (`.tint`, for the controls that honour it) and of the app's own marks.
    static var tint: NSColor { dynamic(0x3A3A3C, 0x636366) }
    /// The sidebar's small glyph buttons and marks (filter, +): `tint` in light mode,
    /// lighter in dark mode, where `tint` on the sidebar's panel was about 2:1.
    static var sidebarGlyph: NSColor { dynamic(0x3A3A3C, 0xC2C2C7) }
    /// The placeholder and the magnifier of the sidebar's search field, at least 4.5:1 on it.
    static var searchPrompt: NSColor { dynamic(0x5C5C61, 0xB8B8BD) }
    /// The default action's fill (`PrimaryButtonStyle`), under the pointer and pressed (darker, in both appearances).
    /// White text on it is 6.2:1 (light) and 5.1:1 (dark) at least; the fill is 5.3:1 and 3.3:1 against the window.
    static let action = dynamic(0x0B5CC7, 0x2D6BD0)
    static let actionHover = dynamic(0x0A52B3, 0x285FC4)
    static let actionPressed = dynamic(0x08469A, 0x1F4F9F)
    /// Text on `action`.
    static var onAction: NSColor { .white }
    /// A selected row or item: the light grey band, with the item's own (primary) text. Explicit, not the system's
    /// selection colours, so it is the same in a key and a background window.
    static var selection: NSColor { dynamic(0xDCDCDE, 0x46464A) }
    /// The selected tab: a band lighter than the selection, with primary text; hovering an unselected tab.
    static var selectedTab: NSColor { dynamic(0xE4E4E6, 0x3E3E42) }
    static var hoverTab: NSColor { dynamic(0xEEEEF0, 0x323236) }
    /// Segmented choices: the track, and the selected segment (its text is `text`).
    static var segmentTrack: NSColor { dynamic(0xE8E8EA, 0x2E2E31) }
    static var segmentSelected: NSColor { dynamic(0xFFFFFF, 0x636366) }
    /// An unselected segment under the pointer, and pressed.
    static let segmentHover = dynamic(0xDCDCDF, 0x3A3A3D)
    static let segmentPressed = dynamic(0xCFCFD3, 0x46464A)

    /// A colour for the light and the dark appearance.
    static func dynamic(_ light: UInt32, _ dark: UInt32) -> NSColor {
        CodeTheme.dynamic(light, dark)
    }
}

/// The colours of values, the same as in Falciot Niu. Strings are the primary text colour (red reads as an error); the
/// other types get calm, distinct colours, each at least 4.5:1 on the content and on the selection band, light and dark
/// (checked by the self-test).
enum ValueColors {
    static let string = NSColor.labelColor
    static let number = Palette.dynamic(0x1A55B0, 0x86B8F4)
    static let bool = Palette.dynamic(0x6B3FA0, 0xC9B3FF)
    static let null = Palette.dynamic(0x5B5B60, 0xB4B4BA)
    static let objectId = Palette.dynamic(0x0B6B66, 0x66CCC3)
    static let date = Palette.dynamic(0x8A5300, 0xE6B868)
    static let key = Palette.dynamic(0x45576A, 0xAEBCCB)
    /// A variable in a template, and what the suggestions and the pop-ups say about one.
    static let variable = number
}

extension EnvironmentValues {
    /// Set by `iconControl`: the button shows only a glyph, which the push-button style draws bare.
    @Entry var iconOnlyButton: Bool = false
    /// Set by `chromeSurface()` and `glassSheet()` with Liquid Glass on: push buttons and pop-ups are quiet translucent
    /// keys there (an opaque key would be a hole in the glass).
    @Entry var onGlass: Bool = false
}

/// The primary button, drawn by the app: the area's default action, the one coloured button (`Palette.action`) with
/// white text, the same in a key or a background window and with any system accent (the system's prominent button
/// follows the accent and turns hollow in a background window). Darker under the pointer, darker still pressed.
/// Disabled it takes the neutral disabled look of every push button, so it never passes for an enabled one.
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { PushButtonBody(configuration: configuration, primary: true) }
}

/// Every other push button (Cancel, Copy, Choose…), drawn by the app instead of the system's bordered
/// style, whose look depends on the window being key and on the tint. Enabled: a soft opaque grey fill without an
/// outline and primary text (destructive ones red), at least 4.5:1 in every state, light and dark; darker under the
/// pointer and pressed in light mode, lighter under the pointer and darker pressed in dark mode; on the chrome surface a
/// key instead (`ChromeSurface`). Icon-only buttons (`iconControl`): a bare glyph, with the fill only under the pointer or pressed. Disabled:
/// a fainter fill and grey text, clearly different (checked by the self-test). Set once at the roots of the windows;
/// buttons that ask for `.borderless`, `.plain` or the primary style keep theirs.
struct SecondaryButtonStyle: ButtonStyle {
    static let fill = Palette.dynamic(0xE8E8EB, 0x3A3A3D)
    static let hoverFill = Palette.dynamic(0xDDDDE1, 0x444448)
    static let pressedFill = Palette.dynamic(0xD0D0D5, 0x2E2E31)
    static let text = Palette.dynamic(0x1D1D1F, 0xF2F2F4)
    static let destructiveText = Palette.dynamic(0xA3221B, 0xFF9A91)
    static let disabledFill = Palette.dynamic(0xF3F3F5, 0x2A2A2C)
    /// On the chrome surface a push button is a key raised off it: its colours are `ChromeSurface`'s.
    static let disabledText = Palette.dynamic(0xA1A1A6, 0x6E6E73)
    /// Icon-only: the glyph, its band under the pointer and pressed, and the disabled glyph (no band).
    static let glyph = Palette.dynamic(0x55555A, 0xB8B8BE)
    static let glyphHover = Palette.dynamic(0xE8E8EB, 0x3A3A3D)
    static let glyphPressed = Palette.dynamic(0xD9D9DE, 0x48484C)
    static let glyphDisabled = Palette.dynamic(0xBDBDC2, 0x58585D)

    func makeBody(configuration: Configuration) -> some View { PushButtonBody(configuration: configuration, primary: false) }

    /// The fill of a push button that is not icon-only, on the chrome surface (a key) or elsewhere.
    static func fill(onChrome: Bool, enabled: Bool, pressed: Bool, hover: Bool) -> NSColor {
        if onChrome { return ChromeSurface.keyFill(enabled: enabled, pressed: pressed, hovering: hover) }
        if !enabled { return disabledFill }
        return pressed ? pressedFill : hover ? hoverFill : fill
    }
}

extension View {
    /// The background of a push button: its fill, and on the chrome surface the key's hairline edge,
    /// with the faint shadow of a selected segment while it is enabled and not pressed.
    func pushFill(_ fill: NSColor, radius: CGFloat, onChrome: Bool, raised: Bool, glass: GlassKey? = nil) -> some View {
        background {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            if let glass {
                // On a glass panel: a translucent key in the text's own colour, so the glass shows through it.
                shape.fill(Color.primary.opacity(glass.opacity))
                    .overlay(shape.strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
            } else if onChrome {
                shape.fill(Color(nsColor: fill))
                    .overlay(shape.strokeBorder(Color(nsColor: ChromeSurface.keyEdge), lineWidth: 0.5))
                    .shadow(color: .black.opacity(raised ? 0.08 : 0), radius: 0.5, y: 0.5)
            } else {
                shape.fill(Color(nsColor: fill))
            }
        }
    }
}

/// A key on a glass panel: how much of the text's colour its fill takes.
enum GlassKey {
    case rest, hover, pressed, disabled
    var opacity: Double { switch self { case .rest: 0.09; case .hover: 0.14; case .pressed: 0.20; case .disabled: 0.04 } }
    init(enabled: Bool, pressed: Bool, hover: Bool) { self = !enabled ? .disabled : pressed ? .pressed : hover ? .hover : .rest }
}

/// The drawing both push-button styles share. No focus ring of its own: macOS draws its ring around the button when
/// keyboard navigation is on, as for any control (one ring, the system's).
private struct PushButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let primary: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.iconOnlyButton) private var iconOnly
    @Environment(\.onChromeSurface) private var onChrome
    @Environment(\.onGlass) private var onGlass
    @State private var hovering = false

    var body: some View {
        typealias S = SecondaryButtonStyle
        let small = controlSize == .small || controlSize == .mini
        let icon = iconOnly && !primary
        let pressed = enabled && configuration.isPressed
        let hover = enabled && hovering
        let fill: NSColor, text: NSColor
        if !enabled {
            fill = icon ? .clear : S.fill(onChrome: onChrome, enabled: false, pressed: false, hover: false)
            text = icon ? S.glyphDisabled : S.disabledText
        } else if primary {
            fill = pressed ? Palette.actionPressed : hover ? Palette.actionHover : Palette.action
            text = Palette.onAction
        } else if icon {
            fill = pressed ? S.glyphPressed : hover ? S.glyphHover : .clear
            text = S.glyph
        } else {
            fill = S.fill(onChrome: onChrome, enabled: true, pressed: pressed, hover: hover)
            text = configuration.role == .destructive ? S.destructiveText : S.text
        }
        return configuration.label
            .font(.system(size: small ? 11 : 13, weight: primary ? .medium : .regular))
            .foregroundStyle(Color(nsColor: text))
            .lineLimit(1)
            // Never narrower than its label, as the system's push button.
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, icon ? (small ? 5 : 7) : (small ? 8 : 12))
            .frame(minWidth: icon ? (small ? 22 : 26) : nil, minHeight: small ? 20 : 24)
            .pushFill(fill, radius: small ? 5 : 7, onChrome: onChrome && !icon && (!primary || !enabled), raised: enabled && !pressed,
                      glass: onGlass && !icon && (!primary || !enabled) ? GlassKey(enabled: enabled, pressed: pressed, hover: hover) : nil)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// A button that reads as text (Disable all, Clear): the label colour, red for a destructive one, underlined under the
/// pointer, with the pointing hand. The system's link style is drawn in its accent.
struct LinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { LinkBody(configuration: configuration) }

    private struct LinkBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            let color = !enabled ? SecondaryButtonStyle.disabledText
                : configuration.role == .destructive ? SecondaryButtonStyle.destructiveText : Palette.text
            configuration.label
                .underline(hovering && enabled)
                .foregroundStyle(Color(nsColor: color).opacity(configuration.isPressed ? 0.6 : 1))
                .lineLimit(1)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .pointerStyle(enabled ? .link : nil)
        }
    }
}

extension Color {
    static var paletteIcon: Color { Color(nsColor: Palette.icon) }
    static var paletteText: Color { Color(nsColor: Palette.text) }
    static var paletteTint: Color { Color(nsColor: Palette.tint) }
    static var paletteSelection: Color { Color(nsColor: Palette.selection) }
    static var paletteSelectedTab: Color { Color(nsColor: Palette.selectedTab) }
    static var paletteHoverTab: Color { Color(nsColor: Palette.hoverTab) }
    static var sidebarGlyph: Color { Color(nsColor: Palette.sidebarGlyph) }
}

extension View {
    /// A tab of the strip: the selected one a solid band with a hairline edge, an unselected one under the pointer a
    /// fainter band, the others the bar itself (Palette, the same in a key or a background window).
    func tabChip(active: Bool, hovering: Bool = false) -> some View {
        background(active ? Color.paletteSelectedTab : hovering ? Color.paletteHoverTab : Color.clear, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(active ? 0.14 : 0.06), lineWidth: 0.5))
    }

    /// The area's one primary button (Send): `PrimaryButtonStyle`.
    func primaryButton() -> some View { buttonStyle(PrimaryButtonStyle()) }

    /// A sheet's or a form's default button: Return triggers it, and it is drawn as the primary button.
    func primaryAction() -> some View { keyboardShortcut(.defaultAction).buttonStyle(PrimaryButtonStyle()) }

    /// A pop-up that shows a value: its title in the label colour. macOS draws the title of such a pop-up in the tint
    /// while its window is key, and the neutral tint every root gets (`appChrome`) is too faint for text.
    func valuePopUp() -> some View { tint(Color.primary) }

    /// What the root of every window, sheet and popover gets: the neutral tint and the app's push-button style. A sheet
    /// or popover does not take these from the view that presents it, so each one is presented through `appSheet` /
    /// `appPopover`.
    func appChrome() -> some View {
        tint(Color.paletteTint)
            .buttonStyle(SecondaryButtonStyle())   // every push button that does not ask for another style
    }

    /// `sheet(item:)` with the app's chrome on its content (see `appChrome`).
    func appSheet<Item: Identifiable, Content: View>(item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        sheet(item: item) { content($0).appChrome() }
    }

    /// `sheet(isPresented:)` with the app's chrome on its content.
    func appSheet<Content: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) -> some View {
        sheet(isPresented: isPresented) { content().appChrome() }
    }

    /// `popover(isPresented:arrowEdge:)` with the app's chrome on its content.
    func appPopover<Content: View>(isPresented: Binding<Bool>, arrowEdge: Edge = .top, @ViewBuilder content: @escaping () -> Content) -> some View {
        popover(isPresented: isPresented, arrowEdge: arrowEdge) { content().appChrome() }
    }

    /// An icon-only control: `label` (localized) is the name VoiceOver reads instead of the symbol's, and the tooltip
    /// unless `help` gives a longer one. A push button under it is drawn as a bare glyph (`SecondaryButtonStyle`); one
    /// that asks for `.borderless` or `.plain` keeps that.
    func iconControl(_ label: String, help: String? = nil) -> some View {
        self.help(help ?? label).accessibilityLabel(Text(verbatim: label)).environment(\.iconOnlyButton, true)
    }

    /// A menu whose label is only a glyph, drawn as an icon-only button.
    func iconMenu(_ label: String, help: String? = nil) -> some View {
        menuStyle(.button).buttonStyle(SecondaryButtonStyle()).menuIndicator(.hidden).fixedSize().iconControl(label, help: help)
    }

    /// A selectable row of a `List`, with the app's own grey band when it is selected instead of the list's selection,
    /// which is drawn in the accent (see `NeutralSelection`).
    func neutralRow(selected: Bool, inset: CGFloat = 10) -> some View {
        environment(\.backgroundProminence, .standard)   // the band is grey: the row keeps its own colours, focused or not
            .background(NeutralSelection())
            .listRowBackground(
                Group {
                    if selected {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.paletteSelection).padding(.horizontal, inset)
                    }
                }
            )
    }
}

/// Behind a list's row: tells the table the row is in to draw no selection of its own. The list keeps its selection
/// (⌘-click, ⇧-click, the arrow keys, the context menu); only its drawing is the app's. Public API: if the list were
/// not a table, its own selection would stay.
private struct NeutralSelection: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ v: Probe, context: Context) { v.apply() }

    final class Probe: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); apply() }
        func apply() {
            var v = superview
            while let s = v, !(s is NSTableView) { v = s.superview }
            guard let t = v as? NSTableView, t.selectionHighlightStyle != .none else { return }
            t.selectionHighlightStyle = .none
        }
    }
}
