import SwiftUI

/// Every SF Symbol a sidebar row shows as its icon, with the ink it draws: the one table of the sidebar's symbols.
///
/// A symbol's nominal size says little about the ink it draws: at one font size the widest symbol's ink is well over
/// twice the narrowest's. Every symbol is drawn at the density's one size (`SidebarDensity.iconHeight`) and its ink is
/// centred in the icon slot, which is as wide as the median of these ink widths (`medianInkWidth`,
/// `SidebarDensity.iconWidth`): a narrower symbol has more space on both sides, and one that would be wider is drawn
/// smaller, exactly as wide as the slot (`fontSize`, `SidebarSymbolIcon`).
///
/// `ink` is measured, not nominal: SwiftUI's `Image(systemName:)` at `.system(size: 100)` drawn by `ImageRenderer` at
/// 4x, the box of its pixels at least half opaque, in points per point of font size: the ink's width and height, and
/// the space between the ink's right edge and the image's own trailing edge. The self-test draws every case through
/// `SidebarSymbolIcon` at every density and fails if its ink is not the width the table gives or not centred in the
/// slot, so a system update that redraws a symbol is caught; a symbol added to the sidebar needs a case here (the rows
/// take a `SidebarSymbol`).
enum SidebarSymbol: String, CaseIterable, Sendable {
    case collection = "shippingbox"
    case folder = "folder"
    /// An item the app keeps but cannot send (gRPC, WebSocket).
    case other = "bolt.horizontal"
    /// A GraphQL module (GraphQLModules.swift): three points joined in a triangle, the figure of GraphQL's own mark.
    case graphQLModule = "point.3.connected.trianglepath.dotted"
    /// A Business Central module (BusinessCentral.swift): two buildings, a company's offices.
    case businessCentralModule = "building.2"

    struct Ink {
        let width: CGFloat
        let height: CGFloat
        let trailing: CGFloat
    }

    /// The measured ink, per point of font size (see the type's comment).
    var ink: Ink {
        switch self {
        case .collection: return Ink(width: 0.985, height: 1.0625, trailing: 0.1275)
        case .folder: return Ink(width: 1.1075, height: 0.8925, trailing: 0.1275)
        case .other: return Ink(width: 1.345, height: 0.6025, trailing: 0.1025)
        case .graphQLModule: return Ink(width: 1.0425, height: 0.85, trailing: 0.1275)
        case .businessCentralModule: return Ink(width: 0.95, height: 1.1425, trailing: 0.125)
        }
    }

    /// The symbols the slot's width is the median of: the collection, the folder and the item that cannot be sent, as
    /// when the rule was set (the owner's rule, 2026-12-14). A GraphQL module is a kind of folder: its symbol is drawn
    /// in that slot (narrower than it, so centred with more space on both sides) and does not move it; counted in the
    /// median, four symbols would have narrowed the slot by half a point at every density and drawn the folder smaller.
    /// A Business Central module is another kind of folder: the same, its symbol drawn in that slot and not counted.
    static let slotCases: [SidebarSymbol] = [.collection, .folder, .other]

    /// The size the symbol is drawn at: the density's symbol size, or smaller for a symbol whose ink would be wider
    /// than the icon slot (the median ink width): none is drawn wider than the slot.
    func fontSize(_ d: SidebarDensity) -> CGFloat { min(d.iconHeight, d.iconWidth / ink.width) }

    /// The median of the symbols' ink widths, per point of font size: the icon slot's width (`SidebarDensity.iconWidth`).
    static let medianInkWidth: CGFloat = {
        let widths = slotCases.map(\.ink.width).sorted()
        let mid = widths.count / 2
        return widths.count % 2 == 1 ? widths[mid] : (widths[mid - 1] + widths[mid]) / 2
    }()
}

/// A sidebar row's symbol, at the density's one symbol size (`iconHeight`), its ink centred in the icon slot
/// (`iconWidth`, the median ink width): a symbol narrower than the slot has the same space on both sides; one that
/// would be wider is drawn smaller, as wide as the slot (`SidebarSymbol.fontSize`).
struct SidebarSymbolIcon: View {
    @Environment(\.sidebarDensity) private var density
    let symbol: SidebarSymbol

    init(_ symbol: SidebarSymbol) { self.symbol = symbol }

    var body: some View {
        let size = symbol.fontSize(density)
        let slot = density.iconWidth
        // The image's own margins are not even: set its ink's right edge where a centred ink ends.
        Image(systemName: symbol.rawValue)
            .font(.system(size: size))
            .frame(width: slot, alignment: .trailing)
            .offset(x: symbol.ink.trailing * size + (symbol.ink.width * size - slot) / 2)
    }
}
