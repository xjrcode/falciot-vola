import SwiftUI
import AppKit
import WebKit
import PDFKit

// The find bar outside the code view (ResponseFind.swift): its keys wherever the response is shown, and how a table
// cell, a rendered HTML page and a PDF give their text and paint what was found in it.

/// Test aid: what the find bar last found, where, and the match it is on. Nothing but the self-test reads it.
@MainActor
enum FindProbe {
    static var last: (pane: FindPane, total: Int, current: Int?, note: String?)?
}

// MARK: - Keys

/// ⌘F, ⌘G, ⇧⌘G and Escape for the response, whatever it shows: a window offers every key equivalent to its whole view
/// tree, wherever the keyboard is, and an Escape nobody took ends there too. A view that draws nothing and takes no
/// clicks, laid behind the response.
struct FindKeys: NSViewRepresentable {
    /// True when the key was used.
    var onFind: (FindCommand) -> Bool

    func makeNSView(context: Context) -> Catcher {
        let v = Catcher()
        v.onFind = onFind
        return v
    }

    func updateNSView(_ v: Catcher, context: Context) { v.onFind = onFind }

    final class Catcher: NSView {
        var onFind: ((FindCommand) -> Bool)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if window != nil, !isHiddenOrHasHiddenAncestor, let command = FindCommand.from(event), onFind?(command) == true { return true }
            return super.performKeyEquivalent(with: event)
        }
    }
}

// MARK: - Table cells

enum FoundText {
    /// `text` with what was found in it painted behind, the match the bar is on stronger. `hits` keep their place among
    /// all the matches (a slice), which is how the current one is told.
    static func marked(_ text: String, hits: ArraySlice<FindHit>, current: Int?) -> AttributedString {
        var out = AttributedString(text)
        for i in hits.indices {
            guard let range = Range(hits[i].range, in: out) else { continue }
            out[range].swiftUI.backgroundColor = Color(nsColor: i == current ? CodeTheme.findCurrent : CodeTheme.findMatch)
        }
        return out
    }
}

// MARK: - Rendered HTML

/// Find in the HTML preview. The page's scripts stay off (`allowsContentJavaScript`): this runs the app's own script, in
/// a world of its own that the page cannot reach, and it loads nothing. The script gives the page's text as it is
/// rendered (hidden elements left out, white space collapsed as the page collapses it, a line break between blocks);
/// the search is made over that text by the same engine as everywhere else, so plain text and expressions count the
/// same; what was found is painted with CSS highlights, which do not change the page's elements.
@MainActor @Observable
final class PageFindController {
    /// Counts the pages that finished loading: another load is another text.
    private(set) var loads = 0
    @ObservationIgnored private weak var web: WKWebView?
    @ObservationIgnored private var painted = false

    /// Matches painted at most, around the one the bar is on; the count is of all of them.
    static let paintLimit = 5000
    private static let world = WKContentWorld.world(name: "VolaFind")

    func loaded(_ web: WKWebView) {
        self.web = web
        painted = false
        loads += 1
    }

    /// Whether the page that last loaded is still there to read.
    var hasPage: Bool { web != nil }

    /// The text of the page in view; nil when it cannot be read.
    func text() async -> String? {
        guard let web else { return nil }
        return (try? await web.callAsyncJavaScript(Self.collect, arguments: [:], in: nil, contentWorld: Self.world)) as? String
    }

    /// Paints `ranges` of the text `text()` gave and brings the current one into view.
    func paint(_ ranges: [NSRange], current: Int?) {
        guard let web, painted || !ranges.isEmpty else { return }
        painted = !ranges.isEmpty
        let count = min(ranges.count, Self.paintLimit)
        let from = max(0, min((current ?? 0) - count / 2, ranges.count - count))
        let flat = ranges[from..<(from + count)].flatMap { [$0.location, NSMaxRange($0)] }
        let arguments: [String: Any] = ["ranges": flat, "current": current.map { $0 - from } ?? -1]
        Task { _ = try? await web.callAsyncJavaScript(Self.paintScript, arguments: arguments, in: nil, contentWorld: Self.world) }
    }

