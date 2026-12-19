# Working on md-viewer

Open [specs/index.md](specs/index.md) for product intent. Keep ordinary reader instructions in [docs/reader-guide.md](docs/reader-guide.md), verification evidence in [specs/verification.md](specs/verification.md), and recurring engineering lessons in the project skill.

For changes to reader behavior use [spec-driven-workflow](skills/spec-driven-workflow/SKILL.md) with [readerview-change](skills/readerview-change/SKILL.md). The user’s requested implementation authorizes building and testing the reader. Record the checks actually completed and any outstanding acceptance evidence. Apply [agent-skill-architect](skills/agent-skill-architect/SKILL.md) when changing a skill. Keep vendor skills pristine and adjust the project skill when conversation or implementation evidence changes how work should be done.

Use the current repository as the source for implementation. Prefer an existing Apple framework or already bundled capability for a new behavior. For a dependency, identify its owner, maintenance evidence, license, pinned version and distribution impact. Remove superseded code, unused settings and obsolete documentation within the changed scope.

Before handing off, run the checks in the README and `node scripts/check-workflow.mjs` from the project root. Compare the changed behavior with its acceptance scenario and its end-user instructions. Include the observed result and remaining manual checks in the handoff.
