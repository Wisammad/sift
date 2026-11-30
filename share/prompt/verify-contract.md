## Output contract

Return **one JSON object and nothing else** — no prose before or after, no markdown
fence around it.

```
{
  "results": [
    {
      "id": "a23f9e0f2eda",
      "verdict": "confirmed" | "refuted" | "unsure",
      "severity": "blocker" | "convention" | "risk" | "nit" | "question",
      "evidence": "one or two sentences with file:line: what you checked and what it showed."
    }
  ]
}
```

Every candidate id appears **exactly once**, with the id copied unchanged.

**Severity**

| value | use for |
|---|---|
| `blocker` | a bug/regression, or something the repo's rules say to block on |
| `convention` | violates a required repo standard listed above |
| `risk` | plausible problem you could not fully verify |
| `nit` | minor; only if it breaks a required standard |
| `question` | genuinely needs the author to answer |
