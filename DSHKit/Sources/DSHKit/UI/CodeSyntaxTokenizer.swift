// CodeSyntaxTokenizer
//
// 纯 Swift 零依赖 O(N) 线性代码词法着色器：
// 不引入 JavaScriptCore / Prism，不跑正则回溯，保证低内存与主线程零卡顿。
// 覆盖日常开发最高频的 Swift / JS / TS / Python / Shell / Go / Rust / JSON 语法。

import Foundation

public enum CodeTokenKind: Equatable, Sendable {
    case plain
    case keyword
    case string
    case comment
    case number
    case type
}

public struct CodeSyntaxSpan: Equatable, Sendable {
    public let text: String
    public let kind: CodeTokenKind

    public init(text: String, kind: CodeTokenKind) {
        self.text = text
        self.kind = kind
    }
}

public enum CodeSyntaxTokenizer {
    private static let commonKeywords: Set<String> = [
        // Swift / C-family / JS / TS / Go / Rust / Python 通用关键字
        "func", "fn", "def", "function", "class", "struct", "enum", "protocol", "interface", "trait", "impl",
        "extension", "actor", "typealias", "type", "import", "export", "from", "package", "module", "use",
        "let", "var", "const", "mut", "static", "final", "public", "private", "fileprivate", "internal", "open",
        "if", "else", "elif", "guard", "switch", "case", "default", "match", "for", "while", "repeat", "loop",
        "in", "of", "break", "continue", "return", "yield", "throw", "throws", "rethrows", "try", "catch",
        "finally", "do", "defer", "async", "await", "new", "delete", "typeof", "instanceof", "as", "is", "where",
        "self", "Self", "super", "this", "nil", "null", "None", "undefined", "true", "false", "True", "False",
        "and", "or", "not", "pass", "lambda", "with", "go", "chan", "select", "range", "pub", "mod", "crate",
        "some", "any", "inout", "override", "init", "deinit", "get", "set", "mutating", "nonmutating",
        "weak", "unowned", "lazy", "associatedtype", "operator", "precedencegroup",
        // Shell 常用词
        "fi", "then", "done", "esac", "local", "echo", "cd", "git", "sudo"
    ]

    private static let hashCommentLanguages: Set<String> = [
        "py", "python", "sh", "bash", "zsh", "shell", "yaml", "yml", "toml", "rb", "ruby", "dockerfile", "makefile"
    ]

