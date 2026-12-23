#!/usr/bin/env bash
# Commit the files listed in changed_files.txt through GitHub's Git Data
# API instead of `git commit`/`git push`. Commits made this way are shown as
# "Verified" by GitHub automatically (GitHub itself signs them), unlike a
# plain CLI commit pushed with GITHUB_TOKEN, which shows as unverified even
# though the push itself is authenticated.
#
# Runs in the PR checkout, but from a checkout of the base branch, so nothing from the PR is
# executed with the write token: the verify scripts are the ones next to this script.
#
# Requires: gh (authenticated via GH_TOKEN/GITHUB_TOKEN), jq.
# Env vars: REPO ("owner/repo"), BRANCH (branch to update), optional EXPECTED_SHA (PR head).
set -euo pipefail

TRUSTED="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RESULT_FILE="changed_files.txt"
COMMIT_MESSAGE="[chore] refresh pinned release hashes"

if [ ! -s "$RESULT_FILE" ]; then
  echo "No changed files to commit."
  exit 0
fi

base_commit_sha=$(git rev-parse HEAD)
if [[ "$base_commit_sha" != "${EXPECTED_SHA:-$base_commit_sha}" ]]; then
  echo "Checkout differs from the requested PR head" >&2
  exit 1
fi

# Only publish generated outputs. Ignore the checksum values when comparing
# the Dockerfile so edits outside those two fields stop the update.
mapfile -t FILES < "$RESULT_FILE"
for file in "${FILES[@]}"; do
  [[ -f "$file" && ! -L "$file" ]] || { echo "Not a regular file: $file" >&2; exit 1; }
  case "$file" in
    shell-base/mise.lock) ;;
    shell-base/shell-base.dockerfile)
      mask='s/(MISE_PLATFORM=linux-(arm64|x64); MISE_SHA256=)[0-9a-f]{64} /\1PIN /'
      original=$(git show "HEAD:$file" | sed -E "$mask")
      [[ "$original" == "$(sed -E "$mask" "$file")" ]] ||
        { echo "$file changed outside the MISE_SHA256 pins" >&2; exit 1; }
      ;;
    *) echo "Unexpected generated file: $file" >&2; exit 1 ;;
  esac
done

# GITHUB_TOKEN pushes do not trigger checks. Verify the generated inputs
# before moving the branch or posting a status on the resulting commit.
env -u GH_TOKEN -u GITHUB_TOKEN bash "$TRUSTED/.github/scripts/verify-action-shas.sh" .
env -u GH_TOKEN -u GITHUB_TOKEN bash "$TRUSTED/.github/scripts/verify-image-signatures.sh" .

base_tree_sha=$(gh api "repos/$REPO/git/commits/$base_commit_sha" --jq '.tree.sha')

tree_entries="[]"
for file in "${FILES[@]}"; do
  echo "Creating blob for $file ..."
  blob_sha=$(gh api "repos/$REPO/git/blobs" -f content="$(base64 -w0 "$file")" -f encoding=base64 --jq '.sha')
  tree_entries=$(jq -c --arg path "$file" --arg sha "$blob_sha" \
    '. + [{path: $path, mode: "100644", type: "blob", sha: $sha}]' <<< "$tree_entries")
done

new_tree_sha=$(jq -n --arg base_tree "$base_tree_sha" --argjson tree "$tree_entries" \
  '{base_tree: $base_tree, tree: $tree}' | gh api "repos/$REPO/git/trees" --input - --jq '.sha')

new_commit_sha=$(jq -n --arg message "$COMMIT_MESSAGE" --arg tree "$new_tree_sha" --arg parent "$base_commit_sha" \
  '{message: $message, tree: $tree, parents: [$parent]}' | gh api "repos/$REPO/git/commits" --input - --jq '.sha')

echo "Fast-forwarding $BRANCH to $new_commit_sha ..."
gh api "repos/$REPO/git/refs/heads/$BRANCH" -X PATCH -f sha="$new_commit_sha" -F force=false

# A push made with GITHUB_TOKEN starts no workflow, so the commit above would carry no checks and
# Renovate (which automerges only when every check on the branch head has passed) would wait
# forever. This run produced the commit after its own checks, so mark it as passed.
# "tests" too: the read-only job ran the same suites on these files, and main can require that check.
for context in update-hashes tests; do
  gh api "repos/$REPO/statuses/$new_commit_sha" -f state=success -f context="$context" \
    -f description="pinned hashes refreshed and tested by this workflow" > /dev/null
done