    func clear() { paint([], current: nil) }

    /// Walks the text nodes that are rendered and keeps, for each, where its text starts in the whole.
    private static let collect = """
    const st = { nodes: [], starts: [], lens: [], pre: [], lead: [] };
    globalThis.__volaFind = st;
    const body = document.body;
    if (!body) return '';
    const known = new Map();
    function describe(el) {
      let d = known.get(el);
      if (d) return d;
      const cs = getComputedStyle(el);
      let block = el;
      if (el !== body && el.parentElement && (cs.display === 'inline' || cs.display === 'contents')) block = describe(el.parentElement).block;
      const keep = cs.whiteSpace.startsWith('pre') || ['preserve', 'preserve-breaks', 'break-spaces'].includes(cs.whiteSpaceCollapse || '');
      d = { visible: el.tagName !== 'TEXTAREA' && el.checkVisibility({ visibilityProperty: true }), pre: keep, block: block };
      known.set(el, d);
      return d;
    }
    const out = [];
    let length = 0, tail = '', last = null, lastPre = true;
    const walker = document.createTreeWalker(body, NodeFilter.SHOW_TEXT);
    for (let n = walker.nextNode(); n; n = walker.nextNode()) {
      const parent = n.parentElement;
      if (!parent) continue;
      const d = describe(parent);
      if (!d.visible) continue;
      let s = d.pre ? n.data : n.data.replace(/[ \\t\\n\\r\\f]+/g, ' ');
      const boundary = length > 0 && d.block !== last;
      let lead = 0;
      if (!d.pre && s.startsWith(' ') && (length === 0 || boundary || tail === ' ' || tail === '\\n')) { s = s.slice(1); lead = 1; }
      if (!s.length) continue;
      if (boundary) {
        if (!lastPre && tail === ' ') {
          out[out.length - 1] = out[out.length - 1].slice(0, -1);
          st.lens[st.lens.length - 1] -= 1;
          length -= 1;
          tail = '';
        }
        if (tail !== '\\n') { out.push('\\n'); length += 1; }
      }
      st.nodes.push(n); st.starts.push(length); st.lens.push(s.length); st.pre.push(d.pre); st.lead.push(lead);
      out.push(s);
      length += s.length;
      tail = s[s.length - 1];
      last = d.block;
      lastPre = d.pre;
    }
    return out.join('');
    """

    /// `ranges`: start and end of each match in the collected text, one after the other; `current`: which of them.
    private static let paintScript = """
    const st = globalThis.__volaFind;
    if (!st || typeof CSS === 'undefined' || !CSS.highlights) return false;
    if (!st.sheet) {
      const sheet = new CSSStyleSheet();
      sheet.replaceSync('::highlight(vola-find){background-color:#FFF0A8;color:#000}::highlight(vola-find-current){background-color:#FFD400;color:#000}');
      document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
      st.sheet = sheet;
    }
    function locate(offset) {
      let lo = 0, hi = st.starts.length - 1;
      while (lo < hi) { const mid = (lo + hi + 1) >> 1; if (st.starts[mid] <= offset) lo = mid; else hi = mid - 1; }
      return lo;
    }
    function rawIndex(i, k) {
      const data = st.nodes[i].data;
      if (st.pre[i]) return Math.min(k, data.length);
      const target = k + st.lead[i];
      let seen = 0, space = false;
      for (let j = 0; j < data.length; j++) {
        const c = data.charCodeAt(j);
        const w = c === 32 || c === 9 || c === 10 || c === 13 || c === 12;
        if (w && space) continue;
        if (seen === target) return j;
        seen += 1;
        space = w;
      }
      return data.length;
    }
    function make(a, b) {
      if (!st.nodes.length || b <= a) return null;
      let i = locate(a), k = a - st.starts[i];
      if (k >= st.lens[i]) { i += 1; k = 0; if (i >= st.nodes.length) return null; }
      const j = locate(b - 1), m = b - 1 - st.starts[j];
      try {
        const r = new Range();
        r.setStart(st.nodes[i], rawIndex(i, k));
        r.setEnd(st.nodes[j], m >= st.lens[j] ? st.nodes[j].data.length : rawIndex(j, m) + 1);
        return r.collapsed ? null : r;
      } catch (e) { return null; }
    }
    const all = new Highlight();
    let now = null;
    for (let x = 0; x + 1 < ranges.length; x += 2) {
      const r = make(ranges[x], ranges[x + 1]);
      if (!r) continue;
      if (x / 2 === current) now = r; else all.add(r);
    }
    CSS.highlights.set('vola-find', all);
    if (now) {
      const h = new Highlight(now);
      h.priority = 1;
      CSS.highlights.set('vola-find-current', h);
      const box = now.getBoundingClientRect();
      if (box.top < 0 || box.bottom > innerHeight || box.left < 0 || box.right > innerWidth) {
        const el = now.startContainer.parentElement;
        if (el) el.scrollIntoView({ block: 'center', inline: 'nearest' });
      }
    } else {
      CSS.highlights.delete('vola-find-current');
    }
    return true;
    """
}

