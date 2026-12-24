import Foundation

/// Following an OData answer's `@odata.nextLink` (Business Central, Microsoft Graph, any OData V4 service), which pages
/// on the server: paging by hand with `$skip`/`$top` is discouraged there. Two ways, from the response on screen:
/// - the next page: the request sent again to the link, a new answer in the history;
/// - every page: the links followed until there is none, the rows of all of them in one answer.
/// The request is built as for Send (authentication, headers) and sent only to its own origin, without redirects,
/// so a link can never take the credentials to another server.
enum ODataPaging {
    /// Pages "every page" follows at most.
    static let maxPages = 1000

    /// The next link of each answer already asked about, by answer id (an answer never changes): the header asks on
    /// every redraw, and a large body is not parsed again each time.
    @MainActor static var links: [String: URL?] = [:]
    /// The answers whose link is being read.
    @MainActor static var reading: Set<String> = []

    /// The next page's link of an answer: a 2xx JSON object with an `@odata.nextLink` string. Cheap to ask of any
    /// answer (the body is parsed only when it names the key).
    static func nextLink(_ r: StoredResponse) -> URL? {
        guard (200..<300).contains(r.statusCode), r.error == nil,
              r.body.range(of: Data("@odata.nextLink".utf8)) != nil,
              let obj = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any],
              let link = obj["@odata.nextLink"] as? String, !link.isEmpty,
              let base = URL(string: r.url) else { return nil }
        return URL(string: link, relativeTo: base)?.absoluteURL
    }

    /// The bytes between the brackets of the top-level `"value"` array of a JSON object, as the server wrote them (so
    /// numbers keep their exact text). Nil when the body is not such an object.
    static func valueRange(_ body: Data) -> Range<Int>? {
        let b = [UInt8](body)
        var i = 0, depth = 0
        var key: [UInt8]? = nil          // the last string read at depth 1, while it may be a key
        func skipString() -> Range<Int>? {
            let start = i + 1
            i += 1
            while i < b.count {
                if b[i] == 0x5C { i += 2; continue }
                if b[i] == 0x22 { i += 1; return start..<(i - 1) }
                i += 1
            }
            return nil
        }
        while i < b.count {
            let c = b[i]
            switch c {
            case 0x22:
                guard let r = skipString() else { return nil }
                key = depth == 1 ? Array(b[r]) : nil
                continue
            case 0x7B, 0x5B:                                   // { [
                if c == 0x5B, depth == 1, key == Array("value".utf8) {
                    let open = i
                    var d = 0
                    while i < b.count {
                        switch b[i] {
                        case 0x22: guard skipString() != nil else { return nil }; continue
                        case 0x5B, 0x7B: d += 1
                        case 0x5D, 0x7D:
                            d -= 1
                            if d == 0 { return (open + 1)..<i }
                        default: break
                        }
                        i += 1
                    }
                    return nil
                }
                depth += 1
            case 0x7D, 0x5D: depth -= 1                        // } ]
            case 0x2C: key = nil                               // ,
            default: break                                     // `:` keeps the key for the value after it
            }
            i += 1
        }
        return nil
    }

    /// One answer with the rows of every page: `@odata.context` of the first, then `value` with each page's rows in
    /// order, byte for byte.
    static func merged(_ pages: [Data]) -> Data? {
        guard let first = pages.first,
              let obj = try? JSONSerialization.jsonObject(with: first) as? [String: Any] else { return nil }
        var parts: [Data] = []
        for p in pages {
            guard let r = valueRange(p) else { return nil }
            let inner = p.subdata(in: r)
            if !String(decoding: inner, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(inner) }
        }
        var out = Data("{".utf8)
        if let ctx = obj["@odata.context"] as? String,
           let enc = try? JSONSerialization.data(withJSONObject: [ctx], options: [.withoutEscapingSlashes]) {
            out.append(Data("\"@odata.context\":".utf8))
            out.append(enc.dropFirst().dropLast())
            out.append(Data(",".utf8))
        }
        out.append(Data("\"value\":[".utf8))
        for (n, p) in parts.enumerated() {
            if n > 0 { out.append(Data(",".utf8)) }
            out.append(p)
        }
        out.append(Data("]}".utf8))
        return out
    }
}

