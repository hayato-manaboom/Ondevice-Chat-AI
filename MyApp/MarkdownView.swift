import SwiftUI

/// AI の返答（Markdown + LaTeX）を表示するビュー。
/// 標準の Markdown パーサは日本語の太字（例: `**「重要」**とは`）を正しく扱えないため、
/// 日本語向けに緩いルールで解釈する自前パーサを使う。
struct MarkdownView: View {
    let text: String

    var body: some View {
        let blocks = MarkdownParser.parseBlocks(text)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks.indices, id: \.self) { index in
                BlockView(block: blocks[index], isFirst: index == 0)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Block model

enum MarkdownBlock {
    case heading(level: Int, text: String)
    case paragraph(String)
    case listItem(marker: String, indent: Int, text: String)
    case quote(String)
    case code(String)
    case table(header: [String], rows: [[String]])
    case rule
}

// MARK: - Block rendering

private struct BlockView: View {
    let block: MarkdownBlock
    let isFirst: Bool

    var body: some View {
        switch block {
        case .heading(let level, let text):
            Text(MarkdownParser.inline(text))
                .font(headingFont(level))
                .padding(.top, isFirst ? 0 : (level <= 2 ? 10 : 6))

        case .paragraph(let text):
            Text(MarkdownParser.inline(text))
                .lineSpacing(4)

        case .listItem(let marker, let indent, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(minWidth: 14, alignment: .trailing)
                Text(MarkdownParser.inline(text))
                    .lineSpacing(4)
            }
            .padding(.leading, CGFloat(indent) * 18)

        case .quote(let text):
            HStack(spacing: 10) {
                Capsule()
                    .fill(.purple.opacity(0.6))
                    .frame(width: 3)
                Text(MarkdownParser.inline(text))
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)

        case .code(let code):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(.callout, design: .monospaced))
                    .padding(12)
            }
            .background(Color.secondary.opacity(0.12), in: .rect(cornerRadius: 12))

        case .table(let header, let rows):
            TableBlock(header: header, rows: rows)

        case .rule:
            Divider().padding(.vertical, 4)
        }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .title2.bold()
        case 2: .title3.bold()
        case 3: .headline
        default: .subheadline.bold()
        }
    }
}

private struct TableBlock: View {
    let header: [String]
    let rows: [[String]]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(header.indices, id: \.self) { i in
                        cell(header[i], bold: true)
                    }
                }
                .background(Color.secondary.opacity(0.15))

                ForEach(rows.indices, id: \.self) { r in
                    Divider()
                    GridRow {
                        ForEach(0..<header.count, id: \.self) { i in
                            cell(i < rows[r].count ? rows[r][i] : "")
                        }
                    }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.25)))
            .clipShape(.rect(cornerRadius: 10))
        }
    }

    private func cell(_ text: String, bold: Bool = false) -> some View {
        Text(MarkdownParser.inline(text))
            .fontWeight(bold ? .semibold : nil)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
    }
}

// MARK: - Parser

enum MarkdownParser {

    // MARK: Blocks

    static func parseBlocks(_ source: String) -> [MarkdownBlock] {
        let lines = preprocess(source).components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var i = 0

        func flushParagraph() {
            if !paragraph.isEmpty {
                blocks.append(.paragraph(paragraph.joined(separator: "\n")))
                paragraph.removeAll()
            }
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // コードブロック ```
            if trimmed.hasPrefix("```") {
                flushParagraph()
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(lines[i])
                    i += 1
                }
                blocks.append(.code(code.joined(separator: "\n")))
                i += 1
                continue
            }

            // 空行
            if trimmed.isEmpty {
                flushParagraph()
                i += 1
                continue
            }

            // 見出し #〜######
            if let match = trimmed.wholeMatch(of: #/(#{1,6})\s+(.+?)\s*#*/#) {
                flushParagraph()
                blocks.append(.heading(level: match.1.count, text: String(match.2)))
                i += 1
                continue
            }

            // 区切り線 --- *** ___
            if trimmed.wholeMatch(of: #/([-*_])(\s*\1){2,}/#) != nil {
                flushParagraph()
                blocks.append(.rule)
                i += 1
                continue
            }

            // 表 | a | b |
            if trimmed.hasPrefix("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                flushParagraph()
                let header = tableCells(trimmed)
                var rows: [[String]] = []
                i += 2
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    rows.append(tableCells(lines[i]))
                    i += 1
                }
                blocks.append(.table(header: header, rows: rows))
                continue
            }

            // 箇条書き - * + ・
            let indent = line.prefix(while: { $0 == " " || $0 == "\t" }).count / 2
            if let match = trimmed.wholeMatch(of: #/[-*+・]\s+(.*)/#) {
                flushParagraph()
                blocks.append(.listItem(marker: indent == 0 ? "•" : "◦", indent: indent, text: String(match.1)))
                i += 1
                continue
            }

