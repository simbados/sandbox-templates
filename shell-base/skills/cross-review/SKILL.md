---
name: cross-review
disable-model-invocation: true
description: >
  On-demand cross-model code review: invokes the OTHER coding agent (agy/Gemini
  from Claude Code, or claude from Antigravity) in read-only plan mode to get an
  independent second opinion on a git diff. ONLY run when the user explicitly
  invokes /cross-review or asks for a cross-model review — never run
  automatically on changes.
---

# Cross-Model Review (`/cross-review`)

Get an independent, read-only code review from the peer model installed in this sandbox (`sbx-up all`). Never run this automatically—only when the user explicitly invokes it.

## Step 1: Pick the peer CLI

- If you are **Claude Code**, the peer reviewer is **`agy`** (Google Antigravity / Gemini).
- If you are **Antigravity (`agy`)**, the peer reviewer is **`claude`** (Claude Code).

Check `command -v <peer>`. If it is not installed, stop and tell the user:
> `<peer>` is not installed in this sandbox. Start the project with `sbx-up all` to enable cross-model reviews.

## Step 2: Determine what to review

Use whatever scope the user passed (e.g. a commit range, branch, or file path). If no scope was given:
1. If `git status --porcelain` is non-empty, review uncommitted changes (`git diff HEAD` plus any untracked files).
2. Otherwise, review the current branch against the default branch: resolve it with
   `git rev-parse --abbrev-ref origin/HEAD 2>/dev/null | sed 's|^origin/||'` (falling back to
   `main`), then run `git diff <default>...HEAD` (falling back to `HEAD~1..HEAD` if already on the
   default branch).

Keep the diff bounded: if there is nothing to review, tell the user and stop.

## Step 3: Run the peer reviewer (read-only)

Run the peer CLI non-interactively in **read-only plan mode** so it cannot edit files or trigger recursive skills:

- **Calling `agy` (from Claude Code):**
  ```bash
  agy -p "$PROMPT" --mode plan --disable-slash-commands --print-timeout 300s
  ```
- **Calling `claude` (from Antigravity):**
  ```bash
  claude -p "$PROMPT" --permission-mode plan
  ```

Include the target scope (e.g. `git diff HEAD` or `git diff main...HEAD`) in `$PROMPT` and instruct the peer reviewer to:
- Inspect the diff and any surrounding code it needs for context (read-only).
- Focus only on concrete **bugs, edge cases, security issues, and clear simplifications** (skip style nitpicks).
- Cite exact `file:line` locations and keep the response concise in Markdown.

## Step 4: Present the review

- Show the peer model's findings clearly, noting which model produced them.
- Briefly flag any point where you disagree or where the peer missed local context.
- **Do not apply fixes automatically**—wait for the user to tell you which findings to act on.
