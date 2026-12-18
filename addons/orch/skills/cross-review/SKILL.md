---
name: cross-review
description: >
  On-demand cross-model code review through orch: the other installed agents (claude, agy,
  codex) review the current work read-only and in parallel, Python decides the verdict, and you
  fix the findings, for several rounds if asked (/cross-review 3). ONLY run when the user
  explicitly invokes /cross-review or asks for a cross-model review — never automatically.
---

# Cross-Model Review (orch)

`orch` runs the review; you are the driver. Check `command -v orch`; if it is missing, tell the
user that orch is an add-on: rebuild the sandbox with it (`sbx-up -r all +orch` on the host) and stop.

## Arguments

- A number is the round limit: `/cross-review 3`. Default: 1 round (review only, then fix).
- `review only`: report the findings, change nothing.
- Anything else (e.g. `-r codex`, `--base main`) is passed on to `orch review`.

## One round

1. **Start** (returns at once; reviewers are every other agent):

   ```bash
   orch review --self <you> --context "<one or two sentences: what this change is for>" [--prev <last id>]
   ```

   `<you>` is `claude`, `agy` or `codex`. It reviews the current checkout against where it left
   the default branch, **uncommitted and new files included**; nothing is changed. Pass
   `--prev <id>` from round 2 on, so the reviewers check the earlier findings.

2. **Wait**: `orch wait <id>`. It returns within 8 minutes. On exit code 20 ("still running"),
   run the same command again. Don't start a second review meanwhile.

3. **Read the result.** Exit codes: 0 `approved`, 10 `changes`, 11 `needs_decision`,
   12 `incomplete`, 1 error. Each finding has an ID (`B1` blocking, `N1` nit), the reviewers who
   reported it, `file:line` and a short detail; the full text is in the `findings.json` it names.
   `DISPUTED` means reviewers disagree on its severity; `merger suggests dismissing` means one
   agent thinks it's wrong.

4. **Check `git status`** still shows only your own changes (orch never touches the checkout; if
   anything else changed, stop and tell the user).

5. **Handle each finding** against the code (unless `review only`):
   - **Clearly right:** fix it and verify (run the tests).
   - **Wrong or missing context:** skip it, note one line why.
   - **Unsure, a trade-off, DISPUTED or suggested for dismissal:** don't ask now. Park it for the
     user and go on.

## Rounds

With a round limit above 1, repeat: fix, then the next round with `--prev <last id>`. Stop at the
first of:

| Stop when | |
|---|---|
| `approved` | done |
| the round limit is reached | |
| only parked findings are left | they need the user |
| the same findings come back after your fix | no progress; don't spend more tokens |
| `incomplete` twice in a row, or an error | tell the user what failed (see the reviewers line) |

`incomplete` once: run the round again. It means a reviewer failed (timeout, no valid answer, or
it changed its checkout), so the verdict can't count.

## Report (once, at the end)

```
cross-review: 3 rounds, approved | changes | needs_decision
fixed:   B1 X-Forwarded-For trusted (agy, codex), B2 …
skipped: N1 naming: style only
for you: 1. reset the counter after a successful login? (codex, blocking)
         2. 5/min: codex says too low, agy says fine (DISPUTED)
```

Ask the parked questions together, then offer one more round after the user answers. Don't
commit or push unless the user asks.
