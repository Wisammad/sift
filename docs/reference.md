# Sift reference

The details behind the [README](../README.md).

## What it does

An agent (or you) runs `sift <PR URL>` after a push. Sift then:

- reviews the PR in passes. Every pass reads the findings already posted, only raises what is new, and the sweep stops when a pass finds nothing new (cap: `maxPassesPerPr`, default 5);
- runs the reviewers `claude`, `codex`, `cursor`, `opencode` and `agy` in parallel on every pass, each in a new session. It reads the commit trailers and PR text to find which coding agent wrote the PR, and when that one is also a reviewer the review says so. At least two must answer: with one, its findings are posted, but the status is an error and the sweep stops as not finished. `sift <name> <url>` asks for one reviewer on purpose;
- follows the repo's own review guidelines when it has them (a review skill under `.agents/skills/`, a `.github` review file, `CONTRIBUTING.md`, or the `promptPath` named in the repo's `.sift/config.json`);
- has a second model (the verifier) re-read the code for every candidate before it is posted: it confirms, refutes, marks one unsure (posted, labelled "Not confirmed") or drops it as a duplicate of another candidate or of a finding already posted on the PR (the reviewers it came from are credited on the one that stays);
- posts ONE grouped GitHub review with inline comments, clearly marked as automated, and sets the `sift/review` commit status;
- never approves and never blocks: the review is always a comment.

Nothing is sent anywhere except GitHub and the AI CLIs you already use.

## Install

You need `gh` (logged in), `jq`, `git` and `claude`, which the verifier always runs on, plus at least one of `codex`, `cursor-agent`, `opencode` and `agy`: a review needs two reviewers. With `claude` alone, use `sift claude <url>`.

```bash
git clone https://github.com/Wisammad/sift.git && cd sift
ln -s "$PWD/bin/sift" ~/.local/bin/sift
sift doctor
```

## Use

```bash
sift https://github.com/OWNER/REPO/pull/123           # review until clean
sift https://github.com/OWNER/REPO/pull/123 --plan    # dry run: posts nothing
sift https://github.com/OWNER/REPO/pulls              # every open PR, fanoutWorkers at a time
sift codex https://github.com/OWNER/REPO/pull/123     # only that reviewer (claude|codex|cursor|opencode|agy)
sift local [--base REF]                               # this repo's unpushed work (committed, uncommitted, untracked) against the merge-base with REF (default origin/HEAD): one pass, findings printed and saved to ~/.sift/last-local.md, and to ~/.sift/last-local-page.md as the review would look on GitHub, nothing posted
sift run --repo OWNER/REPO --pr 123                   # one pass (a sweep runs this per pass)
sift doctor                                           # gh, jq, git, and which reviewers are ready
sift version | help
```

At the end of a sweep Sift prints a summary (passes, findings by priority, minor P2 notes counted apart, duration). The log line for each
pass lists every reviewer with its time, and a failed reviewer says why. A reviewer whose plan has run out is
skipped, not waited on: Sift reads its error output while it runs and stops it at the first out-of-usage message, for
example `opencode 6s skipped (out of usage: Free usage limit reached …)`. Any run still going after an hour is stopped too.

## Priorities and comments

Every finding has one priority and one kind.

| priority | meaning |
|---|---|
| P0 | blocks the merge: it hurts someone the day it ships, or costs more to undo once it is in. Wrong or lost data or money, a number or result someone relies on that is silently wrong, private data reaching where it should not, a security hole, money spent without the approval the project requires (confirmed, these block however rare the input); a crash or a feature that does not work in normal use; a half fix, where the problem the PR sets out to fix still happens elsewhere in the codebase, even if it was there before or sits behind a setting that is off; anything that breaks others (the build, a deploy, an app version already installed, a flaky test); a step that cannot be undone; code that repeats what exists, that nothing uses or that nobody asked for; a contradiction of the core idea; a repo rule that says itself that it blocks. A question or an unconfirmed finding is never P0. A type error, a broken test or a broken lint-style rule is P0 unless Sift found the check in this repo's own CI, then P1; a rule that says itself that it blocks stays P0. An extra check that states its own priority always keeps it. Only P0 makes the verdict "blocks the merge" |
| P1 | should fix, but safe to fix after: a bug that needs unusual timing or input, does little harm and has a small fix, any other broken rule the repo marks as required, a test that proves nothing, a doc the diff makes wrong, a comment the too-much-yap check cuts |
| P2 | consider: minor or stylistic, or a rare harmless case that is cheaper to accept than to handle. Never an inline comment: listed in the review body under "minor notes" |

