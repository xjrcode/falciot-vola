import SwiftUI
import AppKit

/// How tightly the sidebar lists the collection, its folders and requests (Settings › Appearance › Sidebar, and
/// View › Sidebar Density). The same three densities, values and wording as the owner's other app, so both feel alike.
/// Every value is here, and in MECHANICS.md / mechanics.json.
/// - Comfortable (the default): the sidebar list at the row size of System Settings › Appearance › Sidebar icon size
///   (32 pt rows at Medium).
/// - Cosy: the same sidebar list at its small row size (24 pt rows and smaller icons, `iconWidth`), with the
///   text at Comfortable's size. A sidebar list does not draw rows shorter than its row size, whatever it is asked
///   (minimum row height, row insets).
/// - Compact: a plain list (no separators, the sidebar's background showing through) whose rows are as short as their
///   content, at least 20 pt: 13 pt text and icons, smaller method badges and header text.
enum SidebarDensity: String, CaseIterable, Sendable {
    case comfortable
    case cosy
    case compact

    /// The stored value (`AppSettings.sidebarDensity`); anything unknown is Comfortable.
    init(setting: String) { self = SidebarDensity(rawValue: setting) ?? .comfortable }

    var title: String {
        switch self {
        case .comfortable: return L("Amplia")
        case .cosy: return L("Media")
        case .compact: return L("Compacta")
        }
    }

