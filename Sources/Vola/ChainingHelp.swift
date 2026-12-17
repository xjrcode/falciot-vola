import SwiftUI
import AppKit

// Help on response chaining (`{% response %}`): one worked example, reachable from the footer of the autocomplete
// list. Shown in a popover at the place being edited. Every value in it is invented.

@MainActor
enum ChainingHelp {
    private static var popover: NSPopover?

    /// Popover under the character at `location` of `textView`.
    static func show(in textView: NSTextView, at location: Int) {
        guard let window = textView.window else { return }
        popover?.close()
        let p = NSPopover()
        p.behavior = .transient
        p.animates = false
        p.contentViewController = NSHostingController(rootView: ChainingHelpView().appChrome())
        // `firstRect` is in screen coordinates; the popover wants the view's.
        let length = (textView.string as NSString).length
        let screen = textView.firstRect(forCharacterRange: NSRange(location: min(location, length), length: 0), actualRange: nil)
        var rect = textView.convert(window.convertFromScreen(screen), from: nil)
        if rect.isEmpty || !textView.visibleRect.intersects(rect.insetBy(dx: -1, dy: -1)) {
            rect = NSRect(x: textView.visibleRect.minX + 8, y: textView.visibleRect.minY, width: 1, height: textView.visibleRect.height)
        }
        rect.size.width = max(rect.width, 1)
        p.show(relativeTo: rect, of: textView, preferredEdge: .maxY)
        popover = p
    }

    static var isShown: Bool { popover?.isShown == true }
    static func close() { popover?.close() }
}

struct ChainingHelpView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Usar la respuesta de otra petición")).font(.headline)
            Text(L("Una petición puede enviar un valor que devolvió otra: el token de un inicio de sesión, el id de algo recién creado… La etiqueta lee la última respuesta guardada de esa petición y, si se lo pides, la vuelve a enviar antes."))
            Divider()
            Text(L("Ejemplo")).font(.subheadline.weight(.semibold))
            step("1", L("«POST Login» devuelve:"), code: #"{ "access_token": "demo-7f3a9c", "expires_in": 3600 }"#)
            step("2", L("En «GET Pedidos», la cabecera Authorization vale:"),
                 code: "Bearer {% response 'body', 'req_login', '$.access_token', 'when-expired', 3600 %}")
            step("3", L("Al enviar «GET Pedidos» sale «Authorization: Bearer demo-7f3a9c». Pasada una hora, Login se vuelve a enviar antes."), code: nil)
            Text(L("Con autenticación Bearer, basta la etiqueta en el campo Token: el prefijo lo pone Vola."))
                .foregroundStyle(.secondary)
            Divider()
            Text(L("Para escribirla: clic derecho en un campo › «Insertar respuesta de otra petición…», o escribe {% y elige «Respuesta de otra petición». La lista pide la petición (el id lo escribe ella), el valor (salen los de su última respuesta, así que envíala una vez antes) y cuándo reenviarla."))
            Text(L("«Esta petición · …» son datos de la petición que editas, no de otra."))
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .frame(width: 460, alignment: .leading)
    }

    private func step(_ n: String, _ text: String, code: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(n).font(.callout.weight(.semibold)).foregroundStyle(.secondary).frame(width: 12, alignment: .trailing)
            VStack(alignment: .leading, spacing: 4) {
                Text(text)
                if let code {
                    Text(code)
                        .font(MonoFont.ui(-2))
                        .textSelection(.enabled)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
    }
}
