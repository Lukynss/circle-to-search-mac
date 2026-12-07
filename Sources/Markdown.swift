import SwiftUI

/// A small block-level Markdown renderer. SwiftUI's `Text` only understands inline
/// Markdown, so headings, lists, quotes and code fences are laid out here and the
/// inline spans inside each block are handed to `AttributedString`.
enum MarkdownBlock {
    case heading(level: Int, text: String)
    case paragraph(String)
    case item(marker: String, indent: Int, text: String)
    case code(String)
    case quote(String)
    case rule
}

enum MarkdownParser {
    static func parse(_ source: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var code: [String]?

        func flush() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(paragraph.joined(separator: "\n")))
            paragraph.removeAll()
        }

        for rawLine in source.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if code != nil {
                if trimmed.hasPrefix("```") {
                    blocks.append(.code(code!.joined(separator: "\n")))
                    code = nil
                } else {
                    code!.append(rawLine)
                }
                continue
            }
            if trimmed.hasPrefix("```") {
                flush()
                code = []
                continue
            }
            if trimmed.isEmpty {
                flush()
                continue
            }
            if trimmed.hasPrefix("#") {
                let level = trimmed.prefix(while: { $0 == "#" }).count
                let rest = trimmed.dropFirst(level)
                if level <= 6, rest.hasPrefix(" ") {
                    flush()
                    blocks.append(.heading(level: level, text: rest.trimmingCharacters(in: .whitespaces)))
                    continue
                }
            }
            if trimmed.count >= 3, Set(trimmed).count == 1, let only = trimmed.first, "-*_".contains(only) {
                flush()
                blocks.append(.rule)
                continue
            }
            if trimmed.hasPrefix(">") {
                flush()
                blocks.append(.quote(trimmed.dropFirst().trimmingCharacters(in: .whitespaces)))
                continue
            }

            let indent = rawLine.prefix(while: { $0 == " " || $0 == "\t" }).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } / 2
            if let first = trimmed.first, "-*+•".contains(first), trimmed.dropFirst().hasPrefix(" ") {
                flush()
                blocks.append(.item(marker: "•", indent: indent, text: trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)))
                continue
            }
            let digits = trimmed.prefix(while: \.isNumber)
            if !digits.isEmpty, digits.count <= 3 {
                let rest = trimmed.dropFirst(digits.count)
                if let separator = rest.first, ".)".contains(separator), rest.dropFirst().hasPrefix(" ") {
                    flush()
                    blocks.append(.item(marker: "\(digits).", indent: indent, text: rest.dropFirst(2).trimmingCharacters(in: .whitespaces)))
                    continue
                }
            }
            paragraph.append(trimmed)
        }

        flush()
        // An unterminated fence simply means the answer is still streaming.
        if let code { blocks.append(.code(code.joined(separator: "\n"))) }
        return blocks
    }

    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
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

struct MarkdownView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(MarkdownParser.parse(text).enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func view(for block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(MarkdownParser.inline(text))
                .font(.system(size: level == 1 ? 16 : level == 2 ? 15 : 14, weight: .semibold))
                .padding(.top, 2)
        case .paragraph(let text):
            Text(MarkdownParser.inline(text))
                .font(.system(size: 13.5))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        case .item(let marker, let indent, let text):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(marker)
                    .font(.system(size: 13.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Text(MarkdownParser.inline(text))
                    .font(.system(size: 13.5))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 14 + 2)
            .padding(.top, -3)
        case .code(let code):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: 12, design: .monospaced))
                    .lineSpacing(2)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(10)
            }
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        case .quote(let text):
            HStack(spacing: 9) {
                RoundedRectangle(cornerRadius: 1.5).fill(Color.primary.opacity(0.2)).frame(width: 3)
                Text(MarkdownParser.inline(text))
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .rule:
            Divider()
        }
    }
}