    /// The sidebar list's own row size; nil keeps the system's. (A plain list draws its rows taller at the small size,
    /// so Compact keeps the system's: its rows follow their content.)
    var rowSize: SidebarRowSize? { self == .cosy ? .small : nil }
    /// Compact only: the shortest row and the shortest header row the plain list may draw.
    var minRowHeight: CGFloat? { self == .compact ? 20 : nil }
    var minHeaderHeight: CGFloat? { self == .compact ? 22 : nil }
    /// The space above and below a row's content: Compact 2 pt (the plain list's own is 4 pt); Cosy 2.5 pt, so its rows
    /// stay the small row size with Comfortable's larger text; Comfortable the list's own.
    var rowInset: CGFloat? {
        switch self {
        case .comfortable: return nil
        case .cosy: return 2.5
        case .compact: return 2
        }
    }
    /// The size of a row's text: Comfortable the list's own (13 pt at the system's Medium sidebar size); Cosy the same
    /// size as Comfortable (the small rows alone would make it 11 pt: only the row height shrinks); Compact 13 pt
    /// (icons follow it).
    func fontSize(systemRowSize: SidebarRowSize) -> CGFloat? {
        switch self {
        case .comfortable: return nil
        case .cosy: return Self.textSize(systemRowSize)
        case .compact: return Self.compactFontSize
        }
    }
    /// The sidebar list's text at each of the system's sidebar sizes. Medium is 13 pt; Small and Large are the system
    /// font's small and large sizes.
    static func textSize(_ size: SidebarRowSize) -> CGFloat {
        switch size {
        case .small: return 11
        case .large: return 15
        default: return 13
        }
    }
    static let compactFontSize: CGFloat = 13
    /// A request's method badge (GET, POST…): its text size. Comfortable keeps the badge it always had. The badge is the
    /// request's icon: right-aligned on the icon slot's trailing edge (`iconWidth`), so its name starts where every
    /// other row's text of the level does, `iconGap` after it, as every symbol's ink ends there; a badge wider than the
    /// slot reaches into the chevron slot, which a request leaves empty (`methodRoom`).
    var methodFont: CGFloat { self == .comfortable ? 10 : 9 }
    /// The space between a method badge's ink and its text frame's trailing edge (the last letter's own margin in the
    /// bold monospaced font): measured 0.25–1 pt at 9 and 10 pt, so the badge is moved right by its middle
    /// (`MethodRowIcon`).
    static let methodInkMargin: CGFloat = 0.5
    /// The room a method badge has: the chevron slot, the space after it and the icon slot.
    var methodRoom: CGFloat { chevronSlot + chevronGap + iconWidth }
    /// A plain list instead of the sidebar list.
    var plain: Bool { self == .compact }
    /// Every density draws the outline itself: every row is a row of the list (the list knows of no nesting, so the
    /// outline under it has nothing it could open or close by itself), indented by its level (`indentStep` a level),
    /// with its own chevron in a slot just before its icon (`chevronSlot` wide, empty for a row with nothing to fold,
    /// so the icons of a level line up). The header row is level 0; the collection and what is at its root level 1,
    /// what a folder holds one more. Comfortable and Cosy: 12.5 pt a level, the chevron 1.5 pt before the icon, the
    /// header without a chevron slot. Compact: 10 pt a level, the chevron 3 pt before the icon.
    var indentStep: CGFloat { plain ? 10 : 12.5 }
    var chevronSlot: CGFloat { 10 }
    /// The chevron's size, and the space between the chevron slot and the row's icon.
    var chevronSize: CGFloat { plain ? 9 : 10 }
    var chevronGap: CGFloat { plain ? 3 : 1.5 }
    /// Every row's icon (the collection's box, a folder, a request's method badge) is set in a slot this wide after
    /// the chevron slot, against its trailing edge, and the row's text starts `iconGap` after the slot: on one level
    /// every row's text starts on the same x. What is equal from row to row is the ink, not the slot: each symbol is
    /// drawn at the size that makes its ink `iconWidth` wide, or `iconHeight` tall when that comes first, its ink's
    /// right edge on the slot's trailing edge (`SidebarSymbol`, `SidebarSymbolIcon`). So the space from an icon's ink
    /// to its text is `iconGap` on every row, and from the chevron to the icon the same on every row but those whose
    /// symbol stops at `iconHeight` (narrower: the extra space is on the chevron's side). The width is about the
    /// folder's at the size the system's sidebar list drew it (17 pt, 19 pt wide, measured); the height that size. The
    /// same values as the owner's other app.
    var iconWidth: CGFloat {
        switch self {
        case .comfortable: return 19
        case .cosy: return 17
        case .compact: return 15
        }
    }
    var iconHeight: CGFloat {
        switch self {
        case .comfortable: return 17
        case .cosy: return 15
        case .compact: return 13
        }
    }
    var iconGap: CGFloat { 7 }
    /// The rows' symbols (the collection's box, folders) in a window that is not active, in the sidebar list: the
    /// accent colour as the system's sidebar label dimmed it (measured on its pictures, background window: light
    /// #D2D1D1, dark #676765). See `sidebarRowIcon`.
    static let inactiveIcon = CodeTheme.dynamic(0xD2D1D1, 0x676765)
    /// The level drawn flush with the row's leading inset: Compact the header row (with its empty chevron slot), the
    /// others the collection's rows (the header row has no chevron slot there).
    var firstLevel: Int { plain ? 0 : 1 }
    var headerChevronSlot: Bool { plain }
    /// The row's content from the list's left and right edges: Compact's plain list adds its own 8 pt; the sidebar list
    /// (Comfortable, Cosy) its own, so -3 puts a row's chevron where the system's outline had it.
    var rowLeading: CGFloat { plain ? 14 : -3 }
    /// The header row's text ("Requests", the number of search results).
    var headerFont: CGFloat { 11 }
    /// The height of a one-line row's content (the row less `rowInset` above and below), so an icon a little taller
    /// than the text (the collection's box) does not make its row taller than the others: Cosy 19 pt (24 pt rows),
    /// Compact 16 pt (20 pt rows); Comfortable the list's own.
    var contentHeight: CGFloat? {
        switch self {
        case .comfortable: return nil
        case .cosy: return 19
        case .compact: return 16
        }
    }
    /// The header row's content: Compact 18 pt (a 22 pt row); the others the row size's own.
    var headerContentHeight: CGFloat? { plain ? 18 : nil }
    /// The bars above and below the list (quick request and collection picker; environment, cookies and data folder):
    /// the space above and below their content.
    var barPadding: CGFloat {
        switch self {
        case .comfortable: return 8
        case .cosy: return 6
        case .compact: return 4
        }
    }
    /// The quick request button above the collection picker: the space above and below it.
    var quickPadding: (top: CGFloat, bottom: CGFloat) {
        switch self {
        case .comfortable: return (6, 2)
        case .cosy: return (4, 1)
        case .compact: return (3, 0)
        }
    }
    /// The text of a window that is not the active app's key window: the system's sidebar list (Comfortable, Cosy)
    /// dims its labels then; Compact's plain list does not, so it is given the same dimmed colours (measured on the
    /// sidebar list's own rows in the other app): primary text light #8D8C8C, dark #747371; secondary and tertiary
    /// text light #A7A6A6, dark #5A5957.
    static let inactiveText = CodeTheme.dynamic(0x8D8C8C, 0x747371)
    static let inactiveSecondaryText = CodeTheme.dynamic(0xA7A6A6, 0x5A5957)
}

