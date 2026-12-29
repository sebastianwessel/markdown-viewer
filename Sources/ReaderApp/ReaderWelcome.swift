import AppKit
import ReaderRendering
import SwiftUI

func welcomeString(_ key: String) -> String {
    localized(key, table: "Welcome")
}

/// The reader stays usable while these optional tips are visible.
struct ReaderWelcome: View {
    let folder: Bool
    let repository: Bool
    let firstSteps: Bool
    let open: () -> Void
    let new: () -> Void
    let pullRequest: () -> Void
    let setup: () -> Void
    var resume: (label: String, action: () -> Void)? = nil
    @State private var skipped = false
    @FocusState private var openFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var showsFirstSteps: Bool { firstSteps && !skipped && !folder }

    var body: some View {
        GeometryReader { area in
            let wide = area.size.width >= 660
            // A short, wide reader has just as little vertical space as a narrow one.
            let compact = area.size.height < 400
            let layout =
                wide
                ? AnyLayout(HStackLayout(spacing: 48))
                : AnyLayout(VStackLayout(spacing: compact ? ReaderChrome.gap : 28))
            ScrollView {
                layout {
                    actions(compact: compact)
                        .controlSize(compact ? .regular : .large)
                        .frame(maxWidth: 260).accessibilityElement(children: .contain)
                    if showsFirstSteps {
                        tips(compact: compact).frame(maxWidth: 310).accessibilityElement(children: .contain)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, compact ? ReaderChrome.inset : 20)
                .frame(maxWidth: .infinity, minHeight: area.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    var detail: String {
        guard folder else { return welcomeString("offline") }
        #if !APP_STORE
            if repository { return localized("welcome.repository") }
        #endif
        return localized("toolbar.chooseDocumentDetail")
    }

    private func actions(compact: Bool) -> some View {
        VStack(spacing: compact ? 8 : 12) {
            if !compact {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().scaledToFit().frame(width: 64, height: 64).accessibilityHidden(true)
            }
            Text(folder ? localized("toolbar.chooseDocument") : localized("Markdown Viewer"))
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(detail)
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 6)
            action(localized("welcome.open"), "folder", open)
                .buttonStyle(.borderedProminent)
                .fontWeight(.semibold)
                .accessibilityIdentifier("welcomeOpen")
                .help(localized("welcome.open") + " (⌘O)")
                .focused($openFocused)
            if let resume {
                action(resume.label, "clock.arrow.circlepath", resume.action)
                    .lineLimit(1).truncationMode(.middle)
                    .help(resume.label)
                    .accessibilityIdentifier("resumeDocument")
            }
            action(writingString("newDocument"), "square.and.pencil", new)
                .accessibilityIdentifier("welcomeNew")
                .help(writingString("newDocument") + " (⌘N)")
            #if !APP_STORE
                action(PullRequestWorkspace.Action.open.title, ReaderWorkspaceDestination.reviews.symbol, pullRequest)
                    .accessibilityIdentifier("openPullRequest")
                    .help(PullRequestWorkspace.Action.open.title + " (⇧⌘P)")
            #endif
            if showsFirstSteps {
                Button(action: setup) {
                    #if APP_STORE
                        let title = assistantString("Assistant")
                    #else
                        let title = welcomeString("setup")
                    #endif
                    Label(title, systemImage: "gearshape")
                        .frame(minHeight: ReaderChrome.actionSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.link)
                .controlSize(.regular)
                .accessibilityIdentifier("welcomeSetup")
            }
        }
        .multilineTextAlignment(.center)
    }

    private func action(_ title: String, _ symbol: String, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: ReaderChrome.gap) {
                Image(systemName: symbol).frame(width: 22).accessibilityHidden(true)
                Text(verbatim: title).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, ReaderChrome.gap)
            .frame(maxWidth: .infinity, minHeight: ReaderChrome.actionSize, alignment: .leading)
            .contentShape(Rectangle())
        }
    }

    private func tips(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? ReaderChrome.gap : 18) {
            HStack {
                Text(welcomeString("title")).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { skipped = true }
                    openFocused = true
                } label: {
                    Text(welcomeString("skip"))
                        .frame(minHeight: ReaderChrome.actionSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.link)
                .keyboardShortcut(.cancelAction)
                .help(welcomeString("revisit"))
                .accessibilityIdentifier("skipFirstSteps")
                .accessibilityLabel(welcomeString("skip") + " · " + welcomeString("title"))
                .accessibilityHint(welcomeString("revisit"))
            }
            tip("read", "book")
            tip("note", ReaderWorkspaceDestination.comments.symbol)
            #if !APP_STORE
                tip("history", "clock.arrow.circlepath")
                tip("review", ReaderWorkspaceDestination.reviews.symbol)
            #endif
            tip("assistant", "sparkles")
        }
    }

    private func tip(_ key: String, _ symbol: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).frame(width: 22).foregroundStyle(.tint).accessibilityHidden(true)
            Text(welcomeString(key)).fixedSize(horizontal: false, vertical: true)
        }
    }
}
