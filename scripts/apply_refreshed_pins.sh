#!/usr/bin/env bash
# Write the pins that update-hashes.yml's read-only job refreshed into the PR checkout (the current
# directory) and list the changed files in changed_files.txt for commit_via_api.sh. That job runs
# third-party code, so its values are checked and can reach nothing but these two files.
#
# Env vars: LOCK (base64 of shell-base/mise.lock), SHA_X64 and SHA_ARM64 (the mise checksums).
#   LOCK=W3Rvb2xz... SHA_X64=9de5... SHA_ARM64=c240... apply_refreshed_pins.sh
#     =>  changed_files.txt: shell-base/mise.lock
set -euo pipefail

lock=shell-base/mise.lock
dockerfile=shell-base/shell-base.dockerfile
# A link in the PR could point the writes below at the scripts that run with the write token.
for path in shell-base "$lock" "$dockerfile" changed_files.txt; do
  [ ! -L "$path" ] || { echo "Refusing a symlink: $path" >&2; exit 1; }
done
for sha in "$SHA_X64" "$SHA_ARM64"; do
  [[ "$sha" =~ ^[0-9a-f]{64}$ ]] || { echo "Not a SHA-256 checksum: $sha" >&2; exit 1; }
done
[ -n "$LOCK" ] || { echo "Empty lockfile" >&2; exit 1; }

base64 -d <<< "$LOCK" > "$lock"
sed -i -E "s/(MISE_PLATFORM=linux-x64; MISE_SHA256=)[0-9a-f]{64} /\\1${SHA_X64} /
           s/(MISE_PLATFORM=linux-arm64; MISE_SHA256=)[0-9a-f]{64} /\\1${SHA_ARM64} /" "$dockerfile"
git diff --name-only > changed_files.txt
