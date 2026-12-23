### Check: could be a lint rule (`lint_note`)

This is not a finding, and a verifier ignores it. A reviewer returns one `lint_note` for the whole review, or `null`.

Ask what kind of mistake this PR cleans up, and whether a script could stop the next one. The strongest case is a PR that fixes the same mistake in several places: it will come back, so suggest the rule. Then look at the findings you raise and the written rules the diff touches.

A rule qualifies when it reads the code alone and is right nearly every time it fires. It does not have to catch every case: a narrow rule that catches the common form is enough, and old cases can be frozen in a baseline. Return `null` when telling right from wrong needs judgement, when the mistake is a one-off, or when the repo already checks it: search its lint config, its own lint plugins, check scripts and CI first.

`{"rule": "what the check forbids, in at most 12 plain words; the exact pattern goes in example", "example": "path:line of the mistake, and the exact pattern the check would match", "checked": "the lint config and check scripts you searched, as paths"}`

It is a suggestion for an engineer, who decides whether to add it. Never ask the author to add it in this PR.
