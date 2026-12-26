import Foundation

enum GitHubReviewError: String, Error {
    case missingCLI, signIn, noOrigin, unsupportedOrigin, noCommit, noPull, missingRevisions, stale, pending,
        cannotRead, missingGit, offline, insufficientAccess, rateLimited, notFound,
        tooLarge, uncertain, checkpoint, rejected

    var message: String { gitHubReviewString(rawValue) }

    /// Only for a read or a failed check before sending. An unconfirmed write
    /// always has its own recovery path.
    static func retryableReadMessage(_ error: Error) -> String? {
        guard let failure = error as? Self,
            [.offline, .rateLimited, .cannotRead, .signIn, .insufficientAccess].contains(failure)
        else { return nil }
        return failure.message
    }

    func message(for number: Int?) -> String {
        guard self == .missingRevisions, let number, number > 0 else { return message }
        return String(format: gitHubReviewString("fetchRevisions"), number)
    }
}

/// Run Git and authenticated GitHub operations off the UI actor.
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

            func matches(_ other: Branch) -> Bool {
                sha == other.sha && ref.utf8.elementsEqual(other.ref.utf8)
                    && repo?.name.lowercased() == other.repo?.name.lowercased()
            }
        }
        let number: Int
        let title: String
        let state: String
        let head: Branch
        let base: Branch
        struct Author: Decodable, Equatable { let login: String }
        var user: Author? = nil

        func belongs(to repository: String) -> Bool {
            number > 0 && base.repo?.name.lowercased() == repository.lowercased()
        }

        func matches(_ other: Pull) -> Bool {
            number == other.number && head.matches(other.head) && base.matches(other.base)
        }
    }

    struct Session {
        let repository: String
        let login: String
        let pulls: [Pull]
        // Only a PR explicitly opened in the reader may differ from the current checkout.
        let isPinned: Bool
    }

    private struct User: Decodable { let login: String }
    func signedInLogin() throws -> String {
        let user: User = try read("user")
        guard !user.login.isEmpty else { throw GitHubReviewError.signIn }
        return user.login
    }

    private struct Review: Decodable {
        enum CodingKeys: String, CodingKey {
            case state, user, id
            case commit = "commit_id"
        }
        let id: Int?
        let commit: String?
        let state: String
        let user: User?
    }

    enum Command {
        case git([String])
        case api(String, Data? = nil)
    }

    var creationAttempt: PullCreationAttempt?
    nonisolated let root: URL
    private let run: (Command) throws -> Data

    init(root: URL, run: ((Command) throws -> Data)? = nil) {
        self.root = root
        self.run = run ?? { try Self.execute($0, root: root) }
    }

    static func repository(_ remote: String) -> String? {
        let prefixes = [
            "git@github.com:", "ssh://git@github.com/", "ssh://git@github.com:22/",
            "ssh://git@ssh.github.com:443/", "https://github.com/", "https://github.com:443/",
        ]
        guard remote.utf8.count <= 8192, remote.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        let normalized = remote.lowercased()
        guard let prefix = prefixes.first(where: { normalized.hasPrefix($0) }) else { return nil }
        var name = String(remote.dropFirst(prefix.count))
        if name.hasSuffix("/") { name.removeLast() }
        if name.hasSuffix(".git") { name.removeLast(4) }
        guard name.range(of: #"\A[A-Za-z0-9_-]+/[A-Za-z0-9._-]+\z"#, options: .regularExpression) != nil,
            !name.hasSuffix("/.."), !name.hasSuffix("/.")
        else { return nil }
        return name
    }

    func origin() throws -> String {
        // --get returns only the last URL, which can differ from Git's fetch
        // destination. Multiple destinations aren't a single review target.
        let remote = try requiredGit(
            ["config", "--local", "--no-includes", "--get-all", "remote.origin.url"], missing: .noOrigin)
        guard let repository = Self.repository(remote) else { throw GitHubReviewError.unsupportedOrigin }
        return repository
    }

    func checkout() throws -> (repository: String, head: String) {
        let repository = try origin()
        let head = try requiredGit(["rev-parse", "--verify", "HEAD^{commit}"], missing: .noCommit)
        return (repository, head)
    }

    private func requiredGit(_ args: [String], missing: GitHubReviewError) throws -> String {
        do {
            let value = try git(args)
            guard !value.isEmpty else { throw missing }
            return value
        } catch is CancellationError {
            throw CancellationError()
        } catch GitInspectionError.unavailable {
            throw GitHubReviewError.missingGit
        } catch let reason as GitHubReviewError {
            throw reason
        } catch { throw missing }
    }

    func git(_ args: [String]) throws -> String {
        String(decoding: try run(.git(args)), as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    func read<T: Decodable>(_ path: String) throws -> T {
        try decodeRead(run(.api(path)))
    }

    // A malformed GET can be checked again. Keep write acknowledgements on
    // their separate, uncertain-delivery path.
    private func decodeRead<T: Decodable>(_ bytes: Data) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: bytes)
        } catch is DecodingError {
            throw GitHubReviewError.cannotRead
        }
    }

    func post(_ input: Data, to path: String) throws -> Data {
        try Task.checkCancellation()
        return try run(.api(path, input))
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
            let next: [T] = try decodeRead(bytes)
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
        let repository = try origin()
        if let preferred, !preferred.belongs(to: repository) {
            throw GitHubReviewError.stale
        }
        let login = try signedInLogin()
        if let preferred {
            // A known destination needs one lookup, even for repositories with thousands of open PRs.
            let target = try PullRequestTarget(input: String(preferred.number), repository: repository)
            let current = try pullRequest(target)
            guard current.state == "open", current.matches(preferred) else { throw GitHubReviewError.stale }
            try requireRevisions(current)
            return Session(repository: repository, login: login, pulls: [current], isPinned: true)
        }
        let checkout = try checkout()
        guard checkout.repository == repository else { throw GitHubReviewError.stale }
        let matches = try openPulls(in: repository).filter { $0.head.sha == checkout.head }
        guard !matches.isEmpty else { throw GitHubReviewError.noPull }
        return Session(repository: repository, login: login, pulls: matches, isPinned: false)
    }

    func openPulls(in repository: String) throws -> [Pull] {
        let pulls: [Pull] = try pages("repos/\(repository)/pulls?state=open")
        var seen = Set<Int>()
        return pulls.filter {
            $0.state == "open" && $0.belongs(to: repository) && seen.insert($0.number).inserted
        }
    }

    private func verify(_ pull: Pull, session: Session, checkPending: Bool) throws {
        guard pull.belongs(to: session.repository), session.pulls.contains(where: { $0.matches(pull) }) else {
            throw GitHubReviewError.stale
        }
        let endpoint = "repos/\(session.repository)/pulls/\(pull.number)"
        if checkPending {
            let reviews: [Review] = try pages(endpoint + "/reviews")
            if reviews.contains(where: { $0.state == "PENDING" && $0.user?.login == session.login }) {
                throw GitHubReviewError.pending
            }
        }
        let user: User = try read("user")
        guard user.login == session.login else { throw GitHubReviewError.stale }
        try verifyRevision(pull, repository: session.repository)
        if !session.isPinned, try git(["rev-parse", "--verify", "HEAD^{commit}"]) != pull.head.sha {
            throw GitHubReviewError.stale
        }
    }

    private func verifyRevision(_ pull: Pull, repository: String) throws {
        let latest: Pull = try read("repos/\(repository)/pulls/\(pull.number)")
        guard try origin() == repository, latest.state == "open", latest.matches(pull)
        else { throw GitHubReviewError.stale }
        try requireRevisions(pull)
    }

    func comparison(_ pull: Pull, session: Session) throws -> GitComparisonBranch {
        try verify(pull, session: session, checkPending: false)
        return try localBase(for: pull)
    }

    func comparePullRequest(_ target: PullRequestTarget, listed: Pull? = nil) throws -> (GitComparisonBranch, Pull) {
        guard try origin() == target.repository else { throw GitHubReviewError.stale }
        // A sidebar selection opens the precise pair the reader saw in GitHub's list.
        // Feedback and publishing independently revalidate the live PR before sending.
        if let listed {
            guard listed.belongs(to: target.repository), listed.number == target.number else {
                throw GitHubReviewError.stale
            }
            guard listed.state == "open" else { throw PullRequestWorkspaceError.closed }
            try requireRevisions(listed)
            return (try localBase(for: listed), listed)
        }
        let pull = try pullRequest(target)
        guard pull.state == "open" else { throw PullRequestWorkspaceError.closed }
        try verifyRevision(pull, repository: target.repository)
        return (try localBase(for: pull), pull)
    }

    func requireRevisions(_ pull: Pull) throws {
        let ids = [pull.base.sha, pull.head.sha]
        guard ids.allSatisfy(GitInspection.isCommitID), pull.base.sha.utf8.count == pull.head.sha.utf8.count
        else { throw GitHubReviewError.stale }
        for id in ids {
            let args = ["rev-parse", "--verify", "--quiet", "--end-of-options", "\(id)^{commit}"]
            guard try requiredGit(args, missing: .missingRevisions) == id else {
                throw GitHubReviewError.missingRevisions
            }
        }
    }

    private func localBase(for pull: Pull) throws -> GitComparisonBranch {
        let ref = "refs/remotes/origin/" + pull.base.ref
        guard (try? git(["check-ref-format", ref])) != nil else { throw GitHubReviewError.stale }
        return GitComparisonBranch(
            ref: ref, name: "origin/" + pull.base.ref, isRemote: true, pinnedCommit: pull.base.sha)
    }

    private func verifiedMergeBase(
        for pull: Pull, session: Session, drafts: [ReviewDraft], copies: GitHubCommentBatch? = nil
    ) throws -> String? {
        let base = try? git(["merge-base", "--", pull.base.sha, pull.head.sha])
        guard session.isPinned else { return base }
        // Never let an unmatched note from a different branch slip into the opt-in summary.
        guard let base,
            drafts.allSatisfy({ draft in
                // Explicit working-file copies may be unpinned. Inline placement
                // still needs a matching blob, path and diff in the preview.
                guard let source = draft.note.source else { return copies != nil }
                switch source.side {
                case "current":
                    if copies != nil, source.commit == nil, source.comparisonHead == nil { return true }
                    return source.commit == pull.head.sha
                        && (source.comparisonHead == nil || source.comparisonHead == pull.head.sha)
                case "previous":
                    return source.commit == base && source.comparisonHead == pull.head.sha
                default: return false
                }
            })
        else { throw GitHubReviewError.stale }
        return base
    }

    func preview(_ requests: [ReviewDraft], pull: Pull, session: Session, copies: GitHubCommentBatch? = nil) throws
        -> GitHubReviewPreview
    {
        // A selected batch is the complete scope, never an addition to folder feedback.
        guard copies == nil || requests.isEmpty else { throw GitHubReviewError.stale }
        let drafts = try copies?.prepare(root: root) ?? requests
        let files: [GitHubReviewPreview.File] = try pages("repos/\(session.repository)/pulls/\(pull.number)/files")
        try verify(pull, session: session, checkPending: true)
        let base = try verifiedMergeBase(for: pull, session: session, drafts: drafts, copies: copies)
        return GitHubReviewPreview(
            root: root, drafts: drafts, files: files, head: pull.head.sha,
            mergeBase: base, verbatim: copies != nil
        ) { revision, path in
            try? run(.git(["cat-file", "blob", revision + ":" + path]))
        }
    }

    @discardableResult
    func create(
        _ payload: GitHubReviewPreview.Payload, pull: Pull, session: Session, drafts: [ReviewDraft],
        copies: GitHubCommentBatch? = nil,
        willPost: @MainActor @Sendable () throws -> Void = {}
    ) async throws -> Int? {
        guard payload.commitID == pull.head.sha else { throw GitHubReviewError.stale }
        if session.isPinned { _ = try verifiedMergeBase(for: pull, session: session, drafts: drafts, copies: copies) }
        let input = try JSONEncoder().encode(payload)
        func validateSources() throws {
            do {
                if let copies { try copies.validate(drafts, root: root) } else { try ReviewDraft.validate(drafts) }
            } catch { throw GitHubReviewError.stale }
        }
        try validateSources()
        try Task.checkCancellation()
        let store = ReviewCheckpointStore(root: root)
        guard let checkpoint = try? store.capture(drafts) else { throw GitHubReviewError.checkpoint }
        // Capturing large documents and checking the remote can take time.
        // Another window may have edited, resolved or made a request private.
        do {
            try verify(pull, session: session, checkPending: true)
            try Task.checkCancellation()
            try await willPost()
            try validateSources()
            try Task.checkCancellation()
        } catch {
            try? store.delete(checkpoint)
            throw error
        }
        // Once the POST starts, an interrupted connection is ambiguous. Never retry automatically.
        let endpoint = "repos/\(session.repository)/pulls/\(pull.number)/reviews"
        let output: Data
        do {
            output = try post(input, to: endpoint)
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
            review.state == (payload.event == nil ? "PENDING" : "COMMENTED"), review.user?.login == session.login,
            review.commit == nil || review.commit == payload.commitID
        else { throw GitHubReviewError.uncertain }
        return review.id.flatMap { $0 > 0 ? $0 : nil }
    }

    #if !APP_STORE
        static func githubCLI() throws -> URL {
            guard case .installed(let cli) = ToolLocation.github() else { throw GitHubReviewError.missingCLI }
            return cli
        }
    #endif

    private static func execute(_ command: Command, root: URL) throws -> Data {
        #if APP_STORE
            throw GitHubReviewError.missingCLI
        #else
            try Task.checkCancellation()
            switch command {
            case .git(let args):
                let expected = root.standardizedFileURL.resolvingSymlinksInPath()
                guard GitInspection.root(containing: root)?.path == expected.path else { throw GitHubReviewError.stale }
                return try GitInspection().run(args, in: root)
            case .api(let path, let body):
                // Don't let the repository choose an executable, host, pager or credentials.
                let process = Process()
                process.environment = [
                    "PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(),
                    "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "NO_COLOR": "1", "LC_ALL": "C",
                ]
                process.currentDirectoryURL = URL(fileURLWithPath: "/")
                process.executableURL = try githubCLI()
                process.arguments =
                    ["api", "--hostname", "github.com", path, "--include"]
                    + (body == nil ? ["--method", "GET"] : ["--method", "POST", "--input", "-"])
                let data: Data
                do {
                    data = try GitInspection(timeout: .seconds(45), outputLimit: 16 * 1_024 * 1_024)
                        .runBounded(process, input: body, includeDiagnostics: body == nil)
                } catch {
                    // After launch even cancellation can race a successful POST.
                    if body != nil {
                        throw process.processIdentifier > 0 ? GitHubReviewError.uncertain : GitHubReviewError.rejected
                    }
                    if error is CancellationError { throw error }
                    if case GitInspectionError.unsupported = error { throw GitHubReviewError.tooLarge }
                    if case GitInspectionError.unavailable = error { throw GitHubReviewError.missingCLI }
                    throw GitHubReviewError.cannotRead
                }
                if body != nil { return try postResponse(data, exitStatus: process.terminationStatus) }
                return try getResponse(data, exitStatus: process.terminationStatus)
            }
        #endif
    }

    /// Read errors never include command output, response bodies or account details.
    /// Keep writes on the separate conservative path below, even for the same HTTP status.
    static func getResponse(_ data: Data, exitStatus: Int32) throws -> Data {
        if exitStatus == 4 { throw GitHubReviewError.signIn }
        let status = String(decoding: data.prefix(512).prefix { $0 != 10 }, as: UTF8.self)
            .split(whereSeparator: \.isWhitespace)
        guard status.count >= 2, status[0].hasPrefix("HTTP/"), let code = Int(status[1]) else {
            guard exitStatus != 0 else { throw GitHubReviewError.cannotRead }
            let text = String(decoding: data.prefix(4096), as: UTF8.self).lowercased()
            if text.contains("gh auth login") || text.contains("not logged in") {
                throw GitHubReviewError.signIn
            }
            if [
                "error connecting to", "network is unreachable", "no such host", "connection refused",
                "connection reset", "timed out", "i/o timeout", "context deadline exceeded",
            ].contains(where: text.contains) {
                throw GitHubReviewError.offline
            }
            throw GitHubReviewError.cannotRead
        }
        let end = data.range(of: Data("\r\n\r\n".utf8)) ?? data.range(of: Data("\n\n".utf8))
        switch code {
        case 200..<300:
            guard exitStatus == 0, let end else { throw GitHubReviewError.cannotRead }
            return data.subdata(in: end.upperBound..<data.endIndex)
        case 401: throw GitHubReviewError.signIn
        case 403:
            let headers = String(decoding: data.prefix(end?.lowerBound ?? 0), as: UTF8.self).lowercased()
            if headers.contains("x-ratelimit-remaining: 0") || headers.contains("retry-after:") {
                throw GitHubReviewError.rateLimited
            }
            throw GitHubReviewError.insufficientAccess
        case 404: throw GitHubReviewError.notFound
        case 429: throw GitHubReviewError.rateLimited
        case 502...504: throw GitHubReviewError.offline
        default: throw GitHubReviewError.cannotRead
        }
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
