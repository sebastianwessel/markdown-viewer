import AppKit

/// Colors lexical tokens in the existing TextKit string without changing the source or its ranges.
@MainActor
enum CodeHighlighter {
    private enum Ink {
        case comment, keyword, string, number, field, addition, deletion

        static let colors: [Ink: NSColor] = [
            .comment: .readerColor(light: 0x505e67, dark: 0xa2adb7), .keyword: .readerColor(light: 0x743597, dark: 0xd9a5fc),
            .string: .readerColor(light: 0x12613b, dark: 0x89d7a4), .number: .readerColor(light: 0x894306, dark: 0xf6b380),
            .field: .readerColor(light: 0x14568c, dark: 0x8ac6fb),
            .addition: .readerColor(light: 0x17603a, dark: 0x8adca7), .deletion: .readerColor(light: 0x9f2438, dark: 0xffa0a8)
        ]
    }

    private typealias Rule = (ink: Ink, pattern: String)

    private enum Language: Hashable {
        case swift, javascript, typescript, python, shell, json, yaml, sql, c, cpp, java, rust, go, markup
        case diff, css, toml, ini, dockerfile

        init?(_ hint: String) {
            switch hint {
            case "swift": self = .swift
            case "js", "javascript", "jsx", "mjs", "cjs": self = .javascript
            case "ts", "typescript", "tsx": self = .typescript
            case "python", "py": self = .python
            case "shell", "sh", "bash", "zsh": self = .shell
            case "json": self = .json
            case "yaml", "yml": self = .yaml
            case "sql": self = .sql
            case "c", "h": self = .c
            case "c++", "cpp", "cxx", "hpp": self = .cpp
            case "java": self = .java
            case "rust", "rs": self = .rust
            case "go", "golang": self = .go
            case "html", "xml", "svg": self = .markup
            case "diff", "patch", "udiff": self = .diff
            case "css": self = .css
            case "toml": self = .toml
            case "ini", "cfg", "dosini": self = .ini
            case "dockerfile", "docker", "containerfile": self = .dockerfile
            default: return nil
            }
        }

        var keywords: String {
            switch self {
            case .swift:
                return "actor any as associatedtype async await break case catch class continue default defer deinit do else enum extension fallthrough fileprivate final for func guard if import in init inout internal is let mutating nonisolated open private protocol public repeat rethrows return self Self some static struct subscript super switch throw throws try typealias var where while"
            case .javascript, .typescript:
                let js = "as async await break case catch class const continue debugger default delete do else export extends finally for from function get if import in instanceof let new of return set static super switch this throw try typeof var void while yield"
                return self == .typescript ? js + " abstract any boolean declare enum implements infer interface keyof namespace never number private protected public readonly satisfies string type unknown" : js
            case .python:
                return "and as assert async await break case class continue def del elif else except finally for from global if import in is lambda match nonlocal not or pass raise return try while with yield"
            case .shell:
                return "break case continue do done elif else esac export fi for function if in local readonly return select then until while"
            case .sql:
                return "alter and as asc begin between by case commit constraint create database default delete desc distinct drop else end exists from full group having in index inner insert into is join left like limit not on or order outer primary references right rollback select set table then union unique update values when where with"
            case .c, .cpp:
                let c = "auto break case char const continue default do double else enum extern float for goto if inline int long register return short signed sizeof static struct switch typedef union unsigned void volatile while"
                return self == .cpp ? c + " bool catch class constexpr delete friend namespace new noexcept operator private protected public template this throw try typename using virtual" : c
            case .java:
                return "abstract boolean break byte case catch char class const continue default do double else enum extends final finally float for if implements import instanceof int interface long new package private protected public return short static super switch synchronized this throw throws try void while"
            case .rust:
                return "as async await break const continue crate dyn else enum extern fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait type unsafe use where while"
            case .go:
                return "break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var"
            case .json, .yaml, .markup, .diff, .css, .toml, .ini, .dockerfile:
                return ""
            }
        }

