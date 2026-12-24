import CoreGraphics
import Foundation

struct ReaderHistory {
    struct Review: Equatable {
        var baseline: GitComparisonBaseline
        var readingFragment: String?
        var readingViewport: CGPoint?
    }

    struct ReadingPlace: Equatable {
        let passage: PassagePosition
        let digest: Data
    }

    struct Entry: Equatable {
        let url: URL
        var fragment: String?
        var viewport: CGPoint?
        var review: Review?
        // A link may leave the original project. Back and Forward should
        // restore the folder the reader was browsing, even across checkouts.
        var browsingRoot: URL?
        // Tie a Discover return to this visit, even if a document is visited repeatedly.
        var discoveryReturn: UUID?
        // The source tab keeps its own history. Only this visit can return to
        // the pinned investigation, even when the same URL is opened again.
        var exploreVisit: UUID?
        // The reader can inspect local wording while reviewing a proposal.
        // Never carry author privileges or a comment anchor to this copy.
        var reviewingSource = false
        var readingPlace: ReadingPlace?
        // A path selected from Git may have no corresponding file or folder on disk.
        let snapshotRoot: URL?

        init(
            url: URL, fragment: String? = nil, viewport: CGPoint? = nil,
            review: Review? = nil, snapshotRoot: URL? = nil
        ) {
            self.url = url.standardizedFileURL
            self.fragment = fragment
            self.viewport = viewport
            self.review = review
            self.snapshotRoot = snapshotRoot
        }
    }

    private(set) var current: Entry?
    private var back: [Entry] = []
    private var forward: [Entry] = []

    var position: Int { back.count }
    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }

    mutating func rememberReviewingSource(_ reviewing: Bool) {
        current?.reviewingSource = reviewing
    }

    mutating func rememberExploreVisit(_ id: UUID) {
        current?.exploreVisit = id
    }

    mutating func rememberReadingPlace(_ place: ReadingPlace?) {
        current?.readingPlace = place
    }

    mutating func rememberBrowsingRoot(_ root: URL) {
        current?.browsingRoot = root
    }

    /// Don’t keep Back/Forward destinations that no longer exist. An entry
    /// pinned to a Git revision still refers to its original path.
    mutating func fileMoved(from source: URL, to destination: URL?) {
        func updated(_ entry: Entry) -> Entry? {
            guard entry.url.path == source.path else { return entry }
            if let review = entry.review, review.baseline != .workingTree { return entry }
            return destination.map {
                var renamed = Entry(url: $0, fragment: entry.fragment, viewport: entry.viewport, review: entry.review)
                renamed.browsingRoot = entry.browsingRoot
                return renamed
            }
        }
        back = back.compactMap(updated)
        forward = forward.compactMap(updated)
        if let current { self.current = updated(current) ?? back.popLast() ?? forward.popLast() }
    }

    // A mode switch isn't another page. Keep the original reading position
    // separate from the position in the (possibly much longer) comparison.
    mutating func setReview(_ baseline: GitComparisonBaseline?, readingViewport: CGPoint) {
        guard var entry = current, entry.review?.baseline != baseline else { return }
        if let baseline {
            entry.review =
                entry.review
                ?? Review(
                    baseline: baseline, readingFragment: entry.fragment,
                    readingViewport: readingViewport)
            entry.review?.baseline = baseline
            entry.fragment = nil
            entry.viewport = nil
        } else {
            entry.fragment = entry.review?.readingFragment
            entry.viewport = entry.review?.readingViewport
            entry.review = nil
        }
        current = entry
    }

    @discardableResult
    mutating func navigate(to entry: Entry, leaving viewport: CGPoint?, load: (Entry) -> Bool) -> Bool {
        if current?.url == entry.url && current?.fragment == entry.fragment { return true }
        guard load(entry) else { return false }
        if var previous = current {
            previous.viewport = viewport
            back.append(previous)
        }
        current = entry
        forward.removeAll()
        return true
    }

    @discardableResult
    mutating func goBack(leaving viewport: CGPoint?, load: (Entry) -> Bool) -> Bool {
        guard let destination = back.last, var previous = current, load(destination) else { return false }
        previous.viewport = viewport
        forward.append(previous)
        current = back.removeLast()
        return true
    }

    @discardableResult
    mutating func goForward(leaving viewport: CGPoint?, load: (Entry) -> Bool) -> Bool {
        guard let destination = forward.last, var previous = current, load(destination) else { return false }
        previous.viewport = viewport
        back.append(previous)
        current = forward.removeLast()
        return true
    }
}
