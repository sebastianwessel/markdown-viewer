#if !APP_STORE
    import Darwin
    import Foundation
    import XCTest

    @testable import ReaderApp

    final class GitCommandLimitTests: XCTestCase {
        private func command(_ script: String, timeout: Duration = .seconds(5), limit: Int = 131_072) throws
            -> (GitInspection, URL)
        {
            let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(".git"),
                withIntermediateDirectories: true)
            addTeardownBlock { try? FileManager.default.removeItem(at: root) }
            let executable = root.appendingPathComponent("git-fixture")
            try Data(("#!/bin/sh\n" + script + "\n").utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
            return (GitInspection(executable: executable, timeout: timeout, outputLimit: limit), root)
        }

        private func childPID(_ root: URL) throws -> pid_t {
            let value = try String(contentsOf: root.appendingPathComponent("pid"), encoding: .utf8)
            guard let pid = pid_t(value.trimmingCharacters(in: .newlines)) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return pid
        }

        private func assertReaped(_ pid: pid_t) {
            XCTAssertGreaterThan(pid, 1)
            let result = Darwin.kill(pid, 0)
            let status = errno
            XCTAssertEqual(result, -1)
            XCTAssertEqual(status, ESRCH)
        }

        func testBoundedCommandPreservesInputAndRejectedResponseForCaller() throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", "/bin/cat; exit 1"]
            let input = Data(repeating: 0x61, count: 262_144)
            let result = try GitInspection().runBounded(process, input: input)
            XCTAssertEqual(result, input)
            XCTAssertEqual(process.terminationStatus, 1)
        }

        func testTimeoutStillAppliesWhenChildClosesOutputAndIgnoresTermination() throws {
            let (git, root) = try command(
                """
                trap '' TERM
                exec 1>&-
                echo $$ >pid
                exec /bin/sleep 12
                """, timeout: .milliseconds(500))
            let process = Process()
            process.currentDirectoryURL = root
            process.executableURL = root.appendingPathComponent("git-fixture")
            do {
                _ = try git.runBounded(process)
                XCTFail("Expected timeout")
            } catch GitInspectionError.failed {}
            // A natural exit followed by a late timeout error must fail.
            XCTAssertFalse(process.isRunning)
            XCTAssertEqual(process.terminationReason, .uncaughtSignal)
            XCTAssertEqual(process.terminationStatus, SIGKILL)
            assertReaped(try childPID(root))
        }

        func testCancellingWhileWaitingForTheFirstByteReapsTheChild() async throws {
            let (git, root) = try command(
                """
                trap '' TERM
                echo $$ >pid
                /bin/sleep 12
                echo yes >completed
                """, timeout: .seconds(30))
            let work = Task.detached { try await git.changes(in: root) }
            defer { work.cancel() }
            let deadline = ContinuousClock.now.advanced(by: .seconds(30))
            while (try? childPID(root)) == nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            let pid = try childPID(root)
            work.cancel()
            do {
                _ = try await work.value
                XCTFail("Expected cancellation")
            } catch is CancellationError {}
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("completed").path))
            assertReaped(pid)
        }

        func testAnExactLimitBlobIsIntactAndOneMoreByteRejectsTheWholeBlob() throws {
            for extra in [false, true] {
                let (git, root) = try command(
                    """
                    case "$*" in
                    *ls-tree*) printf '100644 blob abc123\\treadme.md\\0' ;;
                    *cat-file*)
                        echo $$ >pid
                        /bin/dd if=/dev/zero bs=32768 count=4
                        \(extra ? "printf x; exec /bin/sleep 12" : ":")
                        ;;
                    esac
                    """)
                do {
                    let blob = try git.reviewText(
                        path: "readme.md", commit: String(repeating: "a", count: 40), root: root)
                    XCTAssertFalse(extra)
                    XCTAssertEqual(blob?.utf8.count, 131_072)
                } catch GitInspectionError.unsupported {
                    XCTAssertTrue(extra)
                }
                assertReaped(try childPID(root))
            }
        }
    }
#endif
