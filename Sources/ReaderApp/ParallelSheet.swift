#if !APP_STORE
    import SwiftUI

    @MainActor
    enum ParallelSheet {
        static func present(on window: NSWindow, context: ParallelContext, valid: @escaping () -> Bool) {
            let sheet = NSPanel(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: true)
            sheet.title = parallelString("together")
            let host = NSHostingController(
                rootView: ParallelPane(context: context, valid: valid) { [weak window, weak sheet] in
                    if let sheet { window?.endSheet(sheet) }
                })
            host.sizingOptions = []
            sheet.contentViewController = host
            sheet.contentMinSize = NSSize(width: 350, height: 310)
            sheet.setContentSize(
                NSSize(
                    width: min(740, max(350, window.frame.width - 32)),
                    height: min(570, max(310, window.frame.height - 90))))
            let responder = window.firstResponder
            window.beginSheet(sheet) { [weak window, weak responder] _ in
                if let responder { window?.makeFirstResponder(responder) }
            }
        }
    }

    private func isolated(_ value: String) -> String { "\u{2068}" + value + "\u{2069}" }

    struct ParallelPane: View {
        let context: ParallelContext
        let valid: () -> Bool
        let close: () -> Void
        @State private var choices: [ParallelContext.Peer]?
        @State private var login: String?
        @State private var selected: ParallelContext.Peer?
        @State private var result: ParallelComparison?
        @State private var evidence: ParallelEvidence?
        @State private var task: Task<Void, Never>?
        @State private var problem: String?
        @State private var question: String?
        @State private var copied = false
        @State private var open: String?
        @State private var confirmed = Set<String>()
        @State private var source: (index: Int, path: String, line: Int)?
        @State private var generation = UUID()

        private var client: GitHubReviewClient { GitHubReviewClient(root: context.root) }

        private func start(_ operation: @escaping @MainActor () async throws -> Void) {
            guard task == nil else { return }
            guard valid() else {
                problem = parallelString("stale")
                return
            }
            let token = UUID()
            generation = token
            problem = nil
            copied = false
            task = Task {
                defer { if token == generation { task = nil } }
                do { try await operation() } catch {
                    guard !Task.isCancelled, token == generation else { return }
                    if let failure = error as? ParallelComparison.Failure {
                        problem = parallelString(failure.rawValue)
                    } else if let failure = error as? GitHubReviewError {
                        problem = failure.message(for: selected?.pull?.number)
                    } else {
                        problem = parallelString("history")
                    }
                }
            }
        }

        private func stop() {
            generation = UUID()
            task?.cancel()
            task = nil
        }

        private func back() {
            stop()
            problem = nil
            if source != nil {
                source = nil
                return
            }
            if question != nil {
                question = nil
                copied = false
                return
            }
            result = nil
            evidence = nil
            confirmed = []
            open = nil
            selected = nil
        }

        private func load() {
            start {
                let peers = try await context.peers(using: client)
                try Task.checkCancellation()
                guard valid() else { throw ParallelComparison.Failure.stale }
                (choices, login) = peers
            }
        }

        private func compare(_ peer: ParallelContext.Peer) {
            selected = peer
            start {
                let comparison = try await context.compare(peer, login: login, client: client)
                let checks = try await ParallelEvidence.check(comparison)
                try Task.checkCancellation()
                guard valid() else { throw ParallelComparison.Failure.stale }
                result = comparison
                evidence = checks
                confirmed = []
                open = checks.findings.first?.id
            }
        }

        private func copy(_ text: String) {
            guard let result, let selected else { return }
            start {
                _ = try await context.verify(selected, expected: result.b, login: login, client: client)
                try Task.checkCancellation()
                guard valid() else { throw ParallelComparison.Failure.stale }
                let board = NSPasteboard.general
                board.clearContents()
                copied = board.setString(text, forType: .string)
                if !copied { problem = assistantString("Could not copy the text.") }
            }
        }

        private var action: String? {
            if let source { return source.path }
            if question != nil { return assistantString("Ask author") }
            return nil
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                if let action {
                    Text(verbatim: action).font(.headline).lineLimit(2).truncationMode(.middle)
                } else {
                    Text(verbatim: parallelString("preview")).font(.headline)
                    Text(
                        verbatim:
                            "T · \(isolated(context.target.name))    A · \(isolated(context.pull.map { "#\($0.number)" } ?? context.source.name))"
                            + (selected.map { "    B · " + isolated($0.label) } ?? "")
                    )
                    .lineLimit(3).truncationMode(.middle).textSelection(.enabled)
                }
                if let source, let result {
                    ParallelSource(
                        view: result.views[source.index], label: result.viewLabels[source.index],
                        path: source.path, line: source.line)
                } else if let question {
                    ScrollView {
                        Text(verbatim: question).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if copied { Text(assistantString("Copied to the clipboard.")).foregroundStyle(.secondary) }
                } else if let result, let evidence {
                    report(result, evidence)
                } else {
                    picker
                }
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                HStack {
                    if task != nil {
                        ProgressView().controlSize(.small).accessibilityLabel(summaryString("preparing"))
                        Button(summaryString("stop"), action: stop)
                    } else if result != nil {
                        Button(
                            localized("Back", table: "ReviewWorkspace"), systemImage: "chevron.backward", action: back)
                        if let question {
                            Button(assistantString("Copy Question"), systemImage: "doc.on.doc") { copy(question) }
                                .disabled(copied)
                        } else if source == nil, let selected {
                            Button(pullRequestString("refresh")) { compare(selected) }
                        }
                    }
                    Spacer(minLength: 0)
                    Button(gitHubReviewString("Done")) {
                        stop()
                        close()
                    }
                    .keyboardShortcut(.cancelAction)
                }
            }
            .padding(18)
            .onDisappear { stop() }
        }

        @ViewBuilder private var picker: some View {
            Text(parallelString(context.pull == nil ? "chooseBranch" : "choosePR"))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if context.pull != nil {
                Button(pullRequestString("matches"), action: load).disabled(task != nil)
            }
            let items = choices ?? context.branches
            if items.isEmpty {
                if choices != nil { Text(parallelString("noPeers")) }
                Spacer()
            } else {
                List(items) { peer in
                    Button {
                        compare(peer)
                    } label: {
                        HStack {
                            Image(systemName: "arrow.triangle.branch")
                            Text(verbatim: peer.label).lineLimit(2).truncationMode(.middle)
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.forward").foregroundStyle(.secondary)
                        }.frame(minHeight: 28).contentShape(Rectangle())
                    }.buttonStyle(.plain).reviewHover().disabled(task != nil).help(peer.label)
                }
            }
        }

        private func report(_ comparison: ParallelComparison, _ evidence: ParallelEvidence) -> some View {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: comparison.date.formatted(date: .abbreviated, time: .shortened)).font(.callout)
                        .foregroundStyle(.secondary)
                    if comparison.orderDependent {
                        Label(parallelString("order"), systemImage: "arrow.triangle.swap")
                    }
                    ForEach(comparison.results.indices, id: \.self) { i in
                        let outcome = comparison.results[i]
                        if outcome.conflict {
                            let label = ["T + A", "T + B", "T + A + B", "T + B + A"][i]
                            Label(
                                parallelString("conflict") + " · " + isolated(label),
                                systemImage: "exclamationmark.triangle")
                            if !outcome.paths.isEmpty {
                                Text(verbatim: outcome.paths.map(isolated).joined(separator: "\n")).textSelection(
                                    .enabled)
                            }
                        }
                    }
                    if evidence.partial { Text(parallelString("partial")).foregroundStyle(.secondary) }
                    if evidence.findings.isEmpty && !evidence.partial { Text(overviewString("empty")) }
                    ForEach(evidence.findings) { finding in
                        detail(finding, comparison)
                        Divider()
                    }
                    DisclosureGroup(pullRequestString("changesTab") + " · \(comparison.paths.count)") {
                        ForEach(comparison.paths, id: \.self) { path in
                            VStack(alignment: .leading) {
                                Text(verbatim: path).textSelection(.enabled).fontWeight(.medium)
                                ForEach(comparison.views.indices, id: \.self) { index in
                                    sourceButton(comparison, index: index, path: path)
                                }
                            }.padding(.vertical, 6)
                        }
                    }
                    DisclosureGroup(assistantString("Context")) {
                        Text(
                            verbatim: [
                                "T  \(comparison.target)", "A  \(comparison.a)", "B  \(comparison.b)",
                                "T ∩ A  \(comparison.baseA)", "T ∩ B  \(comparison.baseB)",
                            ].map(isolated).joined(separator: "\n")
                        )
                        .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 8)
            }
        }

        private func detail(_ finding: ParallelFinding, _ comparison: ParallelComparison) -> some View {
            let expanded = Binding<Bool>(
                get: { open == finding.id }, set: { open = $0 ? finding.id : nil })
            let checked = Binding<Bool>(
                get: { confirmed.contains(finding.id) },
                set: { value in
                    if value { confirmed.insert(finding.id) } else { confirmed.remove(finding.id) }
                })
            let status = finding.status(confirmed: checked.wrappedValue)
            return DisclosureGroup(isExpanded: expanded) {
                VStack(alignment: .leading, spacing: 8) {
                    let primary = finding.observations.lastIndex { !$0.sources.isEmpty } ?? 3
                    let observation = finding.observations[primary]
                    if let expected = observation.expected, let given = observation.given, expected != given {
                        Label(
                            String(format: parallelString("expected"), isolated(expected), isolated(given)),
                            systemImage: "clock.badge.exclamationmark"
                        )
                        .fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                    }
                    citations(observation, comparison, primary)
                    if finding.confirmation && status != .unknown {
                        Toggle(parallelString("confirm"), isOn: checked).toggleStyle(.checkbox)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    DisclosureGroup(assistantString("Compare passages")) {
                        ForEach(finding.observations.indices, id: \.self) { index in
                            let state = finding.observations[index]
                            HStack {
                                Text(verbatim: isolated(comparison.viewLabels[index])).fontWeight(.semibold)
                                Text(parallelString(testName(state.test))).foregroundStyle(.secondary)
                            }
                            if index != primary { citations(state, comparison, index) }
                        }
                    }
                    Button(assistantString("Ask author")) {
                        copied = false
                        question = parallelString(finding.topic + "Question")
                        if finding.topic == "training", let expected = finding.observations.last?.expected {
                            question = String(format: parallelString("exerciseQuestion"), isolated(expected))
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(parallelString(finding.topic) + " · " + parallelString(status.rawValue)).font(.headline)
                    Text(verbatim: finding.subject).foregroundStyle(.secondary)
                }
            }
        }

        @ViewBuilder private func citations(
            _ observation: ParallelFinding.Observation,
            _ comparison: ParallelComparison, _ index: Int
        ) -> some View {
            ForEach(observation.sources.prefix(2).indices, id: \.self) { sourceIndex in
                let quote = observation.sources[sourceIndex]
                sourceButton(comparison, index: index, path: quote.path, line: quote.line)
                Text(verbatim: quote.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if observation.sources.count > 2 {
                DisclosureGroup(assistantString("Show source")) {
                    Text(verbatim: observation.sources.dropFirst(2).map(\.text).joined(separator: "\n"))
                        .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                }
            }
        }

        private func testName(_ test: ParallelFinding.Test) -> String {
            switch test {
            case .related: "related"
            case .absent: "absent"
            case .unknown: "unknown"
            case .agrees: "agrees"
            case .disagrees: "disagrees"
            }
        }

        @ViewBuilder private func sourceButton(
            _ comparison: ParallelComparison, index: Int, path: String, line: Int? = nil
        )
            -> some View
        {
            let state = comparison.views[index]
            let label = isolated(comparison.viewLabels[index])
            if let oid = state.blobs[path], state.texts[path] != nil {
                let origin = comparison.views.indices.first(where: { comparison.views[$0].blobs[path] == oid }) ?? index
                let region = isolated(comparison.viewLabels[origin])
                Button {
                    source = (index, path, line ?? 1)
                } label: {
                    Text(
                        verbatim: line.map { region + " · " + isolated(path + ":\($0)") }
                            ?? (label + " · " + isolated(String(oid.prefix(10))))
                    )
                    .multilineTextAlignment(.leading)
                }.buttonStyle(.link)
            } else {
                Text(label + " · " + parallelString(state.blobs[path] == nil ? "absent" : "unknown"))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private struct ParallelSource: View {
        let view: ParallelView
        let label: String
        let path: String
        let line: Int

        var body: some View {
            VStack(alignment: .leading) {
                Text(verbatim: isolated(label) + " · " + isolated(view.blobs[path] ?? ""))
                    .font(.caption.monospaced()).textSelection(.enabled)
                ScrollViewReader { proxy in
                    let lines = (view.texts[path] ?? "").components(separatedBy: "\n")
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(lines.indices, id: \.self) { i in
                                Text(verbatim: lines[i]).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(line == i + 1 ? Color.accentColor.opacity(0.16) : .clear)
                                    .id(i + 1)
                            }
                        }
                    }.onAppear { proxy.scrollTo(line, anchor: .center) }
                }
            }
        }
    }
#endif
