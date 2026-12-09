import AppKit
import SwiftUI

/// Block-level Markdown parser & renderer supporting headings, paragraphs, lists,
/// fenced code blocks (with language tag + copy button), merged blockquotes,
/// horizontal rules, and GitHub-style tables.
enum MarkdownBlock: Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case item(marker: String, indent: Int, text: String)
    case code(language: String, content: String)
    case quote(String)
    case table(headers: [String], rows: [[String]])
    case rule
}

enum MarkdownParser {
    static func parse(_ source: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var quoteLines: [String] = []
        var codeLang: String?
        var codeLines: [String] = []

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(paragraph.joined(separator: "\n")))
            paragraph.removeAll()
        }

        func flushQuote() {
            guard !quoteLines.isEmpty else { return }
            blocks.append(.quote(quoteLines.joined(separator: "\n")))
            quoteLines.removeAll()
        }

        let lines = source.components(separatedBy: "\n")
        var idx = 0

        while idx < lines.count {
            let rawLine = lines[idx]
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if let lang = codeLang {
                if trimmed.hasPrefix("```") {
                    blocks.append(.code(language: lang, content: codeLines.joined(separator: "\n")))
                    codeLang = nil
                    codeLines.removeAll()
                } else {
                    codeLines.append(rawLine)
                }
                idx += 1
                continue
            }

            if trimmed.hasPrefix("```") {
                flushParagraph()
                flushQuote()
                codeLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                codeLines = []
                idx += 1
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                flushQuote()
                idx += 1
                continue
            }

            // GitHub-style pipe table: header row + separator row (e.g. | --- | --- |)
            if trimmed.contains("|"), idx + 1 < lines.count, isTableSeparator(lines[idx + 1]) {
                flushParagraph()
                flushQuote()
                let headers = splitTableRow(trimmed)
                var rows: [[String]] = []
                idx += 2
                while idx < lines.count {
                    let rowLine = lines[idx].trimmingCharacters(in: .whitespaces)
                    if rowLine.isEmpty || !rowLine.contains("|") { break }
                    rows.append(splitTableRow(rowLine))
                    idx += 1
                }
                blocks.append(.table(headers: headers, rows: rows))
                continue
            }

            if trimmed.hasPrefix(">") {
                flushParagraph()
                quoteLines.append(trimmed.dropFirst().trimmingCharacters(in: .whitespaces))
                idx += 1
                continue
            } else {
                flushQuote()
            }

            if trimmed.hasPrefix("#") {
                let level = trimmed.prefix(while: { $0 == "#" }).count
                let rest = trimmed.dropFirst(level)
                if level <= 6, rest.hasPrefix(" ") {
                    flushParagraph()
                    blocks.append(.heading(level: level, text: rest.trimmingCharacters(in: .whitespaces)))
                    idx += 1
                    continue
                }
            }

            if trimmed.count >= 3, Set(trimmed).count == 1, let only = trimmed.first, "-*_".contains(only) {
                flushParagraph()
                blocks.append(.rule)
                idx += 1
                continue
            }

            let indent = rawLine.prefix(while: { $0 == " " || $0 == "\t" }).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } / 2
            if let first = trimmed.first, "-*+•".contains(first), trimmed.dropFirst().hasPrefix(" ") {
                flushParagraph()
                blocks.append(.item(marker: "•", indent: indent, text: trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)))
                idx += 1
                continue
            }

            let digits = trimmed.prefix(while: \.isNumber)
            if !digits.isEmpty, digits.count <= 3 {
                let rest = trimmed.dropFirst(digits.count)
                if let separator = rest.first, ".)".contains(separator), rest.dropFirst().hasPrefix(" ") {
                    flushParagraph()
                    blocks.append(.item(marker: "\(digits).", indent: indent, text: rest.dropFirst(2).trimmingCharacters(in: .whitespaces)))
                    idx += 1
                    continue
                }
            }

            paragraph.append(trimmed)
            idx += 1
        }

        flushParagraph()
        flushQuote()
        if let lang = codeLang {
            blocks.append(.code(language: lang, content: codeLines.joined(separator: "\n")))
        }
        return blocks
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-") && trimmed.contains("|") else { return false }
        let allowed = CharacterSet(charactersIn: "|-: ")
        return trimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard var result = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
        let codeRanges = result.runs.compactMap { run -> Range<AttributedString.Index>? in
            run.inlinePresentationIntent?.contains(.code) == true ? run.range : nil
        }
        for range in codeRanges {
            result[range].font = .system(size: 12.5, design: .monospaced)
            result[range].backgroundColor = Color.primary.opacity(0.08)
        }
        return result
    }
}

