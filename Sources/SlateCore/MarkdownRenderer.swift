import Foundation

/// Fast, zero-dependency pure-Swift Markdown (CommonMark + GFM) to HTML renderer
/// with built-in Day/Night CSS variables and syntax-highlighted fenced code blocks.
public enum MarkdownRenderer {
    public static func renderDocument(
        markdown: String,
        title: String,
        mode: AppearanceMode,
        fontSize: Double = 15,
        baseURLString: String? = nil
    ) -> String {
        let bodyHTML = renderFragment(markdown: markdown)
        let baseTag = baseURLString.map { "<base href=\"\(escapeAttribute($0))\">" } ?? ""
        return """
        <!DOCTYPE html>
        <html lang="en" data-theme="\(mode.rawValue)">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escapeHTML(title))</title>
        \(baseTag)
        <style>
        \(stylesheet(fontSize: fontSize))
        </style>
        </head>
        <body>
        <article class="slate-doc">
        \(bodyHTML)
        </article>
        <script>
        window.__slateSetTheme = function(theme) {
            document.documentElement.dataset.theme = theme;
        };
        window.__slateSetFontSize = function(px) {
            document.documentElement.style.setProperty('--doc-font-size', px + 'px');
        };
        document.addEventListener('click', function(e) {
            const link = e.target.closest('a[href^="#"]');
            if (link) {
                const targetId = decodeURIComponent(link.getAttribute('href').slice(1));
                const el = document.getElementById(targetId);
                if (el) {
                    e.preventDefault();
                    el.scrollIntoView({ behavior: 'smooth', block: 'start' });
                    return;
                }
            }
            const btn = e.target.closest('.copy-btn');
            if (!btn) return;
            const code = btn.parentElement.querySelector('code');
            if (!code) return;
            const text = code.innerText;
            if (navigator.clipboard && navigator.clipboard.writeText) {
                navigator.clipboard.writeText(text);
            } else if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.slateCopy) {
                window.webkit.messageHandlers.slateCopy.postMessage(text);
            }
            const orig = btn.textContent;
            btn.textContent = 'Copied';
            setTimeout(function() { btn.textContent = orig; }, 1200);
        });
        </script>
        </body>
        </html>
        """
    }

    public static func renderFragment(markdown: String) -> String {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var idx = 0
        var out: [String] = []

        // Optional YAML frontmatter
        if lines.first == "---" && lines.count > 2 {
            var endIdx: Int?
            for j in 1..<min(lines.count, 80) {
                if lines[j] == "---" || lines[j] == "..." {
                    endIdx = j
                    break
                }
            }
            if let end = endIdx, end > 1 {
                let fmLines = Array(lines[1..<end])
                out.append(renderFrontmatter(fmLines))
                idx = end + 1
            }
        }

        out.append(renderBlocks(lines: lines, start: idx, end: lines.count))
        return out.joined(separator: "\n")
    }

    // MARK: - Block Parser

