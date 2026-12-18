# orch spec

What orch promises. Every rule has at least one test that names it
(`@spec("V1")` in `tests/`), and `tests/test_spec.py` fails if a rule has
no test or a test names a rule that is not here.

Run all: `python3 -m unittest discover -s addons/orch/orch/tests`

## Verdict

- **V1** No finding is lost. Every finding of a reviewer that succeeded
  ends up in exactly one group, whatever the merger returns.
- **V2** The merger can't change severity. A group is blocking if any of
  its findings is blocking.
- **V3** A group is disputed when its findings have different severities.
- **V4** Group IDs: blocking groups first as B1, B2 …, then nits as
  N1, N2 ….
- **V5** The first matching rule wins:
  tests failed → `changes`;
  no reviewers, or one failed → `incomplete`;
  a blocker is disputed or proposed for dismissal → `needs_decision`;
  any blocker → `changes`;
  otherwise → `approved`.
- **V6** Never `approved` while there is a blocking finding.
- **V7** Dismissing a nit does not change the verdict.

## Findings

- **F1** A malformed answer fails its reviewer: not a list, an item that
  is not an object, or a severity other than `blocking` or `nit`. A
  finding is never silently dropped or turned into a nit.
- **F2** All findings are kept; there is no limit on their number.
- **F3** A finding without a title gets the start of its detail. NUL
  bytes are removed (they can't go into an agent's command line).

## Agents

- **A1** Each agent's answer and session ID are read from its own output
  format: claude and agy stream-json, codex `-o` file.
- **A2** Valid JSON that is not an object counts as no answer.
- **A3** An attempt without an answer is tried once more. A timeout is
  not retried.
- **A4** On timeout the agent's whole process group is killed, so its
  helpers go too. A child that starts its own session would survive.
- **A5** An exit code not listed in `ok_exit` fails the reviewer, even
  with an answer.
- **A6** Placeholders are filled in one pass: text inside a value is not
  filled again, unknown placeholders stay as they are.
- **A7** The shipped `agents.toml` has claude, agy and codex, each with
  `{prompt}` and a known parser.
- **A8** A reviewer does not inherit `CLAUDECODE`, so claude can review
  when claude is the driver.
- **A9** Without structured output, only the last JSON block (or the
  whole text) is the answer. An earlier block may be an example, so a
  broken last block is no answer, never the example.
- **A10** A retried attempt's files are kept as `<agent>.1.jsonl`,
  `.1.err`, `.1.out`.

## Safety

- **S1** The snapshot has all current work (changed, staged and new
  files) and leaves your files, staging area and branch as they were.
  With no changes, the snapshot is HEAD.
- **S2** A reviewer whose copy is changed at the end (HEAD, or a file
  git sees: changed or new, not ignored) fails, and the verdict is
  `incomplete`. This catches mistakes, not attacks: an edit undone
  before the end, an ignored file or a write outside the copy is not
  seen. claude and codex reviewers are blocked from writing by their
  read-only modes; agy is only told not to.
- **S3** All worktrees orch made are removed when the review ends, also
  when a reviewer or the tests fail.
- **S4** Nothing inside the project configures orch. Only
  `~/.config/orch/config.toml` (or `$XDG_CONFIG_HOME/orch/config.toml`),
  with optional `[project."<path>"]` tables, and the shipped
  `agents.toml` (or `$ORCH_AGENTS`). Those two variables are set by you,
  never read from the project.
- **S5** orch refuses a symlinked `.orch`, `.orch/reviews` or `.orch/wt`.
- **S6** `/.orch/` is added to `.git/info/exclude`.
- **S7** A ref `refs/orch/<id>` keeps the snapshot until `orch clean`.

## Review

- **R1** The work is compared against the merge base with the default
  branch. `--base` overrides that.
- **R2** With no changes against the base, orch refuses. No review and
  no snapshot ref is created (`/.orch/` may already be in
  `info/exclude`).
- **R3** `--prev` must name a review whose status is `done`. That is
  checked before a review or a snapshot ref is created.
- **R4** Configured tests run first, in their own worktree: `setup`, then
  `test`. If either fails or runs past `test_timeout`, the reviewers are
  skipped. `--no-tests` skips them.
- **R5** Reviewers run in parallel.
- **R6** `others` means every installed agent except `--self`, and
  `--self` is removed from a named list too. Names are not repeated. orch refuses an unknown name or `--self`, an agent that
  is not installed, and an empty list of reviewers.
- **R7** The merger runs only with 2+ reviewers that succeeded and
  2 to 100 findings. If it fails or changes its copy, the findings stay
  ungrouped, a note says why, and the verdict is still computed.
- **R8** With `--prev`, reviewers get the previous findings to check:
  ID, place, title and the first 300 characters of the detail.
- **R9** Called from a worktree, orch reviews that worktree's work, but
  keeps `.orch/` in the main checkout and matches `[project."<path>"]`
  against the main checkout's path.

## Driver

- **D1** `orch wait` returns by `--timeout`, with exit 20 while the
  review is still running.
- **D2** Exit codes: 0 approved, 10 changes, 11 needs_decision,
  12 incomplete, 1 error or unknown review.
- **D3** A worker that died, also one left as a zombie, is reported as
  an error; so is a review with no `worker.pid` after 30 seconds (its
  start was interrupted). `orch wait` never waits forever.
- **D4** A worker that can't start leaves the review in an error state.
- **D5** The summary is short: one verdict line, who reviewed, one line
  per group plus its first finding's detail cut at 280 characters, and
  the path to `findings.json`. Newlines inside findings are folded, so
  each of these stays one line.
- **D6** `orch show ID` prints a review's summary again; an unknown ID is
  an error.

## Clean

- **C1** `orch clean` removes only finished reviews that orch made: a real
  directory named like its ID, with its `refs/orch/<id>` ref. Running
  reviews and anything else stay.

## Not covered by tests

- **The `/cross-review` skill** is a prompt; the agent may not follow it
  exactly. Check it by hand after an image rebuild, in each agent:
  approved at once, one fix round, an unsure finding parked, the round
  limit reached.
- **The real CLIs** change with updates. `orch doctor` checks them.
