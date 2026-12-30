import Foundation

/// The end of each paired tag in the HTML of one parsed document. Code examples and
/// comments never end an element, and prose such as `List<Object>` has no end.
/// The reader and the draft outline share this, so they hide the same text.
struct ReaderHTMLTags {
    struct Token {
        let name: String
        let closing: Bool
        let range: NSRange
        var hides: Bool { ReaderHTML.hidden.contains(name) }
    }

    /// A closing tag, by the start of its run and its index among the run's tokens.
    struct Position {
        let run: AttributedString.Index
        let token: Int
    }

    private struct Run {
        let start: AttributedString.Index
        let block: Int
        let inline: Bool
        let tokens: [Token]
        var ends: [Position?]
    }

    // Consume every tag before filtering by name. An attribute on an unrelated
    // element can contain what looks like the end of a hidden element.
    private static let tag = #"<(/?)([A-Za-z][\w:-]*+)(?:[^<>"']|"[^"]*"|'[^']*')*>"#
    private static let tags = try! NSRegularExpression(pattern: tag)
    static let tagsAndComments = try! NSRegularExpression(pattern: #"<!--[\s\S]*?(?:-->|\z)|"# + tag)

    private var runs: [Run] = []
    /// Counts every tag examined while pairing, so a test can require linear work.
    private(set) var steps = 0

    init(_ parsed: AttributedString, source: String, lines: MarkdownSourceLines) {
        guard source.contains("<") else { return }
        var number = 0
        for (intent, range) in parsed.runs[\.presentationIntent] {
            number += 1
            let isCode = MarkdownBlock(intent).code
            for run in parsed[range].runs {
                let kind = run.inlinePresentationIntent ?? []
                let isHTML = kind.contains(.inlineHTML) || kind.contains(.blockHTML)
                guard isHTML || isCode else { continue }
                var tokens = Self.tokens(in: String(parsed[run.range].characters))
                if isCode {
                    // A blank line in a script turns its indented rest into a code block.
                    guard let first = tokens.first(where: { $0.hides && $0.name != "object" }), first.closing,
                        let position = run.markdownSourcePosition,
                        let raw = MarkdownSourceLines.range(position, in: lines.rows),
                        !source[raw].hasPrefix("```"), !source[raw].hasPrefix("~~~")
                    else { continue }
                    tokens = [first]
                }
                guard !tokens.isEmpty else { continue }
                // Markdown treats a standalone opener followed by fallback text
                // on the same line as inline HTML. Allow it to span paragraphs,
                // but never pair an example in prose (List<Object>) this way.
                var inline = kind.contains(.inlineHTML)
                if inline, run.range.lowerBound == range.lowerBound, tokens.first?.hides == true,
                    case .paragraph = intent?.components.first?.kind
                {
                    inline = false
                }
                runs.append(
                    Run(
                        start: run.range.lowerBound, block: number, inline: inline, tokens: tokens,
                        ends: Array(repeating: nil, count: tokens.count)))
            }
        }
        pairObjects()
        pairOthers()
    }

    /// The end of each token in the run starting here. Closing and unclosed tags have none.
    func ends(at start: AttributedString.Index) -> [Position?] { index(of: start).map { runs[$0].ends } ?? [] }

    /// Follow hidden elements through a run without rendering it.
    func hidden(after start: AttributedString.Index, from hidden: Position?) -> Position? {
        guard let index = index(of: start) else { return hidden }
        var token = 0
        if let hidden {
            guard hidden.run == start else { return hidden }
            token = hidden.token + 1
        }
        while token < runs[index].tokens.count {
            if runs[index].tokens[token].hides, let end = runs[index].ends[token] {
                guard end.run == start else { return end }
                token = end.token
            }
            token += 1
        }
        return nil
    }

    static func tokens(in html: String, including extra: Set<String> = []) -> [Token] {
        let text = html as NSString
        var found: [Token] = []
        func append(_ match: NSTextCheckingResult) {
            let name = text.substring(with: match.range(at: 2)).lowercased()
            guard extra.contains(name) || ReaderHTML.hidden.contains(name) || ReaderHTML.blocks.contains(name) else {
                return
            }
            found.append(Token(name: name, closing: match.range(at: 1).length > 0, range: match.range))
        }
        for match in tagsAndComments.matches(in: html, range: NSRange(location: 0, length: text.length)) {
            if match.range(at: 2).location != NSNotFound {
                append(match)
            } else if !text.substring(with: match.range).hasSuffix("-->") {
                // A script can contain the start of a comment that never ends.
                tags.matches(in: html, range: match.range).forEach(append)
            }
        }
        return found
    }

    private func index(of start: AttributedString.Index) -> Int? {
        var low = 0
        var high = runs.count
        while low < high {
            let mid = low + (high - low) / 2
            if runs[mid].start < start { low = mid + 1 } else { high = mid }
        }
        return low < runs.count && runs[low].start == start ? low : nil
    }

    /// Objects nest, usually to provide a fallback.
    private mutating func pairObjects() {
        var openBlocks: [(run: Int, token: Int)] = []
        var openInline: [(run: Int, token: Int)] = []
        var block = 0
        for run in runs.indices {
            if runs[run].block != block {
                openInline = []
                block = runs[run].block
            }
            for (token, tag) in runs[run].tokens.enumerated() where tag.name == "object" {
                steps += 1
                if !tag.closing {
                    if runs[run].inline { openInline.append((run, token)) } else { openBlocks.append((run, token)) }
                } else if let open = openInline.popLast() ?? openBlocks.popLast() {
                    runs[open.run].ends[open.token] = Position(run: runs[run].start, token: token)
                }
            }
        }
    }

    /// Other elements end no later than the next closing tag of the same name.
    private mutating func pairOthers() {
        var next: [String: (position: Position, block: Int)] = [:]
        for run in runs.indices.reversed() {
            for (token, tag) in runs[run].tokens.enumerated().reversed() where tag.name != "object" {
                steps += 1
                if tag.closing {
                    next[tag.name] = (Position(run: runs[run].start, token: token), runs[run].block)
                } else if let end = next[tag.name], !runs[run].inline || end.block == runs[run].block {
                    runs[run].ends[token] = end.position
                }
            }
        }
    }
}