extension EnvironmentValues {
    @Entry var sidebarDensity: SidebarDensity = .comfortable
    /// The size of a row's text at this density (nil: the list's own), set on each row's content (`sidebarDensityRow`):
    /// the system's sidebar list gives its rows the font of its row size, whatever the list's environment says.
    @Entry var sidebarTextSize: CGFloat? = nil
}

extension View {
    /// The sidebar list at `density`: its style, row size, shortest rows and text size (Comfortable keeps what it
    /// gets), and the density for the rows' own parts.
    @ViewBuilder func sidebarDensity(_ density: SidebarDensity) -> some View {
        if density.plain {
            self.listStyle(.plain)
                .scrollContentBackground(.hidden)
                .modifier(SidebarDensityModifier(density: density))
        } else {
            self.listStyle(.sidebar)
                .modifier(SidebarDensityModifier(density: density))
        }
    }

    /// A row of the sidebar at the density in the environment: its text size, insets, no separator lines.
    func sidebarDensityRow() -> some View { modifier(SidebarDensityRow()) }

    /// A row of the sidebar's outline drawn at its level, with its own chevron when it folds (`disclosure`), or an
    /// empty chevron slot (`chevron` false: none at all).
    /// `fixedHeight` false: a row of two lines (a search result), or one that sets its own height (the header row).
    func sidebarIndent(level: Int, disclosure: SidebarDisclosureState? = nil, chevron: Bool = true, fixedHeight: Bool = true) -> some View {
        modifier(SidebarIndent(level: level, disclosure: disclosure, chevron: chevron, fixedHeight: fixedHeight))
    }
}

private struct SidebarDensityModifier: ViewModifier {
    let density: SidebarDensity
    @Environment(\.sidebarRowSize) private var systemRowSize
    @Environment(\.defaultMinListRowHeight) private var systemMinRowHeight
    @Environment(\.defaultMinListHeaderHeight) private var systemMinHeaderHeight
    @Environment(\.appearsActive) private var active

    func body(content: Content) -> some View {
        content
            .environment(\.sidebarDensity, density)
            .environment(\.sidebarRowSize, density.rowSize ?? systemRowSize)
            .environment(\.defaultMinListRowHeight, density.minRowHeight ?? systemMinRowHeight)
            .environment(\.defaultMinListHeaderHeight, density.minHeaderHeight ?? systemMinHeaderHeight)
            .environment(\.sidebarTextSize, density.fontSize(systemRowSize: systemRowSize))
            .modifier(InactiveText(plain: density.plain, active: active))
    }
}

