## Output contract

Return **one JSON object and nothing else** — no prose before or after, no markdown
fence around it.

```
{
  "schema_version": 1,
  "summary": "2-5 sentences on what the PR does and your overall read.",
  "suggested_verdict": "approve" | "comment" | "request_changes",
  "findings": [
    {
      "path": "relative/path/from/repo/root.ts",
      "line": 42,
      "start_line": 40,
      "side": "RIGHT",
      "severity": "P0" | "P1" | "P2",
      "kind": "bug" | "rule" | "question" | "yap" | "cant-fail" | "flaky" | "stale-doc" | "idea" | "reuse",
      "title": "what goes wrong, at most 8 words",
      "body": "the trigger, then the fix; at most about 70 words. markdown.",
      "suggestion": "optional replacement code for exactly those lines"
    }
  ],
  "fixed_prior": ["a23f9e0f2eda"],
  "intent_note": {
    "issue": "TICKET-123",
    "verdict": "fulfils" | "partial" | "diverges" | "unknown" | "no_ticket",
    "body": "what the issue asked / what the PR does / gaps"
  }
}
```

**Line anchoring — this matters.** `path` and `line` must point at a line that appears
in the diff below:

- `side: "RIGHT"` (default) → a line that is **added (`+`) or unchanged context**.
  `line` is its line number in the **new** file.
- `side: "LEFT"` → a line that is **removed (`-`)**. `line` is its number in the **old** file.
- For a multi-line finding set `start_line` (first line) and `line` (last line).
- The diff below is annotated with real line numbers — use them exactly.
- A finding whose line is not in the diff is still valuable: include it with the correct
  `path` and omit `line`. It will be reported in the summary instead of inline.

**Priority**

| value | use for |
|---|---|
| `P0` | blocks the merge: it hurts someone the day it ships, or costs more to undo once it is in. Wrong or lost data or money, a number that is silently wrong, a security or privacy hole; a crash or a feature that does not work in normal use; anything that breaks others (the build, a deploy, an app version already installed, a flaky test); a step that cannot be undone; code that repeats what exists, that nothing uses or that nobody asked for; a contradiction of the core idea; a repo rule that says itself that it blocks |
| `P1` | should fix, but safe to fix after: a bug that needs unusual timing or input and does little harm, any other broken rule the repo marks as required, a test that proves nothing, a doc the diff makes wrong, a comment the too-much-yap check cuts |
| `P2` | consider: minor or stylistic. Never posted as a line comment, only listed in the review summary |

When it sits between two, ask: if this merged today, would someone be hurt, or would it be harder to remove next week? No: not `P0`. A `question`, and anything not confirmed, is never `P0`. What a machine could check (a type error, a test that breaks, a lint, size or forbidden-pattern rule the repo wrote down) is `P0` when nothing checks it here, and `P1` only when this repo's CI does: open the workflow and the config it runs, and name them in the finding. Many repos have no such check, so never assume one.

**Kind**

| value | use for |
|---|---|
| `bug` | something fails at runtime or gives a wrong result |
| `rule` | breaks a required repo standard listed above |
| `question` | genuinely needs the author's answer |
| `yap` | a comment on an added line that is not absolutely necessary (extra check, if listed above) |
| `cant-fail` | a new or changed test that proves nothing, or that misses the PR's main change breaking (extra check, if listed above) |
| `flaky` | a test whose result can vary between runs (extra check, if listed above) |
| `stale-doc` | a doc the diff makes wrong and the PR did not update (extra check, if listed above) |
| `idea` | the diff contradicts a core line of the project (extra check, if listed above) |
| `reuse` | added code the PR does not need: it repeats what exists, nothing uses it, nobody asked for it, or it could be much shorter (extra check, if listed above) |

**Writing a finding.** `title` is what goes wrong, in at most 8 words. `body` is at most
about 70 words: the concrete trigger (the input or sequence of events) in 1-3 sentences,
then one sentence on the fix. Do not restate code the reader can see. Include `suggestion`
whenever the fix is a clean replacement of exactly the commented lines.

**`fixed_prior`** lists the ids of findings from "Findings already posted" that the
current code has fixed. Check the code for each one before you list it: the author is
told it is fixed. Leave out anything still present, anything you could not check, and
anything declined. An empty list when there was nothing posted before.

**`suggestion`** must be the exact replacement text for the commented line range —
omit it unless it applies cleanly on its own.

**`intent_note`** answers "does this PR do what its ticket asked?" Use the ticket
context provided above if present; if there is no linked ticket, set
`verdict: "no_ticket"` and leave `body` empty.