    private static func renderBlocks(lines: [String], start: Int, end: Int) -> String {
        var i = start
        var html: [String] = []

        while i < end {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                i += 1
                continue
            }

            // Fenced code block
            if let fence = parseFenceOpen(trimmed) {
                i += 1
                var codeLines: [String] = []
                while i < end {
                    let candidate = lines[i].trimmingCharacters(in: .whitespaces)
                    if isFenceClose(candidate, marker: fence.marker, count: fence.count) {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                html.append(renderCodeBlock(codeLines.joined(separator: "\n"), info: fence.info))
                continue
            }

            // ATX Heading
            if let heading = parseATXHeading(trimmed) {
                let slug = slugify(heading.text)
                html.append("<h\(heading.level) id=\"\(slug)\">\(renderInline(heading.text))</h\(heading.level)>")
                i += 1
                continue
            }

            // Horizontal rule
            if isHorizontalRule(trimmed) {
                html.append("<hr>")
                i += 1
                continue
            }

            // Blockquote (and GitHub-style alerts [!NOTE], [!TIP], [!WARNING], [!IMPORTANT], [!CAUTION])
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while i < end {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix(">") {
                        var stripped = String(t.dropFirst())
                        if stripped.hasPrefix(" ") { stripped.removeFirst() }
                        quoteLines.append(stripped)
                        i += 1
                    } else if t.isEmpty {
                        break
                    } else {
                        quoteLines.append(lines[i])
                        i += 1
                    }
                }
                html.append(renderBlockquote(quoteLines))
                continue
            }

            // GFM Table
            if i + 1 < end && line.contains("|") && isTableSeparator(lines[i + 1]) {
                let headers = splitTableRow(line)
                let alignments = parseTableAlignments(lines[i + 1])
                i += 2
                var rows: [[String]] = []
                while i < end {
                    let rowLine = lines[i]
                    if rowLine.trimmingCharacters(in: .whitespaces).isEmpty || !rowLine.contains("|") {
                        break
                    }
                    rows.append(splitTableRow(rowLine))
                    i += 1
                }
                html.append(renderTable(headers: headers, alignments: alignments, rows: rows))
                continue
            }

            // Lists (unordered & ordered)
            if parseListMarker(line) != nil {
                let (listHTML, nextIndex) = renderList(lines: lines, start: i, end: end)
                html.append(listHTML)
                i = nextIndex
                continue
            }

            // Raw HTML block passthrough (e.g. <details>, <div>, <table>, <img>)
            if trimmed.hasPrefix("<") && isBlockHTMLStart(trimmed) {
                var rawLines: [String] = [line]
                i += 1
                while i < end && !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    rawLines.append(lines[i])
                    i += 1
                }
                html.append(rawLines.joined(separator: "\n"))
                continue
            }

            // Setext heading (next line === or ---)
            if i + 1 < end {
                let nextTrim = lines[i + 1].trimmingCharacters(in: .whitespaces)
                if nextTrim.count >= 3 && nextTrim.allSatisfy({ $0 == "=" }) {
                    let slug = slugify(trimmed)
                    html.append("<h1 id=\"\(slug)\">\(renderInline(trimmed))</h1>")
                    i += 2
                    continue
                }
                if nextTrim.count >= 3 && nextTrim.allSatisfy({ $0 == "-" }) {
                    let slug = slugify(trimmed)
                    html.append("<h2 id=\"\(slug)\">\(renderInline(trimmed))</h2>")
                    i += 2
                    continue
                }
            }

            // Paragraph
            var paraLines: [String] = []
            while i < end {
                let cur = lines[i]
                let curTrim = cur.trimmingCharacters(in: .whitespaces)
                if curTrim.isEmpty { break }
                if !paraLines.isEmpty {
                    if parseFenceOpen(curTrim) != nil || parseATXHeading(curTrim) != nil ||
                        isHorizontalRule(curTrim) || curTrim.hasPrefix(">") || parseListMarker(cur) != nil {
                        break
                    }
                }
                paraLines.append(curTrim)
                i += 1
            }
            html.append("<p>\(renderInline(paraLines.joined(separator: "\n")))</p>")
        }

