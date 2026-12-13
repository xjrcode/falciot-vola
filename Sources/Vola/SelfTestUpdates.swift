import Foundation
import Sparkle

/// Updates (Updates.swift, MECHANICS.md "Updates"): when the updater may run, what Sparkle compares, and the bundle
/// build-app.sh made (when the self-test runs from one). No network: nothing here starts the updater.
enum SelfTestUpdates {
    typealias Result = SelfTestSidebar.Result

    @MainActor
    static func run() -> (results: [Result], info: [String]) {
        var results: [Result] = [], info: [String] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: what)) }
        // A real-looking key: 32 bytes in base64.
        let key = Data(repeating: 7, count: 32).base64EncodedString()
        let feed = "https://github.com/xjrcode/falciot-vola/releases/latest/download/appcast.xml"
        let plistInfo: [String: Any] = ["SUPublicEDKey": key, "SUFeedURL": feed]

        // When it runs.
        check(UpdatePolicy.off(arguments: ["Vola"], info: plistInfo) == nil
              && UpdatePolicy.off(arguments: ["Vola", "-ApplePersistenceIgnoreState", "YES"], info: plistInfo) == nil,
              "actualizaciones: un arranque normal con clave y feed arranca el actualizador")
        let modes: [[String]] = [["--selftest", "/tmp/d", "offline"], ["--screenshot", "/tmp/x.png"], ["--ui-demo", "about"], ["--profile", "/tmp/p"]]
        check(modes.allSatisfy { UpdatePolicy.off(arguments: ["Vola"] + $0, info: plistInfo) == .testRun($0[0]) },
              "actualizaciones: nunca con --selftest, --screenshot, --ui-demo ni --profile")
        var testBuild = plistInfo
        testBuild["VolaUpdateTest"] = true
        check(UpdatePolicy.off(arguments: ["Vola", "--profile", "/tmp/p"], info: testBuild) == nil
              && UpdatePolicy.off(arguments: ["Vola", "--profile", "/tmp/p", "--ui-demo", "about"], info: testBuild) == .testRun("--ui-demo"),
              "actualizaciones: una copia para la prueba de actualización las usa con un --profile desechable, nunca en una demo")
        check(UpdatePolicy.off(arguments: ["Vola", "x", "--profile"], info: plistInfo) == .testRun("--profile")
              && UpdatePolicy.off(arguments: ["--profile"], info: plistInfo) == nil,
              "actualizaciones: las opciones se buscan en los argumentos, no en la ruta del programa")
        let placeholder = "PLACEHOLDER: no update key yet (see MECHANICS.md, Updates)"
        check(UpdatePolicy.off(arguments: ["Vola"], info: ["SUFeedURL": feed]) == .noKey
              && UpdatePolicy.off(arguments: ["Vola"], info: ["SUFeedURL": feed, "SUPublicEDKey": placeholder]) == .noKey
              && UpdatePolicy.off(arguments: ["Vola"], info: ["SUFeedURL": feed, "SUPublicEDKey": Data(count: 31).base64EncodedString()]) == .noKey
              && UpdatePolicy.off(arguments: ["Vola"], info: ["SUPublicEDKey": key]) == .noFeed,
              "actualizaciones: desactivadas sin una clave pública válida (ninguna, la provisional, 31 bytes) o sin feed")
        check(AppUpdater.shared.off != nil, "actualizaciones: este autotest no ha arrancado el actualizador")

        // What Sparkle compares: CFBundleVersion against sparkle:version, both the marketing version.
        let cases: [(feed: String, installed: String, offered: Bool, what: String)] = [
            ("1.2.0", "1.2.0", false, "otra compilación de la versión instalada (misma versión, build mayor)"),
            ("1.3.0", "1.2.0", true, "una versión nueva"),
            ("1.10.0", "1.9.0", true, "1.10.0 sobre 1.9.0 (números, no texto)"),
            ("1.2.0", "1.3.0", false, "una versión anterior"),
            ("2.0", "1.12.4", true, "una versión mayor nueva"),
        ]
        for c in cases {
            check(UpdatePolicy.isOffered(feedVersion: c.feed, installedVersion: c.installed) == c.offered,
                  "actualizaciones: \(c.what) \(c.offered ? "se ofrece" : "no se ofrece") (feed \(c.feed), instalada \(c.installed))")
        }

        // The bundle build-app.sh made, when the self-test runs from one (`make test` runs the debug binary instead).
        let bundle = Bundle.main
        guard bundle.bundleURL.pathExtension == "app" else {
            info.append("INFO actualizaciones: no se ejecuta desde un .app, se omiten las comprobaciones de su Info.plist")
            return (results, info)
        }
        let plist = bundle.infoDictionary ?? [:]
        let version = plist["CFBundleShortVersionString"] as? String
        check(version != nil && plist["CFBundleVersion"] as? String == version && (plist["VolaBuildNumber"] as? String)?.isEmpty == false,
              "actualizaciones: CFBundleVersion es la versión (\(version ?? "-")), el número de build es VolaBuildNumber (\(plist["VolaBuildNumber"] as? String ?? "-"))")
        let feedURL = URL(string: plist["SUFeedURL"] as? String ?? "")
        check(plist["VolaUpdateTest"] != nil || (feedURL?.scheme == "https" && feedURL?.host == "github.com"
                                                 && feedURL?.path.hasSuffix("/releases/latest/download/appcast.xml") == true),
              "actualizaciones: el feed es el appcast.xml de la última release de GitHub (\(feedURL?.absoluteString ?? "ninguno"))")
        check(plist["SUEnableSystemProfiling"] as? Bool == false && plist["SUVerifyUpdateBeforeExtraction"] as? Bool == true
              && plist["SUEnableAutomaticChecks"] == nil,
              "actualizaciones: sin perfil del sistema, archivos verificados antes de extraerlos, Sparkle pregunta antes de buscar solo")
        let bundleKey = plist["SUPublicEDKey"] as? String
        check(bundleKey.map(UpdatePolicy.isPublicKey) ?? true, "actualizaciones: la clave pública falta (desactivadas) o es una clave ed25519 válida")
        let fw = bundle.privateFrameworksURL?.appendingPathComponent("Sparkle.framework")
        let languages = fw.flatMap { Bundle(url: $0) }?.localizations ?? []
        check(["ca", "es", "Base"].allSatisfy(languages.contains), "actualizaciones: Sparkle.framework va dentro con sus textos en catalán, español e inglés (Base)")
        let xpc = fw.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("Versions/Current/XPCServices").path) } ?? true
        check(!xpc, "actualizaciones: sin los servicios XPC de Sparkle (Vola no está en sandbox)")
        return (results, info)
    }
}
