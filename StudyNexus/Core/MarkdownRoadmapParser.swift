import Foundation

public struct MarkdownParseError: Error, LocalizedError, Equatable {
    public let message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

public struct ParsedTopic: Equatable, Sendable {
    public var title: String
    public var done: Bool

    public init(title: String, done: Bool) {
        self.title = title
        self.done = done
    }

    public static func fromRaw(_ raw: String) -> ParsedTopic {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[x]") || trimmed.hasPrefix("[X]") {
            return ParsedTopic(title: String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines), done: true)
        }
        if trimmed.hasPrefix("[ ]") {
            return ParsedTopic(title: String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines), done: false)
        }
        return ParsedTopic(title: trimmed, done: false)
    }
}

public struct RawParsedMilestone: Equatable, Sendable {
    public var dayNumber: Int
    public var title: String
    public var objective: String
    public var topics: [String]
    public var durationDays: Int
}

public struct ParsedMilestone: Equatable, Sendable {
    public var dayNumber: Int
    public var title: String
    public var objective: String
    public var topics: [ParsedTopic]
    public var durationDays: Int
}

/// Reads and writes roadmap tables, 1:1 with the desktop parser (`parser.rs`).
public enum MarkdownRoadmapParser {
    public static func parseMarkdownTable(_ markdown: String) throws -> [ParsedMilestone] {
        try parseMarkdownTableRaw(markdown).map { row in
            ParsedMilestone(
                dayNumber: row.dayNumber,
                title: row.title,
                objective: row.objective,
                topics: row.topics.map { ParsedTopic.fromRaw($0) },
                durationDays: row.durationDays
            )
        }
    }

    /// Like `parseMarkdownTable`, keeping the `[x]` or `[ ]` in front of each checklist topic.
    public static func parseMarkdownTableRaw(_ markdown: String) throws -> [RawParsedMilestone] {
        let lines = markdown.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")

        func looksLikeHeader(_ line: String) -> Bool {
            guard line.contains("|") else { return false }
            let lower = line.lowercased()
            return lower.contains("day") || lower.contains("milestone")
        }

        // Prefer a line with the `| --- |` row under it, so text above the table is not taken for one.
        var headerIdx = lines.indices.first { idx in
            looksLikeHeader(lines[idx]) && isSeparatorRow(idx + 1 < lines.count ? lines[idx + 1] : "")
        }
        if headerIdx == nil { headerIdx = lines.firstIndex { looksLikeHeader($0) } }
        guard let header = headerIdx else {
            throw MarkdownParseError("Could not find a valid Markdown table header.")
        }

        let headers = splitTableCells(lines[header]).map { $0.lowercased() }
        let topicsColumn = headers.firstIndex { $0.contains("topics") || $0.contains("tasks") } ?? -1
        let durationColumn = headers.firstIndex { $0.contains("duration") || $0.contains("allocated days") } ?? -1

        var roadmap: [RawParsedMilestone] = []
        guard header + 2 <= lines.count else { return [] }
        for row in lines.dropFirst(header + 2) {
            if !row.contains("|") { continue }
            let cells = splitTableCells(row)
            if cells.count < 2 || cells.allSatisfy({ $0.isEmpty }) { continue }
            let dayNumber = positiveInt(cells[0]) ?? (roadmap.count + 1)
            let rawTitle = singleLine(cleanCell(cells[1]))
            let title = rawTitle.isEmpty ? "Untitled Milestone" : rawTitle
            let objective = cleanCell(cells.count > 2 ? cells[2] : "").trimmingCharacters(in: .whitespacesAndNewlines)
            let topicCell = (topicsColumn >= 0 && topicsColumn < cells.count) ? cells[topicsColumn] : ""
            let topics = extractTopics(topicCell)
            let durationCell = (durationColumn >= 0 && durationColumn < cells.count) ? cells[durationColumn] : ""
            let durationDays = positiveInt(durationCell) ?? 7
            roadmap.append(RawParsedMilestone(dayNumber: dayNumber, title: title, objective: objective, topics: topics, durationDays: durationDays))
        }
        return roadmap
    }

    /// Writes a table that `parseMarkdownTable` reads back unchanged.
    public static func formatMarkdownTable(_ milestones: [ParsedMilestone]) -> String {
        var out = "| Day | Milestone | Objective | Topics | Duration |\n"
        out += "| --- | --- | --- | --- | --- |\n"
        for ms in milestones {
            let topics = ms.topics.map { "\($0.done ? "[x]" : "[ ]") \(escapeTopicCell($0.title))" }.joined(separator: "; ")
            out += "| \(ms.dayNumber) | \(escapeTableCell(ms.title)) | \(escapeTableCell(ms.objective)) | \(topics) | \(ms.durationDays) |\n"
        }
        return out
    }

