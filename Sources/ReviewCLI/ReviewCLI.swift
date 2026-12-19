import AppKit
import ReviewTransport

enum Command: Equatable {
    case review(URL, Int)
    case mcp(URL)
    case response(ReviewResponse)

    static let help = """
        Usage: md-viewer review --wait [--timeout SECONDS] FILE.md
               md-viewer mcp --root DIRECTORY
               md-viewer response REQUEST_ID evidence|question TEXT

        Wait for feedback explicitly sent from Markdown Viewer. Timeout defaults to 900 seconds (1–86400).
        The stdio MCP server accepts project-relative Markdown paths below DIRECTORY.
        The response command prints JSON for Import Responses without saving or sending it.
        """

    struct UsageError: LocalizedError {
        var errorDescription: String? { Command.help }
    }

    init(_ arguments: [String]) throws {
        if arguments.count == 4, arguments.first == "response" {
            self = .response(try ReviewResponse(id: arguments[1], kind: arguments[2], text: arguments[3]))
            return
        }
        if arguments.count == 3, arguments.prefix(2) == ["mcp", "--root"], !arguments[2].isEmpty {
            let root = URL(fileURLWithPath: arguments[2], isDirectory: true).standardizedFileURL
                .resolvingSymlinksInPath()
            guard root.path != "/", !arguments[2].contains("\0"),
                let info = try? root.resourceValues(forKeys: [.isDirectoryKey, .volumeIsLocalKey]),
                info.isDirectory == true, info.volumeIsLocal == true
            else { throw ReviewFailure.document }
            self = .mcp(root)
            return
        }
        guard arguments.prefix(2) == ["review", "--wait"] else { throw UsageError() }
        var rest = Array(arguments.dropFirst(2))
        var timeout = 900
        if let index = rest.firstIndex(of: "--timeout") {
            guard rest.indices.contains(index + 1), let value = Int(rest[index + 1]), (1...86400).contains(value)
            else { throw UsageError() }
            timeout = value
            rest.removeSubrange(index...(index + 1))
        }
        guard rest.count == 1, !rest[0].hasPrefix("-") else { throw UsageError() }
        self = .review(try reviewDocument(rest[0]), timeout)
    }
}

@MainActor
enum ReviewClient {
    static func application(for executable: URL) throws -> URL {
        var directory = executable.resolvingSymlinksInPath().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let app = "Markdown Viewer.app"
        var candidates = [URL(fileURLWithPath: "/Applications/\(app)")]
        if directory.pathExtension == "app" { candidates.insert(directory, at: 0) }
        if directory.lastPathComponent == "out" { directory.deleteLastPathComponent() }
        if directory.lastPathComponent == ".build" {
            candidates.insert(directory.deletingLastPathComponent().appendingPathComponent("build/\(app)"), at: 0)
        }
        guard
            let appURL = candidates.first(where: {
                Bundle(url: $0)?.bundleIdentifier == "dev.sebastianwessel.MarkdownViewer"
            })
        else { throw ReviewFailure.unavailable }
        return appURL
    }

    static func request(_ document: URL, timeout: Int) async throws -> String {
        guard let executable = Bundle.main.executableURL else { throw ReviewFailure.unavailable }
        let app = try application(for: executable)
        return try await wait(document, timeout: .seconds(timeout)) { url in
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.addsToRecentItems = false
            let running = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: configuration)
            return { running.isTerminated }
        }
    }

    static func wait(
        _ document: URL, timeout: Duration, launch: (URL) async throws -> () -> Bool
    ) async throws -> String {
        let channel = try ReviewChannel(documentURL: document)
        let start = ContinuousClock.now
        let terminated = try await launch(channel.url)
        while start.duration(to: .now) < timeout {
            try Task.checkCancellation()
            if let feedback = try channel.receive() { return feedback }
            if terminated()
                || (start.duration(to: .now) > .seconds(30) && FileManager.default.fileExists(atPath: channel.url.path))
            {
                throw ReviewFailure.unavailable
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        throw ReviewFailure.timeout
    }
}

@main
@MainActor
struct ReviewCLI {
    static func main() async {
        exit(await run(Array(CommandLine.arguments.dropFirst()), request: ReviewClient.request))
    }

    static func run(
        _ arguments: [String], input: FileHandle = .standardInput, output: FileHandle = .standardOutput,
        errors: FileHandle = .standardError, request: @escaping (URL, Int) async throws -> String
    ) async -> Int32 {
        if arguments == ["--help"] {
            output.write(Data((Command.help + "\n").utf8))
            return 0
        }
        do {
            switch try Command(arguments) {
            case .response(let response):
                output.write(Data((response.json + "\n").utf8))
            case .review(let document, let timeout):
                let feedback = try await request(document, timeout)
                output.write(Data((feedback + "\n").utf8))
            case .mcp(let root):
                let server = MCPServer(root: root, request: request) { message in
                    output.write(message + Data([10]))
                }
                for try await line in input.bytes.lines {
                    server.handle(Data(line.utf8))
                }
                server.stop()
            }
            return 0
        } catch {
            errors.write(Data((error.localizedDescription + "\n").utf8))
            switch error {
            case ReviewFailure.cancelled: return 2
            case ReviewFailure.timeout: return 124
            default: return 1
            }
        }
    }
}
