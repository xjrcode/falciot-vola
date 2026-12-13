import SwiftUI

/// Every SF Symbol a sidebar row shows as its icon, with the ink it draws: the one table of the sidebar's symbols.
///
/// A symbol's nominal size says little about the ink it draws: at the same font size the gRPC item's symbol is 1.4
/// times as wide as the collection's box, so with the text on a common x the visible space around each icon differed
/// from row to row. Each symbol is therefore drawn at the font size that makes its ink `SidebarDensity.iconWidth`
/// wide, unless that would make it taller than `iconHeight`: a tall symbol (the collection's box) stops at that height
/// and stays narrower. Every icon's ink ends `iconGap` before the text, so the space between icon and text is the same
/// on every row; a narrower icon leaves its extra space on the chevron's side (`SidebarSymbolIcon`). The same rule and
/// values as the owner's other app.
///
/// `ink` is measured, not nominal: SwiftUI's `Image(systemName:)` at `.system(size: 100)` drawn by `ImageRenderer` at
/// 4x, the box of its pixels at least half opaque, in points per point of font size: the ink's width and height, and
/// the space between the ink's right edge and the image's own trailing edge. The self-test draws every case through
/// `SidebarSymbolIcon` at every density and fails if its ink is not the width (or height) and position it should be,
/// so a system update that redraws a symbol is caught; a symbol added to the sidebar needs a case here (the rows take
/// a `SidebarSymbol`).
enum SidebarSymbol: String, CaseIterable, Sendable {
    case collection = "shippingbox"
    case folder = "folder"
    /// An item the app keeps but cannot send (gRPC, WebSocket).
    case other = "bolt.horizontal"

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
        }
    }

    /// The font size that draws the symbol `iconWidth` wide, or `iconHeight` tall if that is reached first.
    func fontSize(_ d: SidebarDensity) -> CGFloat {
        min(d.iconWidth / ink.width, d.iconHeight / ink.height)
    }
}

/// A sidebar row's symbol at its size for the density (`SidebarSymbol.fontSize`), in a frame `iconWidth` wide whose
/// trailing edge is the ink's right edge: the text after it (`SidebarLabelStyle`) is then `iconGap` from the ink
/// whatever the symbol, and a narrower symbol's extra space is on the chevron's side.
struct SidebarSymbolIcon: View {
    @Environment(\.sidebarDensity) private var density
    let symbol: SidebarSymbol

    init(_ symbol: SidebarSymbol) { self.symbol = symbol }

    var body: some View {
        let size = symbol.fontSize(density)
        Image(systemName: symbol.rawValue)
            .font(.system(size: size))
            .frame(width: density.iconWidth, alignment: .trailing)
            .offset(x: symbol.ink.trailing * size)
    }
}
