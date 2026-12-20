import SwiftUI
import AppKit

/// What lies behind the sidebar's search field, header, list and footer.
/// - Translucent sidebar (Settings › Appearance › Sidebar): the desktop, blurred (a behind-window material, which the
///   window server composites: no per-frame work here) instead of the list's own background. It follows the window's
///   active state, and macOS makes it opaque under Reduce Transparency.
/// - Glass panels (Settings › Appearance › Liquid Glass): the sidebar is one floating panel, `inset` points inside
///   the column on every side (title bar included, so the window buttons are on it), with `radius` corners. The
///   system draws the column as an edge-to-edge surface with a divider line at its right; nothing public insets it
///   or removes the line, so the column is covered with the window's colour and the panel is drawn over that, and
///   `SidebarDividerCover` hides the line. No system view is looked for or changed.
///   The list blurs what scrolls under its header and footer, the panel behind them included, which smeared the
///   panel's corners: the surround of the panel and its hairline edge are therefore drawn again in front of the
///   content (`SidebarPanelSurround`), where they take no click.
/// Values, not branches: switching either setting keeps the list (its scroll position, its rows) as it is.
struct SidebarSurface: ViewModifier {
    let floating: Bool
    let translucent: Bool
    static let inset: CGFloat = 6
    static let radius: CGFloat = 16
    static var gap: Color { Color(nsColor: .windowBackgroundColor) }

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(floating || translucent ? .hidden : .automatic)
            .padding([.horizontal, .bottom], floating ? Self.inset : 0)
            .background {
                // No clicks: it lies in front of the title bar's marker (`TitleBarArea`) and would take its double-click.
                Group {
                    if floating {
                        ZStack {
                            Self.gap
                            Group {
                                if translucent {
                                    BehindWindowMaterial(radius: Self.radius)
                                } else {
                                    Color.clear.glassEffect(.regular, in: RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
                                }
                            }
                            .padding(Self.inset)
                        }
                        .ignoresSafeArea()
                    } else if translucent {
                        BehindWindowMaterial(radius: 0).ignoresSafeArea()
                    }
                }
                .allowsHitTesting(false)
            }
            .overlay {
                if floating {
                    ZStack {
                        SidebarPanelSurround(inset: Self.inset, radius: Self.radius)
                            .fill(Self.gap, style: FillStyle(eoFill: true))
                        RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
                            .padding(Self.inset)
                    }
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                }
            }
    }
}

/// The column around the floating panel: everything but the panel's rounded rectangle (filled even-odd).
private struct SidebarPanelSurround: Shape {
    let inset: CGFloat
    let radius: CGFloat
    func path(in rect: CGRect) -> Path {
        var p = Path(rect)
        p.addPath(RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect.insetBy(dx: inset, dy: inset)))
        return p
    }
}

/// The desktop behind the window, blurred, as the system's sidebar material. Rounded through the view's own mask
/// image: a behind-window material is not clipped by a layer mask or a SwiftUI clip shape.
private struct BehindWindowMaterial: NSViewRepresentable {
    let radius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .sidebar
        v.blendingMode = .behindWindow
        v.state = .followsWindowActiveState
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        guard radius > 0 else { v.maskImage = nil; return }
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        v.maskImage = image
    }
}

/// With the sidebar floating: a line of the gap's colour over the split view's divider, which lies in the last point
/// of the sidebar column in front of both columns. `edge`: where the content starts in the window. Never takes a
/// click, so the edge is still dragged to resize.
struct SidebarDividerCover: View {
    let edge: CGFloat
    var body: some View {
        if edge > 1 {
            SidebarSurface.gap.frame(width: 1).frame(maxHeight: .infinity)
                .offset(x: edge - 1)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }
}

/// The sidebar toggle, instead of the system's: a bare glyph, as the sidebar's other icons. The system's is a 36 pt
/// glass circle whose place cannot be set: with Glass panels on it came out 2 pt from the panel's edge, and with them
/// off it did not fit the hidden title bar's band and was cut off at the top of the window.
struct SidebarToggleItem: ToolbarContent {
    let placement: ToolbarItemPlacement
    @Binding var columns: NavigationSplitViewVisibility
    var body: some ToolbarContent {
        ToolbarItem(placement: placement) {
            let hidden = columns == .detailOnly
            Button { columns = hidden ? .all : .detailOnly } label: {
                Image(systemName: "sidebar.left")
            }
            // The app's own bare glyph, as Falciot Niu's: a `.borderless` button in the title bar is given the system's
            // glass circle in a key window, drawn past the top of the window (cut off there).
            .buttonStyle(SecondaryButtonStyle())
            .iconControl(L("Mostrar u ocultar la barra lateral"), help: L("Mostrar u ocultar la barra lateral") + " (⌃⌘S)")
            // In the sidebar, as far from the panel's right edge as from its top (12 pt).
            .padding(.trailing, hidden ? 0 : 4)
        }
        .sharedBackgroundVisibility(.hidden)
    }
}

/// The sidebar's search. The app's own field, not `.searchable`: the system's has a fixed place, 3 pt from the edge of
/// the floating panel (its focus ring runs over the edge), and on the panel its placeholder is grey on the same grey.
struct SidebarSearchField: View {
    @Binding var text: String
    @FocusState private var focused: Bool
    /// The placeholder and the magnifier, at least 4.5:1 on the field.
    private static let prompt = Palette.searchPrompt

    var body: some View {
        let prompt = Color(nsColor: Self.prompt)
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(prompt).accessibilityHidden(true)
            TextField("", text: $text)
                .textFieldStyle(.plain).focused($focused)
                // Not the field's own prompt: it ignores any colour given to it.
                .background(alignment: .leading) {
                    if text.isEmpty { Text("Buscar peticiones").foregroundStyle(prompt).lineLimit(1).accessibilityHidden(true) }
                }
                .onExitCommand { text = "" }
                .accessibilityLabel(Text("Buscar peticiones"))
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(prompt) }
                    .buttonStyle(.borderless).help(L("Borrar la búsqueda")).accessibilityLabel(L("Borrar la búsqueda"))
            }
        }
        .padding(.horizontal, 9).frame(height: 28)
        .background(Color.primary.opacity(0.08), in: Capsule())
        .overlay {
            // The focus ring inside the field, clear of the panel's edge.
            Capsule().strokeBorder(focused ? Color(nsColor: .keyboardFocusIndicatorColor) : Color.primary.opacity(0.12),
                                   lineWidth: focused ? 2 : 0.5)
        }
        .contentShape(Capsule())
        .onTapGesture { focused = true }
    }
}
