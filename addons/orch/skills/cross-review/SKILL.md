---
name: cross-review
description: >
  Cross-model code review through orch: the other installed agents review the current work
  read-only and in parallel, Python decides the verdict, and you fix clear findings. Runs both
  on demand (/cross-review [N] [review only] [orch flags]) and automatically before pushing
  according to AGENTS.md (0 rounds for small/trivial changes, 1 for medium, up to 2 for large
  features, unless overridden by the user or project).
---

# Cross-Model Review (orch)

You are the driver; the other installed agents review (`orch review --self <you>`, never hardcode
reviewers).

- **Missing `orch` or other agents:** on an explicit `/cross-review`, tell the user if `orch` is
  missing (`sbx-up -r all +orch` on the host) and stop. If `orch` is installed but no other agent
  is available, fall back to a fresh, read-only subagent with no implementation context (pass only
  the diff/base ref, a short goal, and prior findings on round 2; ask for blocking vs. nit findings
  and stop early when none are blocking), or run `orch review -r <you>` without `--self` to reuse
  the orch round loop below — and note it in the report. On an automatic pre-push review, use that
  same fallback without failing.
- **Arguments (on demand):** a number sets the round limit (default 1). `review only`: report,
  change nothing. Anything else (`-r codex`, `--base main`) goes to `orch review`. When triggered
  automatically before push, use the round limit from `AGENTS.md` (0 small, 1 medium, 2 large),
  unless the user or project `AGENTS.md` overrides it.

## One round

1. `orch review --self <agent> --context "<what the change is for>" [--prev <last id>]`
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

On an automatic pre-push review (never in `review only` mode or on an explicit mid-work
`/cross-review`): after the last round's clear fixes and tests pass, commit and push without an
extra round, and note in the PR who reviewed, how many rounds ran, and whether final fixes weren't
re-reviewed. If parked findings remain, ask the user before pushing.

## Report, once at the end

```
cross-review: 2 rounds, approved | changes | needs_decision
fixed:   B1 X-Forwarded-For trusted (agy, codex), B2 …
skipped: N1 naming: style only
for you: 1. reset the counter after a successful login? (codex, blocking)
         2. 5/min: codex says too low, agy says fine (DISPUTED)
```

Ask the parked questions together, then offer another round.
