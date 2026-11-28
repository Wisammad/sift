<img src="share/ui/sift.png" width="96" alt="Sift">

# Sift

**Reviews the pull requests that ask for your review, pass after pass until nothing new turns up, on the AI subscriptions you already pay for.**

Sift began as a fork of [merge-goblin](https://github.com/Kiril-P/merge-goblin) by Kiril-P (MIT).

Sift watches for PRs where you're a requested reviewer, reads the repo's *own* review
guidelines, and posts one clearly-labelled automated review with line-anchored comments —
plus a second comment answering "does this actually do what the ticket asked?"

Commit signatures identify whether Claude, Codex, or Cursor contributed the code. The other
two agents then review independently in parallel, and the GitHub review names the contributor
signal and both reviewer/model routes. With no recognized signature, the fallback is Claude
Opus 5 plus the configured companion provider (OpenAI Codex by default).

Reviews have no time limit: Sift waits until the provider finishes, fails, or
you stop the run. An active audit keeps its local lock and budget reservation
regardless of how long it takes. The old `timeoutSecs` setting no longer limits reviews.

> ### Sift blocks the merge.
> `claude/sonnet` · inspected `aa309fb` — 12 files, +1976 −296 against `main`
>
> **🔴 1 blocker · 🟠 2 convention**

Sift is a desktop control panel and a CLI, running on your Mac, on your schedule, on
your account — nothing is sent anywhere except to the AI CLI you already use.

---

## Why

Hosted review bots are per-seat and send your code to another vendor. Meanwhile your team
already has Claude, ChatGPT and Cursor seats sitting there. Sift drives two of those CLIs
in parallel, so a review costs nothing beyond the subscriptions you're already paying for.

- **Your subscription, not an API key.** `claude`, `codex` or `cursor-agent`, whichever is installed.
- **One review, not twenty notifications.** All findings in a single grouped review.
- **Reads your repo's rules.** If the repo has review guidelines, Sift follows them. No config needed.
- **Never approves, never blocks.** Advisory by default, and it says so in every comment.
- **Never double-reviews.** Several teammates can run Sift; exactly one reviews each PR.
- **A real off switch.** One toggle in the panel, plus snooze and a daily spend cap.

## Install

> Handing this to a teammate? Send them **[docs/TEAM-SETUP.md](docs/TEAM-SETUP.md)** —
> it assumes nothing and takes about ten minutes.

Requires macOS, [`gh`](https://cli.github.com), `jq`, and at least one AI CLI you're signed into.

```bash
git clone https://github.com/Wisammad/sift.git && cd sift
./install.sh
```

The installer asks which account to review as, which subscription to use, and which repo to
watch, then schedules Sift and installs the control panel. Re-run it any time to upgrade.

Upgrading is always those two commands — `git pull && ./install.sh`. Sift checks once a
day whether a newer version exists and says so in the panel, in `sift doctor` and in the log,
but Sift never installs it itself: that would mean rewriting the code mid-run and reloading the
scheduler behind your back. Turn the check off with `sift config set .update.notify false`.

```bash
brew install gh jq                      # if you need them
```

The installer also drops **Sift.app** in `~/Applications` — a menu bar app that
shows what Sift is doing, which PRs are waiting for you, and lets you change everything below
without touching a terminal. Turn on **Start at login** from its menu and it's there every
morning.

It's compiled on your machine from `app/` (about ten seconds, AppKit and WebKit only) and
ad-hoc signed, so there is no Xcode project, nothing to notarise and no Gatekeeper prompt.
`xcode-select --install` is all it needs; if `swiftc` is missing the installer skips the app
and says so, because the CLI works without it.

```bash
sift app rebuild          # after editing share/ui/panel.css or app/*.swift
sift app status           # bundle, login item, whether it's running
```

## Use

Most people only need the menu bar app. There's also a browser panel, which is
the fallback if the app won't build:

```bash
sift ui                   # the browser panel on 127.0.0.1
```

Everything is adjustable there: the on/off switch, snooze, which subscription
reviews, model, spend caps, repos, teammates, verdict policy, notifications, plus
a health check with a one-click **Fix** button and your review history.

The CLI does the same things, if you prefer:

```bash
sift status                  # where things stand
sift run --plan              # dry run: show exactly what would be posted, post nothing
sift run --pr 123            # review one PR right now
sift --auto                  # watch your open PRs everywhere; review each new head
sift --auto owner/name       # same watcher, limited to one repo
sift https://github.com/owner/name/pull/123  # review that PR until a pass finds nothing new
sift https://github.com/owner/name/pull/123 --once   # ...or just once
sift https://github.com/owner/name/pulls     # every open PR, 3 at a time, same sweep
sift run --pr 123 --repo owner/name --until-clean    # the same sweep, without a link
sift run --repo owner/name --until-clean     # every open PR in the repo, 3 at a time
sift run --repo owner/name --force           # review every open PR in one repo, once each
sift doctor                  # diagnose anything odd (--fix repairs the safe stuff)

sift off / sift on            # master switch (off survives reboots)
sift snooze 1h               # temporary quiet
sift budget 5                # stop after $5/day

sift provider list           # which subscriptions are ready
sift provider use codex      # choose the companion for unknown-contributor fallback
sift repos add owner/name    # watch another repo

sift update                  # is there a newer Sift? (tells you; installs nothing)
```

Start with **`sift run --plan`**. It assembles the real prompt and shows you the diff,
the review rules it found and the lines it can comment on — without calling a model.

`sift --auto` is a foreground watcher: leave it running and stop it with Ctrl-C. It
looks only at PRs authored by your configured GitHub user, across every repository that
account can see. Each distinct PR head is reviewed once. Set `SIFT_WATCH_INTERVAL`
to change the 30-second check interval. `--auto owner/name` limits the same user-scoped
watch to one repository.

To review one PR right now, paste its GitHub URL straight after `sift` — the link
from your browser's address bar, tracking parameters and `#files` anchor included. It
runs immediately, regardless of the automatic scope. Paste the repo's `/pulls` page
to fan that same until-clean sweep across every open PR, three at a time; when a
worker finishes it takes the next PR nobody else is already reviewing.
`sift run --repo owner/name --until-clean` is the same thing without a link.

### The sweep

A pasted link does not review once — it **keeps reviewing until a pass finds nothing
new**. Each pass reads the findings already on the PR, tells the reviewers not to raise
them again, and posts only what is new, so the passes converge: the pass that adds
nothing is the pass that says the PR is clean. It is the manual "run it again to see
what else is in there" loop, automated.

It stops on the first of:

- a pass that raises no finding the sweep has not already seen — **clean**
- a pass that fails, or that is refused by the daily review cap or the spend cap
- the PR merging or closing underneath it
- `maxPassesPerPr` passes (default **5**)

Paste the repo's `/pulls` page (or `sift run --repo owner/name --until-clean`) and
the same sweep runs on every open PR, **three at a time**. When a worker finishes a
PR it takes the next one that another Sift is not already holding. Tune the width
with `fanoutWorkers`.

Every pass is a real review, so it spends a `maxReviewsPerDay` slot and, on a metered
provider, real money. Tune or turn it off:

```bash
sift config set .maxPassesPerPr 8      # allow more passes per sweep
sift config set .sweepUntilClean false # a pasted link reviews once again
sift config set .fanoutWorkers 3       # parallel workers on a /pulls paste
sift <PR_URL> --once                   # just this once
sift run --pr 123 --repo o/n --until-clean --max-passes 3
```

Exact-PR audits can run concurrently in separate terminals. Different PRs use isolated
temporary checkouts; a second audit of the same PR is skipped to prevent duplicate reviews.
Parallel audits can consume AI-provider quota faster than sequential reviews.

## What Sift posts

A single review, from your account, that cannot be mistaken for you:

> <img src="share/ui/sift.png" width="20" align="top" alt="Sift"> ![Sift](https://img.shields.io/badge/Sift-sifts%20every%20PR%20until%20nothing%20new%20turns%20up-3b6fb6?style=flat-square&labelColor=1c2b4a)
>
> ### Sift has notes.
> `claude/sonnet` · inspected `fd4e602` — 12 files, +142 −38 against `main`
>
> **🟠 2 convention · 🟡 1 risk**
>
> …summary…
>
> ---
> <sub>posted automatically by **Sift** running on @you's machine — this is
> **not** a human review from @you. advisory only: it neither approves nor blocks.</sub>

His verdict line tells you how bad it is before you read a word:

| | |
|---|---|
| no findings | *Clean: nothing found.* |
| findings, none blocking | *Sift has notes.* |
| a blocker | *Sift blocks the merge.* |
| approved (opt-in) | *Sift approves.* |

Plus inline comments on the exact lines, and an intent check against the linked issue.

## How it decides what to look for

Sift uses **your repo's existing review guidance**, in this order:

1. `.sift/config.json` → `{"promptPath": "..."}`
2. a review skill under `.agents/skills/*pr-review*/SKILL.md`
3. `.github/PULL_REQUEST_REVIEW.md`, `.github/CODE_REVIEW.md`, `CONTRIBUTING.md`
4. convention sections your guide points at (e.g. a named section of `AGENTS.md`)
5. a built-in general-purpose reviewer prompt

Sift keeps your rules on *what to flag and how to write*, and ignores anything about *how to
submit* — Sift owns posting, so severity and verdict are enforced in code rather than trusted
to the model.

## Running it as a team

Everyone installs Sift and lists the same teammates:

```bash
sift fleet add alice && sift fleet add bob && sift fleet add carol
```

For each PR, `hash(pr + commit) % fleet` picks exactly one owner, so the work — and the token
spend — spreads evenly instead of landing on whoever's laptop is awake. Before reviewing,
the assigned Sift takes an **atomic lock** (a git ref, which GitHub creates exactly once), so even if
two configs disagree a PR is never reviewed twice. If the owner's machine is asleep, another
Sift picks it up after a grace period.

## Cost and control

Only Claude reports real dollar cost; the subscription CLIs report usage but not money, so
Sift also caps **reviews per run**. Everything is visible in the panel and `sift status`.

| control | what it does |
|---|---|
| `sift off` | stops the scheduler entirely, survives reboot |
| `sift pause` | temporary; returns at next login |
| `sift snooze 1h` / `tomorrow` | auto-resumes |
| `sift budget 5` | pause for the day once today's spend passes $5 |
| `maxReviewsPerRun` | hard stop per cycle, so a backlog can't run away |

## Configuration

`~/.sift/config.json` — edit with `sift config set <jq-path> <value>`, `sift config edit`, or the panel.

| key | default | |
|---|---|---|
| `provider` | `claude` | `claude` · `codex` · `cursor` |
| `providers.cursor.model` | `cursor-grok-4.6-high` | any id `cursor-agent models` lists; blank lets the CLI pick |
| `providerFallback` | `[]` | try these if the main one is out of quota |
| `verdictMode` | `comment` | `comment` · `request-changes` · `full` |
| `allowApprove` | `false` | second opt-in required before Sift can ever approve |
| `budgetCapUsd` | `10` | 0 = unlimited |
| `maxReviewsPerDay` | `30` | pause once this many have posted today; 0 = unlimited |
| `fanoutWorkers` | `3` | parallel sweeps when pointing at `/pulls` (1–8) |
| `maxReviewsPerRun` | `5` | |
| `maxFindings` | `25` | |
| `sweepUntilClean` | `true` | a pasted PR link re-reviews until a pass finds nothing new |
| `maxPassesPerPr` | `5` | ceiling on those passes; each one is a real review |
| `fleet` | `[]` | teammates also running Sift |
| `intervalSeconds` | `300` | re-run `install.sh` after changing |

## How it works

```
launchd ──▶ sift run ──▶ pick PRs ──▶ assign ──▶ claim (git ref)
                                                    │
                       repo's review rules ─┐       ▼
                       annotated diff ──────┼──▶ two reviewer CLIs ──▶ merged findings JSON
                       linked issue ────────┘                              │
                                                                           ▼
                                          validate ▸ drop unpostable lines ▸
                                          one grouped review + intent comment
```

The reviewers never receive GitHub credentials and return JSON; Sift alone does the
posting. Each parallel reviewer gets an isolated temporary checkout, so a tool-capable CLI
cannot affect the other review.

State lives in `~/.sift/`: `config.json`, `events.jsonl` (history and spend), `ledger`
(what's been reviewed), `repos/` (scratch clones), `sift.log`.

## Uninstall

```bash
./uninstall.sh            # send Sift home, keep history
./uninstall.sh --purge    # remove everything
```

## Notes

- **macOS only** (uses `launchd`). Bash 3.2 + `jq`. The optional control panel uses
  the `python3` that ships with Xcode's command line tools — no packages to install.
- **Sift posts under your GitHub account.** Subscription CLIs have no bot identity, so every
  artifact is labelled and disclaims being your review. Sift never approves or requests
  changes unless you explicitly opt in twice.
- **On subscription terms:** Sift drives interactive AI CLIs non-interactively. That may sit
  outside what those plans intend, and heavy use can hit rate limits. Check your plan; use
  it deliberately.
- Reviews are only as good as the model and the repo's guidelines. Read the first few and
  tune `maxFindings` / the repo prompt.

## Development

```bash
./tests/run.sh            # offline: fake gh/claude/launchctl, no network, no cost
shellcheck bin/sift lib/*.sh lib/providers/*.sh
SIFT_HOME=/tmp/gtest ./install.sh --non-interactive --no-agent --no-app --home /tmp/gtest
sift ui --no-open --port 8790     # panel without launching a browser
sift ui --stop                   # shut a running panel down
```

The panel is `share/ui/app.html` (one file, no framework) served by
`share/ui/server.py` (stdlib only). Every button shells out to the `sift` CLI, so
there is exactly one implementation of every action.

Adding a provider is one file in `lib/providers/` implementing `probe` and `review`.
Renaming Sift is one file: `lib/brand.sh`.

MIT licensed.