extension AppModel {
    /// The next page's link of the response on screen for a request, if it has one.
    func nextPageLink(_ requestID: String) -> URL? {
        guard let r = shownResponseValue(requestID) else { return nil }
        if let known = ODataPaging.links[r.id] { return known }
        func keep(_ link: URL?) {
            if ODataPaging.links.count > 200 { ODataPaging.links.removeAll() }
            ODataPaging.links[r.id] = .some(link)
        }
        // A big body is read off the main actor: the buttons come a moment after the answer.
        if r.body.count > 1_000_000 {
            guard ODataPaging.reading.insert(r.id).inserted else { return nil }
            Task {
                let link = await Task.detached(priority: .userInitiated) { ODataPaging.nextLink(r) }.value
                keep(link)
                ODataPaging.reading.remove(r.id)
                if link != nil { redrawResponses() }
            }
            return nil
        }
        let link = ODataPaging.nextLink(r)
        keep(link)
        return link
    }

    private func shownResponseValue(_ requestID: String) -> StoredResponse? {
        let hist = loadedHistory(requestID) ?? []
        if let id = shownResponse[requestID], let r = hist.first(where: { $0.id == id }) { return r }
        return hist.first
    }

    /// Sends the request to the next page of the answer on screen; the page is a new answer in the history.
    func sendNextPage(_ requestID: String) {
        guard let next = nextPageLink(requestID), !sending.contains(requestID) else { return }
        sending.insert(requestID)
        sendStarted[requestID] = Date()
        tasks[requestID] = Task { [weak self] in
            guard let self else { return }
            let res = await self.perform(requestID, target: next)
            self.record(res)
            self.sending.remove(requestID)
            self.sendStarted[requestID] = nil
            self.tasks[requestID] = nil
        }
    }

    /// Follows the next links from the answer on screen until there is none, and keeps one answer with the rows of
    /// every page (that one and the ones after it). Stops on the first failed page (which is kept in the history, so
    /// the error can be read), on Cancel, or after `ODataPaging.maxPages` pages; what was read until then is kept.
    func sendAllPages(_ requestID: String) {
        guard let start = shownResponseValue(requestID), let firstNext = ODataPaging.nextLink(start),
              let firstURL = URL(string: start.url), !sending.contains(requestID) else { return }
        sending.insert(requestID)
        sendStarted[requestID] = Date()
        tasks[requestID] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.sending.remove(requestID)
                self.sendStarted[requestID] = nil
                self.tasks[requestID] = nil
            }
            var bodies = [start.body]
            var seen: Set<URL> = [firstURL]
            var timeline = [String(format: L("* Página %d: %@"), 1, start.url)]
            var elapsed = start.elapsedMs, bytes = max(start.bytesRead, start.body.count)
            var next: URL? = firstNext
            var last = start
            var stop: String?
            while let url = next {
                if Task.isCancelled { stop = L("Cancelado."); break }
                guard seen.count < ODataPaging.maxPages else {
                    stop = String(format: L("Se alcanzó el límite de %d páginas."), ODataPaging.maxPages); break
                }
                guard !seen.contains(url) else { stop = L("El servidor devolvió una página ya leída."); break }
                seen.insert(url)
                let page = await self.perform(requestID, target: url)
                elapsed += page.elapsedMs
                bytes += max(page.bytesRead, page.body.count)
                guard page.error == nil, (200..<300).contains(page.statusCode), ODataPaging.valueRange(page.body) != nil else {
                    self.record(page, show: false)
                    stop = String(format: L("La página %d falló; se guarda en el historial."), seen.count)
                    break
                }
                timeline.append(String(format: L("* Página %d: %@"), seen.count, url.absoluteString))
                bodies.append(page.body)
                last = page
                next = ODataPaging.nextLink(page)
            }
            guard let body = ODataPaging.merged(bodies) else { return }
            var out = start
            out.id = newID("res")
            out.date = Date()
            out.body = body
            out.bytesRead = bytes
            out.elapsedMs = elapsed
            out.headers = last.headers.filter { $0.name.lowercased() != "content-length" }
            out.error = stop
            out.timeline = timeline + [String(format: L("* %d páginas en una sola respuesta."), bodies.count)]
                + (stop.map { ["* " + $0] } ?? [])
            self.record(out)
        }
    }
}