    /// Formats text for a table cell so that `parseMarkdownTable` reads the same text back.
    public static func escapeTableCell(_ raw: String) -> String {
        let text = Array(raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        var out = ""
        for i in text.indices {
            let ch = text[i]
            if ch == "\n" {
                if out.hasSuffix("\\") { out.append(" ") }
                out.append("<br>")
            } else if ch == "|" {
                out.append("\\|")
            } else if ch == "<" && htmlTagAt(text, i) != nil {
                out.append("\\<")
            } else {
                out.append(ch)
            }
        }
        return out
    }

    /// Formats one topic for the checklist cell, like `escapeTableCell`.
    public static func escapeTopicCell(_ raw: String) -> String {
        let line = Array(raw.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " "))
        var out = ""
        for i in line.indices {
            let ch = line[i]
            let isBreak = isEscapedNewlineAt(line, i)
            let isBox = isCheckboxAt(line, i) && (canStartTopicAt(line, i) || (i > 0 && line[i - 1] == "\\"))
            if isBreak || isBox { out.append("\\") }
            out.append(ch)
        }
        return escapeTableCell(out)
    }

    private static func isSeparatorRow(_ line: String) -> Bool {
        guard line.contains("-") else { return false }
        return line.allSatisfy { $0 == "|" || $0 == "-" || $0 == ":" || $0.isWhitespace }
    }

