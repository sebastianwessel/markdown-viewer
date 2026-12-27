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

    private static let names = ReaderHTML.hidden.union(ReaderHTML.blocks).sorted().joined(separator: "|")
    private static let tag = "<(/?)(\(names))(?![\\w:-])[^<>]*>?"
    private static let tags = try! NSRegularExpression(pattern: tag, options: .caseInsensitive)
    private static let tagsAndComments = try! NSRegularExpression(
        pattern: #"<!--[\s\S]*?(?:-->|\z)|"# + tag, options: .caseInsensitive)

    private var runs: [Run] = []
    /// Counts every tag examined while pairing, so a test can require linear work.
    private(set) var steps = 0

    init(_ parsed: AttributedString, source: String, lines: MarkdownSourceLines) {
        let all = NSRange(location: 0, length: source.utf16.count)
        guard Self.tags.firstMatch(in: source, range: all) != nil else { return }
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
                runs.append(
                    Run(
                        start: run.range.lowerBound, block: number, inline: kind.contains(.inlineHTML), tokens: tokens,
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

    static func tokens(in html: String) -> [Token] {
        let text = html as NSString
        func token(_ match: NSTextCheckingResult) -> Token {
            Token(
                name: text.substring(with: match.range(at: 2)).lowercased(), closing: match.range(at: 1).length > 0,
                range: match.range)
        }
        var found: [Token] = []
        for match in tagsAndComments.matches(in: html, range: NSRange(location: 0, length: text.length)) {
            if match.range(at: 2).location != NSNotFound {
                found.append(token(match))
            } else if !text.substring(with: match.range).hasSuffix("-->") {
                // A script can contain the start of a comment that never ends.
                found += tags.matches(in: html, range: match.range).map(token)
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
