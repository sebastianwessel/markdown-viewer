# md-viewer specification

Use the [development worklist](worklist.md) to capture feedback, check current priorities and track outstanding verification.

Read the [reader contract](reader.md) for supported behavior and component ownership. Each capability has a stable scenario in the [acceptance criteria](acceptance.yaml). The [verification record](verification.md) describes the checks performed and the evidence still needed. The [native design guide](design.md) defines window hierarchy, control conventions, and review checks.

The project adapts [Zerolang's checked-edit workflow](https://zerolang.ai/) to native Swift development. A scenario identifies the intended change. The implementation uses named symbols and target dependencies to locate callers, compiles the changed code and exercises its entry points. The resulting observations provide the basis for review.
