import SwiftUI

/// Lightweight native SwiftUI Markdown renderer supporting inline streaming
/// formatting (bold, italic, inline code, links) and block elements (headings,
/// lists, quotes, fenced code blocks) without external dependencies.
struct MarkdownText: View {
    let markdown: String
    var fontSize: CGFloat = 12.5
    var inline: Bool = false
    var textColor: Color = FJTheme.textPrimary

    var body: some View {
        if inline {
            inlineText(markdown, size: fontSize, color: textColor)
        } else {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(Self.parseBlocks(markdown).enumerated()), id: \.offset) { _, block in
                    blockView(block)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            let extra: CGFloat = level == 1 ? 2 : (level == 2 ? 1 : 0.5)
            inlineText(text, size: fontSize + extra, color: textColor, weight: .semibold)
                .padding(.top, level == 1 ? 2 : 1)

        case .bullet(let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("•")
                    .font(.system(size: fontSize, weight: .semibold))
                    .foregroundStyle(FJTheme.textSecondary)
                inlineText(text, size: fontSize, color: textColor)
                    .lineSpacing(2)
            }

        case .numbered(let prefix, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(prefix)
                    .font(.system(size: max(11, fontSize - 0.5), weight: .medium, design: .monospaced))
                    .foregroundStyle(FJTheme.textSecondary)
                inlineText(text, size: fontSize, color: textColor)
                    .lineSpacing(2)
            }

        case .quote(let text):
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(FJTheme.borderEmphasized)
                    .frame(width: 2)
                inlineText(text, size: fontSize, color: FJTheme.textSecondary)
                    .lineSpacing(2)
            }
            .fixedSize(horizontal: false, vertical: true)

        case .codeBlock(_, let code):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: max(11, fontSize - 1), design: .monospaced))
                    .foregroundStyle(textColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(8)
            .background(FJTheme.bgBody.opacity(0.85), in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous)
                    .strokeBorder(FJTheme.borderDefault, lineWidth: 1)
            )

        case .paragraph(let text):
            inlineText(text, size: fontSize, color: textColor)
                .lineSpacing(2.5)
        }
    }

    private func inlineText(_ raw: String, size: CGFloat, color: Color, weight: Font.Weight = .regular) -> some View {
        let baseFont = Font.system(size: size, weight: weight)
        if let attributed = try? AttributedString(
            markdown: raw,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace,
                failurePolicy: .returnPartiallyParsedIfPossible
            )
        ) {
            return Text(attributed)
                .font(baseFont)
                .foregroundStyle(color)
        }
        return Text(raw)
            .font(baseFont)
            .foregroundStyle(color)
    }

    private enum MarkdownBlock {
        case heading(level: Int, text: String)
        case bullet(text: String)
        case numbered(prefix: String, text: String)
        case quote(text: String)
        case codeBlock(language: String?, code: String)
        case paragraph(text: String)
    }

    private static func parseBlocks(_ markdown: String) -> [MarkdownBlock] {
        let lines = markdown.components(separatedBy: .newlines)
        var blocks: [MarkdownBlock] = []
        var paragraphLines: [String] = []
        var inCodeBlock = false
        var codeLang: String?
        var codeLines: [String] = []

        func flushParagraph() {
            guard !paragraphLines.isEmpty else { return }
            let joined = paragraphLines.joined(separator: "\n")
            if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                blocks.append(.paragraph(text: joined))
            }
            paragraphLines.removeAll()
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCodeBlock {
                    blocks.append(.codeBlock(language: codeLang, code: codeLines.joined(separator: "\n")))
                    inCodeBlock = false
                    codeLang = nil
                    codeLines.removeAll()
                } else {
                    flushParagraph()
                    inCodeBlock = true
                    let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    codeLang = lang.isEmpty ? nil : lang
                }
                continue
            }

            if inCodeBlock {
                codeLines.append(line)
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix(while: { $0 == "#" })
                let after = trimmed.dropFirst(hashes.count)
                if (1...6).contains(hashes.count), after.first == " " || after.first == "\t" {
                    flushParagraph()
                    blocks.append(.heading(level: hashes.count, text: after.trimmingCharacters(in: .whitespaces)))
                    continue
                }
            }

            if trimmed.hasPrefix("> ") || trimmed == ">" {
                flushParagraph()
                blocks.append(.quote(text: String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)))
                continue
            }

            if let bulletText = stripBulletPrefix(trimmed) {
                flushParagraph()
                blocks.append(.bullet(text: bulletText))
                continue
            }

            if let (prefix, rest) = stripNumberedPrefix(trimmed) {
                flushParagraph()
                blocks.append(.numbered(prefix: prefix, text: rest))
                continue
            }

            paragraphLines.append(line)
        }

        if inCodeBlock {
            blocks.append(.codeBlock(language: codeLang, code: codeLines.joined(separator: "\n")))
        } else {
            flushParagraph()
        }

        if blocks.isEmpty && !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return [.paragraph(text: markdown)]
        }
        return blocks
    }

    private static func stripBulletPrefix(_ trimmed: String) -> String? {
        for prefix in ["- ", "* ", "• "] where trimmed.hasPrefix(prefix) {
            return String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private static func stripNumberedPrefix(_ trimmed: String) -> (String, String)? {
        let digits = trimmed.prefix(while: { $0.isNumber })
        guard !digits.isEmpty, digits.count <= 3 else { return nil }
        let afterDigits = trimmed.dropFirst(digits.count)
        guard afterDigits.hasPrefix(". ") else { return nil }
        let rest = String(afterDigits.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        return ("\(digits).", rest)
    }
}
