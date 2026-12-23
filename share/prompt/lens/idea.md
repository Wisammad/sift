### Check: against the core idea (`kind: "idea"`)

Report a finding only when the diff contradicts a core line listed in the project section; quote that line's source in the body. `P0`. When it only leans that way, raise at most a `question`.

A reviewer also returns `idea_note` (a verifier ignores this paragraph): `{"verdict": "aligned" | "drifting" | "against", "body": "which core line, and how the PR fits or strays from it, in a few sentences"}`, or `null` when the project section has no core lines.
