---
name: cross-review
description: >
  On-demand cross-model code review through orch: the other installed agents (claude, agy,
  codex) review the current work read-only and in parallel, Python decides the verdict, and you
  fix the findings, for several rounds if asked (/cross-review 3). ONLY run when the user
  explicitly invokes /cross-review or asks for a cross-model review — never automatically.
---

# Cross-Model Review (orch)

You are the driver; the other agents review. If `command -v orch` fails, tell the user orch is an
add-on (`sbx-up -r all +orch` on the host) and stop.

**Arguments:** a number is the round limit (default 1). `review only`: report, change nothing.
Anything else (`-r codex`, `--base main`) goes to `orch review`.

## One round

1. `orch review --self <claude|agy|codex> --context "<what the change is for>" [--prev <last id>]`
   reviews the checkout against the default branch, uncommitted and new files included.
   Pass `--prev` from round 2 on.
2. `orch wait <id>`. Exit 20 means still running: run it again. Don't start a second review.
3. The output names the verdict and lists each finding (`B1` blocking, `N1` nit). `DISPUTED`:
   reviewers disagree on severity. `merger suggests dismissing`: one agent thinks it's wrong.
4. `git status` must show only your changes; if not, stop and tell the user.
5. Unless `review only`, per finding: clearly right → fix and run the tests. Wrong → skip, one
   line why. Unsure, a trade-off, disputed or suggested for dismissal → park it for the user.

## Rounds

Repeat with `--prev`. Stop when:
- `approved`, or the round limit is reached;
- only parked findings are left, or the same findings come back (no progress);
- `incomplete` twice in a row, or an error: report what failed. Once: just rerun.

## Report, once at the end

```
cross-review: 3 rounds, approved | changes | needs_decision
fixed:   B1 X-Forwarded-For trusted (agy, codex), B2 …
skipped: N1 naming: style only
for you: 1. reset the counter after a successful login? (codex, blocking)
         2. 5/min: codex says too low, agy says fine (DISPUTED)
```

Ask the parked questions together, then offer another round.
