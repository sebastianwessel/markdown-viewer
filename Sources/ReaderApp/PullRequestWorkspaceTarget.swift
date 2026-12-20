import Foundation

/// A destination built from the validated checkout, never from a pasted URL.
struct PullRequestTarget: Equatable {
    let repository: String
    let number: Int

    init(input: String, repository: String) throws {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.count <= 8_192 else { throw PullRequestWorkspaceError.invalid }
        // Resolve copied GitHub paths only against the checkout's verified repository.
        if value.hasPrefix("pull/") || value.hasPrefix("/pull/") {
            if value.hasPrefix("/") { value.removeFirst() }
            value = "https://github.com/\(repository)/\(value)"
        }
        let digits: String
        if let url = URLComponents(string: value), url.scheme != nil {
            guard url.scheme?.lowercased() == "https", url.host?.lowercased() == "github.com",
                url.port == nil, url.user == nil, url.password == nil
            else { throw PullRequestWorkspaceError.invalid }
            var parts = url.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
            if parts.last?.isEmpty == true { parts.removeLast() }
            guard (5...6).contains(parts.count), parts[0].isEmpty, parts[3] == "pull",
                parts.count == 5 || ["files", "commits", "checks", "changes"].contains(parts[5])
            else { throw PullRequestWorkspaceError.invalid }
            guard "\(parts[1])/\(parts[2])".lowercased() == repository.lowercased() else {
                throw PullRequestWorkspaceError.wrongRepository
            }
            digits = String(parts[4])
        } else {
            let parts = value.split(separator: "#", omittingEmptySubsequences: false)
            guard parts.count <= 2 else { throw PullRequestWorkspaceError.invalid }
            if parts.count == 2, !parts[0].isEmpty, parts[0].lowercased() != repository.lowercased() {
                throw PullRequestWorkspaceError.wrongRepository
            }
            digits = String(parts.last ?? "")
        }
        guard digits.utf8.allSatisfy({ (48...57).contains($0) }), let number = Int(digits), number > 0 else {
            throw PullRequestWorkspaceError.invalid
        }
        self.repository = repository
        self.number = number
    }

    var conversation: URL? { URL(string: "https://github.com/\(repository)/pull/\(number)") }
}

enum PullRequestWorkspaceError: String, Error, Equatable {
    case invalid, wrongRepository, detached, closed, browser, localMismatch, checkoutWriter
}

struct PullRequestCreation: Equatable {
    let repository: String
    let branch: String
    let url: URL
}

extension GitHubReviewClient {
    func preparePullRequest() throws -> PullRequestCreation {
        let checkout = try checkout()
        let prefix = "refs/heads/"
        guard let ref = try? git(["symbolic-ref", "-q", "HEAD"]), ref.hasPrefix(prefix),
            (try? git(["check-ref-format", ref])) != nil
        else { throw PullRequestWorkspaceError.detached }
        let branch = String(ref.dropFirst(prefix.count))
        let remotePrefix = "refs/remotes/origin/"
        var comparison = branch
        if let remote = try? git(["symbolic-ref", "-q", remotePrefix + "HEAD"]), remote.hasPrefix(remotePrefix),
            (try? git(["check-ref-format", remote])) != nil
        {
            let base = String(remote.dropFirst(remotePrefix.count))
            if base != branch { comparison = base + "..." + branch }
        }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")
        guard let path = comparison.addingPercentEncoding(withAllowedCharacters: allowed),
            let url = URL(string: "https://github.com/\(checkout.repository)/compare/\(path)?quick_pull=1")
        else { throw PullRequestWorkspaceError.invalid }
        return PullRequestCreation(repository: checkout.repository, branch: branch, url: url)
    }
}