        var rules: [Rule] {
            let quoted = #""(?:\\[^\r\n]|[^"\\\r\n])*"?"#
            let singleQuoted = #"'(?:\\[^\r\n]|[^'\\\r\n])*'?"#
            switch self {
            case .diff:
                return [
                    (.comment, #"(?m)^(?:(?:---|\+\+\+)[ \t]|diff |index |(?:new|deleted) file mode |rename (?:from|to) |\\ No newline)[^\r\n]*"#),
                    (.field, #"(?m)^@@[^\r\n]*"#),
                    (.addition, #"(?m)^\+[^\r\n]*"#),
                    (.deletion, #"(?m)^-[^\r\n]*"#)
                ]
            case .css:
                return [
                    (.comment, #"/\*[\s\S]*?(?:\*/|\z)"#),
                    (.string, quoted + "|" + singleQuoted),
                    (.number, #"#(?:[\da-fA-F]{8}|[\da-fA-F]{6}|[\da-fA-F]{3,4})(?![\w-])(?=[ \t]*(?:[;})!,]|\z))"#),
                    (.keyword, #"@[-\w]+|[.#][-\p{L}_][\w-]*|!important\b"#),
                    (.field, #"(?<![.#\w-])[-\p{L}_][\w-]*(?=[ \t]*:(?!:))"#),
                    (.number, #"(?<![\w-])-?(?:\d+(?:\.\d+)?|\.\d+)(?:%|[a-zA-Z]+)?"#)
                ]
            case .toml, .ini:
                let key = #"(?:[\w-]+|"[^"\r\n]*"|'[^'\r\n]*')"#
                let separator = self == .toml ? "=" : "[:=]"
                var rules: [Rule] = [
                    (.comment, self == .toml ? #"#[^\r\n]*"# : #"(?m)^[ \t]*[;#][^\r\n]*"#),
                    (.keyword, #"(?m)^[ \t]*\[\[?[^\r\n\]]+\]\]?"#),
                    (.field, #"(?m)^[ \t]*"# + key + #"(?:[ \t]*\.[ \t]*"# + key + #")*(?=[ \t]*"# + separator + ")")
                ]
                if self == .toml {
                    rules.append((.string, #"\"\"\"[\s\S]*?(?:\"\"\"|\z)|'''[\s\S]*?(?:'''|\z)"#))
                }
                rules.append((.string, quoted + "|" + singleQuoted))
                rules.append((.number, #"(?<![\w-])(?:true|false|[+-]?\d[\d_]*(?:\.\d[\d_]*)?)(?![\w-])"#))
                return rules
            case .dockerfile:
                return [
                    (.comment, #"(?m)^[ \t]*#[^\r\n]*"#),
                    (.keyword, #"(?im)^[ \t]*(?:ADD|ARG|CMD|COPY|ENTRYPOINT|ENV|EXPOSE|FROM|HEALTHCHECK|LABEL|MAINTAINER|ONBUILD|RUN|SHELL|STOPSIGNAL|USER|VOLUME|WORKDIR)\b"#),
                    (.field, #"--[\w-]+(?==)|\$(?:\{[^}\r\n]+\}|[A-Za-z_]\w*)"#),
                    (.string, quoted + "|" + singleQuoted),
                    (.number, #"\b\d+\b"#)
                ]
            default: break
            }
            if self == .markup {
                return [(.comment, #"<!--[\s\S]*?(?:-->|\z)"#),
                        (.keyword, #"</?[A-Za-z_:][\w.:-]*"#),
                        (.field, #"(?<![\w:.-])[\w:.-]+(?=\s*=)"#),
                        (.string, quoted + "|" + singleQuoted)]
            }
            var result: [Rule] = []
            switch self {
            case .python, .shell, .yaml: result.append((.comment, #"#[^\r\n]*"#))
            case .sql: result.append((.comment, #"--[^\r\n]*|/\*[\s\S]*?(?:\*/|\z)"#))
            case .json: break
            default: result.append((.comment, #"//[^\r\n]*|/\*[\s\S]*?(?:\*/|\z)"#))
            }
            if self == .json || self == .yaml {
                result.append((.field, quoted + #"(?=[ \t]*:)"#))
            }
            if self == .yaml {
                result.append((.field, #"(?m)^[ \t]*(?:-[ \t]+)?[\p{L}_][\w. -]*(?=:(?:\s|$))"#))
            }
            if self == .python || self == .swift {
                result.append((.string, #"\"\"\"[\s\S]*?(?:\"\"\"|\z)"#))
            }
            if self == .python {
                result.append((.string, #"'''[\s\S]*?(?:'''|\z)"#))
            }
            if [.javascript, .typescript, .go, .shell].contains(self) {
                result.append((.string, #"`(?:\\[\s\S]|[^`\\])*`?"#))
            }
            if self == .sql {
                result.append((.string, #"'(?:''|[^'])*'?"#))
            }
            result.append((.string, self == .json ? quoted : quoted + "|" + singleQuoted))
            if !keywords.isEmpty {
                result.append((.keyword, #"\b(?:"# + keywords.replacingOccurrences(of: " ", with: "|") + #")\b"#))
            }
            let literals: String
            switch self {
            case .python: literals = "None|True|False"
            case .swift, .go: literals = "nil|true|false"
            case .c, .cpp: literals = "NULL|nullptr|true|false"
            case .rust, .shell: literals = "true|false"
            case .javascript, .typescript: literals = "null|true|false|undefined"
            default: literals = "null|true|false"
            }
            result.append((.number, #"\b(?:"# + literals + #"|0[xX][\da-fA-F_]+|0[bB][01_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?)\b"#))
            return result
        }
    }

    private struct Lexer {
        let expression: NSRegularExpression
        let inks: [Ink]

        init(_ language: Language) {
            let rules = language.rules
            let pattern = rules.map { "(" + $0.pattern + ")" }.joined(separator: "|")
            // Each outer capture indexes one rule. Patterns are constants owned by the renderer.
            expression = try! NSRegularExpression(pattern: pattern, options: language == .sql ? [.caseInsensitive] : [])
            inks = rules.map(\.ink)
        }
    }

    private static var lexers: [Language: Lexer] = [:]

    static func highlight(_ text: NSMutableAttributedString, range: NSRange, language hint: String) {
        guard range.length > 0, let language = Language(hint) else { return }
        let lexer = lexers[language] ?? Lexer(language)
        lexers[language] = lexer
        // Match a standalone code block, so lookarounds and end anchors stop at its fence.
        let code = text.mutableString.substring(with: range)
        lexer.expression.enumerateMatches(in: code, range: NSRange(location: 0, length: range.length)) { match, _, _ in
            guard let match else { return }
            for (index, ink) in lexer.inks.enumerated() where match.range(at: index + 1).location != NSNotFound {
                let token = NSRange(location: range.location + match.range.location, length: match.range.length)
                text.addAttribute(.foregroundColor, value: Ink.colors[ink]!, range: token)
                break
            }
        }
    }
}
