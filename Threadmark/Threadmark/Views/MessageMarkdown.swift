import SwiftUI

enum ReaderFont: String, CaseIterable {
    case system = "系统"
    case serif = "衬线"
    case rounded = "圆体"
    case monospace = "等宽"

    var design: Font.Design {
        switch self {
        case .system: return .default
        case .serif: return .serif
        case .rounded: return .rounded
        case .monospace: return .monospaced
        }
    }
}

/// 使用系统 Markdown 解析器处理行内样式，块级语义交给 SwiftUI 布局。
enum MarkdownBlock: Equatable {
    case paragraph(AttributedString, level: Int, marker: String?, depth: Int, quote: Bool)
    case code(String, language: String)
    case table([[AttributedString]])
    case rule

    static func parse(_ source: String) -> [MarkdownBlock] {
        let plain = Self.paragraph(AttributedString(source), level: 0, marker: nil, depth: 0, quote: false)
        guard source.utf8.count <= 512_000,
              let parsed = try? AttributedString(markdown: source) else { return [plain] }

        var blocks: [Self] = []
        var previousItem: Int?
        var rows: [[AttributedString]] = []
        var tableID: Int?
        var rowID: Int?
        for (intent, range) in parsed.runs[\.presentationIntent] {
            let parts = intent?.components ?? []
            let text = inline(AttributedString(parsed[range]))
            if let cell = parts.first, case .tableCell(let column) = cell.kind {
                let table = parts.last?.identity
                if tableID != table && !rows.isEmpty {
                    blocks.append(.table(rows))
                    rows.removeAll()
                }
                tableID = table
                let row = parts.dropFirst().first?.identity
                if rows.isEmpty || rowID != row {
                    rows.append([])
                    rowID = row
                }
                let index = rows.count - 1
                while rows[index].count < column { rows[index].append(AttributedString()) }
                rows[index].append(text)
                continue
            }
            if !rows.isEmpty {
                blocks.append(.table(rows))
                rows.removeAll()
            }
            switch parts.first?.kind {
            case .codeBlock(let hint):
                let language = hint?.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
                blocks.append(.code(String(text.characters), language: language))
            case .thematicBreak:
                blocks.append(.rule)
            default:
                var marker: String?
                var depth = 0
                var level = 0
                var quote = false
                for (index, component) in parts.enumerated() {
                    switch component.kind {
                    case .header(let value):
                        level = value
                    case .blockQuote:
                        quote = true
                    case .listItem(let number):
                        if depth == 0 && previousItem != component.identity {
                            let ordered = parts.indices.contains(index + 1) && parts[index + 1].kind == .orderedList
                            marker = ordered ? "\(number)." : "•"
                            previousItem = component.identity
                        }
                        depth += 1
                    default:
                        break
                    }
                }
                blocks.append(.paragraph(text, level: level, marker: marker, depth: depth, quote: quote))
            }
        }
        if !rows.isEmpty { blocks.append(.table(rows)) }
        return blocks.isEmpty ? [plain] : blocks
    }

    private static func inline(_ original: AttributedString) -> AttributedString {
        var output = AttributedString()
        for run in original.runs {
            // 不加载远程图片，也不允许会话里的自定义 URL Scheme 启动本机应用。
            var piece = AttributedString(original[run.range])
            piece.presentationIntent = nil
            piece.imageURL = nil
            if let link = run.link, !["http", "https"].contains(link.scheme?.lowercased() ?? "") {
                piece.link = nil
            }
            if run.inlinePresentationIntent?.contains(.code) == true {
                piece.font = .system(size: 13, design: .monospaced)
                piece.foregroundColor = LibraryStyle.accent
                piece.backgroundColor = LibraryStyle.accent.opacity(0.09)
            }
            if run.inlinePresentationIntent?.contains(.softBreak) == true {
                piece = AttributedString("\n")
            }
            output.append(piece)
        }
        return output
    }
}

