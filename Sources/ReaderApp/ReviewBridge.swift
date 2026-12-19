import Foundation
import ReviewTransport

@MainActor
final class ReviewBridge {
    private var channel: ReviewChannel?
    private var monitor: Task<Void, Never>?
    let documentURL: URL
    var onCancel: (() -> Void)?

    static func handles(_ url: URL) -> Bool { ReviewChannel.handles(url) }

    static func open(_ url: URL) -> ReviewBridge? {
        ReviewChannel(accepting: url).map(ReviewBridge.init)
    }

    private init(channel: ReviewChannel) {
        self.channel = channel
        documentURL = channel.documentURL
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, let channel = self.channel else { return }
                if !channel.isWaiting {
                    self.channel = nil
                    self.onCancel?()
                    return
                }
            }
        }
    }

    deinit {
        monitor?.cancel()
        try? channel?.reply(nil)
    }

    func send(_ feedback: String) throws {
        guard let channel else { throw ReviewFailure.cancelled }
        try channel.reply(feedback)
        self.channel = nil
        monitor?.cancel()
    }

    func cancel() {
        try? channel?.reply(nil)
        channel = nil
        monitor?.cancel()
    }
}
