# Repository review

Reviewed `origin/main` at `3735207`. Prioritize sandbox identity first because it affects both workspace isolation and deletion. This report proposes changes only.

## High priority

### 1. Check the workspace before attaching or removing a sandbox

`bin/sbx-up:160–165, 753–765, 849–861, 891–893, 909–918`

Running the naming function locally produced `shop-claude` for both
`/a/shop` and `/b/shop`. The launcher checks only the name and reuses the
sandbox's stored workspace. A user starting in the second checkout can
therefore edit the first. Rebuilding can remove the first sandbox.

The same issue crosses the sealed workspace boundary. A project named
`sealed` gets `sealed-claude`, exactly the name used by the sealed launcher.
With `-k`, a supposedly empty session can reopen the project. Without
`-k`, it can remove the project sandbox.

Compare the stored workspace with the requested physical path before reuse
or removal. Stop on mismatch or unknown identity, including in unattended
mode. Reserve a separate namespace for sealed sessions. Keep the fish
helpers in `README.md:125–144` consistent with any naming change.

**Regression test** — Stub the sandbox CLI for both collisions. Assert that
neither attach nor removal runs on mismatch and that a matching path still
supports reuse.

### 2. Apply refreshed hashes only to the revision that produced them

`.github/workflows/update-hashes.yml:61, 126–143` and
`scripts/commit_via_api.sh:22–23, 36–40`

The workflow checks out a moving branch. After generating files, the
helper reads the branch tip again and uses it as the parent. If Renovate
pushes B while the job processes A, the helper can put A's entire Dockerfile
or lockfile on top of B. The update is a fast-forward, so `force=false`
accepts it. Cancellation of older jobs can race with the API calls.

Check out the PR head SHA, pass that SHA to the helper, and use it for the
base tree and parent. Keep the non-forced update. Restrict changes to
`shell-base/mise.lock` and the expected checksum lines in
`shell-base/shell-base.dockerfile` before publishing.

**Regression test** — Simulate a branch advancing during generation with a
stubbed GitHub API. Verify B remains untouched and the stale job publishes
no success status.

### 3. Verify the final Renovate commit before reporting success

`scripts/commit_via_api.sh:42–46`, `renovate.json:11–16` and
`.github/workflows/update-hashes.yml:42–56`

The hash refresh uses GitHub's workflow token, so the resulting push does
not automatically trigger the verification workflows. The helper posts a
green status on the new commit immediately. An image signature check on
the previous SHA could still be pending or fail. Whether this permits a
merge depends on repository rules that were outside this review.

Run the action and image checks against the generated tree before reporting
success. Require their results on the final SHA, for example through an
explicit verification workflow dispatched for that revision. Set a timeout
on the write job as well.

**Regression test** — Use a fixture with a failed image check and a changed
lockfile. Assert that the refreshed revision cannot receive a passing
aggregate status.

## Medium priority

### 4. Remove the unconditional hard reset hint

`shell-base/config/git/gh-push-verified:192–194`

After GitHub accepts the push, the helper ignores fetch errors and suggests
a hard reset to the remote-tracking branch. If the fetch failed, that ref
can still point to the previous push. Following the hint can move the
local branch backwards and discard edits made since the push began.

Report remote success and local synchronization separately. Suppress the
hint on fetch failure or if the fetched SHA differs from `NEW_COMMIT`.
Before offering alignment, check that the working tree is clean and the
trees match. Prefer a non-destructive command such as a soft reset to the
verified SHA when the trees are identical.

**Regression test** — Simulate a successful API update followed by a failed
fetch with an older tracking ref. Check that the output identifies the new
commit and contains no reset instruction.

### 5. Run the existing tests on pull requests

`.github/workflows/` and `addons/orch/orch/tests/`

The three workflows cover dependency refreshes and signatures or pins.
None runs the orch suite. A change to verdict handling can merge without
exercising the fake reviewers or the randomized tests.

Add a read-only job running `python3 -m unittest discover -s addons/orch/orch/tests`
for orch changes. Include Bash syntax checks for the launchers and scripts,
then add the stubbed regression cases above. Keep real agent credentials
and live sandbox operations out of the job.

### 6. Keep the GitHub App token out of process arguments

`bin/sbx-gh-token:79–85`

The host helper expands its short-lived App JWT into curl's command line.
Local process inspection can reveal the header while the request runs.
Pass the header through standard input using curl's `--header @-` and
keep the request body on its existing argument. Test with a dummy value
and a stub that checks both the argument list and standard input.

## Additional findings from agy

### 7. Protect linked worktrees and missing hooks directories (high)

`bin/sbx-up:169–204` checks for existing paths below `.git/`. A linked
worktree has a regular `.git` pointer file instead. Protect that pointer,
create and lock a missing hooks directory in a normal repository, and
reject symlinks at the trusted paths before changing flags. Test both
repository layouts, missing paths and dangling links with stubbed `chflags`.

### 8. Resolve pushed files from the repository root (high)

From `bin/`, the literal path lookup at
`shell-base/config/git/gh-push-verified:154` returned no mode for
`bin/sbx-up`. Adding `--full-tree` returned `100755`. Use root-relative
lookups throughout and test an executable pushed from a subdirectory.

### 9. Reject unchecked container actions

`.github/scripts/verify-action-shas.sh:48` skips `docker://` references.
The image verifier scans Dockerfiles and agent references, leaving
workflow containers unchecked. Reject these actions until the verifier
supports their registry and signature policy. Test an unpinned reference.

### 10. Harden orch against malformed inputs and interrupted runs

Under `addons/orch/orch/orch_lib/`, validate review IDs before joining paths
(`review.py:74`), skip unreadable records with a warning (`cli.py:108`),
and distinguish missing structured output from an explicitly empty result
(`agents.py:153–179`). Handle invalid UTF-8 consistently. Report orphaned
review worktrees after abrupt termination so users can inspect them before
cleanup. Include fixtures for each failure.

### 11. Make two defensive changes

- Parse only the sandbox command flags in `bin/sbx-up:284–289`. A payload's
  own `--name` or `--rm` can change which sessions rebuild-open recognizes.
- Create `~/.codex` alongside `~/.claude` in
  `shell-base/shell-base.dockerfile:208`. The current sandbox has an
  agent-owned directory, so the proposed ownership failure is unconfirmed.
  Explicit creation removes reliance on the base image or mixin.

## Evidence and limits

Claude identified the workflow race, missing final checks, timeout,
token handling and test gaps. agy independently flagged workflow and test
gaps and supplied findings 7–11. The local review added the sandbox
collision and reset hint. All 65 existing orch tests passed. Bash syntax
checks passed. The review did not exercise macOS flags, build the image
or mutate GitHub branches to reproduce races.

Cross-review `r-1219-1001-fbf8` completed with both reviewers successful.
The merged verdict requested changes with seven blocking findings and
nine minor findings. The sections above consolidate related items and
prioritize them by observed impact.
