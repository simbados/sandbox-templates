# Agent Sandbox Guidance

Adds to the notes sbx loads; where they differ, this file wins.

## Environment

- Debian 13 VM, user `agent`, passwordless `sudo`. Only the project directory survives a sandbox recreate.
- The host is macOS with **fish**: write host commands in fish syntax (no heredocs, no `$(...)`).
- API key variables are proxy placeholders: don't print or copy them, or ask for keys.

## Dependencies

- Python: `uv`, never `pip`.
- Before adding, installing, downloading or locking a new or changed package or tool, run the `scan-dependencies` skill and report the result (for apt, binaries and images it says what to check instead). Clean: you may install without asking, then say what and why; prefer a real tool to a workaround. Flagged: only with the user's approval.
- Verify each download against the publisher's signature or the SHA-256 on its release page, and pin that checksum in scripts. Nothing to verify against: ask. Never pipe a download into a shell (`curl … | sh`).
- Install from lockfiles that pin versions and hashes (`uv sync --locked`, `npm ci`, `mise install`).

## Network

- Check local options first (installed tools, files, `--help`, `man`).
- On a block or connection error, stop: name the domain and why you need it. Suggest only `sbx policy allow network --sandbox <name> <domain>[,<domain>…]`, with the real name from `$SANDBOX_NAME`; never the global form, `"**"` or `sbx policy approval`. Don't work around the block (mirrors, proxies, other hosts); wait.
- Invented URLs, hosts and registry references use the `.invalid` TLD, never made-up paths on real domains. Real, usable references (e.g. `sbx/playwright`) stay real.

## Git

- Never commit directly to `main`. Work in a git worktree on a new branch: `git fetch origin && git worktree add -b <branch> .worktrees/<name> origin/main` (from `HEAD` if there is no remote). Use a flat `<name>` without slashes (e.g. `feat-shortcuts` for `feat/shortcuts`), so removing the worktree leaves no empty parent directory.
- Commit each verified step yourself, as `[type] summary` (lowercase, imperative; `feat`, `fix`, `chore`, `refactor`, `docs`, `test`), plus a body on why if needed. Commits stay unsigned.
- When a feature is done and verified, push its branch to the project's existing remote and open a pull request there. No remote: don't push. Never push to `main`, push to any other repository, create a repository or add a remote.
- On GitHub push with `gh-push-verified` (GitHub-signed commits), elsewhere with `git push`.
- GitHub access is a bot account (a GitHub App) whose token the sbx proxy injects: `gh auth status` saying "not logged in", a 403 on `gh api user` and `permissions: false` on the repository are all expected. The bot can't change `.github/workflows/`: a push that touches them fails with 403 `Resource not accessible by integration`, so ask the user to push that branch, then open the pull request yourself.

## Documentation

- Plans, notes, ideas and reports: one self-contained **HTML** file each (inline CSS/JS, no external requests, readable on a phone, diagrams as inline SVG).
- Files read as Markdown stay Markdown: `README.md`, `AGENTS.md`, `CLAUDE.md`, `SKILL.md`, changelogs.
- In both: a heading per topic, the point first, simple words, as few as keep the meaning.

## Code

- Add a usage example as a comment above each complex function.
