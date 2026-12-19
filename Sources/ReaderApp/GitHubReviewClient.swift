import Foundation

enum GitHubReviewError: String, Error {
    case missingCLI, signIn, noOrigin, noPull, missingBase, stale, pending, cannotRead, uncertain, checkpoint, rejected

    var message: String { gitHubReviewString(rawValue) }
}

/// Run read-only Git commands and authenticated GitHub API calls off the UI actor.
actor GitHubReviewClient {
    struct Pull: Decodable, Equatable {
        struct Branch: Decodable, Equatable {
            let ref: String
            let sha: String
        }
        let number: Int
        let title: String
        let state: String
        let head: Branch
        let base: Branch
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
        var page = 1
        while true {
            try Task.checkCancellation()
            let next: [T] = try read("\(path)\(separator)per_page=100&page=\(page)")
            items.append(contentsOf: next)
            if next.count < 100 { return items }
            page += 1
        }
    }

    func discover() throws -> Session {
        let checkout = try checkout()
        let user: User
        do { user = try read("user") } catch GitHubReviewError.missingCLI { throw GitHubReviewError.missingCLI } catch {
            throw GitHubReviewError.signIn
        }
        let pulls: [Pull] = try pages("repos/\(checkout.repository)/pulls?state=open")
        let matches = pulls.filter { $0.state == "open" && $0.head.sha == checkout.head }
        guard !matches.isEmpty else { throw GitHubReviewError.noPull }
        return Session(repository: checkout.repository, login: user.login, pulls: matches)
    }

    private func verify(_ pull: Pull, session: Session, checkPending: Bool) throws {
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
            user.login == session.login, latest.state == "open", latest.number == pull.number,
            latest.head == pull.head, latest.base == pull.base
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
        let process = Process()
        process.environment = [
            "PATH": "/usr/bin:/bin", "GIT_TERMINAL_PROMPT": "0", "GIT_NO_LAZY_FETCH": "1",
            "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
            "HOME": NSHomeDirectory(), "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1",
        ]
        var input: Data?
        switch command {
        case .git(let args):
            process.currentDirectoryURL = root
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments =
                [
                    "--no-pager", "--no-optional-locks", "-c", "core.fsmonitor=false",
                    "-c", "core.hooksPath=/dev/null",
                ] + args
        case .api(let path, let body):
            // Don't let the repository choose an executable, host, pager or credentials.
            let locations = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/opt/local/bin/gh"]
            guard let gh = locations.first(where: FileManager.default.isExecutableFile(atPath:)) else {
                throw GitHubReviewError.missingCLI
            }
            process.currentDirectoryURL = URL(fileURLWithPath: "/")
            process.executableURL = URL(fileURLWithPath: gh)
            process.arguments =
                ["api", "--hostname", "github.com", path]
                + (body == nil ? ["--method", "GET"] : ["--method", "POST", "--input", "-", "--include"])
            input = body
        }
        let output = Pipe()
        let stdin = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        if input != nil { process.standardInput = stdin } else { process.standardInput = FileHandle.nullDevice }
        do { try process.run() } catch {
            throw input == nil ? GitHubReviewError.cannotRead : GitHubReviewError.rejected
        }
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 45, execute: timeout)
        defer { timeout.cancel() }
        if let input {
            let writer = stdin.fileHandleForWriting
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            DispatchQueue.global().async {
                try? writer.write(contentsOf: input)
                try? writer.close()
            }
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if input != nil { return try postResponse(data, exitStatus: process.terminationStatus) }
        guard process.terminationStatus == 0 else { throw GitHubReviewError.cannotRead }
        return data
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
