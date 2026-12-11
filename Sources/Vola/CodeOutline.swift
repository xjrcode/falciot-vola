import Foundation

// Pure text analysis for the response body view: line table, syntax tokens and foldable regions.
// No AppKit here, so it can run off the main thread and be checked from a plain command-line program.
// All offsets are UTF-16 code units, the unit NSString / NSTextView ranges use.

enum CodeLanguage: Sendable, Equatable {
    case plain, json, xml, html, yaml, httpHeaders
}

enum CodeTokenKind: UInt8, Sendable {
    case key, string, number, keyword, tag, attribute, comment, meta
}

struct CodeToken: Sendable, Equatable {
    var start: Int32
    var length: Int32
    var kind: CodeTokenKind
}

/// A region that can be collapsed into its opening line.
/// Collapsed, the opening line keeps its first `prefixEnd` units, then a placeholder, then line `endLine`
/// from `suffixStart` on (`}`, `},`, `</item>`; empty for YAML, which has no closing line).
struct FoldRegion: Sendable, Equatable {
    var endLine: Int32
    var prefixEnd: Int32
    var suffixStart: Int32
    /// Direct children: array items, object keys, child elements, YAML child lines.
    var count: Int32
    /// How many folds enclose this one (0 = outermost).
    var depth: Int32 = 0
}

struct CodeOutline: Sendable {
    /// Length of the analysed text in UTF-16 units.
    var length: Int
    /// Offset where each line starts. A text ending in "\n" has a last, empty line.
    var lineStarts: [Int]
    var tokens: [CodeToken]
    /// One entry per line: the fold that opens on that line, if any.
    var folds: [FoldRegion?]

    var lineCount: Int { lineStarts.count }
    var hasFolds: Bool { folds.contains { $0 != nil } }

    /// Length of line `i` without its line break.
    func lineLength(_ i: Int) -> Int {
        let end = i + 1 < lineStarts.count ? lineStarts[i + 1] - 1 : length
        return end - lineStarts[i]
    }

