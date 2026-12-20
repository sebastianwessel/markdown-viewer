import Foundation

enum GitHubReviewError: String, Error {
    case missingCLI, signIn, noOrigin, noPull, missingBase, stale, pending, cannotRead, tooLarge, uncertain, checkpoint,
        rejected

    var message: String { gitHubReviewString(rawValue) }
}

/// Run read-only Git commands and authenticated GitHub API calls off the UI actor.
actor GitHubReviewClient {
    struct Pull: Decodable, Equatable {
        struct Branch: Decodable, Equatable {
            let ref: String
            let sha: String
            // A fork can disappear. Only the base repository owns the PR number.
            struct Repository: Decodable, Equatable {
                enum CodingKeys: String, CodingKey { case name = "full_name" }
                let name: String
            }
            let repo: Repository?
        }
        let number: Int
        let title: String
        let state: String
        let head: Branch
        let base: Branch

        func belongs(to repository: String) -> Bool {
            number > 0 && base.repo?.name.lowercased() == repository.lowercased()
        }

        func matches(_ other: Pull) -> Bool {
            number == other.number && head == other.head && base == other.base
        }
    }

    struct Session {
        let repository: String
        let login: String
        let pulls: [Pull]
    }

    private struct User: Decodable { let login: String }
    private struct Review: Decodable {
        let state: String
        let user: User?
    }

    enum Command {
        case git([String])
        case api(String, Data? = nil)
    }

    private let root: URL
    private let run: (Command) throws -> Data

    init(root: URL, run: ((Command) throws -> Data)? = nil) {
        self.root = root
        self.run = run ?? { try Self.execute($0, root: root) }
    }

    static func repository(_ remote: String) -> String? {
        let prefixes = ["git@github.com:", "ssh://git@github.com/", "https://github.com/"]
        guard let prefix = prefixes.first(where: { remote.hasPrefix($0) }) else { return nil }
        var name = String(remote.dropFirst(prefix.count))
        if name.hasSuffix("/") { name.removeLast() }
        if name.hasSuffix(".git") { name.removeLast(4) }
        guard name.range(of: #"\A[A-Za-z0-9_-]+/[A-Za-z0-9._-]+\z"#, options: .regularExpression) != nil,
            !name.hasSuffix("/.."), !name.hasSuffix("/.")
        else { return nil }
        return name
    }

    func checkout() throws -> (repository: String, head: String) {
        guard let remote = try? git(["config", "--local", "--no-includes", "--get", "remote.origin.url"]),
            let repository = Self.repository(remote),
            let head = try? git(["rev-parse", "--verify", "HEAD^{commit}"])
        else { throw GitHubReviewError.noOrigin }
        return (repository, head)
    }

    func git(_ args: [String]) throws -> String {
        String(decoding: try run(.git(args)), as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    func read<T: Decodable>(_ path: String) throws -> T {
        try JSONDecoder().decode(T.self, from: run(.api(path)))
    }

    func pages<T: Decodable>(_ path: String) throws -> [T] {
        var items = [T]()
        let separator = path.contains("?") ? "&" : "?"
        // Never silently truncate a pending-review check or a list of changed files.
        var remaining = 32 * 1_024 * 1_024
        for page in 1...100 {
            try Task.checkCancellation()
            let bytes = try run(.api("\(path)\(separator)per_page=100&page=\(page)"))
            remaining -= bytes.count
            guard remaining >= 0 else { throw GitHubReviewError.tooLarge }
            let next = try JSONDecoder().decode([T].self, from: bytes)
            items.append(contentsOf: next)
            if next.count < 100 { return items }
        }
        throw GitHubReviewError.tooLarge
    }

    func pullRequest(_ target: PullRequestTarget) throws -> Pull {
        let pull: Pull = try read("repos/\(target.repository)/pulls/\(target.number)")
        guard pull.number == target.number, pull.belongs(to: target.repository) else { throw GitHubReviewError.stale }
        return pull
    }

    func discover(preferred: Pull? = nil) throws -> Session {
        let checkout = try checkout()
        if let preferred, !preferred.belongs(to: checkout.repository) || preferred.head.sha != checkout.head {
            throw GitHubReviewError.stale
        }
        let user: User
        do { user = try read("user") } catch GitHubReviewError.missingCLI { throw GitHubReviewError.missingCLI } catch {
            throw GitHubReviewError.signIn
        }
        if let preferred {
            // A known destination needs one lookup, even for repositories with thousands of open PRs.
            let target = try PullRequestTarget(input: String(preferred.number), repository: checkout.repository)
            let current = try pullRequest(target)
            guard current.state == "open", current.matches(preferred) else { throw GitHubReviewError.stale }
            return Session(repository: checkout.repository, login: user.login, pulls: [current])
        }
        let pulls: [Pull] = try pages("repos/\(checkout.repository)/pulls?state=open")
        var seen = Set<Int>()
        let matches = pulls.filter {
            $0.state == "open" && $0.head.sha == checkout.head && $0.belongs(to: checkout.repository)
                && seen.insert($0.number).inserted
        }
        guard !matches.isEmpty else { throw GitHubReviewError.noPull }
        return Session(repository: checkout.repository, login: user.login, pulls: matches)
    }

    private func verify(_ pull: Pull, session: Session, checkPending: Bool) throws {
        guard pull.belongs(to: session.repository) else { throw GitHubReviewError.stale }
        let endpoint = "repos/\(session.repository)/pulls/\(pull.number)"
        if checkPending {
            let reviews: [Review] = try pages(endpoint + "/reviews")
            if reviews.contains(where: { $0.state == "PENDING" && $0.user?.login == session.login }) {
                throw GitHubReviewError.pending
            }
        }
        let user: User = try read("user")
        let latest: Pull = try read(endpoint)
        let current = try checkout()
        guard current.repository == session.repository, current.head == pull.head.sha,
            user.login == session.login, latest.state == "open", latest.matches(pull)
        else { throw GitHubReviewError.stale }
    }

    func comparison(_ pull: Pull, session: Session) throws -> GitComparisonBranch {
        try verify(pull, session: session, checkPending: false)
        let base = pull.base.ref
        for branch in [
            GitComparisonBranch(ref: "refs/remotes/origin/" + base, name: "origin/" + base, isRemote: true),
            GitComparisonBranch(ref: "refs/heads/" + base, name: base, isRemote: false),
        ] {
            guard (try? git(["check-ref-format", branch.ref])) != nil,
                (try? git(["rev-parse", "--verify", "--end-of-options", branch.ref])) == pull.base.sha,
                (try? git(["symbolic-ref", "-q", "HEAD"])) != branch.ref
            else { continue }
            return branch
        }
        throw GitHubReviewError.missingBase
    }

    func preview(_ drafts: [ReviewDraft], pull: Pull, session: Session) throws -> GitHubReviewPreview {
        let files: [GitHubReviewPreview.File] = try pages("repos/\(session.repository)/pulls/\(pull.number)/files")
        try verify(pull, session: session, checkPending: true)
        let base = try? git(["merge-base", "--", pull.base.sha, pull.head.sha])
        return GitHubReviewPreview(
            root: root, drafts: drafts, files: files, head: pull.head.sha,
            mergeBase: base
        ) { revision, path in
            try? run(.git(["cat-file", "blob", revision + ":" + path]))
        }
    }

    func create(_ payload: GitHubReviewPreview.Payload, pull: Pull, session: Session, drafts: [ReviewDraft]) throws {
        guard payload.commitID == pull.head.sha else { throw GitHubReviewError.stale }
        let input = try JSONEncoder().encode(payload)
        do { try ReviewDraft.validate(drafts) } catch { throw GitHubReviewError.stale }
        try Task.checkCancellation()
        let store = ReviewCheckpointStore(root: root)
        guard let checkpoint = try? store.capture(drafts) else { throw GitHubReviewError.checkpoint }
        // Capturing large documents and checking the remote can take time.
        // Another window may have edited, resolved or made a request private.
        do {
            try verify(pull, session: session, checkPending: true)
            do { try ReviewDraft.validate(drafts) } catch { throw GitHubReviewError.stale }
            try Task.checkCancellation()
        } catch {
            try? store.delete(checkpoint)
            throw error
        }
        // Once the POST starts, an interrupted connection is ambiguous. Never retry automatically.
        let endpoint = "repos/\(session.repository)/pulls/\(pull.number)/reviews"
        let output: Data
        do {
            output = try run(.api(endpoint, input))
        } catch {
            if error is CancellationError
                || [GitHubReviewError.rejected, .missingCLI].contains(error as? GitHubReviewError)
            {
                try? store.delete(checkpoint)
                throw error
            }
            throw GitHubReviewError.uncertain
        }
        guard let review = try? JSONDecoder().decode(Review.self, from: output),
            review.state == "PENDING", review.user?.login == session.login
        else { throw GitHubReviewError.uncertain }
    }

    private static func execute(_ command: Command, root: URL) throws -> Data {
        #if APP_STORE
            throw GitHubReviewError.missingCLI
        #else
            try Task.checkCancellation()
            switch command {
            case .git(let args):
                return try GitInspection().run(args, in: root)
            case .api(let path, let body):
                // Don't let the repository choose an executable, host, pager or credentials.
                let locations = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/opt/local/bin/gh"]
                guard let gh = locations.first(where: FileManager.default.isExecutableFile(atPath:)) else {
                    throw GitHubReviewError.missingCLI
                }
                let process = Process()
                process.environment = [
                    "PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(),
                    "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1",
                ]
                process.currentDirectoryURL = URL(fileURLWithPath: "/")
                process.executableURL = URL(fileURLWithPath: gh)
                process.arguments =
                    ["api", "--hostname", "github.com", path]
                    + (body == nil ? ["--method", "GET"] : ["--method", "POST", "--input", "-", "--include"])
                let data: Data
                do {
                    data = try GitInspection(timeout: .seconds(45), outputLimit: 16 * 1_024 * 1_024)
                        .runBounded(process, input: body)
                } catch {
                    // After launch even cancellation can race a successful POST.
                    if body != nil {
                        throw process.processIdentifier > 0 ? GitHubReviewError.uncertain : GitHubReviewError.rejected
                    }
                    if error is CancellationError { throw error }
                    if case GitInspectionError.unsupported = error { throw GitHubReviewError.tooLarge }
                    throw GitHubReviewError.cannotRead
                }
                if body != nil { return try postResponse(data, exitStatus: process.terminationStatus) }
                guard process.terminationStatus == 0 else { throw GitHubReviewError.cannotRead }
                return data
            }
        #endif
    }

    // gh api --include prints a status line and headers before the JSON.
    static func postResponse(_ data: Data, exitStatus: Int32) throws -> Data {
        let status = String(decoding: data.prefix { $0 != 10 }, as: UTF8.self).split(whereSeparator: \.isWhitespace)
        guard status.count >= 2, status[0].hasPrefix("HTTP/"), let code = Int(status[1]) else {
            throw GitHubReviewError.uncertain
        }
        if (400..<500).contains(code) { throw GitHubReviewError.rejected }
        guard exitStatus == 0, (200..<300).contains(code),
            let end = data.range(of: Data("\r\n\r\n".utf8)) ?? data.range(of: Data("\n\n".utf8))
        else { throw GitHubReviewError.uncertain }
        return data.subdata(in: end.upperBound..<data.endIndex)
    }
}
