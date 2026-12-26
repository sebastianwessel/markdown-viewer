import AppKit
import Observation
import ReaderRendering
import SwiftUI

func suggestionString(_ key: String) -> String { localized(key, table: "SuggestionDecision") }

extension PassageChange {
    var suggestedTopic: String {
        let subject = CommentItem.topicName(source.heading) ?? CommentItem.topicName(source.quote)
        return String((subject ?? source.url.deletingPathExtension().lastPathComponent).prefix(100))
    }

    /// The original quote and proposed wording stay immutable. User edits
    /// are a separate decision and cannot change what was locally checked.
    func canUseWording(_ wording: String) -> Bool {
        !wording.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !wording.contains(where: \.isNewline) && !wording.contains("\0")
            && !wording.utf8.elementsEqual(source.quote.utf8)
    }

    func acceptance(_ wording: String) -> AcceptedSuggestion? {
        guard canUseWording(wording),
            let original = String(data: source.bytes, encoding: .utf8),
            let span = Range(source.range, in: original), original[span].utf8.elementsEqual(source.quote.utf8)
        else { return nil }
        return AcceptedSuggestion(
            before: source.quote, after: wording, adjusted: !replacement.utf8.elementsEqual(wording.utf8),
            digest: PassageAnchor.fingerprint(original), range: source.range)
    }
}

/// One local decision for the pinned instruction, linked definition and
/// destination. Nothing here enters the conversation or a provider prompt.
@MainActor
@Observable
final class SuggestionDecision {
    let fix: KnowledgeFix
    let destination: ReviewDestination
    @ObservationIgnored private weak var owner: ReaderWindow?
    @ObservationIgnored private var current: () -> Bool
    private(set) var declined = false
    private(set) var savedTopic: String?
    // Both SwiftUI surfaces observe the same decision. Only the TextKit
    // transcript needs an explicit callback to reflow its embedded card.
    @ObservationIgnored var onDispositionChange: (() -> Void)?
    var topic: String { savedTopic ?? fix.change.suggestedTopic }

    init(_ fix: KnowledgeFix, destination: ReviewDestination, owner: ReaderWindow, current: @escaping () -> Bool) {
        self.fix = fix
        self.destination = destination
        self.owner = owner
        self.current = current
    }

    func bind(current: @escaping () -> Bool) -> EvidenceAction {
        self.current = current
        let accept: () -> Void = { [weak self] in self?.accept() }
        var action =
            destination.isReview
            ? destination.action(accept)
            : EvidenceAction(title: suggestionString("accept"), symbol: "checkmark", perform: accept)
        action.decision = self
        return action
    }

    func toggleDeclined() {
        guard current() else { return }
        declined.toggle()
        onDispositionChange?()
    }

    private func accept() {
        guard !declined, current(), let owner else { return }
        owner.inspectChange(fix.change, topic: topic, stillActive: canApply)
    }

    private func canApply() -> Bool { !declined && current() }

    func customize(later: Bool) {
        guard canApply(), !destination.isReview, let host = owner?.window, host.attachedSheet == nil else { return }
        let sheet = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        sheet.title = suggestionString(later ? "later" : "adjust")
        sheet.isReleasedWhenClosed = false
        var choice: (topic: String, wording: String)?
        let form = SuggestionForm(fix: fix, later: later, topic: topic, wording: fix.replacement) {
            [weak host, weak sheet] result in
            guard let host, let sheet, host.attachedSheet === sheet else { return }
            choice = result
            host.endSheet(sheet, returnCode: result == nil ? .cancel : .OK)
        }
        let view = NSHostingView(rootView: form)
        sheet.contentView = view
        sheet.setContentSize(view.fittingSize)
        host.beginSheet(sheet) { [weak self] result in
            guard result == .OK, let choice, let self else { return }
            // AppKit can restore key status just before detaching the sheet.
            DispatchQueue.main.async {
                guard self.canApply(), let owner = self.owner else { return }
                if later {
                    owner.inspectChange(
                        self.fix.change, topic: choice.topic,
                        saveForLater: { item in
                            self.savedTopic = item.topic
                            self.onDispositionChange?()
                        },
                        stillActive: self.canApply)
                } else {
                    owner.inspectChange(
                        self.fix.change, topic: choice.topic, wording: choice.wording, stillActive: self.canApply)
                }
            }
        }
    }
}

private struct SuggestionForm: View {
    let fix: KnowledgeFix
    let later: Bool
    @State var topic: String
    @State var wording: String
    @State private var composing = false
    let finish: ((topic: String, wording: String)?) -> Void

    private func filename(_ url: URL) -> String {
        let pair = [fix.source.url, fix.evidence.url]
        guard let folder = WorkspaceFiles.distinguishingFolders(pair, compact: true)[url] else {
            return url.lastPathComponent
        }
        return folder + " / " + url.lastPathComponent
    }

    private var evidence: some View {
        VStack(alignment: .leading, spacing: ReaderChrome.gap) {
            ReviewPassage(text: fix.source.quote, added: false)
            if later {
                ReviewPassage(text: fix.replacement, added: true)
            } else {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: filename(fix.evidence.url)).fontWeight(.medium)
                        Text(verbatim: fix.evidence.quote).textSelection(.enabled)
                    }
                } icon: {
                    Image(systemName: "book").accessibilityHidden(true)
                }
                .foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: suggestionString("heading")).font(.headline).accessibilityAddTraits(.isHeader)
                    .layoutPriority(1)
                Spacer(minLength: ReaderChrome.gap)
                Text(verbatim: filename(fix.source.url)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(.secondary).help(filename(fix.source.url))
            }
            Text(verbatim: suggestionString(later ? "private" : "draft"))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            // Scroll only the quoted text. Keep the wording field and
            // confirmation in place even when the evidence fills the sheet.
            ViewThatFits(in: .vertical) {
                evidence.fixedSize(horizontal: false, vertical: true)
                ScrollView { evidence }
            }.frame(maxHeight: 154)
            if !later {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: suggestionString("after")).fontWeight(.medium)
                    MarkdownComposer(text: $wording, label: suggestionString("after"), composing: $composing)
                        .frame(height: 154)
                        .accessibilityIdentifier("SuggestionWording")
                    if wording.contains(where: \.isNewline) {
                        Text(folderAction("oneLine")).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            LabeledContent(suggestionString("topic")) {
                TextField(suggestionString("topic"), text: $topic)
                    .labelsHidden().accessibilityIdentifier("SuggestionTopic")
            }
            HStack(spacing: ReaderChrome.gap) {
                Spacer()
                Button(writingString("cancel")) { finish(nil) }
                    .keyboardShortcut(.cancelAction)
                Button(suggestionString(later ? "add" : "accept")) {
                    if let topic = CommentItem.topicName(topic) { finish((topic, wording)) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(composing || CommentItem.topicName(topic) == nil || !fix.change.canUseWording(wording))
                .accessibilityIdentifier("SuggestionConfirm")
            }
        }.frame(width: 396).padding(20).background(Color(nsColor: .windowBackgroundColor))
    }
}
