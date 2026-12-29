# md-viewer specification

See [From understanding to a decision](review-journeys.md) for the action and navigation refactor.

The [comment workspace](workspace-journeys.md) connects private questions, attributed Assistant findings, Git history and team review. See the [native navigation and comment behavior](reader.md#work-comments-and-pull-requests).

Use the [development worklist](worklist.md) to capture feedback, check current priorities and track outstanding verification.

The [folder review contract](reader.md#folder-review) and [verification record](verification.md#folder-review) describe local knowledge maintenance. The [research](knowledge-maintenance.md), [implementation sequence](knowledge-refactor.md) and [interactive Atlas example](knowledge-walkthrough.html) include design experiments beyond the current app.

The [connected review concept](connected-review-concept.md) explores how a decision affects related passages and parallel pull requests. The [connected review contract](reader.md#connected-review) identifies the implemented subset and its limits.

The [PR conflict resolution design and delivery notes](pr-conflict-resolution.md) follow one decision from competing edits through a team discussion, a private preview and a verified update to the request branch.

See the [Assistant refactor plan](assistant-refactor.md) for user-initiated document reviews, focused questions and proposed edits. The [optional model study](local-model-options.md) evaluates offline Core AI exports for the [proposed model manager and file actions](assistant-refactor.md#optional-local-models-and-file-actions). The [on-device evaluation](apple-on-device.md) compares Apple frameworks on the Atlas exercise and explains which features work without a generative model.

Read the [reader contract](reader.md) for supported behavior and component ownership. Each capability has a stable scenario in the [acceptance criteria](acceptance.yaml). The [verification record](verification.md) describes the checks performed and the evidence still needed. The [native design guide](design.md) defines window hierarchy, control conventions, and review checks. The [macOS interaction review](native-review.md) traces user actions through the app and identifies the highest-risk transitions.

For changes affecting rendering or GitHub compatibility, check the affected surfaces against the same examples. See the [rendering corpus](rendering-quality.md), [Mermaid benchmark](mermaid-baseline.md) and [math evaluation](math-evaluation.md).

See [what lasts between sessions](workspace-journeys.md#what-lasts-between-sessions) for the boundary between temporary work, committed documents and PR feedback.

## Requirements and evidence

Use the [reader contract](reader.md) and [acceptance scenarios](acceptance.yaml) for agreed behavior. Keep the reason for a new constraint beside it, such as a user decision, a reproducible failure or a platform or safety constraint. Plans and research describe options. A follow-up in the worklist records a question or remaining check unless an explicit release condition applies.

Document current limits with their owner and purpose. A file-size bound can protect memory, while a sharing limit controls what a person can approve. Review changes to those boundaries against the corresponding safety and usability tests. Window sizes, document counts and languages used in a test describe how to reproduce it. Choose additional cases where behavior changes.

For quality comparisons, report what was tested, the baseline, successes, misses and uncertainty. Keep benchmark scores and study designs separate from acceptance criteria. Record the evidence and decision behind any new pass threshold.

### Performance evidence

Report timings as observations. Compare the same task on comparable hardware and builds, record the workload, cache state and sample count, and distinguish time to a usable result from background completion. Prioritize delays that interrupt reading, typing, navigation or cancellation. A benchmark alone does not block delivery. Any proposed timing requirement needs evidence of user impact and an explicit decision before it becomes an acceptance criterion.

The project adapts [Zerolang's checked-edit workflow](https://zerolang.ai/) to native Swift development. A scenario identifies the intended change. The implementation uses named symbols and target dependencies to locate callers, compiles the changed code and exercises its entry points. The resulting observations provide the basis for review.