    /// Splits a table row on `|`, except `\|`, keeping empty cells so later columns stay in place.
    private static func splitTableCells(_ line: String) -> [String] {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        var cells: [String] = []
        var cell: [Character] = []
        for ch in trimmed {
            if ch != "|" {
                cell.append(ch)
            } else if cell.last == "\\" {
                cell[cell.count - 1] = "|"
            } else {
                cells.append(String(cell))
                cell = []
            }
        }
        if !String(cell).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { cells.append(String(cell)) }
        if trimmed.hasPrefix("|") && !cells.isEmpty { cells.removeFirst() }
        return cells.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private static let htmlTags: Set<String> = [
        "a", "abbr", "b", "big", "blockquote", "br", "center", "code", "del", "details", "div", "em",
        "font", "h1", "h2", "h3", "h4", "h5", "h6", "hr", "i", "img", "ins", "kbd", "li", "mark",
        "ol", "p", "pre", "s", "small", "span", "strike", "strong", "sub", "summary", "sup", "u", "ul",
    ]

    private struct HtmlTag {
        let name: String
        let length: Int
    }

    private static func isAsciiAlphanumeric(_ ch: Character) -> Bool {
        ch.isASCII && (ch.isNumber || (ch.isLetter))
    }

    private static func htmlTagAt(_ text: [Character], _ index: Int) -> HtmlTag? {
        guard index >= 0, index < text.count, text[index] == "<" else { return nil }
        guard let close = text[(index + 1)...].firstIndex(of: ">") else { return nil }
        var body = String(text[(index + 1)..<close])
        if body.hasPrefix("/") { body.removeFirst() }
        let name = String(body.prefix { isAsciiAlphanumeric($0) })
        let rest = String(body.dropFirst(name.count))
        var trimEnd = rest
        while trimEnd.hasSuffix("/") { trimEnd.removeLast() }
        let isBare = trimEnd.allSatisfy { $0.isWhitespace }
        let hasAttributes = rest.first?.isWhitespace == true && rest.contains("=")
        if !isBare && !hasAttributes { return nil }
        if name.count == 1, let first = name.first, first.isUppercase { return nil }
        let lower = name.lowercased()
        guard htmlTags.contains(lower) else { return nil }
        return HtmlTag(name: lower, length: close - index + 1)
    }

    /// Removes known HTML tags, turning `<br>` and list items into line breaks.
    private static func cleanCell(_ input: String) -> String {
        let chars = Array(input)
        var out = ""
        var i = 0
        while i < chars.count {
            if let tag = htmlTagAt(chars, i) {
                if tag.name == "br" || tag.name == "li" {
                    while out.hasSuffix(" ") { out.removeLast() }
                    out.append("\n")
                }
                i += tag.length
                continue
            }
            if chars[i] == "\\", let escaped = htmlTagAt(chars, i + 1) {
                out.append(contentsOf: chars[(i + 1)..<(i + 1 + escaped.length)])
                i += 1 + escaped.length
                continue
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }

    private static func singleLine(_ text: String) -> String {
        text.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Reads the whole number at the start of `input`, such as 3 in "3 days", if it is above 0.
    private static func positiveInt(_ input: String) -> Int? {
        var text = input.drop(while: { $0.isWhitespace })
        if text.hasPrefix("+") { text = text.dropFirst() }
        let digits = String(text.prefix { $0.isASCII && $0.isNumber })
        guard let value = Int(digits), value > 0 else { return nil }
        return value
    }

    private static func extractTopics(_ cell: String) -> [String] {
        let clean = expandEscapedNewlines(cleanCell(cell))
        let checkbox = extractCheckboxTopics(clean)
        if !checkbox.isEmpty { return checkbox }
        return splitTopicList(clean)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .map { item -> String in
                if item.hasPrefix("- ") || item.hasPrefix("* ") {
                    return String(item.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                return item
            }
            .filter { topic in
                !topic.allSatisfy { isAsciiPunctuation($0) || $0 == "–" || $0 == "—" }
            }
    }

    private static func isAsciiPunctuation(_ ch: Character) -> Bool {
        guard let ascii = ch.asciiValue, ascii >= 0x21, ascii <= 0x7E else { return false }
        return !isAsciiAlphanumeric(ch)
    }

    /// A typed-out `\n`, unless followed by a small letter (likely LaTeX such as `\nabla`).
    private static func isEscapedNewlineAt(_ text: [Character], _ index: Int) -> Bool {
        guard index + 1 < text.count, text[index] == "\\", text[index + 1] == "n" else { return false }
        if index + 2 < text.count {
            let next = text[index + 2]
            if next.isASCII && next.isLowercase { return false }
        }
        return true
    }

    /// Turns a typed-out `\n` into a line break, and `\\n` into the text `\n`.
    private static func expandEscapedNewlines(_ input: String) -> String {
        let chars = Array(input)
        var out = ""
        var i = 0
        while i < chars.count {
            if isEscapedNewlineAt(chars, i) {
                out.append(out.hasSuffix("\\") ? "n" : "\n")
                i += 2
            } else {
                out.append(chars[i])
                i += 1
            }
        }
        return out
    }

    private static func isCheckboxAt(_ text: [Character], _ index: Int) -> Bool {
        guard index + 2 < text.count, text[index] == "[", text[index + 2] == "]" else { return false }
        let middle = text[index + 1]
        return middle == " " || middle == "x" || middle == "X"
    }

    private static func canStartTopicAt(_ text: [Character], _ index: Int) -> Bool {
        guard index > 0 else { return true }
        let before = text[index - 1]
        return before.isWhitespace || ";,•-*".contains(before)
    }

    private static func extractCheckboxTopics(_ input: String) -> [String] {
        var topics: [String] = []
        for line in input.components(separatedBy: "\n") {
            let chars = Array(line)
            let starts = chars.indices.filter { isCheckboxAt(chars, $0) && canStartTopicAt(chars, $0) }
            for (n, start) in starts.enumerated() {
                let next: Int? = n + 1 < starts.count ? starts[n + 1] : nil
                let end = next ?? chars.count
                guard start + 3 <= end else { continue }
                var title = String(chars[(start + 3)..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
                if next != nil, let last = title.last, ";,•".contains(last) {
                    title = String(title.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if title.isEmpty { continue }
                let isUnchecked = String(chars[start..<(start + 3)]) == "[ ]"
                let mark = isUnchecked ? "[ ]" : "[x]"
                let cleaned = title
                    .replacingOccurrences(of: "\\[ ]", with: "[ ]")
                    .replacingOccurrences(of: "\\[x]", with: "[x]")
                    .replacingOccurrences(of: "\\[X]", with: "[X]")
                topics.append("\(mark) \(cleaned)")
            }
        }
        return topics
    }

    /// The length of the bracketed text at `index`, or 0 if it does not close on the same line.
    private static func bracketedLength(_ text: [Character], _ index: Int) -> Int {
        var open: [Character] = []
        var i = index
        while i < text.count {
            let ch = text[i]
            if ch == "(" { open.append(")") }
            else if ch == "[" { open.append("]") }
            else if ch == "{" { open.append("}") }
            else if ch == "\n" { return 0 }
            else if open.last == ch { open.removeLast() }
            if open.isEmpty { return i > index ? i - index + 1 : 0 }
            i += 1
        }
        return 0
    }

    private static func splitTopicList(_ input: String) -> [String] {
        let chars = Array(input)
        var parts: [String] = []
        var start = 0
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "\n" || ch == "," || ch == "•" || ch == ";" {
                parts.append(String(chars[start..<i]))
                i += 1
                start = i
                continue
            }
            let bracketed = bracketedLength(chars, i)
            if bracketed > 0 {
                i += bracketed
                continue
            }
            if ch.isASCII && ch.isNumber {
                var end = i
                while end < chars.count && chars[end].isASCII && chars[end].isNumber { end += 1 }
                let startsWord = i == 0 || chars[i - 1].isWhitespace
                let isListNumber = startsWord && end < chars.count && chars[end] == "."
                    && end + 1 < chars.count && chars[end + 1].isWhitespace
                if isListNumber {
                    parts.append(String(chars[start..<i]))
                    start = end + 1
                    i = end + 1
                } else {
                    i = end
                }
                continue
            }
            i += 1
        }
        parts.append(String(chars[start..<chars.count]))
        return parts
    }
}
