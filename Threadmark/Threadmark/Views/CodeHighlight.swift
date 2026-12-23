import SwiftUI

/// 只对代码文本做词法着色，不执行脚本、不向外部服务发送内容。
enum CodeHighlight {
    private static let keyword = LibraryStyle.color(0x893AB1, 0xD7A0FF)
    private static let literal = LibraryStyle.color(0x087354, 0x86D9AF)
    private static let number = LibraryStyle.color(0xB45223, 0xFFB277)
    private static let function = LibraryStyle.color(0x265AC1, 0x86BDFF)
    private static let keywords = Set("""
        func let var import class enum struct return guard if else switch case for in while where
        break continue default defer self private public internal fileprivate static final mutating
        optional protocol extension as is some any actor await async try catch throws do throw
        true false nil null none void type typealias const function new export from interface
        extends implements this super abstract override readonly package require yield typeof
        def elif pass with lambda raise except finally not and or assert global nonlocal
        fn pub mut use impl trait match mod move unsafe go chan range select map fallthrough
        int float double char string bool boolean long unsigned auto namespace include template
        using protected virtual typedef sizeof delete get set of undefined end then fi done echo
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let sqlKeywords = Set("""
        into values insert update create table drop alter index distinct join on inner outer
        left right group by having order limit asc desc union all primary key count like offset
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static let standard = pattern(comment: #"//[^\n]*|/\*[\s\S]*?(?:\*/|$)"#)
    private static let hash = pattern(comment: #"#[^\n]*"#)
    private static let sql = pattern(comment: #"--[^\n]*|/\*[\s\S]*?(?:\*/|$)"#)
    private static let markup = pattern(comment: #"<!--[\s\S]*?(?:-->|$)"#)

    private static func pattern(comment: String) -> NSRegularExpression {
        let strings = #""(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`(?:\\.|[^`\\])*`"#
        let numbers = #"\b(?:0[xX][\da-fA-F]+|\d+(?:\.\d+)?)\b"#
        let word = #"[a-zA-Z_$][\w$]*"#
        return try! NSRegularExpression(pattern: "(\(comment))|(\(strings))|(\(numbers))|(\(word))")
    }

    static func render(_ text: String, language: String) -> AttributedString {
        let lang = language.lowercased()
        let input = text as NSString
        var output = AttributedString(text)
        guard input.length < 100_000, !["text", "txt", "plaintext"].contains(lang) else { return output }
        let expression: NSRegularExpression
        switch lang {
        case "sh", "bash", "zsh", "shell", "python", "py", "ruby", "rb", "yaml", "yml", "toml":
            expression = hash
        case "sql", "postgres", "mysql", "sqlite":
            expression = sql
        case "html", "xml", "vue":
            expression = markup
        default:
            expression = standard
        }

        let matches = expression.matches(in: text, range: NSRange(location: 0, length: input.length))
        for token in matches {
            let color: Color
            if token.range(at: 1).location != NSNotFound {
                color = LibraryStyle.muted
            } else if token.range(at: 2).location != NSNotFound {
                color = literal
            } else if token.range(at: 3).location != NSNotFound {
                color = number
            } else {
                let word = input.substring(with: token.range)
                let end = NSMaxRange(token.range)
                let normalized = word.lowercased()
                if keywords.contains(normalized) || (expression === sql && sqlKeywords.contains(normalized)) {
                    color = keyword
                } else if end < input.length && input.character(at: end) == 40 {
                    color = function
                } else if word.first?.isUppercase == true || word.hasPrefix("$") {
                    color = LibraryStyle.accent
                } else {
                    continue
                }
            }
            if let range = Range(token.range, in: output) {
                output[range].foregroundColor = color
            }
        }
        return output
    }
}