    /// 线性单趟 O(N) 切分代码为带分类的连续片段，保证 `spans.map(\.text).joined() == code`。
    public static func tokenize(_ code: String, language: String? = nil) -> [CodeSyntaxSpan] {
        guard !code.isEmpty else { return [] }
        let lang = language?.lowercased() ?? ""
        let supportsHashComment = lang.isEmpty || hashCommentLanguages.contains(lang)

        let chars = Array(code)
        let count = chars.count
        var index = 0
        var spans: [CodeSyntaxSpan] = []
        var plainBuffer: [Character] = []

        func flushPlain() {
            guard !plainBuffer.isEmpty else { return }
            spans.append(CodeSyntaxSpan(text: String(plainBuffer), kind: .plain))
            plainBuffer.removeAll(keepingCapacity: true)
        }

        func emit(_ slice: ArraySlice<Character>, kind: CodeTokenKind) {
            flushPlain()
            spans.append(CodeSyntaxSpan(text: String(slice), kind: kind))
        }

        while index < count {
            let ch = chars[index]

            // 1. 单行注释 //
            if ch == "/", index + 1 < count, chars[index + 1] == "/" {
                let start = index
                index += 2
                while index < count, chars[index] != "\n" { index += 1 }
                emit(chars[start..<index], kind: .comment)
                continue
            }

            // 2. 块注释 /* ... */
            if ch == "/", index + 1 < count, chars[index + 1] == "*" {
                let start = index
                index += 2
                while index + 1 < count, !(chars[index] == "*" && chars[index + 1] == "/") {
                    index += 1
                }
                index = min(count, index + 2)
                emit(chars[start..<index], kind: .comment)
                continue
            }

            // 3. # 注释（Python / Shell / YAML 等）
            if ch == "#", supportsHashComment,
               index == 0 || chars[index - 1] == "\n" || chars[index - 1] == " " || chars[index - 1] == "\t" {
                let start = index
                while index < count, chars[index] != "\n" { index += 1 }
                emit(chars[start..<index], kind: .comment)
                continue
            }

            // 4. 字符串字面量（"..." / '...' / `...`）
            if ch == "\"" || ch == "'" || ch == "`" {
                let quote = ch
                let start = index
                index += 1
                while index < count {
                    let cur = chars[index]
                    if cur == "\\", index + 1 < count {
                        index += 2
                        continue
                    }
                    if cur == quote {
                        index += 1
                        break
                    }
                    if cur == "\n", quote != "`" {
                        break
                    }
                    index += 1
                }
                emit(chars[start..<index], kind: .string)
                continue
            }

            // 5. 数字字面量（仅在非标识符延续位触发）
            if ch.isNumber, index == 0 || !isIdentPart(chars[index - 1]) {
                let start = index
                index += 1
                while index < count, isNumberPart(chars[index]) {
                    index += 1
                }
                emit(chars[start..<index], kind: .number)
                continue
            }

            // 6. 标识符 / 关键字 / 类型名（含 @属性 如 @State / @MainActor）
            if isIdentStart(ch) || (ch == "@" && index + 1 < count && isIdentStart(chars[index + 1])) {
                let start = index
                index += 1
                while index < count, isIdentPart(chars[index]) {
                    index += 1
                }
                let word = String(chars[start..<index])
                if word.hasPrefix("@") || commonKeywords.contains(word) {
                    emit(chars[start..<index], kind: .keyword)
                } else if isLikelyTypeName(word) {
                    emit(chars[start..<index], kind: .type)
                } else {
                    plainBuffer.append(contentsOf: chars[start..<index])
                }
                continue
            }

            plainBuffer.append(ch)
            index += 1
        }

        flushPlain()
        return spans
    }

    private static func isIdentStart(_ ch: Character) -> Bool {
        ch == "_" || ch.isLetter
    }

    private static func isIdentPart(_ ch: Character) -> Bool {
        ch == "_" || ch.isLetter || ch.isNumber
    }

    private static func isNumberPart(_ ch: Character) -> Bool {
        ch.isNumber || ch == "." || ch == "_" || ch == "x" || ch == "X"
            || ("a"..."f").contains(ch) || ("A"..."F").contains(ch)
    }

    private static func isLikelyTypeName(_ word: String) -> Bool {
        guard let first = word.first, first.isUppercase, word.count >= 2 else { return false }
        // 排除全大写常量（如 URL / HTTP / MAX_COUNT）以外的驼峰类型名，或常见标准类型
        if word.allSatisfy({ $0.isUppercase || $0 == "_" || $0.isNumber }) {
            return word == "URL" || word == "UUID" || word == "JSON" || word == "HTTP"
        }
        return true
    }
}

/// 线程安全、支持内存压力自动释放的词法着色结果缓存。
public enum CodeSyntaxCache {
    private final class Box: NSObject {
        let spans: [CodeSyntaxSpan]
        init(_ spans: [CodeSyntaxSpan]) { self.spans = spans }
    }

    private static let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = 128
        return c
    }()

    public static func spans(for code: String, language: String?) -> [CodeSyntaxSpan] {
        let key = "\(language ?? "")\u{001F}\(code)" as NSString
        if let hit = cache.object(forKey: key) {
            return hit.spans
        }
        let result = CodeSyntaxTokenizer.tokenize(code, language: language)
        cache.setObject(Box(result), forKey: key)
        return result
    }

    public static func clear() {
        cache.removeAllObjects()
    }
}
