import AppKit

/// The service of the Finder's context menu (`NSServices` in build-app.sh; its titles are in ServicesMenu.strings): the
/// file it is asked for opens on the Hash page of the Utilities window.
@MainActor
final class FinderService: NSObject {
    static let shared = FinderService()

    /// Files taken since the app started (`--ui-demo service` waits for the first).
    private(set) var taken = 0

    /// The name of this method is `NSMessage` in the Info.plist.
    @objc func hashFile(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        if let problem = take(pasteboard, into: .shared) { error.pointee = problem as NSString; return }
        taken += 1
        Task { await Self.showUtilities() }
    }

    /// Puts the file on the Hash page; what is wrong if there is none. Of several files, the first.
    func take(_ pasteboard: NSPasteboard, into model: UtilitiesModel) -> String? {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        guard let url = urls?.first else { return L("No ha llegado ningún archivo") }
        model.tool = .hash
        // What was pasted to compare with was for another file.
        model.hash.expected = ""
        model.hash.choose(url)
        return nil
    }

    /// The window in front. When the service has just started the app, its menu and windows may not be there yet.
    private static func showUtilities() async {
        let quiet = uiDemo != nil
        if !quiet { NSApp.activate() }
        for _ in 0..<50 {
            if let w = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("utilities") == true && ($0.isVisible || $0.isMiniaturized) }) {
                if w.isMiniaturized { w.deminiaturize(nil) }
                if quiet { w.orderBack(nil) } else { w.makeKeyAndOrderFront(nil); w.orderFrontRegardless() }
                return
            }
            if let menu = NSApp.mainMenu?.items.compactMap(\.submenu).first(where: { $0.title == L("Utilidades") }),
               let k = menu.items.firstIndex(where: { $0.keyEquivalent.lowercased() == "u" && $0.keyEquivalentModifierMask.contains(.command) }) {
                menu.performActionForItem(at: k)
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }
}
