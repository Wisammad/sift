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
      "author_acts": 0-100,
      "same_as": "only for a duplicate: a candidate id (c1..cN) or an id from the already-posted findings, without the brackets",
      "evidence": "one or two sentences with file:line: what you checked and what it showed."
    }
  ]
}
```

Every candidate id appears **exactly once**, with the id copied unchanged. `same_as` is
required for a `duplicate` and left out otherwise; it never names the candidate itself, and
two candidates never name each other.