    /// Index of the line that contains `offset`.
    func line(at offset: Int) -> Int {
        var lo = 0, hi = lineStarts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lineStarts[mid] <= offset { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    static func analyze(_ text: String, language: CodeLanguage) -> CodeOutline {
        let u = Array(text.utf16)
        var starts = [0]
        starts.reserveCapacity(u.count / 24 + 1)
        for i in 0..<u.count where u[i] == 0x0A { starts.append(i + 1) }
        var out = CodeOutline(length: u.count, lineStarts: starts, tokens: [],
                              folds: [FoldRegion?](repeating: nil, count: starts.count))
        switch language {
        case .plain: break
        case .json: out.scanJSON(u)
        case .xml: out.scanMarkup(u, html: false)
        case .html: out.scanMarkup(u, html: true)
        case .yaml: out.scanYAML(u)
        case .httpHeaders: out.scanHeaders(u)
        }
        out.computeDepths()
        return out
    }

    /// Records a fold unless a wider one already opens on the same line (the outermost wins: `[{` folds as `[`).
    private mutating func addFold(openLine: Int, prefixEnd: Int, closeLine: Int, suffixStart: Int, count: Int) {
        guard closeLine > openLine else { return }
        if let f = folds[openLine], Int(f.endLine) > closeLine { return }
        folds[openLine] = FoldRegion(endLine: Int32(closeLine), prefixEnd: Int32(prefixEnd),
                                     suffixStart: Int32(suffixStart), count: Int32(count))
    }

    private mutating func token(_ start: Int, _ end: Int, _ kind: CodeTokenKind) {
        guard end > start else { return }
        tokens.append(CodeToken(start: Int32(start), length: Int32(end - start), kind: kind))
    }

    private mutating func computeDepths() {
        var open: [Int] = []      // end lines of the folds enclosing the current line
        for i in 0..<folds.count {
            guard var f = folds[i] else { continue }
            while let last = open.last, last <= i { open.removeLast() }
            f.depth = Int32(open.count)
            folds[i] = f
            open.append(Int(f.endLine))
        }
    }

    // MARK: JSON

    private mutating func scanJSON(_ u: [UInt16]) {
        struct Open { var line: Int; var col: Int; var count: Int; var expecting: Bool }
        var stack: [Open] = []
        tokens.reserveCapacity(u.count / 8)
        let n = u.count
        var i = 0, line = 0
        func countItem(_ stack: inout [Open]) {
            guard !stack.isEmpty, stack[stack.count - 1].expecting else { return }
            stack[stack.count - 1].count += 1
            stack[stack.count - 1].expecting = false
        }
        while i < n {
            let c = u[i]
            switch c {
            case 0x0A:
                line += 1; i += 1
            case 0x22:      // "
                let s = i
                i += 1
                while i < n {
                    let d = u[i]
                    if d == 0x5C { i += 2; continue }
                    if d == 0x22 { i += 1; break }
                    if d == 0x0A { break }
                    i += 1
                }
                if i > n { i = n }
                var j = i
                while j < n, u[j] == 0x20 || u[j] == 0x09 { j += 1 }
                countItem(&stack)
                token(s, i, j < n && u[j] == 0x3A ? .key : .string)
            case 0x7B, 0x5B:    // { [
                countItem(&stack)
                stack.append(Open(line: line, col: i + 1 - lineStarts[line], count: 0, expecting: true))
                i += 1
            case 0x7D, 0x5D:    // } ]
                if let o = stack.popLast() {
                    addFold(openLine: o.line, prefixEnd: o.col, closeLine: line, suffixStart: i - lineStarts[line], count: o.count)
                }
                i += 1
            case 0x2C:          // ,
                if !stack.isEmpty { stack[stack.count - 1].expecting = true }
                i += 1
            case 0x2D, 0x30...0x39:     // - 0-9
                let s = i
                i += 1
                while i < n, Self.isNumberChar(u[i]) { i += 1 }
                countItem(&stack)
                token(s, i, .number)
            case 0x61...0x7A, 0x41...0x5A:  // letters: true, false, null (anything else stays plain)
                let s = i
                while i < n, Self.isWordChar(u[i]) { i += 1 }
                countItem(&stack)
                if Self.isOneOf(u, s, i, ["true", "false", "null"]) { token(s, i, .keyword) }
            default:
                i += 1
            }
        }
    }

    private static func isNumberChar(_ c: UInt16) -> Bool {
        (c >= 0x30 && c <= 0x39) || c == 0x2E || c == 0x65 || c == 0x45 || c == 0x2B || c == 0x2D
    }

    private static func isWordChar(_ c: UInt16) -> Bool {
        (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F
    }

    private static func isOneOf(_ u: [UInt16], _ s: Int, _ e: Int, _ words: [String], caseInsensitive: Bool = false) -> Bool {
        for w in words {
            let wu = Array(w.utf16)
            guard wu.count == e - s else { continue }
            var ok = true
            for k in 0..<wu.count {
                var c = u[s + k]
                if caseInsensitive, c >= 0x41, c <= 0x5A { c += 0x20 }
                if c != wu[k] { ok = false; break }
            }
            if ok { return true }
        }
        return false
    }

    // MARK: XML / HTML

    private static let voidElements: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link",
                                                    "meta", "param", "source", "track", "wbr", "keygen", "command"]

    private static func hasPrefix(_ u: [UInt16], _ i: Int, _ p: String, caseInsensitive: Bool = false) -> Bool {
        var k = i
        for c in p.utf16 {
            guard k < u.count else { return false }
            var d = u[k]
            if caseInsensitive, d >= 0x41, d <= 0x5A { d += 0x20 }
            if d != c { return false }
            k += 1
        }
        return true
    }

    private static func find(_ u: [UInt16], _ from: Int, _ p: String, caseInsensitive: Bool = false) -> Int? {
        guard let first = p.utf16.first else { return nil }
        var i = from
        while i < u.count {
            var d = u[i]
            if caseInsensitive, d >= 0x41, d <= 0x5A { d += 0x20 }
            if d == first, hasPrefix(u, i, p, caseInsensitive: caseInsensitive) { return i }
            i += 1
        }
        return nil
    }

    private static func isNameStart(_ c: UInt16) -> Bool {
        (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F || c == 0x3A || c > 0x7F
    }

    private static func isNameChar(_ c: UInt16) -> Bool {
        isNameStart(c) || (c >= 0x30 && c <= 0x39) || c == 0x2D || c == 0x2E
    }

    private static func isSpace(_ c: UInt16) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D }

    private mutating func scanMarkup(_ u: [UInt16], html: Bool) {
        struct Open { var name: String; var line: Int; var col: Int; var count: Int }
        var stack: [Open] = []
        tokens.reserveCapacity(u.count / 10)
        let n = u.count
        var i = 0
        func name(_ s: Int, _ e: Int) -> String {
            let raw = String(utf16CodeUnits: Array(u[s..<e]), count: e - s)
            return html ? raw.lowercased() : raw
        }
        while i < n {
            let c = u[i]
            if c == 0x26 {      // & entity
                var j = i + 1
                while j < n, j - i < 12, Self.isNameChar(u[j]) || u[j] == 0x23 { j += 1 }
                if j < n, u[j] == 0x3B, j > i + 1 { token(i, j + 1, .meta); i = j + 1 } else { i += 1 }
                continue
            }
            guard c == 0x3C, i + 1 < n else { i += 1; continue }   // <
            if Self.hasPrefix(u, i, "<!--") {
                let e = Self.find(u, i + 4, "-->").map { $0 + 3 } ?? n
                token(i, e, .comment); i = e
            } else if Self.hasPrefix(u, i, "<![CDATA[") {
                let e = Self.find(u, i + 9, "]]>").map { $0 + 3 } ?? n
                token(i, e, .string); i = e
            } else if u[i + 1] == 0x3F || u[i + 1] == 0x21 {      // <? … ?>  <!DOCTYPE …>
                let e = Self.find(u, i + 2, ">").map { $0 + 1 } ?? n
                token(i, e, .meta); i = e
            } else if u[i + 1] == 0x2F {    // </name>
                var j = i + 2
                let ns = j
                while j < n, Self.isNameChar(u[j]) { j += 1 }
                let tagName = name(ns, j)
                let e = Self.find(u, j, ">").map { $0 + 1 } ?? n
                token(i, e, .tag)
                if let k = stack.lastIndex(where: { $0.name == tagName }) {
                    let o = stack[k]
                    stack.removeSubrange(k...)
                    let closeLine = line(at: i)
                    addFold(openLine: o.line, prefixEnd: o.col, closeLine: closeLine, suffixStart: i - lineStarts[closeLine], count: o.count)
                }
                i = e
            } else if Self.isNameStart(u[i + 1]) {      // <name attr="v" …> or />
                var j = i + 1
                while j < n, Self.isNameChar(u[j]) { j += 1 }
                let tagName = name(i + 1, j)
                token(i, j, .tag)
                var selfClosing = false
                var end = n
                while j < n {
                    let d = u[j]
                    if Self.isSpace(d) { j += 1; continue }
                    if d == 0x3E { token(j, j + 1, .tag); end = j + 1; break }
                    if d == 0x2F, j + 1 < n, u[j + 1] == 0x3E { token(j, j + 2, .tag); end = j + 2; selfClosing = true; break }
                    if d == 0x3C { end = j; break }     // broken tag: let the next one start here
                    if d == 0x22 || d == 0x27 {
                        var k = j + 1
                        while k < n, u[k] != d { k += 1 }
                        token(j, min(k + 1, n), .string); j = k + 1; continue
                    }
                    if d == 0x3D { j += 1; continue }
                    let s = j
                    while j < n, !Self.isSpace(u[j]), u[j] != 0x3D, u[j] != 0x3E, u[j] != 0x3C, !(u[j] == 0x2F && j + 1 < n && u[j + 1] == 0x3E) { j += 1 }
                    // A word right after "=" is an unquoted value, otherwise an attribute name.
                    var b = s - 1
                    while b > i, Self.isSpace(u[b]) { b -= 1 }
                    token(s, j, u[b] == 0x3D ? .string : .attribute)
                    if j == s { j += 1 }
                }
                i = min(end, n)
                if !stack.isEmpty { stack[stack.count - 1].count += 1 }
                if !selfClosing, !(html && Self.voidElements.contains(tagName)) {
                    let l = line(at: max(i - 1, 0))
                    stack.append(Open(name: tagName, line: l, col: i - lineStarts[l], count: 0))
                    // Script and style bodies are not markup.
                    if html, tagName == "script" || tagName == "style" {
                        i = Self.find(u, i, "</" + tagName, caseInsensitive: true) ?? n
                    }
                }
            } else {
                i += 1
            }
        }
    }

    // MARK: YAML

    private mutating func scanYAML(_ u: [UInt16]) {
        let n = lineStarts.count
        var blockIndent: Int? = nil     // inside a "|" / ">" block scalar: lines indented more than this
        // Structure: (line, effective indent); lines are children of the nearest less-indented line above.
        struct Open { var line: Int; var indent: Int; var last: Int; var count: Int }
        var stack: [Open] = []
        func close(_ upTo: Int, _ stack: inout [Open], _ me: inout CodeOutline) {
            while let o = stack.last, o.indent >= upTo {
                stack.removeLast()
                me.addFold(openLine: o.line, prefixEnd: me.lineLength(o.line), closeLine: o.last,
                           suffixStart: me.lineLength(o.last), count: o.count)
                if !stack.isEmpty { stack[stack.count - 1].last = max(stack[stack.count - 1].last, o.last) }
            }
        }
        for l in 0..<n {
            let s = lineStarts[l], e = s + lineLength(l)
            var i = s
            while i < e, u[i] == 0x20 { i += 1 }
            let indent = i - s
            if i >= e || u[i] == 0x0D { continue }      // blank
            if let b = blockIndent {
                if indent > b {
                    token(i, e, .string)
                    if !stack.isEmpty { stack[stack.count - 1].last = l }
                    continue
                }
                blockIndent = nil
            }
            if u[i] == 0x23 { token(i, e, .comment); continue }     // comment-only lines do not shape folds
            if indent == 0, Self.hasPrefix(u, i, "---") || Self.hasPrefix(u, i, "...") {
                token(i, e, .meta); close(0, &stack, &self); continue
            }
            // Structure: a "- " entry counts one deeper than its dash.
            var eff = indent
            var p = i
            while p < e, u[p] == 0x2D, p + 1 >= e || u[p + 1] == 0x20 {
                p += 1
                while p < e, u[p] == 0x20 { p += 1 }
                eff = p - s
            }
            if eff > indent { eff = indent + 1 }
            close(eff, &stack, &self)
            if !stack.isEmpty { stack[stack.count - 1].count += 1; stack[stack.count - 1].last = l }
            stack.append(Open(line: l, indent: eff, last: l, count: 0))
            // Key
            var k = p
            if k < e, u[k] == 0x22 || u[k] == 0x27 {
                let q = u[k]
                k += 1
                while k < e, u[k] != q { k += 1 }
                k += 1
                var c = k
                while c < e, u[c] == 0x20 { c += 1 }
                if c < e, u[c] == 0x3A { token(p, min(k, e), .key); p = c + 1 }
            } else {
                while k < e, !(u[k] == 0x3A && (k + 1 >= e || u[k + 1] == 0x20 || u[k + 1] == 0x0D)),
                      !(u[k] == 0x23 && k > p && u[k - 1] == 0x20) { k += 1 }
                if k < e, u[k] == 0x3A { token(p, k, .key); p = k + 1 }
            }
            // Value
            while p < e, u[p] == 0x20 { p += 1 }
            guard p < e else { continue }
            if u[p] == 0x23 { token(p, e, .comment); continue }
            if u[p] == 0x22 || u[p] == 0x27 {
                let q = u[p]
                var j = p + 1
                while j < e, u[j] != q { if q == 0x22, u[j] == 0x5C { j += 1 }; j += 1 }
                token(p, min(j + 1, e), .string)
                p = min(j + 1, e)
            } else {
                var j = p
                while j < e, !(u[j] == 0x23 && j > p && u[j - 1] == 0x20) { j += 1 }
                var ve = j
                while ve > p, u[ve - 1] == 0x20 || u[ve - 1] == 0x0D { ve -= 1 }
                let first = u[p]
                if first == 0x7C || first == 0x3E {     // | or > block scalar
                    token(p, ve, .meta); blockIndent = indent
                } else if first == 0x26 || first == 0x2A || first == 0x21 {     // &anchor *alias !tag
                    token(p, ve, .meta)
                } else if first == 0x7B || first == 0x5B {
                    // flow collections stay plain
                } else if Self.isOneOf(u, p, ve, ["true", "false", "null", "~", "yes", "no", "on", "off"], caseInsensitive: true) {
                    token(p, ve, .keyword)
                } else if Self.isYAMLNumber(u, p, ve) {
                    token(p, ve, .number)
                } else {
                    token(p, ve, .string)
                }
                p = j
            }
            while p < e, u[p] == 0x20 { p += 1 }
            if p < e, u[p] == 0x23 { token(p, e, .comment) }
        }
        close(0, &stack, &self)
    }

    private static func isYAMLNumber(_ u: [UInt16], _ s: Int, _ e: Int) -> Bool {
        guard e > s else { return false }
        var digits = 0
        for k in s..<e {
            let c = u[k]
            if c >= 0x30 && c <= 0x39 { digits += 1; continue }
            if c == 0x2E || c == 0x2D || c == 0x2B || c == 0x65 || c == 0x45 || c == 0x5F { continue }
            if k == s + 1, u[s] == 0x30, c == 0x78 || c == 0x6F { continue }   // 0x / 0o
            if digits > 0, k > s + 1, u[s + 1] == 0x78, (c >= 0x61 && c <= 0x66) || (c >= 0x41 && c <= 0x46) { continue }
            return false
        }
        return digits > 0
    }

    // MARK: HTTP headers ("HTTP/1.1 200 OK", then "Name: value")

    private mutating func scanHeaders(_ u: [UInt16]) {
        for l in 0..<lineStarts.count {
            let s = lineStarts[l], e = s + lineLength(l)
            guard e > s else { continue }
            if l == 0, Self.hasPrefix(u, s, "HTTP/") { token(s, e, .meta); continue }
            var k = s
            while k < e, u[k] != 0x3A { k += 1 }
            if k < e { token(s, k, .key) }
        }
    }
}
