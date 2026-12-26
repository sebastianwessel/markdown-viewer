#if !APP_STORE
    import Observation
    import ReaderRendering
    import SwiftUI

    @MainActor
    enum ParallelSheet {
        static let minimum = NSSize(width: 350, height: 310)

        @discardableResult
        static func present(
            on window: NSWindow, context: ParallelContext,
            client: GitHubReviewClient? = nil, valid: @escaping () -> Bool
        )
            -> ParallelInspection
        {
            let inspection = ParallelInspection(context: context, client: client, valid: valid)
            let sheet = NSPanel(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: true)
            sheet.title = parallelString("together")
            let host = NSHostingController(
                rootView: ParallelPane(inspection: inspection) { [weak window, weak sheet] in
                    if let sheet { window?.endSheet(sheet) }
                })
            host.sizingOptions = []
            sheet.contentViewController = host
            sheet.contentMinSize = minimum
            sheet.setContentSize(
                NSSize(
                    width: min(740, max(minimum.width, window.frame.width - 32)),
                    height: min(570, max(minimum.height, window.frame.height - 90))))
            let responder = window.firstResponder
            window.beginSheet(sheet) { [weak window, weak responder] _ in
                inspection.stop()
                if let responder { window?.makeFirstResponder(responder) }
            }
            return inspection
        }
    }

    private func isolated(_ value: String) -> String { "\u{2068}" + value + "\u{2069}" }

    /// A reported observation and all actions derived from it belong to one comparison.
    /// Retire the entire snapshot before a refresh, including any previous question.
    @MainActor
    @Observable
    final class ParallelInspection {
        let context: ParallelContext
        let valid: () -> Bool
        private let client: GitHubReviewClient

        init(context: ParallelContext, client: GitHubReviewClient? = nil, valid: @escaping () -> Bool) {
            self.context = context
            self.client = client ?? GitHubReviewClient(root: context.root)
            self.valid = valid
        }

        private(set) var choices: [ParallelContext.Peer]?
        var filter = ""
        var peers: [ParallelContext.Peer] { choices ?? context.branches }
        var matches: [ParallelContext.Peer] {
            let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
            return query.isEmpty ? peers : peers.filter { $0.matches(query) }
        }

        private(set) var login: String?
        private(set) var selected: ParallelContext.Peer?
        private(set) var result: ParallelComparison?
        private(set) var evidence: ParallelEvidence?
        private(set) var task: Task<Void, Never>?
        private enum Issue {
            case stale
            case retryable(String)
            case unavailable(String)
        }

        private var issue: Issue?
        var problem: String? {
            switch issue {
            case .stale: parallelString("stale")
            case .retryable(let message), .unavailable(let message): message
            case nil: nil
            }
        }
        var stale: Bool {
            if case .stale = issue { return true }
            return false
        }
        var canRetry: Bool {
            if case .retryable = issue { return true }
            return false
        }
        private(set) var drafting: ParallelFinding.ID?
        private var revisedQuestions = [ParallelFinding.ID: String]()
        var question: String? {
            guard let drafting, let finding = evidence?.findings.first(where: { $0.id == drafting }) else { return nil }
            if let edited = revisedQuestions[drafting] { return edited }
            let subject = finding.subject
            if finding.confirmation, let expected = finding.observations.last?.expected {
                let key =
                    finding.status(confirmed: confirmed.contains(drafting)) == .combined
                    ? "confirmedQuestion" : "exerciseQuestion"
                return subject + "\n" + String(format: parallelString(key), isolated(expected))
            }
            let prompt = parallelString(finding.topic + "Question")
            if finding.topic == "link",
                let reference = finding.observations.last(where: { !$0.sources.isEmpty })?.sources.first
            {
                return "\(reference.path):\(reference.line) → \(subject)\n\(prompt)"
            }
            return subject + "\n" + prompt
        }
        private(set) var copied = false
        var open: String?
        var confirmed = Set<String>()
        var source: (index: Int, path: String, line: Int)?
        @ObservationIgnored private var generation = UUID()

        private func clearReport() {
            source = nil
            drafting = nil
            revisedQuestions.removeAll()
            copied = false
            result = nil
            evidence = nil
            confirmed = []
            open = nil
        }

        private func invalidate() {
            clearReport()
            issue = .stale
        }

        private func start(_ operation: @escaping @MainActor () async throws -> Void) {
            guard task == nil, !stale else { return }
            guard valid() else { return invalidate() }
            let token = UUID()
            generation = token
            issue = nil
            copied = false
            task = Task { [self] in
                defer { if token == generation { task = nil } }
                do {
                    try Task.checkCancellation()
                    try await operation()
                } catch {
                    guard !Task.isCancelled, token == generation else { return }
                    if error as? ParallelComparison.Failure == .stale || error as? GitHubReviewError == .stale {
                        invalidate()
                    } else if let failure = error as? ParallelComparison.Failure {
                        let message = parallelString(failure.rawValue)
                        issue = failure == .history ? .retryable(message) : .unavailable(message)
                    } else if let missing = error as? ParallelContext.MissingRevisions {
                        issue = .retryable("#\(missing.number) · " + GitHubReviewError.missingRevisions.message)
                    } else if let failure = error as? GitHubReviewError {
                        if let message = GitHubReviewError.retryableReadMessage(error) {
                            issue = .retryable(message)
                        } else {
                            issue = .unavailable(failure.message)
                        }
                    } else {
                        issue = .retryable(parallelString("history"))
                    }
                }
            }
        }

        func stop() {
            generation = UUID()
            task?.cancel()
            task = nil
            if result == nil && !stale { selected = nil }
        }

        func back() {
            guard !stale else { return }
            stop()
            issue = nil
            if source != nil {
                source = nil
                return
            }
            if drafting != nil {
                drafting = nil
                copied = false
                return
            }
            clearReport()
            selected = nil
        }

        func load() {
            guard task == nil, !stale else { return }
            clearReport()
            selected = nil
            choices = nil
            login = nil
            start { [self] in
                let (available, account) = try await context.peers(using: client)
                try Task.checkCancellation()
                guard valid() else { throw ParallelComparison.Failure.stale }
                choices = available
                login = account
                if available.count < 2 { filter = "" }
            }
        }

        func compare(_ peer: ParallelContext.Peer) {
            guard task == nil, !stale else { return }
            clearReport()
            selected = peer
            start { [self] in
                let comparison = try await context.compare(peer, login: login, client: client)
                try Task.checkCancellation()
                let checks = try await ParallelEvidence.check(comparison)
                try Task.checkCancellation()
                guard valid() else { throw ParallelComparison.Failure.stale }
                result = comparison
                evidence = checks
                open = checks.findings.first?.id
            }
        }

        var canCopy: Bool {
            !stale && task == nil && source == nil && !copied && question?.contains { !$0.isWhitespace } == true
        }

        func copy(_ text: String) {
            guard canCopy, let result, let selected, text == question else { return }
            start { [self] in
                _ = try await context.verify(selected, expected: result.b, login: login, client: client)
                try Task.checkCancellation()
                guard valid() else { throw ParallelComparison.Failure.stale }
                let board = NSPasteboard.general
                board.clearContents()
                copied = board.setString(text, forType: .string)
                if !copied { issue = .retryable(assistantString("Could not copy the text.")) }
            }
        }

        func draft(_ id: ParallelFinding.ID) {
            guard task == nil, !stale, evidence?.findings.contains(where: { $0.id == id }) == true
            else { return }
            copied = false
            open = id
            drafting = id
        }

        func revise(_ text: String, for id: ParallelFinding.ID) {
            guard drafting == id, task == nil, !stale, source == nil, question != text else { return }
            revisedQuestions[id] = text
            issue = nil
            copied = false
        }
    }

    extension ParallelComparison.Stage {
        fileprivate var title: String { parallelString(rawValue) }
    }

    private struct ParallelPane: View {
        let inspection: ParallelInspection
        let close: () -> Void
        private var context: ParallelContext { inspection.context }

        private var action: String? {
            if inspection.stale { return nil }
            if let source = inspection.source { return source.path }
            if inspection.question != nil { return knowledgeFixString("ask") }
            return nil
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                if let action {
                    Text(verbatim: action).font(.headline).lineLimit(2).truncationMode(.middle).help(action)
                } else {
                    HStack {
                        Label(parallelString("preview"), systemImage: "lock")
                            .font(.headline).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 0)
                        if let result = inspection.result {
                            Text(result.date, style: .time)
                                .font(.callout).foregroundStyle(.secondary)
                                .help(result.date.formatted())
                        }
                    }
                    let change = context.pull.map { "#\($0.number)" } ?? context.source.name
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) {
                            revision(.baseVersion, context.target.name)
                            revision(.firstChange, change)
                            if let selected = inspection.selected { revision(.secondChange, selected.label) }
                        }.fixedSize()
                        VStack(alignment: .leading, spacing: 4) {
                            revision(.baseVersion, context.target.name)
                            revision(.firstChange, change)
                            if let selected = inspection.selected { revision(.secondChange, selected.label) }
                        }
                    }
                }
                if let problem = inspection.problem {
                    Label {
                        Text(verbatim: problem).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }
                if inspection.stale || (inspection.result == nil && inspection.selected != nil) {
                    Spacer()
                } else if let source = inspection.source, let result = inspection.result {
                    ParallelSource(
                        view: result.views[source.index], label: result.viewStages[source.index].title,
                        path: source.path, line: source.line)
                } else if let topic = inspection.drafting, let result = inspection.result,
                    let finding = inspection.evidence?.findings.first(where: { $0.id == topic })
                {
                    questionEditor(for: finding, in: result)
                } else if let result = inspection.result, let evidence = inspection.evidence {
                    report(result, evidence)
                } else if inspection.task != nil {
                    Spacer()
                } else {
                    picker
                }
                Divider()
                HStack {
                    if inspection.task != nil {
                        let loading = inspection.selected == nil && context.pull != nil
                        ReviewActivityLine(loading ? pullRequestString("finding") : summaryString("preparing"))
                    } else if !inspection.stale, let selected = inspection.selected {
                        let back = Button(
                            localized("Back", table: "ReviewWorkspace"), systemImage: "chevron.backward",
                            action: inspection.back)
                        ViewThatFits(in: .horizontal) {
                            back.fixedSize()
                            back.labelStyle(.iconOnly).help(localized("Back", table: "ReviewWorkspace"))
                        }
                        if let question = inspection.question, inspection.source == nil {
                            Button(assistantString("Copy Question"), systemImage: "doc.on.doc") {
                                inspection.copy(question)
                            }.buttonStyle(.borderedProminent).disabled(!inspection.canCopy)
                        } else if inspection.source == nil, inspection.result != nil || inspection.canRetry {
                            let title = pullRequestString(inspection.canRetry ? "retry" : "refresh")
                            Button(title, systemImage: "arrow.clockwise") {
                                inspection.compare(selected)
                            }
                        }
                    } else if !inspection.stale, inspection.choices != nil {
                        Button(pullRequestString("refresh"), systemImage: "arrow.clockwise", action: inspection.load)
                    }
                    Spacer(minLength: 0)
                    if inspection.task != nil {
                        Button(assistantString("Stop"), action: inspection.stop)
                            .keyboardShortcut(.cancelAction)
                    } else {
                        Button(gitHubReviewString("Done"), action: close)
                            .keyboardShortcut(.cancelAction)
                    }
                }
            }
            .padding(18)
            .frame(minWidth: ParallelSheet.minimum.width, minHeight: ParallelSheet.minimum.height)
            .onDisappear { inspection.stop() }
        }

        @ViewBuilder private func questionEditor(for finding: ParallelFinding, in comparison: ParallelComparison)
            -> some View
        {
            if !finding.evidenceIndices.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        passages(finding, comparison)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .disabled(inspection.task != nil)
            }
            let question = Binding(
                get: { inspection.question ?? "" },
                set: { inspection.revise($0, for: finding.id) })
            TextEditor(text: question)
                .font(.body)
                .scrollContentBackground(.hidden).padding(8)
                .frame(minHeight: 72)
                .background(.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator))
                .accessibilityLabel(assistantString("Question"))
                .disabled(inspection.task != nil)
                .id(finding.id)
            if inspection.copied {
                Label(assistantString("Copied to the clipboard."), systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            }
        }

        private func revision(_ stage: ParallelComparison.Stage, _ name: String) -> some View {
            HStack(spacing: 6) {
                Text(stage.title).font(.callout.weight(.medium)).foregroundStyle(.secondary).fixedSize()
                Text(verbatim: isolated(name)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }
            .help(name)
        }

        @ViewBuilder private var picker: some View {
            if context.pull != nil && inspection.choices == nil {
                Text(parallelString("choosePR")).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(parallelString("load"), systemImage: "arrow.down.circle", action: inspection.load)
                    .buttonStyle(.borderedProminent)
                Spacer(minLength: 0)
            } else if inspection.peers.isEmpty {
                Text(parallelString("noPeers")).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            } else {
                Text(parallelString(context.pull == nil ? "chooseBranch" : "sameTarget"))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                let items = inspection.matches
                if inspection.peers.count > 1 {
                    @Bindable var model = inspection
                    let label =
                        context.pull == nil
                        ? localized("filter", table: "RepositoryNavigation") : parallelString("filter")
                    TextField(label, text: $model.filter)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel(label)
                        .onSubmit {
                            if items.count == 1, let peer = items.first { inspection.compare(peer) }
                        }
                }
                if items.isEmpty {
                    Text(knowledgeString("noMatch")).foregroundStyle(.secondary)
                    Button(knowledgeString("all")) { inspection.filter = "" }
                    Spacer(minLength: 0)
                } else {
                    List(items) { peer in
                        Button {
                            inspection.compare(peer)
                        } label: {
                            HStack(spacing: ReaderChrome.gap) {
                                Image(systemName: peer.pull == nil ? "arrow.triangle.branch" : "arrow.triangle.pull")
                                    .foregroundStyle(.secondary).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: peer.label).fontWeight(.medium)
                                        .lineLimit(2).truncationMode(.middle)
                                    if let detail = peer.detail {
                                        Text(verbatim: detail).font(.callout).foregroundStyle(.secondary)
                                            .lineLimit(1).truncationMode(.middle)
                                    }
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.forward").foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                            .frame(minHeight: ReaderChrome.actionSize)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).reviewHover()
                        .help([peer.label, peer.detail].compactMap { $0 }.joined(separator: "\n"))
                    }
                }
            }
        }

        private func report(_ comparison: ParallelComparison, _ evidence: ParallelEvidence) -> some View {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if comparison.orderDependent {
                        Label(parallelString("order"), systemImage: "arrow.triangle.swap")
                    }
                    ForEach(comparison.stages.indices, id: \.self) { i in
                        let outcome = comparison.results[i]
                        if outcome.conflict {
                            let label = comparison.stages[i].title
                            Label(
                                parallelString("conflict") + " · " + isolated(label),
                                systemImage: "exclamationmark.triangle")
                            if !outcome.paths.isEmpty {
                                Text(verbatim: outcome.paths.map(isolated).joined(separator: "\n")).textSelection(
                                    .enabled)
                            }
                        }
                    }
                    if evidence.partial {
                        Label(parallelString("partial"), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                    }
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
                        Text(verbatim: comparison.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.callout).foregroundStyle(.secondary)
                        Text(
                            verbatim: [
                                ("baseVersion", comparison.target), ("firstChange", comparison.a),
                                ("secondChange", comparison.b), ("firstBase", comparison.baseA),
                                ("secondBase", comparison.baseB),
                            ].map { parallelString($0) + "\n" + isolated($1) }.joined(separator: "\n\n")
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
                get: { inspection.open == finding.id }, set: { inspection.open = $0 ? finding.id : nil })
            let checked = Binding<Bool>(
                get: { inspection.confirmed.contains(finding.id) },
                set: { value in
                    if value {
                        inspection.confirmed.insert(finding.id)
                    } else {
                        inspection.confirmed.remove(finding.id)
                    }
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
                    passages(finding, comparison)
                    if finding.confirmation && status != .unknown {
                        Toggle(parallelString("confirm"), isOn: checked).toggleStyle(.checkbox)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    DisclosureGroup(assistantString("Compare passages")) {
                        ForEach(finding.observations.indices, id: \.self) { index in
                            let state = finding.observations[index]
                            HStack {
                                Text(verbatim: isolated(comparison.viewStages[index].title)).fontWeight(.semibold)
                                Text(parallelString(testName(state.test))).foregroundStyle(.secondary)
                            }
                            if !finding.evidenceIndices.contains(index) { citations(state, comparison, index) }
                        }
                    }
                    Button(knowledgeFixString("ask"), systemImage: "square.and.pencil") {
                        inspection.draft(finding.id)
                    }.buttonStyle(.borderedProminent)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Label {
                        Text(parallelString(finding.topic) + " · " + parallelString(status.rawValue))
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        switch status {
                        case .clarify, .unknown:
                            Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
                        case .fixed:
                            Image(systemName: "checkmark.circle").foregroundStyle(.green)
                        case .existing:
                            Image(systemName: "clock").foregroundStyle(.secondary)
                        case .combined, .onlyA, .onlyB, .both:
                            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                        }
                    }.font(.headline)
                    if !expanded.wrappedValue || finding.topic == "link" {
                        Text(verbatim: finding.subject).foregroundStyle(.secondary)
                    }
                }
            }
        }

        @ViewBuilder private func passages(_ finding: ParallelFinding, _ comparison: ParallelComparison) -> some View {
            ForEach(finding.evidenceIndices, id: \.self) { index in
                citations(finding.observations[index], comparison, index)
            }
        }

        @ViewBuilder private func citations(
            _ observation: ParallelFinding.Observation,
            _ comparison: ParallelComparison, _ index: Int
        ) -> some View {
            let sources = observation.sources
            ForEach(sources.prefix(2).indices, id: \.self) { i in
                citation(sources[i], comparison, index)
            }
            if sources.count > 2 {
                DisclosureGroup(assistantString("Show source")) {
                    ForEach(sources.dropFirst(2).indices, id: \.self) { i in
                        citation(sources[i], comparison, index)
                    }
                }
            }
        }

        @ViewBuilder private func citation(
            _ quote: ParallelFinding.Quote, _ comparison: ParallelComparison, _ index: Int
        ) -> some View {
            VStack(alignment: .leading, spacing: 4) {
                sourceButton(comparison, index: index, path: quote.path, line: quote.line)
                    .font(.callout.weight(.medium))
                Text(EvidenceExcerpt.render(quote.text, literal: false))
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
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
            let label = isolated(comparison.viewStages[index].title)
            if let oid = state.blobs[path], state.texts[path] != nil {
                Button {
                    inspection.source = (index, path, line ?? 1)
                } label: {
                    Text(
                        verbatim: line.map { label + " · " + isolated(path + ":\($0)") }
                            ?? label
                    )
                    .multilineTextAlignment(.leading)
                }.buttonStyle(.link).help(oid)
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
                HStack(spacing: 6) {
                    Text(verbatim: label).font(.callout.weight(.medium))
                    if let oid = view.blobs[path] {
                        Text(verbatim: String(oid.prefix(12)))
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                            .textSelection(.enabled).help(oid).accessibilityLabel(Text(verbatim: oid))
                    }
                }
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
