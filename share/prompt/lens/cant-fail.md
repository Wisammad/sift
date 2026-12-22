### Check: test can't fail (`kind: "cant-fail"`)

Report a new or changed test only in these two cases:

- **It proves nothing**: it only restates the code, or a fake or mock returns exactly what the assertion then checks. The fix is to delete it, or to make that same test check the real behaviour.
- **The main behaviour this PR changes is effectively untested**: name a plausible wrong implementation of that behaviour that every test in the PR would still pass.

Do not ask for one more case, input or edge on a test that already fails when the main behaviour breaks, and do not report code merely for having no test. Reading only: you never run tests.

`P1`, with the wrong implementation or the reason it proves nothing in the body.