            // 番号付きリスト 1. 1)
            if let match = trimmed.wholeMatch(of: #/(\d+)[.)]\s+(.*)/#) {
                flushParagraph()
                blocks.append(.listItem(marker: "\(match.1).", indent: indent, text: String(match.2)))
                i += 1
                continue
            }

            // 引用 >
            if let match = trimmed.wholeMatch(of: #/>\s?(.*)/#) {
                flushParagraph()
                blocks.append(.quote(String(match.1)))
                i += 1
                continue
            }

            paragraph.append(trimmed)
            i += 1
        }
        flushParagraph()
        return blocks
    }

    /// コードブロック以外の LaTeX 数式を Unicode に変換する
    private static func preprocess(_ source: String) -> String {
        let parts = source.components(separatedBy: "```")
        return parts.enumerated().map { index, part in
            index.isMultiple(of: 2) ? LaTeXFormatter.format(part) : part
        }
        .joined(separator: "```")
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("|") && trimmed.contains("-")
            && trimmed.allSatisfy { "|-: ".contains($0) }
    }

    private static func tableCells(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    // MARK: Inline

    /// **太字**・*斜体*・~~取り消し線~~・`コード` を解釈する。
    /// CommonMark の「左右フランキング」規則は日本語と相性が悪いので、
    /// 閉じ記号が見つかれば素直に装飾する。
    static func inline(_ text: String) -> AttributedString {
        parseInline(Array(text), intent: [])
    }

    private static func parseInline(_ chars: [Character], intent: InlinePresentationIntent) -> AttributedString {
        var result = AttributedString()
        var buffer = ""
        var i = 0

        func flush() {
            guard !buffer.isEmpty else { return }
            var run = AttributedString(buffer)
            if !intent.isEmpty { run.inlinePresentationIntent = intent }
            result += run
            buffer = ""
        }

        while i < chars.count {
            let c = chars[i]

            // バックスラッシュエスケープ \*
            if c == "\\", i + 1 < chars.count, "*_`~\\#".contains(chars[i + 1]) {
                buffer.append(chars[i + 1])
                i += 2
                continue
            }

            // `コード`
            if c == "`", let close = find("`", in: chars, from: i + 1) {
                flush()
                var run = AttributedString(String(chars[(i + 1)..<close]))
                run.inlinePresentationIntent = intent.union(.code)
                result += run
                i = close + 1
                continue
            }

            // **太字** / __太字__
            if let marker = ["**", "__"].first(where: { matches(Array($0), in: chars, at: i) }),
               let close = find(marker, in: chars, from: i + 2), close > i + 2 {
                flush()
                result += parseInline(Array(chars[(i + 2)..<close]), intent: intent.union(.stronglyEmphasized))
                i = close + 2
                continue
            }

            // ~~取り消し線~~
            if matches(Array("~~"), in: chars, at: i),
               let close = find("~~", in: chars, from: i + 2), close > i + 2 {
                flush()
                result += parseInline(Array(chars[(i + 2)..<close]), intent: intent.union(.strikethrough))
                i = close + 2
                continue
            }

            // *斜体*（掛け算の "2 * 3" や "a*b" を誤検出しないよう条件付き）
            if c == "*",
               i + 1 < chars.count, chars[i + 1] != " ", chars[i + 1] != "*",
               !(i > 0 && chars[i - 1].isASCII && (chars[i - 1].isLetter || chars[i - 1].isNumber)),
               let close = findSingleStar(in: chars, from: i + 1) {
                flush()
                result += parseInline(Array(chars[(i + 1)..<close]), intent: intent.union(.emphasized))
                i = close + 1
                continue
            }

            buffer.append(c)
            i += 1
        }
        flush()
        return result
    }

    private static func matches(_ pattern: [Character], in chars: [Character], at index: Int) -> Bool {
        guard index >= 0, index + pattern.count <= chars.count else { return false }
        return Array(chars[index..<(index + pattern.count)]) == pattern
    }

    private static func find(_ pattern: String, in chars: [Character], from start: Int) -> Int? {
        let p = Array(pattern)
        var j = start
        while j + p.count <= chars.count {
            if Array(chars[j..<(j + p.count)]) == p { return j }
            j += 1
        }
        return nil
    }

    /// 斜体の閉じ * を探す（** は太字なので除外、直前が空白なら閉じとみなさない）
    private static func findSingleStar(in chars: [Character], from start: Int) -> Int? {
        var j = start
        while j < chars.count {
            if chars[j] == "*" {
                if j + 1 < chars.count, chars[j + 1] == "*" { j += 2; continue }
                if chars[j - 1] != " " { return j }
            }
            if chars[j] == "\n" { return nil }
            j += 1
        }
        return nil
    }
}
