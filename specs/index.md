# md-viewer specification

Use the [development worklist](worklist.md) to capture feedback, check current priorities and track outstanding verification.

The [connected review concept](connected-review-concept.md) explores how a decision affects related passages and parallel pull requests. The [connected review contract](reader.md#connected-review) identifies the implemented subset and its limits.

The [on-device evaluation](apple-on-device.md) compares Apple frameworks on the Atlas exercise and explains which features work without a generative model.

Read the [reader contract](reader.md) for supported behavior and component ownership. Each capability has a stable scenario in the [acceptance criteria](acceptance.yaml). The [verification record](verification.md) describes the checks performed and the evidence still needed. The [native design guide](design.md) defines window hierarchy, control conventions, and review checks. The [macOS interaction review](native-review.md) traces user actions through the app and identifies the highest-risk transitions.

Rendering quality and GitHub compatibility are high-priority release checks. See the [rendering corpus](rendering-quality.md), [Mermaid benchmark](mermaid-baseline.md) and [math evaluation](math-evaluation.md).

The project adapts [Zerolang's checked-edit workflow](https://zerolang.ai/) to native Swift development. A scenario identifies the intended change. The implementation uses named symbols and target dependencies to locate callers, compiles the changed code and exercises its entry points. The resulting observations provide the basis for review.
