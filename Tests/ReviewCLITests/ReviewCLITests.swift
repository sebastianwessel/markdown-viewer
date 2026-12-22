import ReviewTransport
import XCTest

@testable import ReviewCLI

final class ReviewCLITests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var document: URL { root.appendingPathComponent("Å file.MD") }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try Data("private".utf8).write(to: document)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testCommandAndPathValidation() throws {
        XCTAssertEqual(try Command(["mcp", "--root", root.path]), .mcp(root))
        XCTAssertEqual(try Command(["review", "--wait", document.path]), .review(document, 900))
        XCTAssertEqual(try Command(["review", "--wait", "--timeout", "60", document.path]), .review(document, 60))
        XCTAssertThrowsError(try Command(["review", "--wait", document.path, "--timeout", "0"]))
        XCTAssertThrowsError(try Command(["review", document.path]))
        XCTAssertThrowsError(try Command(["review", "--wait", "--file"]))
        XCTAssertThrowsError(try Command(["mcp", "--root", "/"]))
        XCTAssertThrowsError(try Command(["mcp", "--root", document.path]))
        XCTAssertTrue(Command.UsageError().localizedDescription.contains("review --wait"))
        XCTAssertEqual(try reviewDocument(document.lastPathComponent, root: root), document)
        let alias = root.appendingPathComponent("alias.md")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: document)
        try Data().write(to: root.appendingPathComponent("test.txt"))
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("dir.md"), withIntermediateDirectories: false)
        for path in [
            "", "missing.md", "alias.md", "dir.md", "test.txt", document.path, "../other.md", "x\0.md", ".git/info.md",
        ] {
            XCTAssertThrowsError(try reviewDocument(path, root: root), path)
        }
    }

    @MainActor
    func testBundleLocationsAndCLIStreams() async throws {
        let bundle = root.appendingPathComponent("build/Markdown Viewer.app", isDirectory: true)
        let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": "dev.sebastianwessel.MarkdownViewer"]
        try PropertyListEncoder().encode(info).write(to: contents.appendingPathComponent("Info.plist"))
        for path in [
            "build/Markdown Viewer.app/Contents/MacOS/md-viewer", ".build/out/Products/Debug/md-viewer",
            ".build/arm64-apple-macosx/release/md-viewer",
        ] {
            XCTAssertEqual(try ReviewClient.application(for: root.appendingPathComponent(path)).path, bundle.path)
        }

        let input = Pipe()
        input.fileHandleForWriting.write(Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}\n".utf8))
        try input.fileHandleForWriting.close()
        let output = Pipe()
        let errors = Pipe()
        let review = ["review", "--wait", document.path]
        for (command, code) in [
            (["--help"], 0), (["mcp", "--root", root.path], 0), (review, 0), (review, 2),
            (review, 124), (["unknown"], 1),
        ] {
            let status = await ReviewCLI.run(
                command, input: input.fileHandleForReading, output: output.fileHandleForWriting,
                errors: errors.fileHandleForWriting
            ) { _, _ in
                if code == 2 { throw ReviewFailure.cancelled }
                if code == 124 { throw ReviewFailure.timeout }
                return "selected"
            }
            XCTAssertEqual(status, Int32(code))
        }
        try output.fileHandleForWriting.close()
        try errors.fileHandleForWriting.close()
        let stdout = String(decoding: try output.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        let stderr = String(decoding: try errors.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        XCTAssertTrue(stdout.hasPrefix(Command.help))
        XCTAssertTrue(stdout.contains("\"result\":{}"))
        XCTAssertTrue(stdout.hasSuffix("selected\n"))
        XCTAssertFalse(stdout.contains("private"))
        XCTAssertTrue(stderr.contains("cancelled"))
        XCTAssertTrue(stderr.contains("timed out"))
    }

    @MainActor
    func testPrepareResponseProducesOnlyImportableJSON() async throws {
        let id = UUID().uuidString
        let output = Pipe()
        let status = await ReviewCLI.run(
            ["response", id, "question", "Do we update \"setup\" for v2?\n"], output: output.fileHandleForWriting
        ) { _, _ in
            XCTFail("Preparing a reply must not open the reader")
            return ""
        }
        try output.fileHandleForWriting.close()
        let data = try XCTUnwrap(output.fileHandleForReading.readToEnd())
        XCTAssertEqual(status, 0)
        XCTAssertEqual(
            try JSONDecoder().decode([String: String].self, from: data),
            [id: "Clarification requested\nDo we update \"setup\" for v2?"])
        XCTAssertThrowsError(try Command(["response", id, "resolve", "Close this"]))
        XCTAssertThrowsError(try Command(["response", "bad", "question", "Hello"]))
        XCTAssertThrowsError(try Command(["response", id, "evidence", "  "]))
        XCTAssertThrowsError(
            try ReviewResponse(id: id, kind: "question", text: String(repeating: "\"", count: 530_000)))
    }

    @MainActor
    func testResponseIDsAreScopedToSuccessfulHandoffsOnThisConnection() async throws {
        typealias Object = [String: Any]
        let id = UUID().uuidString
        let quoted = UUID().uuidString
        let markdown = """
            ## Question · README.md:2
            ID: \(id)

            > ## Change · private.md
            > ID: \(quoted)

            ID: \(quoted)
            """
        var responses = [Object]()
        func connection() -> MCPServer {
            MCPServer(root: root) { _, _ in
                markdown
            } output: { data in
                if let object = try? JSONSerialization.jsonObject(with: data) as? Object { responses.append(object) }
            }
        }
        func send(_ server: MCPServer, _ method: String, _ params: Object = [:]) throws {
            let message: Object = ["jsonrpc": "2.0", "id": 9, "method": method, "params": params]
            server.handle(try JSONSerialization.data(withJSONObject: message))
        }
        func prepare(_ server: MCPServer, _ key: String) throws -> Object {
            let args = ["id": key, "kind": "evidence", "text": "Verified setup in testInstall"]
            try send(server, "tools/call", ["name": "prepare_response", "arguments": args])
            return try XCTUnwrap(responses.last?["result"] as? Object)
        }
        let server = connection()
        try send(server, "initialize")
        try send(server, "tools/list")
        let tools = try XCTUnwrap((responses.last?["result"] as? Object)?["tools"] as? [Object])
        XCTAssertEqual(tools.compactMap { $0["name"] as? String }, ["request_review", "prepare_response"])
        XCTAssertEqual(try prepare(server, id)["isError"] as? Bool, true)
        let request: Object = ["name": "request_review", "arguments": ["path": document.lastPathComponent]]
        try send(server, "tools/call", request)
        let pending = try XCTUnwrap(server.waiting?.task)
        server.stop()
        await pending.value
        XCTAssertEqual(try prepare(server, id)["isError"] as? Bool, true)
        try send(server, "tools/call", request)
        await server.waiting?.task.value
        XCTAssertEqual(try prepare(server, quoted)["isError"] as? Bool, true)
        let result = try prepare(server, id)
        XCTAssertEqual(result["isError"] as? Bool, false)
        let json = try XCTUnwrap((result["content"] as? [Object])?.first?["text"] as? String)
        XCTAssertEqual(
            try JSONDecoder().decode([String: String].self, from: Data(json.utf8)),
            [id: "Evidence\nVerified setup in testInstall"])
        let another = connection()
        try send(another, "initialize")
        XCTAssertEqual(try prepare(another, id)["isError"] as? Bool, true)
        try send(server, "tools/call", ["name": "prepare_response", "arguments": ["path": "out.json"]])
        XCTAssertNotNil(responses.last?["error"])
    }

    @MainActor
    func testWaitAndCleanup() async throws {
        let text = String(repeating: "Test", count: 20_000)
        let answer = try await ReviewClient.wait(document, timeout: .seconds(3)) { url in
            let channel = try XCTUnwrap(ReviewChannel(accepting: url))
            try channel.reply(text)
            return { false }
        }
        XCTAssertEqual(answer, text)
        for terminated in [true, false] {
            var pending: URL?
            do {
                _ = try await ReviewClient.wait(document, timeout: .milliseconds(50)) { url in
                    pending = url
                    return { terminated }
                }
                XCTFail("Unexpected success")
            } catch {
                XCTAssertEqual(error as? ReviewFailure, terminated ? .unavailable : .timeout)
                XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(pending).path))
            }
        }
    }

    func testRejectsForeignOrStaleMarker() throws {
        let outside = root.appendingPathComponent(UUID().uuidString + ".mdreview")
        let unowned = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mdreview")
        try Data(document.path.utf8).write(to: unowned)
        defer { try? FileManager.default.removeItem(at: unowned) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unowned.path)
        XCTAssertNil(ReviewChannel(accepting: unowned))
        XCTAssertNil(ReviewChannel(accepting: outside))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unowned.path))
    }

    @MainActor
    func testOversizedMessageIsDrainedWithoutLosingTheFollowingRequest() async throws {
        var replies = [Data]()
        let replied = expectation(description: "Respond before stdin closes")
        let server = MCPServer(root: root) { _, _ in
            XCTFail("No review requested")
            return ""
        } output: {
            replies.append($0)
            if replies.count == 1 { replied.fulfill() }
        }
        let ping = #"{"jsonrpc":"2.0","id":"🦊","method":"ping"}"#
        let input = Pipe()
        let reading = Task { try await server.readMessages(from: input.fileHandleForReading, limit: ping.utf8.count) }
        try input.fileHandleForWriting.write(contentsOf: Data((ping + "\r\n").utf8))
        await fulfillment(of: [replied], timeout: 2)
        try input.fileHandleForWriting.write(contentsOf: Data((ping + ping + "\n" + ping).utf8))
        try input.fileHandleForWriting.close()
        try await reading.value
        let messages = try replies.map { try XCTUnwrap(JSONSerialization.jsonObject(with: $0) as? [String: Any]) }
        XCTAssertEqual(messages.compactMap { $0["id"] as? String }, ["🦊", "🦊"])
        XCTAssertEqual(messages.count, 3)
        XCTAssertEqual((messages[1]["error"] as? [String: Any])?["code"] as? Int, -32600)
    }

    @MainActor
    func testMCPRequestsAndCancellation() async throws {
        typealias Object = [String: Any]
        var outputs = [Object]()
        var opened = [URL]()
        let server = MCPServer(root: root) { document, timeout in
            opened.append(document)
            if timeout == 1 { throw ReviewFailure.timeout }
            return "selected"
        } output: { data in
            if let message = try? JSONSerialization.jsonObject(with: data) as? Object { outputs.append(message) }
        }
        func send(_ method: String, _ params: Object = [:], id: Int? = 1) throws {
            var message: Object = ["jsonrpc": "2.0", "method": method, "params": params]
            message["id"] = id
            server.handle(try JSONSerialization.data(withJSONObject: message))
        }
        func call(_ path: String, _ timeout: Int = 60) throws {
            try send("tools/call", ["name": "request_review", "arguments": ["path": path, "timeout": timeout]])
        }
        func result() throws -> Object {
            try XCTUnwrap(outputs.last?["result"] as? Object)
        }
        server.handle(Data("bad".utf8))
        server.handle(Data("[]".utf8))
        try send("tools/list")
        try send("initialize", ["protocolVersion": "2025-03-26"])
        XCTAssertEqual(try result()["protocolVersion"] as? String, "2025-03-26")
        try send("notifications/initialized", id: nil)
        try send("ping")
        try send("tools/list")
        XCTAssertEqual((try result()["tools"] as? [Object])?.first?["name"] as? String, "request_review")
        try send("tools/call", ["name": "read_notes"])
        try send("unknown")
        XCTAssertEqual(outputs.filter { $0["error"] != nil }.count, 5)
        try call("../x.md")
        XCTAssertEqual(try result()["isError"] as? Bool, true)
        XCTAssertTrue(opened.isEmpty)
        try call(document.lastPathComponent)
        try call(document.lastPathComponent)
        XCTAssertEqual(try result()["isError"] as? Bool, true)
        let count = outputs.count
        let task = try XCTUnwrap(server.waiting?.task)
        try send("notifications/cancelled", ["requestId": 1], id: nil)
        await task.value
        XCTAssertEqual(outputs.count, count)
        try call(document.lastPathComponent)
        await server.waiting?.task.value
        XCTAssertEqual(opened, [document])
        XCTAssertEqual(try result()["isError"] as? Bool, false)
        XCTAssertEqual((try result()["content"] as? [Object])?.first?["text"] as? String, "selected")
        try call(document.lastPathComponent, 1)
        await server.waiting?.task.value
        XCTAssertEqual(try result()["isError"] as? Bool, true)
    }
}
