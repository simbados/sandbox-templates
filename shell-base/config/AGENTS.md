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

- The main checkout belongs to the user: there, never switch branches, pull, reset, stash, rebase or commit (no `git checkout`, `switch`, `pull`, `reset`, `stash`, `rebase`). It stays on whatever branch the user left it on.
- Do all work, including reviewing or testing someone else's branch, in a git worktree under `.worktrees/<name>`: `git fetch origin && git worktree add -b <branch> .worktrees/<name> origin/main` for new work (from `HEAD` if there is no remote), `git worktree add .worktrees/<name> <branch>` for an existing one. Use a flat `<name>` without slashes (e.g. `feat-shortcuts` for `feat/shortcuts`), so removing the worktree leaves no empty parent directory. Never commit directly to `main`.
- Keep `.worktrees/` out of the user's `git status` without touching the project's files: `x="$(git rev-parse --git-common-dir)/info/exclude"; grep -qxF '/.worktrees/' "$x" || echo '/.worktrees/' >> "$x"` (before the first `worktree add`; works from any checkout).
- Once a branch's pull request is merged or closed, remove its worktree (`git worktree remove .worktrees/<name>`) and its local branch.
- Commit each verified step yourself, as `[type] summary` (lowercase, imperative; `feat`, `fix`, `chore`, `refactor`, `docs`, `test`), plus a body on why if needed. Commits stay unsigned.
- When a feature is done, verified and reviewed (see `## Review`), push its branch to the project's existing remote and open a pull request there. No remote: don't push. Never push to `main`, push to any other repository, create a repository or add a remote.
- On GitHub push with `gh-push-verified` (GitHub-signed commits), elsewhere with `git push`.
- GitHub access is a bot account (a GitHub App) whose token the sbx proxy injects: `gh auth status` saying "not logged in", a 403 on `gh api user` and `permissions: false` on the repository are all expected. The bot can't change `.github/workflows/`: a push that touches them fails with 403 `Resource not accessible by integration`, so ask the user to push that branch, then open the pull request yourself.

## Review

- An explicit user request (`/cross-review`, "skip review", specific reviewers/rounds) or a project `AGENTS.md` rule always wins. Otherwise, before pushing: **small/trivial changes** (typos, comments, formatting, one-line doc/config tweaks) get **0 rounds**; **medium changes** (bug fixes, focused refactors, small features) get **1 round**; **large features** (multi-file features, new subsystems, security/auth/git/sandbox logic) get **up to 2 rounds** (stop early if approved).
- If the `cross-review` skill (`orch`) and at least one other agent are installed, review with them (`orch review --self <you>`, never hardcode reviewers). Otherwise, spawn a **fresh, read-only subagent** with no implementation context — pass only the diff/base ref, a short goal, and prior findings on round 2 (never your conversation history or reasoning); ask for blocking vs. nit findings and stop early when no blocking findings remain. Never self-review in the main context: if no subagent tool exists, use `orch review -r <you>` (without `--self`) when `orch` is installed, or skip review and note in the PR that no independent reviewer was available.
- After the last round of a pre-push review, fix clear findings, commit and run tests, then push without an extra round — note in the PR who reviewed, how many rounds ran, and whether final fixes weren't re-reviewed. If parked or disputed findings remain, ask the user before pushing.

## Documentation

- Plans, notes, ideas and reports: one self-contained **HTML** file each (inline CSS/JS, no external requests, readable on a phone, diagrams as inline SVG).
- Files read as Markdown stay Markdown: `README.md`, `AGENTS.md`, `CLAUDE.md`, `SKILL.md`, changelogs.
- In both: a heading per topic, the point first, simple words, as few as keep the meaning.

## Code

- Add a usage example as a comment above each complex function.
