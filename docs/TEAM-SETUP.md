# Setting up Sift (10 minutes)

Send teammates this page. It assumes nothing.

## What Sift does

When someone requests **your** review on a pull request, Sift reviews it for you
and posts one comment: a summary, a verdict, and line-anchored notes on the specific
lines Sift has a problem with. Sift uses **an AI subscription you already have** (Claude,
ChatGPT/Codex or Cursor) — no API keys, no new bill.

Sift posts from **your GitHub account**, clearly labelled as automated. Sift never
approves and never blocks — it's advice, and your review request stays open.

## 1. Check you have the basics

```bash
gh --version   ||  brew install gh
jq --version   ||  brew install jq
gh auth status ||  gh auth login          # pick HTTPS, and your work account
```

## 2. Sign in to at least one AI CLI

Any one of these is enough. Use whichever seat your org gave you.

| | install | sign in |
|---|---|---|
| **Claude** | https://claude.ai/code | `claude` once, follow the prompt |
| **Codex** | `npm i -g @openai/codex` | `codex login` |
| **Cursor** | `curl https://cursor.com/install -fsS \| bash` | `cursor-agent login` |

Only Claude reports what a review costs in dollars. The others are covered by your
subscription, so Sift caps **reviews per run** instead.

## 3. Install Sift

```bash
git clone https://github.com/Wisammad/sift.git && cd sift
./install.sh
```

Sift asks three things: which GitHub account to review as, which subscription to use,
and which repo to watch. Then Sift schedules itself every 15 minutes and drops
**Sift.app** in `~/Applications`.

If `~/.local/bin` isn't on your `PATH`, the installer tells you the line to add.

## 4. Open the control panel

Double-click **Sift.app**, or:

```bash
sift ui
```

Everything lives there — no terminal needed after this point:

- the on/off switch, and snooze
- **which subscription reviews** (switch any time)
- daily spend cap, max reviews per run
- repos to watch
- teammates (see below)
- how loud Sift is, and what verdict Sift submits
- a health check with a **Fix** button
- every review Sift has posted, with cost

The panel runs only while the app is open. Quit the app (or `sift ui --stop`) to
close it. Sift keeps reviewing on schedule either way — the panel is just the
window into Sift.

## 5. Try it before trusting it

```bash
sift run --plan          # shows exactly what Sift would do. Posts nothing.
```

Then pick one real PR and let Sift do it for real:

```bash
sift run --pr 1234
```

Read what Sift posts. If the tone or threshold is off, say so — its rules come from the
repo's own review guide, so we can tune it for everyone at once.

## 6. Join the fleet

So that two of us never review the same PR, everyone lists the same teammates. In the
panel under **Teammates**, or:

```bash
sift fleet add kiril && sift fleet add alice && sift fleet add bob
```

Each PR is then assigned to exactly one of us — `hash(pr + commit)` picks who — so the
work and the token spend spread out. A git ref lock enforces it even if someone's list
is out of date. If your Mac is asleep, someone else's Sift picks up your PRs after
45 minutes.

**The list must match across the team.** Someone who's on the list but hasn't installed
Sift means their assigned PRs go unreviewed until the takeover window.

## When something looks wrong

```bash
sift doctor          # tells you what's broken and the exact fix
sift doctor --fix    # repairs the safe ones itself
sift log -n 50       # what Sift has been doing
```

`sift doctor` covers every failure this has actually hit: the wrong GitHub account
being active, a scratch clone left dirty, a provider not signed in, the scheduler not
loaded.

## Turning Sift off

| | |
|---|---|
| panel toggle, or `sift off` | full stop, survives reboots |
| `sift pause` | until next login |
| `sift snooze 1h` | auto-resumes |
| daily cap in the panel | stops once today's spend passes it |
| `./uninstall.sh` | removes Sift, keeps your history |

## Worth knowing

- **macOS only** right now (Sift is scheduled with `launchd`).
- **Sift posts as you.** Every comment says it's automated and not your review, but your
  name is on it. If that's not OK for you, don't install Sift.
- **Subscription terms:** Sift drives interactive AI CLIs non-interactively. That may sit
  outside what those plans intend, and heavy use can hit rate limits.
- **Sift is only as good as the model.** Read its first few reviews rather than assuming.
- Nothing leaves your machine except to GitHub and the AI CLI you already use.
