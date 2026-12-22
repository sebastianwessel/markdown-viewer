import AppKit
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
    @State private var skipped = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { area in
            let wide = area.size.width >= 660
            let layout = wide ? AnyLayout(HStackLayout(spacing: 48)) : AnyLayout(VStackLayout(spacing: 28))
            ScrollView {
                layout {
                    actions.frame(maxWidth: 260).accessibilityElement(children: .contain)
                    if firstSteps && !skipped && !folder {
                        tips.frame(maxWidth: 310).accessibilityElement(children: .contain)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, minHeight: area.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var actions: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().scaledToFit().frame(width: 64, height: 64).accessibilityHidden(true)
            Text(folder ? localized("toolbar.chooseDocument") : localized("Markdown Viewer"))
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(
                folder
                    ? localized(repository ? "welcome.repository" : "toolbar.chooseDocumentDetail")
                    : welcomeString("offline")
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, 6)
            action(localized("welcome.open"), "folder", open).buttonStyle(.borderedProminent)
            action(writingString("newDocument"), "square.and.pencil", new)
            #if !APP_STORE
                if !folder {
                    action(PullRequestWorkspace.Action.open.title, "arrow.triangle.pull", pullRequest)
                }
            #endif
        }
        .multilineTextAlignment(.center)
    }

    private func action(_ title: String, _ symbol: String, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Label(title, systemImage: symbol).frame(maxWidth: .infinity)
        }.controlSize(.large)
    }

    private var tips: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(welcomeString("title")).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(welcomeString("skip")) {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { skipped = true }
                }
                .buttonStyle(.link)
                .keyboardShortcut(.cancelAction)
                .help(welcomeString("revisit"))
            }
            tip("read", "book")
            tip("note", "highlighter")
            #if !APP_STORE
                tip("history", "clock.arrow.circlepath")
                tip("review", "arrow.triangle.pull")
            #endif
            tip("assistant", "sparkles")
            Button(welcomeString("setup"), systemImage: "gearshape", action: setup)
        }
    }

    private func tip(_ key: String, _ symbol: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).frame(width: 22).foregroundStyle(.tint).accessibilityHidden(true)
            Text(welcomeString(key)).fixedSize(horizontal: false, vertical: true)
        }
    }
}
