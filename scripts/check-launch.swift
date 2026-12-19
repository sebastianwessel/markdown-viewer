import AppKit
import CoreGraphics

// Run from the project root in a logged-in macOS desktop session after building the app.
let bundle = URL(fileURLWithPath: "build/Markdown Viewer.app", isDirectory: true)
let document = URL(fileURLWithPath: "Examples/Field-Notes.md")
let config = NSWorkspace.OpenConfiguration()
config.createsNewApplicationInstance = true
config.addsToRecentItems = false

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

guard CGSessionCopyCurrentDictionary() != nil else {
    fail("A logged-in macOS desktop with access to WindowServer is required for the packaged launch check.")
}
guard Bundle(url: bundle)?.executableURL != nil, FileManager.default.isReadableFile(atPath: document.path) else {
    fail("Build Markdown Viewer and run this check from the project root.")
}

let runningBeforeLaunch = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
let app: NSRunningApplication
do {
    app = try await withCheckedThrowingContinuation { continuation in
        NSWorkspace.shared.open([document], withApplicationAt: bundle, configuration: config) { app, error in
            if let app {
                continuation.resume(returning: app)
            } else {
                continuation.resume(throwing: error ?? CocoaError(.executableLoad))
            }
        }
    }
} catch {
    fail("Launch Services could not open the packaged reader: \(error.localizedDescription)")
}
guard !runningBeforeLaunch.contains(app.processIdentifier) else {
    fail("Launch Services reused a running reader. Close it before running this check.")
}

func hasVisibleWindow() -> Bool {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    return (windows as? [[String: Any]])?.contains { info in
        info[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier
            && info[kCGWindowLayer as String] as? Int == 0
    } ?? false
}

let deadline = Date().addingTimeInterval(30)
while !app.isTerminated && !hasVisibleWindow() && Date() < deadline {
    try await Task.sleep(nanoseconds: 100_000_000)
}
if app.isTerminated { fail("The packaged reader exited during launch.") }
let windowAppeared = hasVisibleWindow()
app.terminate()
guard windowAppeared else { fail("The packaged reader did not present a visible document window within 30 seconds.") }
print("Launch Services opened the packaged reader with Field Notes and its process presented a window.")
