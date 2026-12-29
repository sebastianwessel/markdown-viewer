#if !APP_STORE
    import ReaderRendering
    import SwiftUI

    struct MergeResultView: View {
        @ObservedObject var review: MergeReview
        let ask: (String) -> Void

        var body: some View {
            if let plan = review.plan {
                let ready = review.readiness
                Text(mergeText(review.candidate == nil ? "checkTogether" : "combined"))
                    .font(.title.bold()).accessibilityAddTraits(.isHeader)
                if plan.disposition == .unsupported || plan.disposition == .clean && ready?.mergeable == false {
                    Label(mergeText("unsupported"), systemImage: "person.2")
                    ForEach(plan.paths, id: \.self) { path in
                        DisclosureGroup(path) {
                            version("proposal", plan.proposed[path])
                            version("target", plan.team[path])
                            version("original", plan.original[path])
                        }
                    }
                }
                ForEach(plan.conflicts) { conflict in
                    Button {
                        review.show(conflict)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: ReaderChrome.gap) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: conflict.location).font(.headline)
                                if let choice = review.choices[conflict.id] {
                                    MergeWording(text: choice, original: conflict.original)
                                }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "pencil").foregroundStyle(.secondary)
                        }.reviewCard(selected: false).multilineTextAlignment(.leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).reviewHover()
                }
                if let check = review.check { findings(check) }
                if let candidate = review.candidate {
                    group(candidate.update, "changes")
                    group(candidate.remaining, "remaining")
                    if candidate.remaining.isEmpty {
                        Label(mergeText("empty"), systemImage: "checkmark.circle")
                    } else if let ready, ready.allowed {
                        authorization(ready)
                    } else {
                        Label(
                            mergeText(ready?.restriction?.rawValue ?? "unverified"), systemImage: "person.crop.circle")
                    }
                }
                if !plan.paths.isEmpty || review.candidate != nil {
                    Button(mergeText("handoff"), systemImage: "bubble.left") {
                        var messages = plan.conflicts.map { $0.message(review.choices[$0.id]) }
                        let paths = plan.paths.filter { path in !plan.conflicts.contains(where: { $0.path == path }) }
                        if !paths.isEmpty { messages += [mergeText("question")] + paths }
                        ask(messages.joined(separator: "\n\n"))
                    }
                }
            }
        }

        @ViewBuilder private func version(_ key: String, _ bytes: Data?) -> some View {
            if let bytes {
                VStack(alignment: .leading) {
                    Text(mergeText(key)).font(.headline)
                    Text(verbatim: String(decoding: bytes, as: UTF8.self)).textSelection(.enabled)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }

        @ViewBuilder private func findings(_ check: MergeReviewCheck) -> some View {
            if check.partial {
                Label(mergeText("partial"), systemImage: "info.circle").foregroundStyle(.secondary)
            }
            if !check.findings.isEmpty {
                Label(mergeText("issues"), systemImage: "exclamationmark.triangle")
                    .font(.title3.bold()).foregroundStyle(.orange)
                ForEach(check.findings) { issue in
                    VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                        Text(verbatim: issue.path).font(.callout).foregroundStyle(.secondary)
                        Text(verbatim: issue.title).font(.headline)
                        DisclosureGroup(assistantString("View sources")) {
                            Text(verbatim: issue.evidence.joined(separator: "\n")).textSelection(.enabled)
                        }
                        ForEach(issue.options.indices, id: \.self) { index in
                            let option = issue.options[index]
                            let wording = option.edits.map { $0.source.url.lastPathComponent + "\n" + $0.replacement }
                                .joined(separator: "\n\n")
                            Text(verbatim: wording).textSelection(.enabled)
                            if review.candidate != nil {
                                Button(mergeText("apply")) { review.preview(applying: option) }
                            } else {
                                Button(mergeText("handoff")) { ask(mergeText("suggestion") + "\n\n" + wording) }
                            }
                        }
                        if issue.options.isEmpty {
                            Button(mergeText("ask")) {
                                ask(issue.path + "\n" + issue.title + "\n" + mergeText("question"))
                            }
                        }
                    }.reviewCard(selected: false)
                }
            } else if !check.partial {
                Label(mergeText("clean"), systemImage: "checkmark").foregroundStyle(.secondary)
            }
            if !review.corrections.isEmpty {
                Button(mergeText("reset")) { review.preview(reset: true) }
            }
        }

        @ViewBuilder private func group(_ changes: [MergeDifference], _ key: String) -> some View {
            if !changes.isEmpty {
                VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                    Text(mergeText(key) + " · \(changes.count)").font(.headline)
                    ForEach(changes, id: \.path) { change in
                        DisclosureGroup {
                            MergeFileComparison(change: change)
                        } label: {
                            Text(verbatim: change.path).truncationMode(.middle)
                        }.id((review.candidate?.tree ?? "") + key + change.path)
                    }
                }
            }
        }

        @ViewBuilder private func authorization(_ ready: MergeReadiness) -> some View {
            Divider()
            VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                Text(mergeText("destination", ready.pin.branch, ready.login)).font(.headline)
                Text(mergeText("explain", ready.pin.targetBranch, ready.pin.targetBranch))
                    .foregroundStyle(.secondary)
                if ready.autoMerge == true {
                    Label(mergeText("auto"), systemImage: "exclamationmark.triangle")
                }
                TextField(pullUpdateString("summary"), text: $review.summary).textFieldStyle(.roundedBorder)
                    .accessibilityLabel(pullUpdateString("summary"))
                if review.requiresExplanation {
                    TextField(mergeText("exception"), text: $review.exception).textFieldStyle(.roundedBorder)
                        .accessibilityLabel(mergeText("exception"))
                }
                if !PullUpdatePreview.isValidSummary(review.commitMessage) {
                    Text(pullRequestString("invalidSummary")).foregroundStyle(.secondary)
                }
                Button(mergeText("update"), systemImage: "arrow.up.circle", action: review.publish)
                    .buttonStyle(.borderedProminent).disabled(!review.canSend)
            }.disabled(review.activity != nil)
        }
    }

    /// Keep the full exact text available, even for mode changes and edits
    /// that look the same when Markdown is rendered.
    private struct MergeFileComparison: View {
        let change: MergeDifference
        @State private var edits: [SnapshotEdit]?
        var body: some View {
            let previous = String(decoding: change.before ?? Data(), as: UTF8.self)
            let current = String(decoding: change.after ?? Data(), as: UTF8.self)
            VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                if change.oldMode != change.newMode {
                    Text(verbatim: (change.oldMode ?? "–") + " → " + (change.newMode ?? "–"))
                }
                if let edits {
                    ForEach(edits.indices, id: \.self) { index in
                        let edit = edits[index]
                        if edit.before.length > 0 {
                            passage((previous as NSString).substring(with: edit.before), removed: true)
                        }
                        if edit.current.length > 0 {
                            passage((current as NSString).substring(with: edit.current), removed: false)
                        }
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
                if change.before != nil {
                    DisclosureGroup(mergeText("before")) { Text(verbatim: previous).textSelection(.enabled) }
                }
                if change.after != nil {
                    DisclosureGroup(mergeText("combined")) { Text(verbatim: current).textSelection(.enabled) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
                .task {
                    let result = await Task.detached { SnapshotEdit.markdown(before: previous, current: current) }.value
                    if !Task.isCancelled { edits = result }
                }
        }

        private func passage(_ text: String, removed: Bool) -> some View {
            Label {
                Text(verbatim: text).textSelection(.enabled)
            } icon: {
                Image(systemName: removed ? "minus" : "plus")
                    .foregroundStyle(removed ? .red : .green)
                    .accessibilityLabel(mergeText(removed ? "before" : "combined"))
            }
        }
    }
#endif