/// The plain list's text dims like the sidebar list's in a window that is not active: its primary, secondary and
/// tertiary text colours; icons and method badges keep their colours, as there. Only for the plain list: any
/// foreground style set on the sidebar list, even `.primary`, stops the system's own dimming of its labels. The
/// branch depends on the density only (a change of the window's state must not make a new list).
private struct InactiveText: ViewModifier {
    let plain: Bool
    let active: Bool
    func body(content: Content) -> some View {
        if plain {
            let dim = AnyShapeStyle(Color(nsColor: SidebarDensity.inactiveSecondaryText))
            content.foregroundStyle(active ? AnyShapeStyle(.primary) : AnyShapeStyle(Color(nsColor: SidebarDensity.inactiveText)),
                                    active ? AnyShapeStyle(.secondary) : dim,
                                    active ? AnyShapeStyle(.tertiary) : dim)
        } else {
            content
        }
    }
}

private struct SidebarDensityRow: ViewModifier {
    @Environment(\.sidebarDensity) private var density
    @Environment(\.sidebarTextSize) private var textSize
    func body(content: Content) -> some View {
        if density.plain {
            content
                .font(textSize.map { .system(size: $0) })
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: density.rowInset ?? 0, leading: density.rowLeading,
                                          bottom: density.rowInset ?? 0, trailing: density.rowLeading))
        } else {
            content
                .font(textSize.map { .system(size: $0) })
                .listRowSeparator(.hidden)
                .listRowInsets(.vertical, density.rowInset)
                .listRowInsets(.horizontal, density.rowLeading)
        }
    }
}

// MARK: - The sidebar's own outline

/// The chevron of the row it is set on: whether what is under the row is shown, and what a click on it does.
struct SidebarDisclosureState {
    let open: Bool
    let toggle: @MainActor () -> Void
}

/// One row of the sidebar's outline: a node of the collection's tree at its level, and whether it is open (nil: it
/// holds nothing that folds, a request).
struct SidebarOutlineRow: Identifiable, Hashable {
    let node: TreeNode
    let level: Int
    let open: Bool?
    var id: String { node.id }

    /// The tree as rows of the list, in screen order: a folder is followed by what it holds only while it is open
    /// (`isOpen`, the model's `expandedFolders`). Nothing here folds by itself.
    static func rows(_ nodes: [TreeNode], level: Int = 1, isOpen: (String) -> Bool) -> [SidebarOutlineRow] {
        var out: [SidebarOutlineRow] = []
        func walk(_ nodes: [TreeNode], _ level: Int) {
            for n in nodes {
                if let children = n.children {
                    let open = isOpen(n.id)
                    out.append(SidebarOutlineRow(node: n, level: level, open: open))
                    if open { walk(children, level + 1) }
                } else {
                    out.append(SidebarOutlineRow(node: n, level: level, open: nil))
                }
            }
        }
        walk(nodes, level)
        return out
    }

    /// What the left and right arrow keys do on the selected row, as in an outline: right opens a closed folder (an
    /// open one: goes to its first row), left closes an open folder (anything else: goes to the folder it is in).
    enum Key: Equatable { case toggle(String), select(String), none }
    static func key(open: Bool, selected: String, in rows: [SidebarOutlineRow]) -> Key {
        guard let i = rows.firstIndex(where: { $0.id == selected }) else { return .none }
        let row = rows[i]
        if open {
            switch row.open {
            case false?: return .toggle(row.id)
            case true?: return i + 1 < rows.count && rows[i + 1].level > row.level ? .select(rows[i + 1].id) : .none
            case nil: return .none
            }
        }
        if row.open == true { return .toggle(row.id) }
        if let parent = rows[..<i].last(where: { $0.level < row.level }) { return .select(parent.id) }
        return .none
    }
}

struct SidebarIndent: ViewModifier {
    @Environment(\.sidebarDensity) private var density
    let level: Int
    let disclosure: SidebarDisclosureState?
    var chevron = true
    var fixedHeight = true

