---
name: cross-review
description: >
  On-demand cross-model code review: runs the peer agent (agy from Claude Code,
  claude from Antigravity) in read-only plan mode on a git diff. ONLY run when
  the user explicitly invokes /cross-review or asks for a cross-model review —
  never automatically.
---

# Cross-Model Review

## 1. Peer & Scope

- **Peer:** Claude Code → `agy`; Antigravity → `claude`. Check `command -v <peer>`; if missing,
  tell the user to start with `sbx-up all` and stop.
- **Scope:** Use what the user passed, otherwise:
  1. Dirty tree (`git status --porcelain`): `git diff HEAD` + untracked files.
  2. Feature branch: `git diff <default>...HEAD` where `<default>` is
     `git rev-parse --abbrev-ref origin/HEAD 2>/dev/null | sed 's|^origin/||'` (fallback `main`).
  3. On default branch: `git diff HEAD~1..HEAD` if `git rev-parse -q --verify HEAD~1`, else
     `git show HEAD` (never hard-code an empty-tree hash; it differs for SHA-1 vs SHA-256).
  - If nothing to review, tell the user and stop.

## 2. Run Peer (Read-Only Plan Mode)

Include the target scope in `$PROMPT` and instruct the peer to: inspect the diff and needed
context read-only; not use skills, slash commands, or subagents; report only concrete **bugs,
edge cases, security issues, and clear simplifications** (skip style nitpicks); cite `file:line`
in concise Markdown.

**Calling `agy` (from Claude Code)** — headless `agy` denies unlisted tools, so pass a temp
`--settings` allow-list:

```bash
ROOT=$(git rev-parse --show-toplevel)
SETTINGS=$(mktemp --suffix=.json)
cat > "$SETTINGS" <<EOF
{"permissions": {"allow": [
  "read_file($ROOT)",
  "command(git show)", "command(git diff)", "command(git log)", "command(git status)",
  "command(git ls-files)", "command(git blame)", "command(git rev-parse)",
  "command(git rev-list)", "command(rg)", "command(grep)", "command(ls)",
  "command(cat)", "command(head)", "command(wc)"
]}}
EOF
agy -p "$PROMPT" --mode plan --settings "$SETTINGS" --print-timeout 300s
rm -f "$SETTINGS"
```

- Never pass `--disable-slash-commands` (breaks `--mode plan` read-only enforcement), `--mode auto`,
  or `--dangerously-skip-permissions`; exclude write/exec tools (`sed`, `find`, `xargs`, interpreters).
- `agy` may exit 2 after printing at the end of plan mode—use the output anyway. If it prints
  `no output produced — a tool required the "<permission>" permission`, add the narrowest grant
  and retry.

**Calling `claude` (from Antigravity):**

```bash
claude -p "$PROMPT" --permission-mode plan \
  --allowedTools "Bash(git show:*)" "Bash(git diff:*)" "Bash(git log:*)"
```

## 3. Act on Findings & Rounds

- Check `git status` still matches pre-review state before editing (alert the user if the peer
  modified anything). Present the findings and which model produced them.
- Unless the user asked for review-only, evaluate each finding against the code:
  - **Clearly correct:** fix and verify.
  - **Incorrect / missing context:** skip and briefly say why.
  - **Unsure / trade-off:** ask the user before changing anything.
- **Multiple rounds** (e.g. "two rounds"): repeat review → fix → review for the requested rounds,
  applying the same rule on every round (including the final one). Summarize fixed, skipped, and
  any open questions.
