<img src="share/ui/bunny.svg" width="96" alt="Sift">

# Sift

**Let AI cook. Sift before you ship. Leave no crumbs.**

An AI code reviewer for GitHub pull requests that runs on the AI subscriptions you already pay for.

## How it works

1. **It learns your project.** What it is for, and the rules you wrote down.
2. **Several AIs read the change at once.** Each starts fresh, without having seen the code being written. If one of them helped write it, the review says so. At least two have to answer, or the review doesn't count as finished.
3. **A second look at every finding.** Another model checks each one against the code. What it can disprove is dropped, and what it can't settle says so.
4. **You get one review**, with short comments on the exact lines and a ready-made fix when there is a simple one.
5. **It goes again**, until a round finds nothing new (five rounds at most).

## The answer, at a glance

| | |
|---|---|
| <img src="share/ui/verdicts/fulfils.svg" width="28" alt="Clean"> | **Clean.** Nothing found. |
| <img src="share/ui/verdicts/incomplete.svg" width="28" alt="Has findings"> | **Has findings.** Look at them, but nothing has to stop you. |
| <img src="share/ui/verdicts/diverges.svg" width="28" alt="Blocks the merge"> | **Blocks the merge.** At least one thing must be fixed first. |

Sift only comments. It never approves or stops a pull request on GitHub: you decide.

## How serious is it?

| | |
|---|---|
| <img src="share/ui/badges/p0.svg" width="28" alt="P0"> | **Must fix.** It hurts someone the day it ships, or is harder to undo later: lost data, a leak, a broken feature, a problem only half fixed, code nobody needs. |
| <img src="share/ui/badges/p1.svg" width="28" alt="P1"> | **Should fix**, but it is safe to fix after. |
| <img src="share/ui/badges/p2.svg" width="28" alt="P2"> | **Worth a look.** Small things, kept in a list so they don't fill your pull request with comments. |

## What it looks for

Bugs first. Then the things that slip in when AI writes the code:

| | |
|---|---|
| <img src="share/ui/badges/reuse.svg" width="28" alt="Less code"> | **Less code.** It repeats something you already have, nothing uses it, or nobody asked for it. Also speaks up when a pull request keeps growing during review. |
| <img src="share/ui/badges/security.svg" width="28" alt="Security"> | **Security.** Ways someone could get in, or see or change what they should not. |
| <img src="share/ui/badges/cost.svg" width="28" alt="Cost"> | **Money.** A wrong cost, spending nobody approved, or wasted computing, calls and logs. |
| <img src="share/ui/badges/yap.svg" width="28" alt="Too much yap"> | **Too much yap.** Comments the code does not need. |
| <img src="share/ui/badges/test.svg" width="28" alt="Test"> | **Tests that don't help.** They can never fail, or fail at random. |
| <img src="share/ui/badges/stale-doc.svg" width="28" alt="Stale doc"> | **Stale docs.** Pages this change makes wrong. |
| <img src="share/ui/badges/rule.svg" width="44" alt="Rule"> | **Your rules.** Something your project wrote down, and this change breaks. |
| <img src="share/ui/badges/question.svg" width="28" alt="Question"> | **A question** only the author can answer. |

It also tells you:

| | |
|---|---|
| <img src="share/ui/badges/idea-aligned.svg" width="28" alt="Fits"> <img src="share/ui/badges/idea-drifting.svg" width="28" alt="Drifts"> <img src="share/ui/badges/idea-against.svg" width="28" alt="Goes against"> | **Does it fit the project?** The bulb is full when it fits what the project is for, half full when it drifts, and crossed out when it goes against it. |
| <img src="share/ui/badges/graph.svg" width="28" alt="Code graph"> | **What else depends on it.** How many other files use the code you changed. The reviewers get the list. Off until you turn it on. |
| <img src="share/ui/badges/lint-rule.svg" width="28" alt="Lint rule"> | **Never again.** When an automatic check could catch this mistake every time, Sift suggests it. An engineer decides. |

Each of these extra checks can be switched off, except your own rules and questions.

## Who reviews

| | |
|---|---|
| <img src="share/ui/reviewers/claude.svg" width="28" alt="Claude"> | **Claude Code** 2.1.354 or later. Reviews, and gives every finding its second look, so this one is required. |
| <img src="share/ui/reviewers/codex.svg" width="28" alt="Codex"> | **OpenAI Codex** |
| <img src="share/ui/reviewers/gemini.svg" width="28" alt="Gemini"> | **Gemini**, through Antigravity (`agy`) |
| <img src="share/ui/reviewers/grok.svg" width="28" alt="Grok"> | **Grok**, through Cursor |
| <img src="share/ui/reviewers/opencode.svg" width="28" alt="OpenCode"> | **OpenCode** |

Use the ones you have. One that runs out of usage is skipped within seconds, and the others carry on.
With [txkn](https://github.com/Wisammad/txkn) you can also borrow Claude or Codex from another machine.

## Start

You need `git`, `jq`, [`gh`](https://cli.github.com) logged in to GitHub, Claude Code and one more reviewer from the list above.

```bash
git clone https://github.com/Wisammad/sift.git && cd sift
ln -s "$PWD/bin/sift" ~/.local/bin/sift
sift doctor
```

`sift doctor` tells you what is ready and what is missing. Then:

```bash
sift https://github.com/OWNER/REPO/pull/123   # one pull request, until it is clean
sift https://github.com/OWNER/REPO/pulls      # every open pull request
sift local                                    # your own work, before anyone sees it: nothing is posted
```

Your code goes only to GitHub and the AI tools you already use.

Settings and details: [docs/reference.md](docs/reference.md).

Started as a fork of [merge-goblin](https://github.com/Kiril-P/merge-goblin) by Kiril-P. MIT, see [LICENSE](LICENSE).