// MARK: - PDF

/// Find in the PDF preview: the search is made over each page's text and what was found is painted as PDFKit's
/// highlighted selections, which leave the document and the person's own selection alone.
@MainActor @Observable
final class PDFFindController {
    /// Counts the documents shown: a view made again has nothing painted.
    private(set) var views = 0
    @ObservationIgnored private weak var view: PDFView?
    @ObservationIgnored private var cache: (id: Int, from: Int, selections: [PDFSelection?], current: Int?)?

    /// Matches painted at most, around the one the bar is on; the count is of all of them.
    static let paintLimit = 1000

    func attached(_ view: PDFView) {
        self.view = view
        cache = nil
        views += 1
    }

    /// Paints the matches of search `id` (`part` is the page) and goes to the current one when it is another.
    func paint(id: Int, hits: [FindHit], current: Int?) {
        guard let view, let document = view.document, !hits.isEmpty else { clear(); return }
        var from = 0
        var selections: [PDFSelection?] = []
        var before: Int?
        if let c = cache, c.id == id, let current, current >= c.from, current < c.from + c.selections.count {
            from = c.from; selections = c.selections; before = c.current
        } else {
            let count = min(hits.count, Self.paintLimit)
            from = max(0, min((current ?? 0) - count / 2, hits.count - count))
            selections = hits[from..<(from + count)].map { hit in
                hit.part < document.pageCount ? document.page(at: hit.part)?.selection(for: hit.range) : nil
            }
        }
        for (k, selection) in selections.enumerated() {
            selection?.color = from + k == current ? CodeTheme.findCurrent : CodeTheme.findMatch
        }
        view.highlightedSelections = selections.compactMap { $0 }
        cache = (id, from, selections, current)
        if let current, current != before, current - from < selections.count, let selection = selections[current - from] {
            view.go(to: selection)
        }
    }

    /// The page in view (0 without one): a search starts on the first match from there.
    var pageIndex: Int {
        guard let view, let page = view.currentPage, let i = view.document?.index(for: page), i != NSNotFound else { return 0 }
        return i
    }

    func clear() {
        guard cache != nil else { return }
        cache = nil
        view?.highlightedSelections = nil
    }

}

enum PDFText {
    /// The text of each page, read off the caller's actor from a document of its own (the one on screen is the
    /// view's). A page without a text layer (a scan) gives "".
    @concurrent static func pages(of data: Data) async -> [String] {
        guard let document = PDFDocument(data: data) else { return [] }
        return (0..<document.pageCount).map { Task.isCancelled ? "" : (document.page(at: $0)?.string ?? "") }
    }
}
