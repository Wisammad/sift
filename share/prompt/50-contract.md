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
| `P0` | must fix before merge: it breaks something users or the system rely on, loses or corrupts data or money, opens a security hole, or repeats code that already exists (the less-code check) |
| `P1` | should fix: a real bug in a narrower case (an edge case, a race, a missing check), a broken rule the repo marks as required, or comments the too-much-yap check cuts |
| `P2` | consider: minor or stylistic. Never posted as a line comment, only listed in the review summary |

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