    func body(content: Content) -> some View {
        HStack(spacing: density.chevronGap) {
            if chevron {
                if let d = disclosure {
                    Image(systemName: "chevron.right")
                        .font(.system(size: density.chevronSize, weight: .semibold))
                        // The grey itself, as the system's outline draws its chevrons: the list's hierarchical
                        // `.secondary` came out far lighter in the sidebar list and the plain list tints it.
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                        .rotationEffect(.degrees(d.open ? 90 : 0))
                        .frame(width: density.chevronSlot, height: density.chevronSlot + 4)
                        .contentShape(Rectangle())
                        .onTapGesture { d.toggle() }
                        .accessibilityLabel(d.open ? Text("Contraer") : Text("Expandir"))
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { d.toggle() }
                } else {
                    Color.clear.frame(width: density.chevronSlot, height: 1).accessibilityHidden(true)
                }
            }
            if let d = disclosure {
                // VoiceOver's actions menu on the row itself, besides the chevron's own button.
                content.labelStyle(SidebarLabelStyle())
                    .accessibilityAction(named: d.open ? Text("Contraer") : Text("Expandir")) { d.toggle() }
            } else {
                content.labelStyle(SidebarLabelStyle())
            }
        }
        .frame(height: fixedHeight ? density.contentHeight : nil)
        .padding(.leading, CGFloat(max(0, level - density.firstLevel)) * density.indentStep)
    }
}

/// A sidebar row's icon and text (every `Label` of a row, set by `SidebarIndent`): the icon in the density's
/// `iconWidth` slot, against its trailing edge, the text `iconGap` after it. The system's sidebar label put each
/// symbol in a wider slot of its own and the method badges were in a column of another width, so the space around the
/// icons and where the text started differed from row to row.
struct SidebarLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        SidebarLabelRow(icon: configuration.icon, title: configuration.title)
    }
}

private struct SidebarLabelRow<Icon: View, Title: View>: View {
    @Environment(\.sidebarDensity) private var density
    let icon: Icon
    let title: Title

    var body: some View {
        HStack(spacing: density.iconGap) {
            icon.font(.system(size: density.iconHeight)).frame(width: density.iconWidth, alignment: .trailing)
            title
        }
    }
}

/// A request's row content: its method badge as the icon (right-aligned on the icon slot's trailing edge, see
/// `SidebarDensity.methodFont`), then `title` where every other row's text starts.
struct MethodRowLabel<Title: View>: View {
    @Environment(\.sidebarDensity) private var density
    let method: String
    @ViewBuilder var title: () -> Title

    var body: some View {
        HStack(spacing: density.iconGap) {
            MethodRowIcon(method: method)
            title()
        }
    }
}

/// A request's method badge as its row's icon: right-aligned on the icon slot's trailing edge, moved right by the
/// letters' own margin (`methodInkMargin`) so that its ink, like every symbol's, ends on that edge.
struct MethodRowIcon: View {
    @Environment(\.sidebarDensity) private var density
    let method: String

    var body: some View {
        MethodLabel(method: method)
            .frame(width: density.iconWidth, alignment: .trailing)
            .offset(x: SidebarDensity.methodInkMargin)
    }
}

extension View {
    /// The colour of a row's symbol (the collection's box, a folder) as the system's sidebar label gave it before the
    /// rows had their own label style: in the sidebar list (Comfortable, Cosy) the accent colour, dimmed in a window
    /// that is not active (`SidebarDensity.inactiveIcon`), and the row's text colour on a selected row drawn in the
    /// accent colour; in Compact's plain list the text's colour (left as it is).
    func sidebarRowIcon() -> some View { modifier(SidebarRowIcon()) }
}

private struct SidebarRowIcon: ViewModifier {
    @Environment(\.sidebarDensity) private var density
    @Environment(\.appearsActive) private var active
    @Environment(\.backgroundProminence) private var prominence

    func body(content: Content) -> some View {
        if density.plain || prominence == .increased {
            content
        } else {
            content.foregroundStyle(active ? AnyShapeStyle(.tint) : AnyShapeStyle(Color(nsColor: SidebarDensity.inactiveIcon)))
        }
    }
}
