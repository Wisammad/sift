## Output contract

Return **one JSON object and nothing else** — no prose before or after, no markdown
fence around it.

```
{
  "results": [
    {
      "id": "c1",
      "verdict": "confirmed" | "refuted" | "unsure" | "duplicate",
      "severity": "P0" | "P1" | "P2",
      "same_as": "only for a duplicate: a candidate id (c1..cN) or an id from the already-posted findings, without the brackets",
      "evidence": "one or two sentences with file:line: what you checked and what it showed."
    }
  ]
}
```

Every candidate id appears **exactly once**, with the id copied unchanged. `same_as` is
required for a `duplicate` and left out otherwise; it never names the candidate itself, and
two candidates never name each other.

**Priority**

| value | use for |
|---|---|
| `P0` | blocks the merge: it hurts someone the day it ships, or costs more to undo once it is in. Wrong or lost data or money, a number that is silently wrong, a security or privacy hole; a crash or a feature that does not work in normal use; anything that breaks others (the build, a deploy, an app version already installed, a flaky test); a step that cannot be undone; code that repeats what exists, that nothing uses or that nobody asked for; a contradiction of the core idea; a repo rule that says itself that it blocks |
| `P1` | should fix, but safe to fix after: a bug that needs unusual timing or input and does little harm, any other broken rule the repo marks as required, a test that proves nothing, a doc the diff makes wrong, a comment the too-much-yap check cuts |
| `P2` | consider: minor or stylistic. Never posted as a line comment, only listed in the review summary |

When it sits between two, ask: if this merged today, would someone be hurt, or would it be harder to remove next week? No: not `P0`. A `question`, and anything not confirmed, is never `P0`. What a machine could check (a type error, a test that breaks, a lint, size or forbidden-pattern rule the repo wrote down) is `P0` when nothing checks it here, and `P1` only when this repo's CI does: open the workflow and the config it runs, and name them in the finding. Many repos have no such check, so never assume one.