The kind is `bug`, `security` (an attacker gains something), `cost` (a cost missing or wrong, money spent without approval, or wasted compute, calls or logs), `rule` (breaks a required repo standard), `question` (needs the author's answer) or one of the extra checks below (`yap`, `cant-fail`, `flaky`, `stale-doc`, `idea`, `reuse`); every kind except `bug` gets a pixel badge and a tag after the title (`· security`, `· cost`, `· rules forbid`, `· question`, `· too much yap`, `· test can't fail`, `· flaky test`, `· stale doc`, `· against the core idea`, `· less code`). The priority is a badge image (`share/ui/badges/`), the verifier sets it, and an inline comment is a title, a short body (the trigger, then the fix), a `suggestion` when the fix is a clean replacement, and the verifier's "Checked" or "Not confirmed" line. When there are notes but no P0, the review's headline is their badges only: each bug by its priority badge, each other kind by its badge (`×N` counts the findings that share it, so a `cant-fail` and a `flaky` show `test ×2`); the words for each kind follow the title in the lists below. The review body then gives the counts and a list of P0 and P1 findings, each linking to its line in the PR's diff; what each reviewer said is folded away at the end. Comments Sift posted before 0.6 carry the old severities in their hidden marker and are still read back.

## Settings

`~/.sift/config.json` (override the folder with `SIFT_HOME`). Every key is optional.

| key | what it does |
|---|---|
| `identity.githubLogin` | the GitHub account to review as; empty means the account `gh` is using |
| `providers.<name>` | `model` (and `reasoningEffort` for codex, `bin` to point at a CLI) for claude, codex, cursor, opencode, agy |
| `providers.<name>.enabled` | `false` takes that reviewer out: it never reviews. `sift <name> <url>` refuses it |
| `providers.claude.baseUrl`, `providers.codex.baseUrl` | a gateway that serves that reviewer's model instead of this machine's own login, for example a [txkn](https://github.com/Wisammad/txkn) gateway (`http://127.0.0.1:8770`) in front of another machine's Claude. `model` is then the gateway's name for the model. The reviewer counts as ready without a login here. `SIFT_GATEWAY_TOKEN` is sent as the token when the gateway asks for one, and only to a reviewer that has a gateway. The verifier runs on claude, so it goes the same way: set `verifier.model` to a model name that gateway serves too, or every pass with a finding to check fails |
| `lenses.security.enabled`, `lenses.yap.enabled`, `lenses.cant-fail.enabled`, `lenses.flaky.enabled`, `lenses.stale-doc.enabled`, `lenses.idea.enabled`, `lenses.reuse.enabled`, `lenses.half-fix.enabled`, `lenses.cost.enabled`, `lenses.lint-rule.enabled` | each defaults to true. An extra check reviewers and the verifier look for, with its own finding kind, pixel badge and tag: `security` (follows what an outsider controls to where it is used, and checks who may do what; a finding names who attacks, what they send and what they get; P0 when confirmed), `yap` (any comment on an added line that is not absolutely necessary, P1), `cant-fail` (a new or changed test that proves nothing, or that misses the PR's main change breaking; never one more case for a test that works), `flaky` (a test that depends on clock, randomness, network, sleeps or shared state), `stale-doc` (a doc the diff makes wrong and the PR left alone; Sift lists the brief's docs that cover the changed files and are not in the PR), `idea` (the diff contradicts a core line of the brief, plus a lightbulb in the review body: in line, drifting or against), `reuse` (added code the PR does not need: it repeats what exists, nothing uses it, nobody asked for it, or it could be much shorter; P0 for a repeat, unused code or code nobody asked for, P2 when it could only be shorter; each finding shows the smaller version; recycle badge; when the PR adds 1.4 times and at least 50 more lines of code than at its first review, tests, docs, lock and generated files, told by their common names, not counted, the review says so and one P0 names what can be removed). False removes that check's instructions from the prompt; `idea` false also stops the lightbulb. `half-fix` finds the problem the PR fixes where it still happens elsewhere in the codebase, as a `bug`, P0, with no badge of its own. `cost` finds work that costs more than the job needs: repeated queries or calls, reads that grow with all the data, timers that run too often, oversized models, and logs nobody needs; P0 when it grows with use, repeats without a limit or calls something paid too often, P1 for a small fixed waste. `lint-rule` is not a finding: one review per PR may carry one line suggesting a lint rule or CI check that would catch the mistake every time, with an example and what was searched for an existing one. An engineer decides; it is never counted, never blocks and never starts another pass. A repo's own written rule beats a check's default |
| `verifier.model` | the Claude model that re-checks every candidate finding against the code before it is posted (default `claude-opus-5-6`, which needs Claude Code 2.1.354 or later and an account with 30-day data retention; set `claude-opus-5-5` otherwise). Empty follows that default; a config written by an older Sift holds the old default as a fixed value, so empty it to follow. A failed check fails the pass, nothing is posted |
| `maxPassesPerPr` | most passes in one sweep (default 5) |
| `fanoutWorkers` | PRs swept at once on a `/pulls` run (default 3) |
| `maxFindings` | most findings posted per review, counted after the verifier (default 25); the log says how many were left out |
| `maxDiffBytes` | diff size sent to the reviewers (default 400000) |
| the project brief | always on, no setting. Once per sweep, from the repo's written rules on the PR's base branch (`AGENTS.md`, `CLAUDE.md`, `.cursor/rules`, `.agents/rules`, `.github/copilot-instructions.md`, `CONTRIBUTING.md`, `README.md`, review guides, `docs/`), one read-only model call on the verifier's model learns what the project is, its core lines and its rules. Every reviewer and the verifier get it: path-scoped rules only for the files the PR changes, and habits seen in the code but not written down as P2 only. The first pass builds it, the later passes of that sweep read it, a new sweep builds it again, and nothing is kept on disk except inside a `last-failure` bundle. Every cited file and line is checked. A wrong citation sends the answer back to the model once, naming every bad one; a brief still wrong after that, or that cannot be built, fails the pass. With `graph.enabled` on, the builder is also pointed at the 20 files most used from other files |
| `graph.enabled`, `graph.maxBytes` | off by default. On: every reviewer and the verifier are told, from a [CodeGraph](https://github.com/colbymchenry/codegraph) index of the PR head, which files the PR does not change use the code it does change; a graph that cannot be built fails the pass. The review shows the graph badge with how many files outside the PR depend on the change, as listed to the reviewers ("At least" when that list was cut), and nothing when there are none. `maxBytes` caps that section (default 20000). `sift doctor` checks `codegraph` 1.6.x and `sqlite3`. `sift local` builds it too, in its own copy under the repos folder, one per git repository |
| `timeoutSecs` | used to age out abandoned locks (default 900); reviews themselves have no deadline |
| `tmpRetentionDays` | days before abandoned scratch folders are removed (default 2) |

## Tests

```bash
./tests/run.sh [filter]
```

Offline: fake `gh` and `claude` on the PATH, a throwaway `SIFT_HOME`, no network, no cost.

## Measuring

```bash
eval/outcomes.sh <owner/repo> <merged-since> [merged-until] <out-dir>
```

Reads (never writes) the PRs merged in a window and classifies every finding Sift posted: FIXED, FALSE_POSITIVE, NOT_FIXING, REPLIED_UNCLEAR, RESOLVED_SILENT or OPEN, with the share of each by priority (older findings show their old severity), reviewer model and verifier result (`findings.csv`, `summary.txt`). It reads three standard replies from people: `Fixed in <sha>`, `False positive: <why>`, `Not fixing: <why>`; the last one on a finding wins. Without one it falls back to Sift's own "no longer flagged" note, older free-text replies and GitHub's outdated flag (a proxy: the commented lines changed). Raw JSON is cached in `<out-dir>/raw/`, so a re-run is cheap. Rules: `eval/outcomes.jq`.

