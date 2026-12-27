import Foundation

@testable import ReaderApp

/// Records every Git process, so a test can notice one starting per file.
struct CountingGit {
    let git: GitInspection
    private let log: URL

    init(in root: URL) throws {
        let folder = root.appendingPathComponent(".git")
        log = folder.appendingPathComponent("launches")
        let wrapper = folder.appendingPathComponent("counting-git")
        try Data("#!/bin/sh\necho \"$*\" >> '\(log.path)'\nexec /usr/bin/git \"$@\"\n".utf8).write(to: wrapper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapper.path)
        git = GitInspection(executable: wrapper)
    }

    func launches(_ command: String = "") throws -> Int {
        try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
            .filter { command.isEmpty || $0.contains(command) }.count
    }
}