        return html.joined(separator: "\n")
    }

    private static func renderFrontmatter(_ lines: [String]) -> String {
        var rows: [String] = []
        for line in lines {
            if let colon = line.firstIndex(of: ":") {
                let k = line[..<colon].trimmingCharacters(in: .whitespaces)
                let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if !k.isEmpty {
                    rows.append("<tr><th>\(escapeHTML(k))</th><td>\(escapeHTML(v))</td></tr>")
                }
            }
        }
        guard !rows.isEmpty else { return "" }
        return "<div class=\"frontmatter\"><table>\(rows.joined())</table></div>"
    }

    private static func renderBlockquote(_ lines: [String]) -> String {
        guard let first = lines.first?.trimmingCharacters(in: .whitespaces) else {
            return "<blockquote></blockquote>"
        }
        let alertTypes: [(prefix: String, cls: String, title: String)] = [
            ("[!NOTE]", "alert-note", "Note"),
            ("[!TIP]", "alert-tip", "Tip"),
            ("[!IMPORTANT]", "alert-important", "Important"),
            ("[!WARNING]", "alert-warning", "Warning"),
            ("[!CAUTION]", "alert-caution", "Caution")
        ]
        for alert in alertTypes {
            if first.uppercased().hasPrefix(alert.prefix) {
                let rest = Array(lines.dropFirst())
                let inner = renderBlocks(lines: rest, start: 0, end: rest.count)
                return "<div class=\"alert \(alert.cls)\"><div class=\"alert-title\">\(alert.title)</div>\(inner)</div>"
            }
        }
        let inner = renderBlocks(lines: lines, start: 0, end: lines.count)
        return "<blockquote>\(inner)</blockquote>"
    }

    private static func renderCodeBlock(_ code: String, info: String) -> String {
        let langName = info.split(separator: " ").first.map(String.init) ?? ""
        let language = Language.detect(extensionOrName: langName)
        let highlighted = highlightToHTML(code, language: language)
        let label = langName.isEmpty ? "" : "<span class=\"code-lang\">\(escapeHTML(langName))</span>"
        return """
        <div class="code-block">\(label)<button class="copy-btn" type="button">Copy</button><pre><code>\(highlighted)</code></pre></div>
        """
    }

    public static func highlightToHTML(_ code: String, language: Language) -> String {
        guard language != .plain else { return escapeHTML(code) }
        let tokens = SyntaxHighlighter.tokenizeDocument(code, language: language)
        guard !tokens.isEmpty else { return escapeHTML(code) }

        let ns = code as NSString
        let total = ns.length
        var out = ""
        out.reserveCapacity(code.count + tokens.count * 24)
        var cursor = 0

        for tok in tokens {
            let start = max(cursor, min(tok.location, total))
            let end = max(start, min(tok.location + tok.length, total))
            if start > cursor {
                out.append(escapeHTML(ns.substring(with: NSRange(location: cursor, length: start - cursor))))
            }
            if end > start {
                let piece = escapeHTML(ns.substring(with: NSRange(location: start, length: end - start)))
                let cls = tok.kind.cssClass
                if cls.isEmpty {
                    out.append(piece)
                } else {
                    out.append("<span class=\"\(cls)\">\(piece)</span>")
                }
                cursor = end
            }
        }
        if cursor < total {
            out.append(escapeHTML(ns.substring(with: NSRange(location: cursor, length: total - cursor))))
        }
        return out
    }

    // MARK: - Lists

    private struct ListMarker {
        let indent: Int
        let ordered: Bool
        let content: String
    }

    private static func parseListMarker(_ line: String) -> ListMarker? {
        var indent = 0
        var idx = line.startIndex
        while idx < line.endIndex && (line[idx] == " " || line[idx] == "\t") {
            indent += (line[idx] == "\t") ? 2 : 1
            idx = line.index(after: idx)
        }
        guard idx < line.endIndex else { return nil }
        let ch = line[idx]
        if ch == "-" || ch == "*" || ch == "+" {
            let next = line.index(after: idx)
            if next < line.endIndex && line[next] == " " {
                return ListMarker(indent: indent, ordered: false, content: String(line[line.index(after: next)...]))
            }
        }
        if ch.isNumber {
            var j = idx
            while j < line.endIndex && line[j].isNumber { j = line.index(after: j) }
            if j < line.endIndex && (line[j] == "." || line[j] == ")") {
                let after = line.index(after: j)
                if after < line.endIndex && line[after] == " " {
                    return ListMarker(indent: indent, ordered: true, content: String(line[line.index(after: after)...]))
                }
            }
        }
        return nil
    }

    private static func renderList(lines: [String], start: Int, end: Int) -> (String, Int) {
        guard let first = parseListMarker(lines[start]) else { return ("", start) }
        let baseIndent = first.indent
        let tag = first.ordered ? "ol" : "ul"
        var items: [String] = []
        var i = start

        while i < end {
            guard let m = parseListMarker(lines[i]), m.indent == baseIndent, m.ordered == first.ordered else {
                break
            }
            var itemText = m.content
            var isTask = false
            var taskChecked = false
            if itemText.hasPrefix("[ ] ") {
                isTask = true
                itemText = String(itemText.dropFirst(4))
            } else if itemText.hasPrefix("[x] ") || itemText.hasPrefix("[X] ") {
                isTask = true
                taskChecked = true
                itemText = String(itemText.dropFirst(4))
            }

            i += 1
            var subHTML = ""
            // Continuation lines or nested list
            while i < end {
                let nextLine = lines[i]
                let trimmed = nextLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty { break }
                if let sub = parseListMarker(nextLine) {
                    if sub.indent > baseIndent {
                        let (nested, nextI) = renderList(lines: lines, start: i, end: end)
                        subHTML += nested
                        i = nextI
                        continue
                    } else {
                        break
                    }
                }
                let nextIndent = nextLine.prefix(while: { $0 == " " || $0 == "\t" }).count
                if nextIndent > baseIndent {
                    itemText += " " + trimmed
                    i += 1
                } else {
                    break
                }
            }

            if isTask {
                let checkedAttr = taskChecked ? " checked" : ""
                items.append("<li class=\"task-item\"><input type=\"checkbox\" disabled\(checkedAttr)><span>\(renderInline(itemText))</span>\(subHTML)</li>")
            } else {
                items.append("<li>\(renderInline(itemText))\(subHTML)</li>")
            }

            // Skip single blank line between loose list items
            if i < end && lines[i].trimmingCharacters(in: .whitespaces).isEmpty,
               i + 1 < end, let upcoming = parseListMarker(lines[i + 1]),
               upcoming.indent == baseIndent, upcoming.ordered == first.ordered {
                i += 1
            }
        }

        return ("<\(tag)>\(items.joined(separator: "\n"))</\(tag)>", i)
    }

    // MARK: - Tables

    private static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-") && trimmed.contains("|") else { return false }
        let cells = splitTableRow(trimmed)
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { cell in
            let c = cell.trimmingCharacters(in: .whitespaces)
            guard !c.isEmpty else { return false }
            return c.allSatisfy { $0 == "-" || $0 == ":" } && c.contains("-")
        }
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func parseTableAlignments(_ line: String) -> [String] {
        splitTableRow(line).map { cell in
            let left = cell.hasPrefix(":")
            let right = cell.hasSuffix(":")
            if left && right { return "center" }
            if right { return "right" }
            return "left"
        }
    }

    private static func renderTable(headers: [String], alignments: [String], rows: [[String]]) -> String {
        var out = "<div class=\"table-wrap\"><table><thead><tr>"
        for (idx, h) in headers.enumerated() {
            let align = idx < alignments.count ? alignments[idx] : "left"
            out += "<th style=\"text-align:\(align)\">\(renderInline(h))</th>"
        }
        out += "</tr></thead><tbody>"
        for row in rows {
            out += "<tr>"
            for idx in 0..<headers.count {
                let cell = idx < row.count ? row[idx] : ""
                let align = idx < alignments.count ? alignments[idx] : "left"
                out += "<td style=\"text-align:\(align)\">\(renderInline(cell))</td>"
            }
            out += "</tr>"
        }
        out += "</tbody></table></div>"
        return out
    }

    // MARK: - Inline Parser

    public static func renderInline(_ text: String) -> String {
        let chars = Array(text)
        let n = chars.count
        var i = 0
        var out = ""
        out.reserveCapacity(text.count + 32)

        while i < n {
            let c = chars[i]

            // Backslash escape
            if c == "\\" && i + 1 < n && isEscapableMarkdownChar(chars[i + 1]) {
                out.append(escapeChar(chars[i + 1]))
                i += 2
                continue
            }

            // Inline code `...`
            if c == "`" {
                var ticks = 0
                while i + ticks < n && chars[i + ticks] == "`" { ticks += 1 }
                if let closeIdx = findClosingTicks(chars, from: i + ticks, count: ticks) {
                    var content = String(chars[(i + ticks)..<closeIdx])
                    if content.count >= 2 && content.first == " " && content.last == " " {
                        content = String(content.dropFirst().dropLast())
                    }
                    out.append("<code>\(escapeHTML(content))</code>")
                    i = closeIdx + ticks
                    continue
                }
            }

            // Image ![alt](src)
            if c == "!" && i + 1 < n && chars[i + 1] == "[" {
                if let parsed = parseBracketLink(chars, openBracket: i + 1) {
                    out.append("<img src=\"\(escapeAttribute(parsed.url))\" alt=\"\(escapeAttribute(parsed.label))\">")
                    i = parsed.endIndex
                    continue
                }
            }

            // Link [label](url)
            if c == "[" {
                if let parsed = parseBracketLink(chars, openBracket: i) {
                    out.append("<a href=\"\(escapeAttribute(parsed.url))\">\(renderInline(parsed.label))</a>")
                    i = parsed.endIndex
                    continue
                }
            }

            // Bold **...** or __...__
            if (c == "*" || c == "_") && i + 1 < n && chars[i + 1] == c {
                if let close = findDoubleMarker(chars, from: i + 2, marker: c) {
                    let inner = String(chars[(i + 2)..<close])
                    out.append("<strong>\(renderInline(inner))</strong>")
                    i = close + 2
                    continue
                }
            }

            // Strikethrough ~~...~~
            if c == "~" && i + 1 < n && chars[i + 1] == "~" {
                if let close = findDoubleMarker(chars, from: i + 2, marker: "~") {
                    let inner = String(chars[(i + 2)..<close])
                    out.append("<del>\(renderInline(inner))</del>")
                    i = close + 2
                    continue
                }
            }

            // Italic *...* or _..._
            if c == "*" || (c == "_" && (i == 0 || !chars[i - 1].isLetter)) {
                if let close = findSingleMarker(chars, from: i + 1, marker: c) {
                    let inner = String(chars[(i + 1)..<close])
                    if !inner.isEmpty && inner.first != " " && inner.last != " " {
                        out.append("<em>\(renderInline(inner))</em>")
                        i = close + 1
                        continue
                    }
                }
            }

            // Inline safe HTML tags (<kbd>, <br>, <sub>, <sup>, <mark>, <img>, <a>, <span>)
            if c == "<" {
                if let close = chars[i...].firstIndex(of: ">") {
                    let tagStr = String(chars[i...close])
                    if tagStr.hasPrefix("<http://") || tagStr.hasPrefix("<https://") {
                        let url = String(tagStr.dropFirst().dropLast())
                        out.append("<a href=\"\(escapeAttribute(url))\">\(escapeHTML(url))</a>")
                        i = close + 1
                        continue
                    }
                    if isAllowedInlineHTML(tagStr) {
                        out.append(tagStr)
                        i = close + 1
                        continue
                    }
                }
            }

            // Autolink bare https:// or http:// (zero allocation on ordinary 'h' letters!)
            if c == "h" && i + 7 < n && chars[i + 1] == "t" && chars[i + 2] == "t" && chars[i + 3] == "p" {
                let isHTTPS = chars[i + 4] == "s" && chars[i + 5] == ":" && chars[i + 6] == "/" && chars[i + 7] == "/"
                let isHTTP = chars[i + 4] == ":" && chars[i + 5] == "/" && chars[i + 6] == "/"
                if isHTTPS || isHTTP {
                    var j = i
                    while j < n && !chars[j].isWhitespace && !isURLStopChar(chars[j]) { j += 1 }
                    while j > i && isTrailingURLPunct(chars[j - 1]) { j -= 1 }
                    let url = String(chars[i..<j])
                    out.append("<a href=\"\(escapeAttribute(url))\">\(escapeHTML(url))</a>")
                    i = j
                    continue
                }
            }

            if c == "\n" {
                out.append(" ")
                i += 1
                continue
            }

            out.append(escapeChar(c))
            i += 1
        }
        return out
    }

    // MARK: - Helpers

    private static func parseFenceOpen(_ trimmed: String) -> (marker: Character, count: Int, info: String)? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let count = trimmed.prefix(while: { $0 == first }).count
        guard count >= 3 else { return nil }
        let info = String(trimmed.dropFirst(count)).trimmingCharacters(in: .whitespaces)
        if first == "`" && info.contains("`") { return nil }
        return (first, count, info)
    }

    private static func isFenceClose(_ trimmed: String, marker: Character, count: Int) -> Bool {
        guard let first = trimmed.first, first == marker else { return false }
        let prefix = trimmed.prefix(while: { $0 == marker })
        return prefix.count >= count && trimmed.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func parseATXHeading(_ trimmed: String) -> (level: Int, text: String)? {
        guard trimmed.first == "#" else { return nil }
        let level = trimmed.prefix(while: { $0 == "#" }).count
        guard level >= 1 && level <= 6 else { return nil }
        let rest = trimmed.dropFirst(level)
        guard rest.isEmpty || rest.first == " " else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("#") { text.removeLast() }
        return (level, text.trimmingCharacters(in: .whitespaces))
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let stripped = trimmed.filter { $0 != " " }
        guard stripped.count >= 3, let first = stripped.first, first == "-" || first == "*" || first == "_" else {
            return false
        }
        return stripped.allSatisfy { $0 == first }
    }

    private static func isBlockHTMLStart(_ trimmed: String) -> Bool {
        let lower = trimmed.lowercased()
        let tags = ["<details", "</details", "<summary", "<div", "</div", "<table", "<figure", "<hr", "<p ", "<p>", "<img ", "<video", "<iframe", "<style", "<!--"]
        return tags.contains { lower.hasPrefix($0) }
    }

    private static func isAllowedInlineHTML(_ tag: String) -> Bool {
        let lower = tag.lowercased()
        let allowed = ["<br", "<kbd", "</kbd", "<sub", "</sub", "<sup", "</sup", "<mark", "</mark", "<small", "</small", "<span", "</span", "<img", "<a ", "</a", "<abbr", "</abbr"]
        return allowed.contains { lower.hasPrefix($0) }
    }

    private static func findClosingTicks(_ chars: [Character], from start: Int, count: Int) -> Int? {
        var i = start
        while i <= chars.count - count {
            if chars[i] == "`" {
                var run = 0
                while i + run < chars.count && chars[i + run] == "`" { run += 1 }
                if run == count { return i }
                i += run
                continue
            }
            i += 1
        }
        return nil
    }

    private static func findDoubleMarker(_ chars: [Character], from start: Int, marker: Character) -> Int? {
        var i = start
        while i + 1 < chars.count {
            if chars[i] == marker && chars[i + 1] == marker {
                return i
            }
            i += 1
        }
        return nil
    }

    private static func findSingleMarker(_ chars: [Character], from start: Int, marker: Character) -> Int? {
        var i = start
        while i < chars.count {
            if chars[i] == marker && (i + 1 >= chars.count || chars[i + 1] != marker) {
                return i
            }
            i += 1
        }
        return nil
    }

    private static func parseBracketLink(_ chars: [Character], openBracket: Int) -> (label: String, url: String, endIndex: Int)? {
        var depth = 0
        var i = openBracket
        var closeBracket: Int?
        while i < chars.count {
            if chars[i] == "[" { depth += 1 }
            else if chars[i] == "]" {
                depth -= 1
                if depth == 0 {
                    closeBracket = i
                    break
                }
            }
            i += 1
        }
        guard let cb = closeBracket, cb + 1 < chars.count, chars[cb + 1] == "(" else { return nil }
        var pDepth = 1
        var j = cb + 2
        while j < chars.count && pDepth > 0 {
            if chars[j] == "(" { pDepth += 1 }
            else if chars[j] == ")" { pDepth -= 1 }
            if pDepth > 0 { j += 1 }
        }
        guard pDepth == 0 else { return nil }
        let label = String(chars[(openBracket + 1)..<cb])
        var url = String(chars[(cb + 2)..<j]).trimmingCharacters(in: .whitespaces)
        if let space = url.firstIndex(of: " "), url.contains("\"") {
            url = String(url[..<space])
        }
        return (label, url, j + 1)
    }

    private static func slugify(_ text: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "- "))
        let cleaned = text.lowercased().unicodeScalars.filter { allowed.contains($0) }
        return String(String.UnicodeScalarView(cleaned))
            .split(separator: " ")
            .joined(separator: "-")
    }

    @inline(__always)
    private static func isEscapableMarkdownChar(_ c: Character) -> Bool {
        switch c {
        case "\\", "`", "*", "_", "{", "}", "[", "]", "(", ")", "#", "+", "-", ".", "!", "~", "|", "<", ">":
            return true
        default:
            return false
        }
    }

    @inline(__always)
    private static func isURLStopChar(_ c: Character) -> Bool {
        switch c {
        case "<", ">", "(", ")", "\"", "'": return true
        default: return false
        }
    }

    @inline(__always)
    private static func isTrailingURLPunct(_ c: Character) -> Bool {
        switch c {
        case ".", ",", ";", ":", "!", "?": return true
        default: return false
        }
    }

    private static func escapeChar(_ c: Character) -> String {
        switch c {
        case "&": return "&amp;"
        case "<": return "&lt;"
        case ">": return "&gt;"
        default: return String(c)
        }
    }

    public static func escapeHTML(_ s: String) -> String {
        // Fast zero-allocation path when string contains no HTML special bytes
        var needsEscape = false
        for b in s.utf8 {
            if b == 38 || b == 60 || b == 62 {
                needsEscape = true
                break
            }
        }
        if !needsEscape { return s }

        var out = ""
        out.reserveCapacity(s.utf8.count + 16)
        for c in s {
            switch c {
            case "&": out.append("&amp;")
            case "<": out.append("&lt;")
            case ">": out.append("&gt;")
            default: out.append(c)
            }
        }
        return out
    }

    private static func escapeAttribute(_ s: String) -> String {
        escapeHTML(s).replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: - Editorial Day/Night Stylesheet

    private static func stylesheet(fontSize: Double) -> String {
        let d = SlatePalette.day
        let n = SlatePalette.night
        return """
        :root {
            --doc-font-size: \(Int(fontSize))px;
            --bg: \(d.canvas.cssHex);
            --surface: \(d.chrome.cssHex);
            --border: \(d.border.cssHex);
            --ink: \(d.ink.cssHex);
            --ink-2: \(d.inkSecondary.cssHex);
            --ink-3: \(d.inkMuted.cssHex);
            --accent: \(d.accent.cssHex);
            --tok-kw: \(d.synKeyword.cssHex);
            --tok-ty: \(d.synType.cssHex);
            --tok-str: \(d.synString.cssHex);
            --tok-num: \(d.synNumber.cssHex);
            --tok-cmt: \(d.synComment.cssHex);
            --tok-fn: \(d.synFunction.cssHex);
            --tok-prop: \(d.synProperty.cssHex);
            --tok-tag: \(d.synTag.cssHex);
            --tok-attr: \(d.synAttribute.cssHex);
            --tok-hd: \(d.synHeading.cssHex);
            --tok-punc: \(d.synPunctuation.cssHex);
        }
        html[data-theme="night"] {
            --bg: \(n.canvas.cssHex);
            --surface: \(n.chrome.cssHex);
            --border: \(n.border.cssHex);
            --ink: \(n.ink.cssHex);
            --ink-2: \(n.inkSecondary.cssHex);
            --ink-3: \(n.inkMuted.cssHex);
            --accent: \(n.accent.cssHex);
            --tok-kw: \(n.synKeyword.cssHex);
            --tok-ty: \(n.synType.cssHex);
            --tok-str: \(n.synString.cssHex);
            --tok-num: \(n.synNumber.cssHex);
            --tok-cmt: \(n.synComment.cssHex);
            --tok-fn: \(n.synFunction.cssHex);
            --tok-prop: \(n.synProperty.cssHex);
            --tok-tag: \(n.synTag.cssHex);
            --tok-attr: \(n.synAttribute.cssHex);
            --tok-hd: \(n.synHeading.cssHex);
            --tok-punc: \(n.synPunctuation.cssHex);
        }
        * { box-sizing: border-box; }
        html, body {
            margin: 0; padding: 0;
            scroll-behavior: smooth;
            background: var(--bg);
            color: var(--ink);
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Inter", "Helvetica Neue", sans-serif;
            font-size: var(--doc-font-size);
            line-height: 1.7;
            -webkit-font-smoothing: antialiased;
        }
        .slate-doc {
            max-width: 760px;
            margin: 0 auto;
            padding: 36px 40px 88px;
        }
        h1, h2, h3, h4, h5, h6 {
            color: var(--ink);
            font-weight: 650;
            letter-spacing: -0.02em;
            line-height: 1.28;
            margin-top: 1.8em;
            margin-bottom: 0.6em;
        }
        h1 { font-size: 1.9em; margin-top: 0.2em; padding-bottom: 0.35em; border-bottom: 1px solid var(--border); }
        h2 { font-size: 1.42em; padding-bottom: 0.25em; border-bottom: 1px solid var(--border); }
        h3 { font-size: 1.18em; }
        p { margin: 0 0 1em; }
        a { color: var(--accent); text-decoration: none; }
        a:hover { text-decoration: underline; }
        strong { font-weight: 600; }
        hr { border: none; border-top: 1px solid var(--border); margin: 2em 0; }
        img { max-width: 100%; height: auto; border-radius: 6px; margin: 0.6em 0; }
        ul, ol { margin: 0 0 1em; padding-left: 1.6em; }
        li { margin: 0.28em 0; }
        li.task-item { list-style: none; margin-left: -1.4em; display: flex; align-items: baseline; gap: 8px; }
        li.task-item input { accent-color: var(--accent); transform: translateY(1px); }
        blockquote {
            margin: 1.2em 0;
            padding: 0.2em 0 0.2em 1.1em;
            border-left: 3px solid var(--accent);
            color: var(--ink-2);
        }
        blockquote p:last-child { margin-bottom: 0; }
        .alert {
            margin: 1.2em 0;
            padding: 12px 16px;
            border-radius: 8px;
            background: var(--surface);
            border: 1px solid var(--border);
            border-left: 3px solid var(--accent);
        }
        .alert-title { font-size: 0.8em; font-weight: 650; text-transform: uppercase; letter-spacing: 0.05em; color: var(--accent); margin-bottom: 4px; }
        .alert p:last-child { margin-bottom: 0; }
        code {
            font-family: "SF Mono", ui-monospace, Menlo, monospace;
            font-size: 0.88em;
            background: var(--surface);
            padding: 0.14em 0.4em;
            border-radius: 5px;
            border: 1px solid var(--border);
        }
        .code-block {
            position: relative;
            margin: 1.2em 0;
            background: var(--surface);
            border: 1px solid var(--border);
            border-radius: 8px;
            overflow: hidden;
        }
        .code-block pre {
            margin: 0;
            padding: 14px 16px;
            overflow-x: auto;
            line-height: 1.55;
        }
        .code-block code {
            background: none;
            border: none;
            padding: 0;
            font-size: 0.86em;
            color: var(--ink);
        }
        .code-lang {
            position: absolute; top: 8px; right: 62px;
            font-family: "SF Mono", ui-monospace, monospace;
            font-size: 11px; color: var(--ink-3);
            text-transform: lowercase; user-select: none;
        }
        .copy-btn {
            position: absolute; top: 6px; right: 8px;
            background: transparent; border: 1px solid var(--border);
            color: var(--ink-2); border-radius: 5px;
            font-size: 11px; padding: 2px 8px; cursor: pointer;
            opacity: 0.65; transition: opacity 120ms ease;
        }
        .code-block:hover .copy-btn { opacity: 1; }
        .copy-btn:hover { border-color: var(--accent); color: var(--accent); }
        .table-wrap { overflow-x: auto; margin: 1.2em 0; }
        table { border-collapse: collapse; width: 100%; font-size: 0.93em; }
        th, td { border: 1px solid var(--border); padding: 8px 12px; }
        th { background: var(--surface); font-weight: 600; }
        .frontmatter {
            margin-bottom: 1.6em;
            border: 1px solid var(--border);
            border-radius: 8px;
            overflow: hidden;
            font-size: 0.85em;
        }
        .frontmatter table { border: none; }
        .frontmatter th { width: 140px; text-align: left; color: var(--ink-2); border-left: none; border-top: none; }
        .frontmatter td { border-right: none; border-top: none; color: var(--ink); }
        .frontmatter tr:last-child th, .frontmatter tr:last-child td { border-bottom: none; }
        kbd {
            font-family: "SF Mono", ui-monospace, monospace;
            font-size: 0.82em;
            padding: 2px 6px;
            border: 1px solid var(--border);
            border-radius: 5px;
            background: var(--surface);
        }
        .tok-kw { color: var(--tok-kw); font-weight: 500; }
        .tok-ty { color: var(--tok-ty); }
        .tok-str { color: var(--tok-str); }
        .tok-num { color: var(--tok-num); }
        .tok-cmt { color: var(--tok-cmt); font-style: italic; }
        .tok-fn { color: var(--tok-fn); }
        .tok-prop { color: var(--tok-prop); }
        .tok-tag { color: var(--tok-tag); }
        .tok-attr { color: var(--tok-attr); }
        .tok-hd { color: var(--tok-hd); font-weight: 600; }
        .tok-punc { color: var(--tok-punc); }
        """
    }
}
