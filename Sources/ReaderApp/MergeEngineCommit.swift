#if !APP_STORE
    import Foundation

    extension ParallelGit {
        private func validate(login: String, email: String, summary: String) throws {
            guard login.utf8.count <= 256, email.utf8.count <= 320, summary.utf8.count <= 4096,
                login.range(of: #"\A[a-zA-Z0-9_-]+\z"#, options: .regularExpression) != nil,
                email.range(of: #"\A[a-zA-Z0-9._+-]+@[a-zA-Z0-9.-]+\z"#, options: .regularExpression) != nil,
                PullUpdatePreview.isValidSummary(summary),
                !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw Failure.unsupported }
        }

        func resolutionCommit(
            _ directory: URL, candidate: MergeCandidate, login: String, email: String, summary: String
        ) throws -> String {
            try validate(login: login, email: email, summary: summary)
            let commit = try id(
                directory, ["commit-tree", candidate.tree, "-p", candidate.head, "-p", candidate.target],
                input: Data((summary + "\n").utf8), author: (login, email))
            try verifyResolution(
                directory, commit: commit, tree: candidate.tree, head: candidate.head, target: candidate.target,
                login: login, email: email, summary: summary)
            return commit
        }

        /// This contract is deliberately separate from PullUpdateGit's
        /// single-parent verifier. Reject extra headers, parents or messages,
        /// including a canonically equivalent but byte-distinct summary.
        func verifyResolution(
            _ directory: URL, commit: String, tree: String, head: String, target: String,
            login: String, email: String, summary: String
        ) throws {
            try validate(login: login, email: email, summary: summary)
            guard [commit, tree, head, target].allSatisfy({ GitInspection.isCommitID($0) && $0.count == head.count }),
                Set([commit, head, target]).count == 3
            else { throw Failure.stale }
            let bytes = try scratch(directory, ["cat-file", "commit", commit]).0
            let lines = bytes.split(separator: 10, omittingEmptySubsequences: false)
            func identity(_ line: Data, title: String) -> Bool {
                let prefix = "\(title) \(login) <\(email)> ".utf8
                guard line.starts(with: prefix) else { return false }
                let date = String(decoding: line.dropFirst(prefix.count), as: UTF8.self)
                return date.range(of: #"\A[0-9]+ [+-][0-9]{4}\z"#, options: .regularExpression) != nil
            }
            guard lines.count == 8,
                lines[0].elementsEqual(("tree " + tree).utf8),
                lines[1].elementsEqual(("parent " + head).utf8),
                lines[2].elementsEqual(("parent " + target).utf8),
                identity(lines[3], title: "author"), identity(lines[4], title: "committer"),
                lines[5].isEmpty, lines[6].elementsEqual(summary.utf8), lines[7].isEmpty,
                try id(directory, ["hash-object", "-t", "commit", "--stdin"], input: bytes) == commit
            else { throw Failure.stale }
        }
    }

    extension MergeEngine {
        /// Recovery takes the exact approved pack and receipt. There is no
        /// commit-tree fallback when an object is missing or fails a check.
        func withRecoveredCommit<T>(
            _ pack: Data, commit: String, tree: String, head: String, target: String,
            login: String, email: String, summary: String, _ body: (URL) throws -> T
        ) throws -> T {
            guard pack.starts(with: "PACK".utf8), pack.count <= 32 * 1024 * 1024 else { throw Failure.unsupported }
            let git = ParallelGit(root: root)
            return try git.withRepository(commits: [head, target]) { directory in
                _ = try git.scratch(directory, ["index-pack", "--strict", "--stdin"], input: pack)
                try git.verifyResolution(
                    directory, commit: commit, tree: tree, head: head, target: target,
                    login: login, email: email, summary: summary)
                _ = try git.manifest(directory, tree)
                try Task.checkCancellation()
                return try body(directory)
            }
        }
    }
#endif
