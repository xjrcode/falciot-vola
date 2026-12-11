import Foundation

/// One piece of work for a `DiskQueue`. Everything it carries is a value (a snapshot taken on the main actor), so
/// nothing the main actor goes on changing is read while the job runs.
enum DiskJob: Sendable {
    /// A stored response, encoded and written atomically to `url`.
    case response(StoredResponse, URL)
    /// A collection file and its secrets (`FolderStore.write`).
    case collection(CollectionSnapshot)
    /// A file that must go, in its place in the queue (a write asked for earlier cannot bring it back).
    case remove(URL)
    /// Anything else that must run in order with the writes (the `.gitignore` header, a barrier).
    case run(@Sendable () -> Void)
}

/// A collection as it was when its save was asked for.
struct CollectionSnapshot: Sendable {
    let id: String
    let url: URL
    let file: CollectionFile
    let keepUnreadable: Bool
    /// Counts the saves asked for this collection; the result of an older one never overrides a newer one's.
    let generation: Int
}

/// What a job reports back to the main actor.
enum DiskResult: Sendable {
    /// `text` is what the file holds now (written, or already on disk); `error` the message to show.
    case collection(id: String, url: URL, generation: Int, text: String?, error: String?)
}

/// Does the jobs, one at a time, in the order they come: the queue's only consumer.
actor DiskWriter {
    /// Files written and writes left out because the file already held the same text (for the self-test).
    private(set) var written = 0
    private(set) var unchanged = 0

    func perform(_ job: DiskJob) -> DiskResult? {
        switch job {
        case .response(let res, let url):
            if let data = try? JSONEncoder().encode(res) {
                try? data.write(to: url, options: .atomic)
                written += 1
            }
            return nil
        case .collection(let s):
            do {
                let wrote = try FolderStore.write(s.file, id: s.id, url: s.url, keepUnreadable: s.keepUnreadable)
                if wrote.changed { written += 1 } else { unchanged += 1 }
                return .collection(id: s.id, url: s.url, generation: s.generation, text: wrote.text, error: nil)
            } catch {
                let message = String(format: L("No se pudo guardar %@: %@"), s.url.lastPathComponent, error.localizedDescription)
                return .collection(id: s.id, url: s.url, generation: s.generation, text: nil, error: message)
            }
        case .remove(let url):
            try? FileManager.default.removeItem(at: url)
            return nil
        case .run(let body):
            body()
            return nil
        }
    }
}

/// The app's own files written off the main actor, in the order they were asked for.
///
/// `submit` puts a job at the end of an `AsyncStream` (it never waits); one task hands the jobs to the
/// `DiskWriter` actor in that order, one after the other. So two writes of the same file land in the order they
/// were asked for and the last one wins, and a removal is never undone by an earlier write. Each write is atomic
/// (a temporary file, then a rename), as before.
///
/// `drainSync()` blocks the calling thread until every job submitted before it is done: at quit
/// (`AppModel.flushSaves`), and before the main actor moves, deletes or reads back a file the queue may still be
/// writing. The writer never waits for the main actor, so blocking it there cannot deadlock.
final class DiskQueue: Sendable {
    let writer: DiskWriter
    /// What the jobs report, in the order they ran.
    let results: AsyncStream<DiskResult>
    private let jobs: AsyncStream<DiskJob>.Continuation

    init(writer: DiskWriter = DiskWriter()) {
        self.writer = writer
        let (jobStream, jobs) = AsyncStream<DiskJob>.makeStream()
        let (results, out) = AsyncStream<DiskResult>.makeStream()
        self.jobs = jobs
        self.results = results
        // User-initiated: the main thread waits for this task at quit, and a semaphore does not raise its priority.
        Task.detached(priority: .userInitiated) {
            for await job in jobStream {
                if let r = await writer.perform(job) { out.yield(r) }
            }
            out.finish()
        }
    }

    deinit { jobs.finish() }

    func submit(_ job: DiskJob) { jobs.yield(job) }

    /// Waits until everything submitted so far is done.
    func drain() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in submit(.run { c.resume() }) }
    }

    /// Blocks the calling thread until everything submitted so far is done; false if it took longer than `timeout`.
    @discardableResult
    func drainSync(timeout: DispatchTimeInterval = .seconds(30)) -> Bool {
        let done = DispatchSemaphore(value: 0)
        submit(.run { done.signal() })
        return done.wait(timeout: .now() + timeout) == .success
    }
}
