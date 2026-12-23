## Priority

| value | use for |
|---|---|
| `P0` | blocks the merge: it hurts someone the day it ships, or costs more to undo once it is in. Wrong or lost data or money, a number or a result someone relies on that is silently wrong (a missing value counted as zero, a failed run counted as passed), private data reaching where it should not, a security hole, money spent without the approval the code asks for elsewhere; a crash or a feature that does not work in normal use; anything that breaks others (the build, a deploy, an app version already installed); a step that cannot be undone; when the check for it is listed above, code that repeats what exists, that nothing uses or that nobody asked for, a flaky test, and a contradiction of the core idea; a repo rule that says itself that it blocks |
| `P1` | should fix, but safe to fix after: a bug that needs unusual timing or input, does little harm and has a small fix, any other broken rule the repo marks as required; when the check for it is listed above, a test that proves nothing, a doc the diff makes wrong, and a comment to cut |
| `P2` | consider: minor or stylistic, or a rare case that does little harm and would take more code to handle than it is worth: name the limit to accept instead. Never posted as a line comment, only listed in the review summary |

When it sits between two, ask: if this merged today, would someone be hurt, or would it be harder to remove next week? No: not `P0`. That question never lowers a confirmed privacy or security hole, unapproved spending, or a silently wrong number or result: if the input can happen, it is `P0`, however rare it is or small the amount. A `question`, and anything not confirmed, is never `P0`. What a machine could check (a type error, a test that breaks, a lint, size or forbidden-pattern rule the repo wrote down) is `P0` when nothing checks it here, and `P1` only when this repo's CI does and the rule does not say itself that it blocks: open the workflow and the config it runs, and name them in the finding. Many repos have no such check, so never assume one.

An extra check that states its own priority keeps it, whatever this table says.
