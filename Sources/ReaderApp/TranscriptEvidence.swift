import AppKit
import ReaderRendering
import SwiftUI

extension EvidencePages {
    var showsInlineAction: Bool { fixAction != nil || next != nil }
    var decision: SuggestionDecision? { fixAction?.decision }
    func sameInlineText(as other: EvidencePages) -> Bool {
        guard decision === other.decision, showsInlineAction == other.showsInlineAction else { return false }
        switch (fix, other.fix) {
        case (nil, nil): return true
        case (.some(let first), .some(let second)): return first.matches(second)
        default: return false
        }
    }
}

/// Reserve a line in the same TextKit flow as the answer. No document text,
/// links or provider output can create an attachment or supply its actions.
final class TranscriptEvidence: NSTextAttachment {
    // The attributed string can be copied. It must not extend the lifetime
    // of any evidence or callbacks owned by the mounted view.
    private weak var controller: NSHostingController<TranscriptEvidenceView>?

    init(controller: NSHostingController<TranscriptEvidenceView>?) {
        self.controller = controller
        super.init(data: nil, ofType: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func attachmentBounds(
        for attributes: [NSAttributedString.Key: Any], location: NSTextLocation,
        textContainer: NSTextContainer?, proposedLineFragment: CGRect, position: CGPoint
    ) -> CGRect {
        let width = max(1, proposedLineFragment.width)
        let height = controller?.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height ?? 0
        return CGRect(x: 0, y: 0, width: width, height: height.rounded(.up))
    }
}

/// Keep the thumbnail and primary action as separate keyboard targets.
/// The complete proposed wording, when available, is selectable above them.
struct TranscriptEvidenceView: View {
    let pages: EvidencePages
    var prepare: EvidenceAction?
    @Environment(\.colorScheme) private var appearance

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let decision = pages.decision, let action = pages.fixAction {
                DecisionControls(decision: decision, action: action)
                if !decision.declined {
                    Rectangle().fill((appearance == .dark ? Color.white : Color.black).opacity(0.12)).frame(height: 1)
                    pages
                }
            } else {
                pages.frame(height: 48)
                if let action = pages.fixAction ?? prepare ?? pages.next {
                    EvidenceButton(action: action, isFix: pages.fix != nil, activate: action.perform)
                        .fixedSize()
                        .accessibilityHint(pages.fix?.replacement ?? "")
                }
            }
        }
        .reviewCard(selected: false)
        .padding(.top, 6)
    }
}

private struct DecisionControls: View {
    let decision: SuggestionDecision
    let action: EvidenceAction
    @Environment(\.colorScheme) private var appearance
    private var detail: Color { (appearance == .dark ? Color.white : Color.black).opacity(0.8) }

    var body: some View {
        if decision.declined {
            Label(suggestionString("declined"), systemImage: "minus.circle").foregroundStyle(detail)
            Button(suggestionString("restore"), action: decision.toggleDeclined)
                .accessibilityIdentifier("SuggestionRestore")
        } else if decision.destination.isReview {
            ReviewCardActions {
                accept
                decline
            }
        } else {
            // Both rows share a column boundary, even when the translation or
            // the saved state changes the width of one of their labels.
            ViewThatFits(in: .horizontal) {
                Grid(alignment: .leading, horizontalSpacing: ReaderChrome.inset, verticalSpacing: ReaderChrome.gap) {
                    GridRow {
                        accept
                        adjust
                    }
                    GridRow {
                        comments
                        decline
                    }
                }.fixedSize()
                VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                    accept
                    adjust
                    comments
                    decline
                }
            }
        }
    }

    private var accept: some View {
        EvidenceButton(action: action, isFix: true, activate: action.perform)
            .fixedSize()
            .accessibilityHint(decision.destination.isReview ? decision.fix.replacement : suggestionString("draft"))
    }

    private var adjust: some View {
        option("adjust", symbol: "pencil", id: "SuggestionAdjust") { decision.customize(later: false) }
    }

    @ViewBuilder private var comments: some View {
        if let topic = decision.savedTopic {
            Label(suggestionString("added"), systemImage: "checkmark.bubble")
                .foregroundStyle(detail)
                .help(suggestionString("added") + " · " + topic)
                .accessibilityValue(topic)
        } else {
            option("later", symbol: "bubble.left", id: "SuggestionLater") { decision.customize(later: true) }
        }
    }

    private var decline: some View {
        option("decline", symbol: "minus.circle", id: "SuggestionDecline", action: decision.toggleDeclined)
    }

    private func option(_ key: String, symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(suggestionString(key), systemImage: symbol)
                .frame(minHeight: ReaderChrome.actionSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(detail)
        .reviewHover()
        .accessibilityIdentifier(id)
        .help(suggestionString(key))
    }
}
