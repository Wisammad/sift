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
| `P0` | must fix before merge: it breaks something users or the system rely on, loses or corrupts data or money, opens a security hole, or repeats code that already exists (the less-code check) |
| `P1` | should fix: a real bug in a narrower case (an edge case, a race, a missing check), a broken rule the repo marks as required, or comments the too-much-yap check cuts |
| `P2` | consider: minor or stylistic. Never posted as a line comment, only listed in the review summary |
