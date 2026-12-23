import SwiftUI

// 固定各栏的层次和来源颜色，跟随系统外观切换明暗对比度。
enum LibraryStyle {
    static let sidebar = color(0xF1F3F8, 0x1D1F26)
    static let list = color(0xFAFBFD, 0x22242C)
    static let paper = color(0xFFFFFF, 0x272932)
    static let surface = color(0xF3F5F9, 0x323540)
    static let ink = color(0x1C2437, 0xEEF0FC)
    static let muted = color(0x657188, 0xABB3C7)
    static let faint = color(0x788399, 0x969FB4)
    static let line = color(0xE4E7EF, 0x383B47)
    static let accent = color(0x425BC0, 0xA2B5FF)
    static let selection = color(0xE5EBFF, 0x343F63)
    static let action = color(0x435BC2, 0x536CD3)
    static let gold = color(0xCD861A, 0xF8BB52)

    static func color(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat(value >> 16) / 255,
                green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255,
                alpha: 1
            )
        })
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

extension SessionProvider {
    var tint: Color {
        switch self {
        case .claude: return LibraryStyle.color(0xCC6039, 0xFF9368)
        case .codex: return LibraryStyle.color(0x11826F, 0x4FD4B3)
        case .grok: return LibraryStyle.ink
        case .opencode: return LibraryStyle.color(0x8053C0, 0xB99AF5)
        case .antigravity: return LibraryStyle.color(0x366DD3, 0x82ACFF)
        }
    }

    var assetName: String { "Provider-\(rawValue)" }
}

struct ProviderMark: View {
    let provider: SessionProvider
    var size: CGFloat = 18

    var body: some View {
        // 使用 Lobe Icons 原图，深浅色变体由资源目录自动匹配。
        Image(provider.assetName)
            .renderingMode(.original)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct IconControl: View {
    let label: String
    let symbol: String
    var tint: Color = LibraryStyle.muted
    let action: () -> Void

    init(_ label: String, _ symbol: String, tint: Color = LibraryStyle.muted, action: @escaping () -> Void) {
        self.label = label
        self.symbol = symbol
        self.tint = tint
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(QuietButtonStyle())
        .accessibilityLabel(label)
        .help(label)
    }
}

struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Highlight(configuration: configuration)
    }

    private struct Highlight: View {
        let configuration: ButtonStyle.Configuration
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(
                    LibraryStyle.muted.opacity(configuration.isPressed ? 0.16 : hovering && enabled ? 0.09 : 0),
                    in: RoundedRectangle(cornerRadius: 7)
                )
                .opacity(enabled ? 1 : 0.42)
                .onHover { hovering = $0 }
        }
    }
}

struct ActionStyle: ButtonStyle {
    var primary = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(primary ? Color.white : LibraryStyle.ink)
            .padding(.horizontal, 13)
            .frame(height: 33)
            .background(primary ? LibraryStyle.action : LibraryStyle.surface, in: RoundedRectangle(cornerRadius: 8))
            .opacity(configuration.isPressed ? 0.78 : 1)
    }
}

extension EnvironmentValues {
    @Entry var searchPattern = SearchPattern("")
}

struct MatchText: View {
    @Environment(\.searchPattern) private var pattern
    let text: String
    let query: String

    var body: some View {
        if query.isEmpty {
            Text(verbatim: text)
        } else {
            Text(Self.highlight(AttributedString(text), pattern: pattern.text == query ? pattern : SearchPattern(query)))
        }
    }

    static func highlight(_ text: AttributedString, pattern: SearchPattern) -> AttributedString {
        guard !pattern.text.isEmpty else { return text }
        var result = text
        let raw = String(text.characters)
        for range in pattern.ranges(in: raw) {
            if let slice = Range<AttributedString.Index>(range, in: result) {
                result[slice].backgroundColor = LibraryStyle.gold.opacity(0.28)
            }
        }
        return result
    }
}

struct EmptyPane: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 27, weight: .medium))
                .foregroundStyle(LibraryStyle.accent)
                .frame(width: 62, height: 62)
                .background(LibraryStyle.selection, in: Circle())
                .padding(.bottom, 6)
            Text(title).font(.system(size: 17, weight: .semibold))
            Text(message)
                .foregroundStyle(LibraryStyle.muted)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .frame(maxWidth: 270)
        }
        .padding(20)
    }
}
