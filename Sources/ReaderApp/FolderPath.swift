import Foundation

extension URL {
    /// The path below a folder that contains this file, separated by "/".
    func path(below folder: URL) -> String {
        pathComponents.dropFirst(folder.pathComponents.count).joined(separator: "/")
    }

    /// Whether this is the folder itself or lies anywhere below it. Compare
    /// whole components so "notes-old" is never taken to be inside "notes".
    func isWithin(_ folder: URL) -> Bool {
        pathComponents.starts(with: folder.pathComponents)
    }
}