private struct CodeBlockView: View {
    let language: String
    let content: String
    @State private var copied = false
    @State private var hoveringCopy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(language.isEmpty ? "code" : language)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(content, forType: .string)
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.8)) { copied = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) {
                        withAnimation(.easeOut(duration: 0.2)) { copied = false }
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .contentTransition(.symbolEffect(.replace))
                        Text(copied ? L10n.t("Copied", cs: "Zkopírováno") : L10n.t("Copy", cs: "Kopírovat"))
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(copied ? Color.green : (hoveringCopy ? Color.primary : Color.secondary))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(Color.primary.opacity(hoveringCopy ? 0.08 : 0)))
                }
                .buttonStyle(.plain)
                .onHover { hoveringCopy = $0 }
                .animation(.easeOut(duration: 0.14), value: hoveringCopy)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .background(Color.primary.opacity(0.045))

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.75)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(content)
                    .font(.system(size: 12, design: .monospaced))
                    .lineSpacing(3)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(11)
            }
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.055)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.8))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct TableBlockView: View {
    let headers: [String]
    let rows: [[String]]

    var body: some View {
        let cols = max(headers.count, rows.map(\.count).max() ?? 0)
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                GridRow {
                    ForEach(0..<cols, id: \.self) { c in
                        Text(MarkdownParser.inline(c < headers.count ? headers[c] : ""))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary.opacity(0.92))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Rectangle()
                    .fill(Color.primary.opacity(0.10))
                    .frame(height: 0.75)
                    .gridCellUnsizedAxes(.horizontal)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(0..<cols, id: \.self) { c in
                            Text(MarkdownParser.inline(c < row.count ? row[c] : ""))
                                .font(.system(size: 12.2))
                                .foregroundStyle(.primary.opacity(0.86))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(10)
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.085), lineWidth: 0.8))
    }
}

struct MarkdownView: View {
    let text: String

    var body: some View {
        let blocks = MarkdownParser.parse(text)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                view(for: block, isFirst: index == 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func view(for block: MarkdownBlock, isFirst: Bool) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(MarkdownParser.inline(text))
                .font(.system(size: level == 1 ? 15.5 : level == 2 ? 14.5 : 13.5, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.96))
                .padding(.top, isFirst ? 0 : 4)
        case .paragraph(let text):
            Text(MarkdownParser.inline(text))
                .font(.system(size: 13.5))
                .foregroundStyle(.primary.opacity(0.90))
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        case .item(let marker, let indent, let text):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(marker)
                    .font(.system(size: 13.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Text(MarkdownParser.inline(text))
                    .font(.system(size: 13.5))
                    .foregroundStyle(.primary.opacity(0.90))
                    .lineSpacing(3.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 14 + 2)
            .padding(.top, -3)
        case .code(let language, let content):
            CodeBlockView(language: language, content: content)
        case .quote(let text):
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.primary.opacity(0.24))
                    .frame(width: 2.5)
                Text(MarkdownParser.inline(text))
                    .font(.system(size: 13.2))
                    .foregroundStyle(.secondary)
                    .lineSpacing(3.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)
        case .table(let headers, let rows):
            TableBlockView(headers: headers, rows: rows)
        case .rule:
            Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(height: 0.75)
                .padding(.vertical, 2)
        }
    }
}
