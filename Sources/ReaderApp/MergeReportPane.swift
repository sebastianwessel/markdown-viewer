#if !APP_STORE
    import SwiftUI
    import ReaderRendering

    /// A drill-down in the existing report. The initial check never takes
    /// focus or changes the page someone is already reading.
    struct MergeReportPane<Overview: View>: View {
        @ObservedObject var review: MergeReview
        @ObservedObject var report: PullReviewReport
        @ViewBuilder let overview: () -> Overview
        @State private var privateMessage: String?
        @State private var copied = false

        var body: some View {
            if review.route == .overview {
                overview()
            } else {
                VStack(spacing: 0) {
                    HStack {
                        ReviewBackButton(title: mergeText("overview"), action: review.back)
                            .disabled(review.publishing)
                        Spacer()
                        Text(verbatim: "#\(review.pull.number)  " + review.pull.title)
                            .lineLimit(1).foregroundStyle(.secondary)
                    }.padding(ReaderChrome.gap)
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: ReaderChrome.inset) {
                            if case .decide(let id) = review.route, let plan = review.plan,
                                let index = plan.conflicts.firstIndex(where: { $0.id == id })
                            {
                                let conflict = plan.conflicts[index]
                                if let root = report.mergeDiscussion(for: conflict, review: review) {
                                    let reply = report.replies(to: root).last ?? root
                                    Label(
                                        "@" + (reply.user?.login ?? discussionString("unknown")),
                                        systemImage: "bubble.left"
                                    )
                                    .foregroundStyle(.secondary)
                                    Text(verbatim: reply.body).textSelection(.enabled)
                                }
                                MergeChoiceView(
                                    review: review, conflict: conflict,
                                    index: index, total: plan.conflicts.count, ask: ask
                                )
                                .id(id)
                            } else {
                                MergeResultView(review: review, ask: ask)
                            }
                            MergeProgress(review: review)
                        }.frame(maxWidth: 820, alignment: .leading).padding(ReaderChrome.inset)
                            .frame(maxWidth: .infinity)
                    }.id(review.route)
                }.onExitCommand { review.back() }
                    .onChange(of: review.route) { privateMessage = nil }
                    .popover(
                        isPresented: Binding(get: { privateMessage != nil }, set: { if !$0 { privateMessage = nil } })
                    ) {
                        if let privateMessage {
                            VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                                Text(mergeText("keepDraft")).font(.headline)
                                ScrollView { Text(verbatim: privateMessage).textSelection(.enabled) }.frame(
                                    maxHeight: 220)
                                Button(mergeText(copied ? "copyDone" : "copy"), systemImage: "doc.on.doc") {
                                    NSPasteboard.general.clearContents()
                                    copied = NSPasteboard.general.setString(privateMessage, forType: .string)
                                }
                            }.frame(width: 290).padding()
                        }
                    }
            }
        }

        private func ask(_ message: String) {
            guard review.valid(), !review.publishing else { return }
            let conflict: MergeConflict?
            if case .decide(let id) = review.route {
                conflict = review.plan?.conflicts.first { $0.id == id }
            } else {
                conflict = nil
            }
            if report.prepareMergeDiscussion(message, conflict: conflict, review: review) {
                review.back()
            } else {
                copied = false
                privateMessage = message
            }
        }
    }

    struct MergeReportRow: View {
        @ObservedObject var review: MergeReview
        var body: some View {
            VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                if let receipt = review.receipt, !review.publishing {
                    MergeConfirmation(review: review, receipt: receipt)
                } else if review.needsScope {
                    Button(mergeText("scope"), systemImage: "arrow.triangle.merge") { review.start(explicit: true) }
                    Text(mergeText("scopeHint")).font(.callout).foregroundStyle(.secondary)
                } else if let plan = review.plan, !review.stale, review.activity == nil {
                    if plan.disposition == .alreadyIncluded {
                        Text(mergeText("included"))
                    } else if plan.disposition != .clean || review.check?.findings.isEmpty == false
                        || review.readiness?.mergeable == false
                    {
                        entry(plan)
                    } else {
                        Label(
                            mergeText(plan.partial || review.check?.partial == true ? "partial" : "clean"),
                            systemImage: plan.partial || review.check?.partial == true ? "info.circle" : "checkmark"
                        )
                        .font(.callout).foregroundStyle(.secondary)
                    }
                    if let ready = review.readiness {
                        let states = ready.conditions
                        if !states.isEmpty {
                            Text(verbatim: states.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                MergeProgress(review: review)
            }
        }

        private func entry(_ plan: MergePlan) -> some View {
            let item = review.outstanding.first
            return Button(action: review.begin) {
                HStack(spacing: ReaderChrome.inset) {
                    Image(systemName: item == nil ? "doc.text.magnifyingglass" : "arrow.triangle.branch")
                        .foregroundStyle(.orange).font(.title2)
                    VStack(alignment: .leading, spacing: 4) {
                        if let item {
                            Text(mergeText("count", review.outstanding.count, plan.conflicts.count))
                                .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                            Text(verbatim: review.impact[item.id]?.question ?? item.subject(in: plan)).font(
                                .title3.bold())
                            Text(verbatim: item.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        } else {
                            Text(mergeText(plan.disposition == .conflicted ? "result" : "checkTogether")).font(
                                .headline)
                            if plan.disposition == .unsupported
                                || review.readiness?.mergeable == false && plan.disposition == .clean
                            {
                                Text(mergeText("unsupported")).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.forward").foregroundStyle(.secondary)
                }.reviewCard(selected: false).contentShape(Rectangle()).multilineTextAlignment(.leading)
            }.buttonStyle(.plain).reviewHover()
        }
    }

    extension MergeReadiness {
        fileprivate var conditions: [String] {
            var keys: [String] = []
            if mergeable == nil { keys.append("waiting") }
            if state == "BEHIND" { keys.append("behind") }
            if checks == "PENDING" || checks == "EXPECTED" { keys.append("pending") }
            if checks == "FAILURE" || checks == "ERROR" { keys.append("checksFailed") }
            if review == "REVIEW_REQUIRED" { keys.append("review") }
            if review == "CHANGES_REQUESTED" { keys.append("requested") }
            if keys.isEmpty && state == "BLOCKED" { keys.append("blocked") }
            if pin.queued || pin.queueEnabled { keys.append("queue") }
            if autoMerge == true { keys.append("auto") }
            return keys.map { mergeText($0) }
        }
    }

    private struct MergeProgress: View {
        @ObservedObject var review: MergeReview
        var body: some View {
            if let activity = review.activity {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(mergeText(activity.rawValue))
                    if !review.publishing {
                        Button(reviewString("Cancel")) { review.cancel() }
                    }
                }
            } else if let failure = review.failure {
                Label(review.stale ? mergeText("stale") : failure, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary).textSelection(.enabled)
                if review.stale {
                    Button(mergeText("latest")) { review.reopen?() }
                } else if review.receipt == nil {
                    Button(pullRequestString("refresh")) { review.start() }
                }
            } else if review.needsStatus {
                Button(pullRequestString("refresh")) { review.start() }
            } else if review.plan == nil && !review.needsScope && review.receipt == nil {
                Button(mergeText("scope")) { review.start() }
            }
        }
    }

    private struct MergeConfirmation: View {
        @ObservedObject var review: MergeReview
        let receipt: MergeReceipt
        var body: some View {
            let delivered = receipt.status == .delivered || receipt.status == .targetAdvanced
            Label(
                mergeText(receipt.status == .checking ? "unknown" : receipt.status.rawValue),
                systemImage: delivered ? "checkmark.circle" : "info.circle"
            ).font(.headline)
            Text(verbatim: receipt.summary + " · " + receipt.branch + " · " + receipt.commit.prefix(8))
                .foregroundStyle(.secondary).textSelection(.enabled)
            if receipt.status == .retryAvailable {
                Text(mergeText("destination", receipt.branch, receipt.login))
                if receipt.pin.autoMergeMethod != nil { Text(mergeText("auto")) }
            }
            if review.activity == nil {
                ReviewCardActions {
                    if delivered {
                        Button(mergeText("latest")) { review.reopen?() }
                    } else {
                        Button(mergeText("status")) { review.confirm() }
                        if receipt.status == .retryAvailable {
                            Button(pullUpdateString("retry")) { review.confirm(retry: true) }
                        }
                        if receipt.canForget {
                            Button(mergeText("discard"), role: .destructive) { review.discard() }
                        }
                    }
                }
            }
        }
    }

    extension MergeConflict {
        func subject(in plan: MergePlan) -> String {
            if line > 0, let bytes = plan.proposed[path], let text = String(data: bytes, encoding: .utf8),
                let heading = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).prefix(line)
                    .last(where: { $0.hasPrefix("#") && $0.drop(while: { $0 == "#" }).first == " " })
            {
                return String(heading.drop(while: { $0 == "#" || $0 == " " }))
            }
            return mergeText("decision")
        }

        var location: String { path + (line > 0 ? " · \(line)" : "") }
        func message(_ choice: String?) -> String {
            if let choice {
                return location + "\n" + mergeText("suggestion") + "\n" + quote(choice)
            }
            return location + "\n" + mergeText("question") + "\n\n"
                + mergeText("proposal") + "\n" + quote(proposed) + "\n\n" + mergeText("target") + "\n" + quote(team)
        }
        private func quote(_ text: String) -> String {
            (text.isEmpty ? mergeText("removed") : text).split(
                omittingEmptySubsequences: false, whereSeparator: \.isNewline
            )
            .map { "> " + $0 }.joined(separator: "\n")
        }
    }

    struct MergeChoiceView: View {
        @ObservedObject var review: MergeReview
        let conflict: MergeConflict
        let index: Int
        let total: Int
        let ask: (String) -> Void
        @State private var selected: String?
        @State private var custom: String?
        @State private var composing = false
        @State private var restored = false

        var body: some View {
            let impact = review.impact[conflict.id]
            VStack(alignment: .leading, spacing: 5) {
                Text(mergeText("step", index + 1, total) + " · " + conflict.location).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle)
                Text(impact?.question ?? mergeText("decision")).font(.title.bold()).accessibilityAddTraits(.isHeader)
                Text(mergeText("private")).foregroundStyle(.secondary)
            }
            if let both = conflict.suggested {
                option("both", wording: both, impact: impact?.both)
            }
            option("proposal", wording: conflict.proposed, impact: impact?.proposed)
            option("target", wording: conflict.team, impact: impact?.team)
            if let impact {
                DisclosureGroup(mergeText("counts")) {
                    Text(verbatim: impact.table.joined(separator: "\n")).monospaced().textSelection(.enabled)
                }
            }
            if review.inspect != nil, conflict.line > 0, conflict.teamLine > 0 {
                Button(evidenceString("compare"), systemImage: "doc.on.doc") {
                    if let plan = review.plan, let papers = conflict.evidence(in: plan, root: review.root) {
                        review.inspect?(papers)
                    }
                }
            }
            DisclosureGroup(mergeText("original")) {
                Text(verbatim: conflict.original).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let ready = review.readiness {
                MergeReasoningView(
                    context: .init(
                        id:
                            "\(ready.pin.account)-\(ready.pin.requestID)-\(ready.pin.head)-\(ready.pin.target)-\(conflict.id)",
                        original: conflict.original, proposed: conflict.proposed, team: conflict.team,
                        isCurrent: { [weak review] in review?.canDecide == true && review?.route == .decide(conflict.id)
                        }
                    )
                ) { text in edit(text) }.disabled(composing)
            }
            if custom != nil {
                MarkdownComposer(
                    text: Binding(get: { custom ?? "" }, set: edit), label: mergeText("custom"), composing: $composing
                )
                .frame(minHeight: 150, idealHeight: 190, maxHeight: 260)
                .disabled(!review.canDecide)
            }
            ViewThatFits(in: .horizontal) {
                HStack { actions }.fixedSize()
                VStack(alignment: .leading) { actions }
            }
            .disabled(composing || !review.canDecide)
            .onAppear {
                guard !restored else { return }
                restored = true
                let choice = review.choices[conflict.id]
                if let draft = review.drafts[conflict.id] {
                    custom = draft
                } else if let choice {
                    let options = [conflict.proposed, conflict.team, conflict.suggested].compactMap { $0 }
                    if options.contains(where: { $0.utf8.elementsEqual(choice.utf8) }) {
                        selected = choice
                    } else {
                        custom = choice
                    }
                }
            }
        }

        private var value: String? {
            guard let custom else { return selected }
            guard !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            if custom.last?.isNewline != true, conflict.proposed.utf8.last == 10 || conflict.team.utf8.last == 10 {
                return custom + (conflict.proposed.hasSuffix("\r\n") || conflict.team.hasSuffix("\r\n") ? "\r\n" : "\n")
            }
            return custom
        }

        private func edit(_ text: String) {
            custom = text
            review.draft(text, for: conflict.id)
        }

        @ViewBuilder private var actions: some View {
            let more = review.outstanding.contains { $0.id != conflict.id }
            let last = review.plan?.disposition == .conflicted ? "result" : "handoff"
            Button(mergeText(more ? "next" : last)) {
                if let value { review.choose(value, for: conflict) }
            }.buttonStyle(.borderedProminent).disabled(value == nil)
            if custom == nil {
                Button(mergeText("custom")) { edit(selected ?? conflict.suggested ?? conflict.proposed) }
            }
            Button(mergeText("ask")) {
                var message = conflict.message(value)
                if value == nil, let impact = review.impact[conflict.id] {
                    message =
                        conflict.location + "\n" + (impact.question ?? mergeText("question"))
                        + "\n" + mergeText("proposal") + " · " + mergeText("impact", impact.proposed)
                        + "\n" + mergeText("target") + " · " + mergeText("impact", impact.team)
                }
                ask(message)
            }
        }

        private func option(_ title: String, wording: String, impact: String?) -> some View {
            let chosen = custom == nil && selected?.utf8.elementsEqual(wording.utf8) == true
            return Button {
                selected = wording
                custom = nil
                review.draft(nil, for: conflict.id)
            } label: {
                VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                    HStack {
                        Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(chosen ? Color.accentColor : .secondary)
                        Text(mergeText(title)).font(.headline)
                    }
                    if let impact { Text(mergeText("impact", impact)).fontWeight(.semibold).foregroundStyle(.tint) }
                    MergeWording(text: wording, original: conflict.original)
                        .font(.body).fixedSize(horizontal: false, vertical: true)
                }.reviewCard(selected: chosen).contentShape(Rectangle()).multilineTextAlignment(.leading)
            }.buttonStyle(.plain).reviewHover().disabled(composing || !review.canDecide)
        }
    }
#endif
