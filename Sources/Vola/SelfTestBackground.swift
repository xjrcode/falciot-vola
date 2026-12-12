import Foundation
import AppKit
import Darwin

/// The work moved off the main actor and the cancellations that must reach it: the writers' order and last write,
/// the synchronous flush at quit, jq stopped when its task is cancelled, and a chained send cancelled with the send
/// that needs it. Writes only inside `folder`; needs no server (a local socket that never answers stands in for a slow one).
enum SelfTestBackground {
    typealias Result = SelfTestSidebar.Result

    static func run(folder: URL) async -> (results: [Result], info: [String]) {
        var results: [Result] = [], info: [String] = []
        func check(_ ok: Bool, _ what: String) { results.append(Result(ok: ok, what: what)) }
        let fm = FileManager.default
        let root = folder.appendingPathComponent("background-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // 1. The writer: 40 writes of one file, large and small taking turns, land in the order asked for.
        do {
            let q = DiskQueue()
            let f = root.appendingPathComponent("response.json")
            for i in 0..<40 {
                var r = StoredResponse(requestID: "order")
                r.body = Data(("body-\(i)" + (i % 2 == 0 ? String(repeating: "x", count: 2_000_000) : "")).utf8)
                q.submit(.response(r, f))
            }
            await q.drain()
            let last = AppModel.readStoredResponse(f).map { String(decoding: $0.body, as: UTF8.self) }
            check(last == "body-39", "disk writer: 40 writes of one file, the last asked for is the one on disk (\(last.map { String($0.prefix(8)) } ?? "nil"))")

            // A removal is not undone by a write asked for before it, and a write after it brings the file back.
            let g = root.appendingPathComponent("removed.json")
            q.submit(.response(StoredResponse(requestID: "a"), g)); q.submit(.remove(g))
            await q.drain()
            let goneAfterRemove = !fm.fileExists(atPath: g.path)
            q.submit(.remove(g)); q.submit(.response(StoredResponse(requestID: "b"), g))
            await q.drain()
            check(goneAfterRemove && AppModel.readStoredResponse(g)?.requestID == "b",
                  "disk writer: a removal stays removed; a write after it is kept")
        }

        // 2. Collections: the last snapshot wins, results come back in order, an unchanged file is not written again.
        do {
            let q = DiskQueue()
            var c = CollectionFile(); c.name = "Order 0"
            let url = root.appendingPathComponent("order.yaml")
            for i in 1...20 {
                c.name = "Order \(i)"
                q.submit(.collection(CollectionSnapshot(id: c.id, url: url, file: c, keepUnreadable: false, generation: i)))
            }
            q.submit(.collection(CollectionSnapshot(id: c.id, url: url, file: c, keepUnreadable: false, generation: 21)))
            await q.drain()
            var generations: [Int] = []
            for await r in q.results {
                if case .collection(_, _, let g, _, let error) = r, error == nil { generations.append(g) }
                if generations.count == 21 { break }
            }
            let onDisk = (try? String(contentsOf: url, encoding: .utf8)).flatMap { try? YAMLIO.decode($0) }?.name
            let unchanged = await q.writer.unchanged
            check(onDisk == "Order 20" && generations == Array(1...21),
                  "collection writer: the last of 20 saves is on disk, reported in order (\(onDisk ?? "nil"))")
            check(unchanged >= 1, "collection writer: a save with the same text leaves the file alone (\(unchanged))")
        }

        // 3. Flush at quit: debounced saves and queued writes are on disk when `flushSaves` returns, on the main thread.
        do {
            let saved = SecretStore.config.withLock { $0 }
            let dir = root.appendingPathComponent("flush", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let outcome: (name: String?, response: Int?, inFlight: Int) = await MainActor.run {
                let m = AppModel(readOnly: false)
                var c = CollectionFile(); c.name = "Flush"
                var r = Request(); r.name = "One"
                c.collection = [.request(r)]
                let d = CollectionDoc(file: c, url: dir.appendingPathComponent("flush.yaml"))
                m.docs = [d]
                for i in 1...6 { m.updateCollection(d.id) { $0.name = "Flush \(i)" } }   // debounced: nothing written yet
                var big = StoredResponse(requestID: "flush")
                big.body = Data(repeating: 0x61, count: 3_000_000)
                let resp = dir.appendingPathComponent("flush.json")
                m.responseStore.submit(.response(big, resp))
                m.flushSaves()
                let name = (try? String(contentsOf: d.url, encoding: .utf8)).flatMap { try? YAMLIO.decode($0) }?.name
                return (name, AppModel.readStoredResponse(resp)?.body.count, m.collectionWritesInFlight)
            }
            SecretStore.config.withLock { $0 = saved }
            check(outcome.name == "Flush 6" && outcome.response == 3_000_000,
                  "flush at quit: the last debounced save and a queued 3 MB response are on disk when flushSaves returns (\(outcome.name ?? "nil"), \(outcome.response.map(String.init) ?? "nil") bytes)")
        }

        // 4. jq: a cancelled run stops the process at once; a run past its time limit is stopped too.
        if ResponseFilter.jqPath != nil {
            let start = Date()
            let t = Task { await ResponseFilter.jq("last(range(1e12))", input: Data("null".utf8)) }
            try? await Task.sleep(for: .milliseconds(400))
            let runningBefore = jqChildren()
            t.cancel()
            let outcome = await t.value
            let elapsed = Date().timeIntervalSince(start)
            try? await Task.sleep(for: .milliseconds(300))
            let runningAfter = jqChildren()
            var cancelled = false
            if case .error = outcome { cancelled = true }
            info.append("INFO jq: \(runningBefore) running before the cancel, \(runningAfter) after; returned after \(String(format: "%.2f", elapsed)) s")
            check(cancelled && elapsed < 2 && runningBefore == 1 && runningAfter == 0,
                  "jq: cancelling the task stops the process (\(runningBefore) → \(runningAfter), \(String(format: "%.2f", elapsed)) s)")
            let t0 = Date()
            let slow = await ResponseFilter.jq("last(range(1e12))", input: Data("null".utf8), timeout: .milliseconds(500))
            let slowElapsed = Date().timeIntervalSince(t0)
            var timedOut = false
            if case .error(let e) = slow { timedOut = e == L("jq tardó demasiado y se ha detenido") }
            check(timedOut && slowElapsed < 3 && jqChildren() == 0, "jq: a run past its time limit is stopped (\(String(format: "%.2f", slowElapsed)) s)")
        } else {
            info.append("SKIP jq: cancellation (no jq on this Mac)")
        }

        // 5. Chaining: cancelling a send cancels the send it chains to, which would otherwise wait for its timeout.
        if let server = SilentServer() {
            defer { server.close() }
            let (m, a, b): (AppModel, String, String) = await MainActor.run {
                let m = AppModel(readOnly: true)
                m.settings.timeoutMs = 20_000
                var ra = Request(); ra.name = "Slow"; ra.url = "http://127.0.0.1:\(server.port)/slow"
                var rb = Request(); rb.name = "Needs slow"; rb.url = "http://127.0.0.1:\(server.port)/next"
                rb.headers = [KV(name: "X-Token", value: "{% response 'body', '\(ra.id)', '', 'always', 60 %}")]
                var c = CollectionFile(); c.name = "Chain"
                c.collection = [.request(ra), .request(rb)]
                m.docs = [CollectionDoc(file: c, url: URL(fileURLWithPath: "/dev/null"))]
                m.selectedCollectionID = m.docs.first?.id
                return (m, ra.id, rb.id)
            }
            let start = Date()
            let t = Task { await m.sendAndWait(b) }
            try? await Task.sleep(for: .milliseconds(600))
            t.cancel()
            let res = await t.value
            let elapsed = Date().timeIntervalSince(start)
            let chained = await MainActor.run { m.history(a).first }
            info.append("INFO chaining: returned after \(String(format: "%.2f", elapsed)) s; chained send recorded: \(chained != nil), with an error: \(chained?.error != nil)")
            check(res.error != nil && chained?.error != nil && elapsed < 4,
                  "chaining: cancelling a send cancels the send it chains to (\(String(format: "%.2f", elapsed)) s, not the 20 s timeout)")
        } else {
            check(false, "chaining: could not open a local socket for the test")
        }
        return (results, info)
    }

    /// jq processes started by this one.
    private static func jqChildren() -> Int {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-P", String(getpid()), "-x", "jq"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return -1 }
        p.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return text.split(whereSeparator: \.isNewline).count
    }
}

/// A TCP port on 127.0.0.1 that takes connections (the system's backlog) and never answers: a request to it waits
/// until it is cancelled or times out.
final class SilentServer: Sendable {
    let port: Int
    private let fd: Int32

    init?() {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return nil }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, len) } }
        guard bound == 0, listen(s, 16) == 0,
              withUnsafeMutablePointer(to: &addr, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) } }) == 0 else {
            Darwin.close(s); return nil
        }
        fd = s
        port = Int(UInt16(bigEndian: addr.sin_port))
    }

    func close() { Darwin.close(fd) }
}
