import AppKit

/// Colors lexical tokens in the existing TextKit string without changing the source or its ranges.
@MainActor
package enum CodeHighlighter {
    /// Accept CommonMark info strings and the language class/line options
    /// used by Pandoc and documentation generators. Keep unknown names for
    /// the header, without guessing a grammar from the source.
    nonisolated package static func normalizedHint(_ hint: String) -> String? {
        var token = hint.drop(while: \.isWhitespace)
        if token.first == "{" { token = token.dropFirst().drop(while: \.isWhitespace) }
        var name = token.prefix { !$0.isWhitespace && !"{}[:,".contains($0) }.lowercased()
        if name.hasPrefix("."), name != ".env", !name.hasPrefix(".env.") { name.removeFirst() }
        let language = name.hasPrefix("language-") ? String(name.dropFirst("language-".count)) : name
        return language.isEmpty ? nil : language
    }

    enum Ink {
        case comment, keyword, string, number, field, function, type, addition, deletion

        static let colors: [Ink: NSColor] = [
            .comment: .readerColor(light: 0x526372, dark: 0xa4b2c2),
            .keyword: .readerColor(light: 0x903073, dark: 0xff9ec9),
            .string: .readerColor(light: 0x11613d, dark: 0x92dfa8),
            .number: .readerColor(light: 0x984000, dark: 0xffb47c),
            .field: .readerColor(light: 0x1157a7, dark: 0x8fcaff),
            .function: .readerColor(light: 0x6739b3, dark: 0xc6abff),
            .type: .readerColor(light: 0x006568, dark: 0x74dedb),
            .addition: .readerColor(light: 0x17603a, dark: 0x8adca7),
            .deletion: .readerColor(light: 0x9f2438, dark: 0xffa0a8),
        ]
    }

    private typealias Rule = (ink: Ink, pattern: String)

    private enum Language: Hashable {
        case swift, javascript, typescript, python, shell, json, yaml, sql, c, cpp, java, rust, go, markup
        case mermaid, diff, css, toml, ini, dockerfile, jsonc
        case csharp, objectiveC, kotlin, scala, dart, php, ruby, lua, r, powershell, graphql, hcl, scss

        init?(_ hint: String) {
            switch hint {
            case "mermaid": self = .mermaid
            case "swift": self = .swift
            case "js", "javascript", "jsx", "mjs", "cjs", "javascriptreact", "javascript-react", "js-react",
                "react", "node", "nodejs":
                self = .javascript
            case "ts", "typescript", "tsx", "mts", "cts", "typescriptreact", "typescript-react", "ts-react", "ts-node":
                self = .typescript
            case "python", "python3", "py", "py3": self = .python
            case "shell", "sh", "bash", "zsh", "console", "shell-session", "bash-session": self = .shell
            case "json", "jsonl", "ndjson": self = .json
            case "json5", "jsonc", "json-with-comments": self = .jsonc
            case "yaml", "yml": self = .yaml
            case "sql", "sqlite", "mysql", "pgsql", "postgres", "postgresql": self = .sql
            case "c", "h": self = .c
            case "c++", "cpp", "cxx", "cc", "hh", "hxx", "hpp": self = .cpp
            case "c#", "cs", "csharp": self = .csharp
            case "objective-c", "objc", "objectivec", "obj-c": self = .objectiveC
            case "kotlin", "kt", "kts": self = .kotlin
            case "scala", "sc": self = .scala
            case "dart": self = .dart
            case "php", "php8": self = .php
            case "ruby", "rb": self = .ruby
            case "lua", "luau": self = .lua
            case "r", "rscript": self = .r
            case "powershell", "pwsh", "ps1", "psm1": self = .powershell
            case "graphql", "gql": self = .graphql
            case "hcl", "terraform", "tf", "tfvars": self = .hcl
            case "java": self = .java
            case "rust", "rs": self = .rust
            case "go", "golang": self = .go
            case "html", "html5", "xml", "xhtml", "svg": self = .markup
            case "diff", "patch", "udiff": self = .diff
            case "css": self = .css
            case "scss": self = .scss
            case "toml": self = .toml
            case "ini", "cfg", "dosini": self = .ini
            case "dockerfile", "docker", "containerfile": self = .dockerfile
            default: return nil
            }
        }

        var keywords: String {
            switch self {
            case .swift:
                return
                    "actor any as associatedtype borrowing consuming async await break case catch class continue default defer deinit do else enum extension fallthrough fileprivate final for func guard if import in init inout internal is let mutating nonisolated open package private protocol public repeat rethrows return self Self some static struct subscript super switch throw throws try typealias var where while"
            case .javascript, .typescript:
                let js =
                    "as async await break case catch class const continue debugger default delete do else export extends finally for from function get if import in instanceof let new of return set static super switch this throw try typeof var void while yield"
                return self == .typescript
                    ? js
                        + " abstract accessor asserts constructor declare enum implements infer interface is keyof module namespace override private protected public readonly satisfies type unique using"
                    : js
            case .python:
                return
                    "and as assert async await break case class continue def del elif else except finally for from global if import in is lambda match nonlocal not or pass raise return try while with yield"
            case .shell:
                return
                    "break case continue do done elif else esac export fi for function if in local readonly return select then until while"
            case .sql:
                return
                    "alter and as asc begin between by case commit constraint create database default delete desc distinct drop else end exists from full group having in index inner insert into is join left like limit not on or order outer over partition primary references right rollback returning select set table then union unique update values when where with"
            case .c, .cpp, .objectiveC:
                let c =
                    "auto break case char const continue default do double else enum extern float for goto if inline int long register return short signed sizeof static struct switch typedef union unsigned void volatile while"
                return self == .cpp
                    ? c
                        + " bool catch class constexpr delete friend namespace new noexcept operator private protected public template this throw try typename using virtual"
                    : c
            case .csharp:
                return
                    "abstract as async await base bool break byte case catch char class const continue decimal default delegate do double else enum event explicit extern finally fixed float for foreach get if implicit in init int interface internal is lock long namespace new object operator out override params partial private protected public readonly record ref return sealed set short static string struct switch this throw try typeof uint ulong unsafe using var virtual void when where while yield"
            case .kotlin:
                return
                    "abstract actual as break by catch class companion const constructor continue data do else enum expect finally for fun if import in infix init inline interface internal is lateinit object open operator out override package private protected public reified return sealed suspend this throw try typealias val var when where while"
            case .scala:
                return
                    "abstract case catch class def do else end enum export extends final finally for given if implicit import inline lazy match new object opaque override package private protected return sealed super then this throw trait try type using val var while with yield"
            case .dart:
                return
                    "abstract as async await break case catch class const continue default do dynamic else enum export extends extension factory final finally for get if implements import in interface is late library mixin new on override part required return set static super switch this throw try typedef var void while with yield"
            case .php:
                return
                    "abstract as break case catch class const continue declare default do echo else elseif enum extends final finally fn for foreach function if implements include instanceof interface match namespace new private protected public readonly require require_once return static switch throw trait try use while yield"
            case .ruby:
                return
                    "alias and begin break case class def defined do else elsif end ensure for if in module next not or private protected public redo require require_relative rescue retry return self super then undef unless until when while yield"
            case .lua:
                return
                    "and break do else elseif end for function goto if in local not or repeat return then until while"
            case .r:
                return "break else for function if in next repeat return while"
            case .powershell:
                return
                    "begin break catch class continue data do dynamicparam else elseif end enum exit filter finally for foreach function if in param process return switch throw trap try until using while"
            case .graphql:
                return
                    "directive enum extend fragment implements input interface mutation on query scalar schema subscription type union"
            case .hcl:
                return "data dynamic for if in locals module output provider resource terraform variable"
            case .java:
                return
                    "abstract boolean break byte case catch char class const continue default do double else enum extends final finally float for if implements import instanceof int interface long new package private protected public return short static super switch synchronized this throw throws try void while"
            case .rust:
                return
                    "as async await break const continue crate dyn else enum extern fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait type unsafe use where while"
            case .go:
                return
                    "break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var"
            case .mermaid, .json, .jsonc, .yaml, .markup, .diff, .css, .scss, .toml, .ini, .dockerfile:
                return ""
            }
        }

        static let parameter = #"\$(?:\{[^{}\r\n]++\}|[A-Za-z_]\w*|[0-9@*#?$!-])"#

        var rules: [Rule] {
            // A colon inside a JSON string (for example https://) must never be treated as the key separator.
            let quoted = #""(?:\\[^\r\n]|[^"\\\r\n])*+"?"#
            let singleQuoted = #"'(?:\\[^\r\n]|[^'\\\r\n])*+'?"#
            switch self {
            case .mermaid:
                let commands =
                    #"\b(?:flowchart|graph|subgraph|end|direction|classDef|class|style|linkStyle|click|"#
                    + #"sequenceDiagram|participant|actor|as|activate|deactivate|loop|alt|else|opt|par|and|"#
                    + #"note|Note|over|stateDiagram(?:-v2)?|state|classDiagram|erDiagram|journey|gantt|"#
                    + #"pie|mindmap|timeline|gitGraph|title|section)\b"#
                return [
                    (.comment, #"%%[^\r\n]*"#), (.string, quoted),
                    (.keyword, commands),
                    (.type, #"\b(?:TB|TD|BT|LR|RL)\b"#),
                    (.field, #"(?:<<?)?(?:--+|==+|-\.+-)(?:>>?|[ox])?"#),
                    (.string, #"\|[^|\r\n]*\|"#),
                ]
            case .diff:
                return [
                    (
                        .comment,
                        #"(?m)^(?:(?:---|\+\+\+)[ \t]|diff |index |(?:new|deleted) file mode |rename (?:from|to) |\\ No newline)[^\r\n]*"#
                    ),
                    (.field, #"(?m)^@@[^\r\n]*"#),
                    (.addition, #"(?m)^\+[^\r\n]*"#),
                    (.deletion, #"(?m)^-[^\r\n]*"#),
                ]
            case .css, .scss:
                var styles: [Rule] = []
                if self == .scss {
                    styles.append((.comment, #"(?<!:)//[^\r\n]*"#))
                    styles.append((.field, #"\$[\w-]+"#))
                }
                return styles + [
                    (.comment, #"/\*[\s\S]*?(?:\*/|\z)"#),
                    (.string, quoted + "|" + singleQuoted),
                    (.number, #"#(?:[\da-fA-F]{8}|[\da-fA-F]{6}|[\da-fA-F]{3,4})(?![\w-])(?=[ \t]*(?:[;})!,]|\z))"#),
                    (.keyword, #"@[-\w]+|[.#][-\p{L}_][\w-]*|!important\b"#),
                    (.field, #"(?<![.#\w-])[-\p{L}_][\w-]*(?=[ \t]*:(?!:))"#),
                    (.number, #"(?<![\w-])-?(?:\d+(?:\.\d+)?|\.\d+)(?:%|[a-zA-Z]+)?"#),
                ]
            case .toml, .ini:
                let key = #"(?:[\w-]+|"[^"\r\n]*"|'[^'\r\n]*')"#
                let separator = self == .toml ? "=" : "[:=]"
                var rules: [Rule] = [
                    (.comment, self == .toml ? #"#[^\r\n]*"# : #"(?m)^[ \t]*[;#][^\r\n]*"#),
                    (.keyword, #"(?m)^[ \t]*\[\[?[^\r\n\]]+\]\]?"#),
                    (.field, #"(?m)^[ \t]*"# + key + #"(?:[ \t]*\.[ \t]*"# + key + #")*(?=[ \t]*"# + separator + ")"),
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
                    (
                        .keyword,
                        #"(?im)^[ \t]*(?:ADD|ARG|CMD|COPY|ENTRYPOINT|ENV|EXPOSE|FROM|HEALTHCHECK|LABEL|MAINTAINER|ONBUILD|RUN|SHELL|STOPSIGNAL|USER|VOLUME|WORKDIR)\b"#
                    ),
                    (.field, #"--[\w-]+(?==)|\$(?:\{[^}\r\n]+\}|[A-Za-z_]\w*)"#),
                    (.string, quoted + "|" + singleQuoted),
                    (.number, #"\b\d+\b"#),
                ]
            default: break
            }
            if self == .markup {
                return [
                    (.comment, #"<!--[\s\S]*?(?:-->|\z)"#),
                    (.keyword, #"</?[A-Za-z_:][\w.:-]*"#),
                    (.field, #"(?<![\w:.-])[\w:.-]+(?=\s*=)"#),
                    (.string, quoted + "|" + singleQuoted),
                ]
            }
            var result: [Rule] = []
            switch self {
            case .python, .yaml, .ruby, .graphql, .r: result.append((.comment, #"#[^\r\n]*"#))
            case .powershell: result.append((.comment, #"<#[\s\S]*?(?:#>|\z)|#[^\r\n]*"#))
            case .php, .hcl: result.append((.comment, #"#(?!\[)[^\r\n]*|//[^\r\n]*|/\*[\s\S]*?(?:\*/|\z)"#))
            case .lua:
                result.append((.comment, #"--(?:\[\[[\s\S]*?(?:\]\]|\z)|[^\r\n]*)"#))
                result.append((.string, #"\[\[[\s\S]*?(?:\]\]|\z)"#))
            case .shell: result.append((.comment, #"(?<![^\s;|&])#[^\r\n]*"#))
            case .sql: result.append((.comment, #"--[^\r\n]*|/\*[\s\S]*?(?:\*/|\z)"#))
            case .json: break
            default: result.append((.comment, #"//[^\r\n]*|/\*[\s\S]*?(?:\*/|\z)"#))
            }
            if self == .json || self == .jsonc || self == .yaml {
                result.append((.field, quoted + #"(?=[ \t]*:)"#))
            }
            if self == .jsonc {
                result.append((.field, singleQuoted + #"(?=[ \t]*:)"#))
                result.append((.field, #"\b[\p{L}_]\w*+(?=[ \t]*:)"#))
            }
            if self == .yaml {
                result.append((.field, #"(?m)^[ \t]*(?:-[ \t]+)?[\p{L}_][\w. -]*(?=:(?:\s|$))"#))
            }
            if [.javascript, .typescript].contains(self) {
                // Colors for JSX elements, custom attributes and quoted object keys. Match
                // the tag boundary so generic calls keep their own function/type colors.
                result.append((.type, #"(?<![\w$])</?[\p{L}_$][\w.$:-]*+(?=[\s/>])"#))
                result.append((.field, #"(?<!\S)[a-zA-Z_][\w]*+(?:-[\w-]++)(?=[ \t]*=)"#))
                result.append((.field, "(?:" + quoted + "|" + singleQuoted + #")(?=[ \t]*:)"#))
                if self == .typescript {
                    result.append(
                        (.type, #"(?<!\.)\b(?:any|bigint|boolean|never|number|object|string|symbol|unknown|void)\b"#))
                }
            }
            if [.python, .swift, .kotlin, .scala, .dart, .csharp, .graphql].contains(self) {
                result.append((.string, #"\"\"\"[\s\S]*?(?:\"\"\"|\z)"#))
            }
            if self == .python || self == .dart {
                result.append((.string, #"'''[\s\S]*?(?:'''|\z)"#))
            }
            if [.javascript, .typescript, .go, .shell].contains(self) {
                result.append((.string, #"`(?:\\[\s\S]|[^`\\])*`?"#))
            }
            if self == .sql {
                result.append((.string, #"'(?:''|[^'])*'?"#))
            }
            if self == .csharp {
                result.append((.string, #"@\"(?:\"\"|[^\"])*\"?"#))
            }
            if self == .powershell {
                result.append((.function, #"\b[a-z]+-[a-z][\w-]*"#))
                result.append((.type, #"(?<!\S)-[a-z][\w-]*"#))
            }
            result.append((.string, self == .json ? quoted : quoted + "|" + singleQuoted))
            if !keywords.isEmpty {
                result.append(
                    (.keyword, #"(?<!\.)\b(?:"# + keywords.replacingOccurrences(of: " ", with: "|") + #")\b"#))
            }
            let literals: String
            switch self {
            case .python: literals = "None|True|False"
            case .swift, .go, .ruby, .lua: literals = "nil|true|false"
            case .c, .cpp: literals = "NULL|nullptr|true|false"
            case .objectiveC: literals = "NULL|nil|YES|NO|true|false"
            case .r: literals = "NULL|TRUE|FALSE|NA|NaN|Inf"
            case .rust, .shell: literals = "true|false"
            case .javascript, .typescript: literals = "null|true|false|undefined|NaN|Infinity"
            default: literals = "null|true|false"
            }
            result.append(
                (
                    .number,
                    #"\b(?:"# + literals
                        + #"|0[xX][\da-fA-F_]+|0[bB][01_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?)\b"#
                ))
            result.append(contentsOf: identifierRules)
            return result
        }

        // Match whole identifiers before checking their immediate context.
        // Leave ordinary references and delimiters in the body ink.
        private var identifierRules: [Rule] {
            let name = #"\b[\p{L}_]\w*+"#
            switch self {
            case .shell:
                return [
                    (.field, Self.parameter),
                    (.field, name + #"(?==)"#),
                    (.type, #"(?<!\S)--?[a-zA-Z][\w-]*"#),
                    (.function, #"(?m)(?:^|(?<=[|;&(]))[ \t]*(?:\$[ \t]+)?[A-Za-z_./][\w./-]*+(?=[ \t;|&)]|$)"#),
                    (
                        .function,
                        #"(?<!\S)(?:cd|echo|printf|read|source|test|exec|exit|eval|set|unset|curl|git|npm|pnpm|yarn|bun|python3?|node|docker)\b"#
                    ),
                ]
            case .sql:
                return [(.function, name + #"(?=[ \t]*\()"#)]
            case .powershell:
                return [(.field, Self.parameter), (.type, #"\[[\w.]+\]"#)]
            case .javascript, .typescript, .swift, .python, .c, .cpp, .java, .go, .rust, .csharp, .objectiveC,
                .kotlin, .scala, .dart, .php, .ruby, .lua, .r, .graphql, .hcl:
                var rules: [Rule] = []
                if [.swift, .python, .java, .typescript, .kotlin, .scala, .objectiveC, .graphql, .dart].contains(self) {
                    rules.append((.keyword, #"@[\p{L}_][\w.]*"#))
                }
                if [.c, .cpp, .objectiveC, .csharp].contains(self) {
                    rules.append((.keyword, #"(?m)^[ \t]*#[ \t]*\w+"#))
                }
                if self == .php || self == .graphql { rules.append((.field, #"\$[a-zA-Z_]\w*"#)) }
                if self == .ruby {
                    rules.append((.field, #"@@?[\p{L}_]\w*|(?<!:):[\p{L}_]\w*"#))
                    rules.append((.function, #"\b(?:puts|print|warn|raise|attr_reader|attr_writer|attr_accessor)\b"#))
                }
                if self == .r { rules.append((.keyword, #"<-|->|%>%|\|>"#)) }
                if self == .javascript || self == .typescript {
                    rules.append((.type, #"\b(?:console|document|window|globalThis|process|module|exports)\b"#))
                    rules.append(
                        (
                            .function,
                            #"\b[a-zA-Z_$][\w$]*+(?=[ \t]*=[ \t]*(?:async[ \t]+)?(?:function\b|\([^()\r\n]{0,120}\)[ \t]*=>))"#
                        ))
                }
                if self == .python {
                    rules.append((.type, #"\b(?:str|int|float|bool|bytes|tuple|dict|set|list|object)\b"#))
                }
                rules.append((.type, #"\b\p{Lu}\w*+"#))
                if [
                    .javascript, .typescript, .swift, .python, .kotlin, .scala, .dart, .csharp, .graphql, .hcl, .ruby,
                    .lua, .r,
                ].contains(self) {
                    rules.append((.field, name + #"(?=[ \t]*(?:\??:(?!:)|=(?![=>])))"#))
                }
                // Bound generic lookahead so a '<' comparison can't scan the rest of the block.
                let generic = #"(?:<[\w., \t\[\]?|&]{1,120}>)?"#
                let suffix =
                    [Language.typescript, .swift, .cpp, .java, .kotlin, .dart, .csharp].contains(self) ? generic : ""
                rules.append((.function, name + #"(?="# + suffix + #"[ \t]*\()"#))
                if [.javascript, .typescript, .kotlin, .dart, .scala, .hcl, .csharp].contains(self) {
                    rules.append((.field, #"(?<=\.)[\p{L}_$][\w$]*+"#))
                }
                rules.append((.keyword, #"=>|->|\?\?"#))
                return rules
            default:
                return []
            }
        }
    }

    private struct Lexer {
        let expression: NSRegularExpression
        let inks: [Ink]
        let interpolation: (delimiter: unichar, expression: NSRegularExpression)?

        init(_ language: Language) {
            let rules = language.rules
            let pattern = rules.map { "(" + $0.pattern + ")" }.joined(separator: "|")
            // Each outer capture indexes one rule. Patterns are constants owned by the renderer.
            let insensitive = language == .sql || language == .powershell
            expression = try! NSRegularExpression(pattern: pattern, options: insensitive ? [.caseInsensitive] : [])
            inks = rules.map(\.ink)

            // Interpolate only inside the language's matching string delimiter.
            // Escaped characters are consumed without a capture.
            let patternForValue: String
            let delimiter: unichar
            switch language {
            case .shell, .powershell, .kotlin, .dart, .php:
                delimiter = 34  // double quote
                patternForValue = Language.parameter
            case .ruby:
                delimiter = 34
                patternForValue = #"#\{[^{}\r\n]++\}"#
            case .javascript, .typescript:
                delimiter = 96  // backtick
                patternForValue = #"\$\{[^{}\r\n]++\}"#
            default:
                interpolation = nil
                return
            }
            interpolation = (delimiter, try! NSRegularExpression(pattern: #"\\.|("# + patternForValue + ")"))
        }
    }

    private static var lexers: [Language: Lexer] = [:]

    package static func highlight(_ text: NSMutableAttributedString, range: NSRange, language hint: String) {
        guard range.length > 0, let hint = normalizedHint(hint) else { return }
        if ["env", ".env", "dotenv", "shellenv"].contains(hint) || hint.hasPrefix(".env.") {
            DotEnvHighlighter.highlight(text, range: range)
            return
        }
        guard let language = Language(hint) else { return }
        let lexer = lexers[language] ?? Lexer(language)
        lexers[language] = lexer
        // Match a standalone code block, so lookarounds and end anchors stop at its fence.
        let code = text.mutableString.substring(with: range)
        let source = code as NSString
        lexer.expression.enumerateMatches(in: code, range: NSRange(location: 0, length: range.length)) { match, _, _ in
            guard let match else { return }
            for (index, ink) in lexer.inks.enumerated() where match.range(at: index + 1).location != NSNotFound {
                let token = NSRange(location: range.location + match.range.location, length: match.range.length)
                text.addAttribute(.foregroundColor, value: Ink.colors[ink]!, range: token)
                if ink == .string, let interpolation = lexer.interpolation,
                    source.character(at: match.range.location) == interpolation.delimiter,
                    source.range(of: language == .ruby ? "#" : "$", options: .literal, range: match.range).location
                        != NSNotFound
                {
                    let literal = source.substring(with: match.range)
                    let local = NSRange(location: 0, length: match.range.length)
                    interpolation.expression.enumerateMatches(in: literal, range: local) { value, _, _ in
                        guard let part = value?.range(at: 1), part.location != NSNotFound else { return }
                        let valueRange = NSRange(location: token.location + part.location, length: part.length)
                        text.addAttribute(.foregroundColor, value: Ink.colors[.field]!, range: valueRange)
                    }
                }
                break
            }
        }
    }
}
