### Check: could be a lint rule (`lint_note`)

This is not a finding, and a verifier ignores it. A reviewer returns one `lint_note` for the whole review, or `null`. Most reviews are `null`.

Look at the bug this PR fixes, the findings you raise, and the written rules the diff touches. Suggest a lint rule or CI check only when a script could catch every new case of one of them from the code alone, with no judgement and next to no false alarms, and the mistake is likely to come back. Search the repo's lint config, check scripts and CI first: if something already covers it, return `null`.

`{"rule": "what the check forbids, in at most 12 plain words; the exact pattern goes in example", "example": "path:line of the mistake, and the exact pattern the check would match", "checked": "the lint config and check scripts you searched, as paths"}`

It is a suggestion for an engineer, who decides whether to add it. Never ask the author to add it in this PR.
