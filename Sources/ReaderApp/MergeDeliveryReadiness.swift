#if !APP_STORE
    import Foundation

    enum MergeRestriction: String, Sendable {
        case fork, readOnly, protectedBranch, unverified, queue, gitOperation, closed, stale, noConflict
    }

    /// Keep a PR's identity separate from its two moving revisions. Git branch
    /// names are byte strings even when two spellings compare equal in Swift.
    struct MergePin: Codable, Equatable, Sendable {
        let host: String
        let repository: String
        let repositoryID: String
        let headRepositoryID: String?
        let requestID: String
        let number: Int
        let branch: String
        let targetBranch: String
        let head: String
        let target: String
        let login: String
        let account: Int
        let permission: String?
        let autoMergeMethod: String?
        let queueEnabled: Bool
        let queued: Bool

        var email: String { GitHubReviewClient.CommitAuthor(login: login, id: account).email }

        func sameDestination(as other: Self) -> Bool {
            host == "github.com" && host == other.host && repository == other.repository
                && repositoryID == other.repositoryID && headRepositoryID == other.headRepositoryID
                && requestID == other.requestID && number == other.number
                && branch.utf8.elementsEqual(other.branch.utf8)
                && targetBranch.utf8.elementsEqual(other.targetBranch.utf8)
                && login == other.login && account == other.account
        }

        func matches(_ pull: GitHubReviewClient.Pull) -> Bool {
            pull.belongs(to: repository) && pull.number == number
                && pull.head.ref.utf8.elementsEqual(branch.utf8) && pull.base.ref.utf8.elementsEqual(targetBranch.utf8)
                && pull.head.sha == head && pull.base.sha == target
        }
    }

    struct MergeReadiness: Sendable {
        let pin: MergePin
        /// GitHub can update the underlying branch before the PR catches up.
        let sourceTip: String?
        let mergeable: Bool?
        let state: String
        let checks: String?
        let review: String?
        let restriction: MergeRestriction?
        let checkedAt: Date

        var login: String { pin.login }
        var email: String { pin.email }
        var autoMerge: Bool? { pin.autoMergeMethod != nil }
        var queued: Bool? { pin.queued }
        var queueEnabled: Bool? { pin.queueEnabled }
        var allowed: Bool { restriction == nil }
    }

    extension GitHubReviewClient {
        private struct MergeDetails: Decodable {
            struct Account: Decodable {
                let login: String
                let databaseId: Int
            }
            struct Repository: Decodable {
                struct Branch: Decodable { let name: String }
                let id: String
                let nameWithOwner: String
                let isArchived: Bool
                let viewerPermission: String?
                let defaultBranchRef: Branch?
                let pullRequest: Request
            }
            struct Request: Decodable {
                struct Author: Decodable {
                    let login: String
                    // A deleted author or a non-user actor is not evidence
                    // of ownership by the active GitHub account.
                    let databaseId: Int?
                }
                struct Source: Decodable {
                    let id: String
                    let nameWithOwner: String
                }
                struct Head: Decodable {
                    struct Commit: Decodable {
                        struct Checks: Decodable { let state: String }
                        let oid: String
                        let statusCheckRollup: Checks?
                    }
                    let target: Commit
                }
                // A missing field must fail decoding. Only explicit null means off.
                struct AutoMerge: Decodable {
                    let method: String?
                    init(from decoder: Decoder) throws {
                        struct Setting: Decodable { let mergeMethod: String }
                        let value = try decoder.singleValueContainer()
                        method = value.decodeNil() ? nil : try value.decode(Setting.self).mergeMethod
                    }
                }
                let id: String
                let number: Int
                let state: String
                let author: Author?
                let headRepository: Source?
                let headRef: Head?
                let headRefName: String
                let headRefOid: String
                let baseRefName: String
                let baseRefOid: String
                let mergeable: String
                let mergeStateStatus: String
                let reviewDecision: String?
                let autoMergeRequest: AutoMerge
                let isInMergeQueue: Bool
                let isMergeQueueEnabled: Bool
            }
            let viewer: Account
            let repository: Repository
        }

        /// One account-bound detail read for the normal report. Do not query
        /// write policy, or inspect a local index, on a clean comparison.
        func mergeReadiness(repository: String, number: Int, expected: Pull?) throws -> MergeReadiness {
            guard number > 0, try origin().lowercased() == repository.lowercased(),
                Self.repository("https://github.com/" + repository + ".git") == repository
            else { throw GitHubReviewError.stale }
            let parts = repository.components(separatedBy: "/")
            let query = """
                query($owner:String!, $name:String!, $number:Int!) {
                  viewer { login databaseId }
                  repository(owner:$owner, name:$name) {
                    id nameWithOwner isArchived viewerPermission defaultBranchRef { name }
                    pullRequest(number:$number) {
                      id number state headRefName headRefOid baseRefName baseRefOid
                      author { login ... on User { databaseId } }
                      headRepository { id nameWithOwner }
                      headRef { target { oid ... on Commit { statusCheckRollup { state } } } }
                      mergeable mergeStateStatus reviewDecision
                      autoMergeRequest { mergeMethod } isInMergeQueue isMergeQueueEnabled
                    }
                  }
                }
                """
            let data: MergeDetails
            do {
                data = try graph(query, variables: ["owner": parts[0], "name": parts[1], "number": number])
            } catch {
                try Task.checkCancellation()
                throw GitHubReviewError.cannotRead
            }
            let repo = data.repository
            let pr = repo.pullRequest
            let owner = data.viewer
            guard pr.number == number, repo.nameWithOwner.lowercased() == repository.lowercased(),
                !repo.id.isEmpty, !pr.id.isEmpty, owner.databaseId > 0,
                owner.login.range(of: #"\A[a-zA-Z0-9_-]+\z"#, options: .regularExpression) != nil,
                [pr.headRefOid, pr.baseRefOid].allSatisfy(GitInspection.isCommitID)
            else { throw GitHubReviewError.stale }
            let pin = MergePin(
                host: "github.com", repository: repo.nameWithOwner, repositoryID: repo.id,
                headRepositoryID: pr.headRepository?.id, requestID: pr.id, number: number,
                branch: pr.headRefName, targetBranch: pr.baseRefName, head: pr.headRefOid, target: pr.baseRefOid,
                login: owner.login, account: owner.databaseId, permission: repo.viewerPermission,
                autoMergeMethod: pr.autoMergeRequest.method, queueEnabled: pr.isMergeQueueEnabled,
                queued: pr.isInMergeQueue)
            let mergeable: Bool?
            switch pr.mergeable {
            case "MERGEABLE": mergeable = true
            case "CONFLICTING": mergeable = false
            default: mergeable = nil
            }

            func restriction() throws -> MergeRestriction? {
                guard let expected else { return .unverified }  // Status read after sending.
                guard pr.state == "OPEN", expected.state == "open" else { return .closed }
                guard pin.matches(expected) else { return .stale }
                guard let source = pr.headRepository, source.id == repo.id,
                    source.nameWithOwner.lowercased() == repository.lowercased(),
                    expected.supportsCheckout(in: repository)
                else { return .fork }
                guard pr.headRef?.target.oid == pin.head else { return .stale }
                guard let mergeable else { return .unverified }
                guard !mergeable else { return .noConflict }
                guard !pin.queued else { return .queue }
                guard let permission = repo.viewerPermission, let defaultBranch = repo.defaultBranchRef?.name,
                    !defaultBranch.isEmpty, ["DIRTY", "BLOCKED", "DRAFT"].contains(pr.mergeStateStatus),
                    pin.autoMergeMethod.map({ ["MERGE", "REBASE", "SQUASH"].contains($0) }) != false
                else { return .unverified }
                // Ordinary collaborators can review someone else's wording
                // without taking over their PR. Check author identity again
                // for both the first transmission and a receipt retry.
                let maintainer = permission == "ADMIN" || permission == "MAINTAIN"
                let author =
                    permission == "WRITE" && pr.author?.databaseId == owner.databaseId
                    && pr.author?.login.lowercased() == owner.login.lowercased()
                guard !repo.isArchived, maintainer || author else { return .readOnly }
                guard pin.branch.lowercased() != defaultBranch.lowercased(),
                    pin.branch.lowercased() != pin.targetBranch.lowercased()
                else { return .protectedBranch }
                do {
                    try PullCheckoutGit(root: root).checkNames(expected)
                    try checkMergeCheckout()
                } catch {
                    try Task.checkCancellation()
                    return .gitOperation
                }
                return try mergePolicy(pin)
            }

            let reason = try restriction()
            try Task.checkCancellation()
            return MergeReadiness(
                pin: pin, sourceTip: pr.headRef?.target.oid, mergeable: mergeable, state: pr.mergeStateStatus,
                checks: pr.headRef?.target.oid == pin.head ? pr.headRef?.target.statusCheckRollup?.state : nil,
                review: pr.reviewDecision, restriction: reason, checkedAt: Date())
        }

        func checkMergeCheckout() throws {
            let directory = try PullUpdateGit(root: root).metadata(additionalHooks: ["pre-merge-commit"])
            guard !FileManager.default.fileExists(atPath: directory.appendingPathComponent("index.lock").path) else {
                throw PullUpdateError.unsafeCheckout
            }
        }

        /// Refuse both classic protection and active rules, including inherited
        /// organization rules. Never infer permission from a 404 or a bypass role.
        private func mergePolicy(_ pin: MergePin) throws -> MergeRestriction? {
            struct Branch: Decodable {
                struct Commit: Decodable { let sha: String }
                let name: String
                let commit: Commit
                let protected: Bool
            }
            struct Rule: Decodable { let type: String }
            guard let path = pin.branch.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
                return .unverified
            }
            do {
                let prefix = "repos/" + pin.repository
                let branch: Branch = try read(prefix + "/branches/" + path)
                guard branch.name.utf8.elementsEqual(pin.branch.utf8), branch.commit.sha == pin.head else {
                    return .stale
                }
                guard !branch.protected else { return .protectedBranch }
                let rules: [Rule] = try read(prefix + "/rules/branches/" + path + "?per_page=1")
                return rules.isEmpty ? nil : .protectedBranch
            } catch {
                try Task.checkCancellation()
                return .unverified
            }
        }
    }
#endif
