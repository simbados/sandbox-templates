---
name: brain
description: >
  Record the project's tasks and keep its docs current with the `brain` command. Use whenever the
  project has a .brain/ folder at its root (in a git worktree: at the main checkout's root): when
  you find something to do, before you start work on it, and when you finish it.
---

# Project tasks and docs (brain)

Only if the project has `.brain/`: `brain path` prints it, also from a worktree (where it's in the
main checkout, not the worktree). If it fails, do nothing here.

- `brain ls` shows the open tasks. Look before you start, so you don't add a task twice.
- `brain add "TITLE" [--note TEXT] [--needs ID...] [--doc PATH]` for anything you find to do. It
  lands in inbox.
- When a task belongs to a section of the docs, link it: `--doc docs/PAGE.html#SECTION-ID` on
  `add`, or `brain doc ID docs/PAGE.html#SECTION-ID` later. Don't write the path in the note.
  Give each docs section its own `id` (`<h2 id="setup">`), so the link jumps to it.
- `brain move ID next` when you plan to do it, `brain start ID` before you work on it,
  `brain wait ID --on ID-or-text` when it's blocked, `brain done ID` when it's finished.
- Keep `.brain/docs/` current when your work changes what the docs describe, as part of the work
  itself: there is nothing to commit or merge.
- Docs are self-contained HTML with no external dependencies: no CDN, web fonts, remote images,
  scripts, stylesheets or iframes. Inline the CSS, use system fonts, draw diagrams as inline SVG
  and embed images as `data:` URIs. The board blocks anything external, so it would only break.
- Never edit `.brain/*.json` by hand. `brain check` validates everything; fix what it reports.

## Git

`.brain/` is never in git (its `.gitignore` is `*`), so it stays current whatever branch is
checked out. There is one, in the main checkout, also when you work in a worktree: `brain path`
prints it, and that's where you edit the docs.

- Never commit anything in `.brain/`. If `brain check` says git tracks some of it, run
  `git rm -r --cached .brain` on that branch and commit that.
- If `brain check` says `.brain/.gitignore` is wrong, write `*` into it.
- A branch that still tracks `.brain/` overwrites it when checked out, and removes it when you
  leave. Never check one out in the main checkout: untrack it from a worktree first (commit the
  removal, then delete the worktree's leftover `.brain/`).
