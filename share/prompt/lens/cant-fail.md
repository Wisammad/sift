### Check: test can't fail (`kind: "cant-fail"`)

For each new or changed test, name a plausible wrong implementation of the code under test that the test would still pass. Also flag a fake or mock that returns exactly what the assertion then checks, and a test that only restates the code. Reading only: you never run tests.

Report the wrong implementation in the body. `P1` when the behaviour this PR changes is left effectively untested, otherwise `P2`.
