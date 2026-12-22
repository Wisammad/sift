<img src="share/ui/bunny.svg" width="96" alt="Sift">

# Sift

**Let AI cook. Sift before you ship. Leave no crumbs.**

An AI code reviewer for GitHub pull requests that runs on the AI subscriptions you already pay for.

- Several AI reviewers read the pull request at once.
- A second model checks every finding against the code, so only real ones get posted.
- It sifts again after each round, until a round finds nothing new.

<img src="share/ui/badges/p0.svg" width="20" alt="P0"> must fix &nbsp; <img src="share/ui/badges/p1.svg" width="20" alt="P1"> should fix &nbsp; <img src="share/ui/badges/p2.svg" width="20" alt="P2"> worth a look

## Connects to

- **GitHub**: reviews pull requests with inline comments
- **Claude Code** 2.1.354 or later: reviews, and checks every finding
- **OpenAI Codex**: reviews
- **Cursor**: reviews with the newest Grok
- **OpenCode**: reviews
- **Gemini (Antigravity `agy`)**: reviews with Gemini Neon
- **[txkn](https://github.com/Wisammad/txkn)**: borrows another machine's Claude or Codex

## Start

```bash
git clone https://github.com/Wisammad/sift.git && cd sift
ln -s "$PWD/bin/sift" ~/.local/bin/sift
sift doctor
sift https://github.com/OWNER/REPO/pull/123
```

Settings and details: [docs/reference.md](docs/reference.md).

Started as a fork of [merge-goblin](https://github.com/Kiril-P/merge-goblin) by Kiril-P. MIT, see [LICENSE](LICENSE).