struct MessageMarkdown: View {
    let source: String
    let pattern: SearchPattern
    @AppStorage("reader.size") private var size = 14.0
    @AppStorage("reader.spacing") private var spacing = 4.0
    @AppStorage("reader.font") private var font = ReaderFont.system
    @State private var blocks: [MarkdownBlock] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(blocks.indices, id: \.self) { index in
                blockView(blocks[index])
            }
        }
        .textSelection(.enabled)
        .task(id: source) {
            let raw = source
            let result = await Task.detached(priority: .userInitiated) { MarkdownBlock.parse(raw) }.value
            if !Task.isCancelled { blocks = result }
        }
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case let .paragraph(text, level, marker, depth, quote):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if depth > 0 {
                    Text(marker ?? "").foregroundStyle(LibraryStyle.accent)
                        .frame(minWidth: 12, alignment: .trailing)
                }
                Text(MatchText.highlight(text, pattern: pattern))
                    .font(
                        level > 0
                            ? .system(size: size + 7 - CGFloat(level), weight: .semibold, design: font.design)
                            : .system(size: size, design: font.design)
                    )
                    .lineSpacing(spacing)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(max(0, depth - 1)) * 15 + (quote ? 12 : 0))
            .foregroundStyle(quote ? LibraryStyle.muted : LibraryStyle.ink)
            .overlay(alignment: .leading) {
                if quote { Capsule().fill(LibraryStyle.accent.opacity(0.5)).frame(width: 3) }
            }
        case let .code(code, language):
            CodePanel(code: code, language: language, pattern: pattern)
        case .rule:
            Divider()
        case .table(let rows):
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: spacing + 4) {
                    ForEach(rows.indices, id: \.self) { row in
                        GridRow {
                            ForEach(rows[row].indices, id: \.self) { column in
                                Text(MatchText.highlight(rows[row][column], pattern: pattern))
                                    .font(.system(size: size, design: font.design))
                                    .fontWeight(row == 0 ? .semibold : .regular)
                                    .frame(maxWidth: 260, alignment: .leading)
                            }
                        }
                        if row == 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                    }
                }
                .padding(12)
            }
            .background(LibraryStyle.surface, in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

private struct CodePanel: View {
    let code: String
    let language: String
    let pattern: SearchPattern
    @AppStorage("reader.size") private var size = 14.0
    @AppStorage("reader.spacing") private var spacing = 4.0
    @State private var copied = false
    @State private var collapsed = false
    @State private var highlighted: AttributedString?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { collapsed.toggle() } label: {
                    Label(
                        language.isEmpty ? "代码" : language,
                        systemImage: collapsed ? "chevron.right" : "chevron.down"
                    )
                    .lineLimit(1)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                }
                .buttonStyle(.plain)
                .help(collapsed ? "展开代码" : "折叠代码")
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                } label: {
                    Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
            }
            .foregroundStyle(LibraryStyle.muted)
            .padding(.horizontal, 13)
            .frame(height: 33)
            .background(LibraryStyle.muted.opacity(0.07))
            if !collapsed {
                ScrollView(.horizontal) {
                    Text(MatchText.highlight(highlighted ?? AttributedString(code), pattern: pattern))
                        .font(.system(size: size - 1, design: .monospaced))
                        .lineSpacing(spacing)
                        .fixedSize()
                        .textSelection(.enabled)
                        .padding(13)
                }
            }
        }
        .background(LibraryStyle.surface, in: RoundedRectangle(cornerRadius: 9))
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .onChange(of: pattern) {
            if pattern.first(in: code) != nil { collapsed = false }
        }
        .task(id: [language, code]) {
            collapsed = false
            let source = code
            let hint = language
            let result = await Task.detached {
                CodeHighlight.render(source, language: hint)
            }.value
            if !Task.isCancelled { highlighted = result }
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { copied = false }
        }
    }
}
