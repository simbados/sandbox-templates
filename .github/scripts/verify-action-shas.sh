#!/usr/bin/env bash
# verify-action-shas.sh - verify every external GitHub Action in .github/workflows/ and
# .github/actions/ is pinned to a 40-char lowercase hex commit SHA reachable in the canonical
# upstream repository (defending against mutable tags and fork-only "impostor" commits).
#
# Uses only bash, git, and standard Unix utilities (grep, awk, sed, sort, uniq).
# Fails closed on unrecognized `uses:` forms (empty values, flow mappings, quoted keys).
#
# Usage:
#   .github/scripts/verify-action-shas.sh [REPO_ROOT]
set -euo pipefail

ROOT="${1:-.}"
TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

FAILED=0

# Extracts `uses:` references from a workflow/action YAML file.
# Ignores comment lines (`#...`). Emits tab-separated records:
#   `<kind>\t<file>\t<line>\t<owner/repo>\t<ref>\t<raw_ref>`
# where `<kind>` is `EXT` (external action), `SKIP` (local `./`), or `ERR` (empty).
#   extract_uses .github/workflows/ci.yml
#     =>  EXT	.github/workflows/ci.yml	12	actions/checkout	3d3c42e5...	actions/checkout@3d3c42e5...
extract_uses() {
  local file="$1"
  awk -v file="$file" '
    /^[[:space:]]*#/ { next }
    /^[[:space:]]*(-[[:space:]]*)?uses:[[:space:]]*/ {
      val = $0
      sub(/^[[:space:]]*(-[[:space:]]*)?uses:[[:space:]]*/, "", val)
      # Strip surrounding single or double quotes, then any trailing inline comment.
      if (substr(val, 1, 1) == "\"") {
        sub(/^"/, "", val)
        sub(/".*$/, "", val)
      } else if (substr(val, 1, 1) == "\047") {
        sub(/^\047/, "", val)
        sub(/\047.*$/, "", val)
      } else {
        sub(/[[:space:]]+#.*$/, "", val)
      }
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", val)

      if (val == "") {
        printf "ERR\t%s\t%d\t-\t-\t(empty or multi-line uses: value)\n", file, NR
        next
      }
      if (tolower(val) ~ /^docker:/) {
        printf "ERR\t%s\t%d\t-\t-\t(unsupported container action: %s)\n", file, NR, val
        next
      }
      if (val ~ /^\.\//) {
        printf "SKIP\t%s\t%d\t-\t-\t%s\n", file, NR, val
        next
      }

      at = index(val, "@")
      if (at == 0) {
        printf "EXT\t%s\t%d\t%s\t-\t%s\n", file, NR, val, val
        next
      }
      raw_repo = substr(val, 1, at - 1)
      ref = substr(val, at + 1)

      # Normalize owner/repo/subpath -> owner/repo
      n = split(raw_repo, parts, "/")
      if (n >= 2 && parts[1] != "" && parts[2] != "") {
        repo = parts[1] "/" parts[2]
      } else {
        repo = raw_repo
      }
      printf "EXT\t%s\t%d\t%s\t%s\t%s\n", file, NR, repo, ref, val
    }
  ' "$file"
}

# Cross-checks that every non-comment line containing a `uses:` key (including flow mappings like
# `- { uses: ... }` or quoted `"uses": ...`) was parsed by extract_uses; fails closed on any miss.
#   verify_no_unparsed_uses .github/workflows/ci.yml "$parsed_lines_file"
verify_no_unparsed_uses() {
  local file="$1" parsed_lines="$2" match line_no
  while IFS= read -r match; do
    [ -n "$match" ] || continue
    line_no="${match%%:*}"
    if ! grep -qxF "$line_no" "$parsed_lines"; then
      printf 'FAIL %s:%s (unrecognized uses: syntax: %s)\n' "$file" "$line_no" "${match#*:}"
      FAILED=1
    fi
  done < <(grep -nE '(^|[^A-Za-z0-9_-])["'\'']?uses["'\'']?[[:space:]]*:' "$file" | grep -Ev '^[0-9]+:[[:space:]]*#' || true)
}

# Runs a command with a 300s timeout when `timeout` is available (always present on ubuntu-latest).
run_with_timeout() {
  if command -v timeout >/dev/null 2>&1; then
    timeout 300 "$@"
  else
    "$@"
  fi
}

# Verifies that a 40-char SHA belongs to an advertised ref (fast path via `git ls-remote`) or is
# reachable from at least one upstream branch or tag (fallback blobless bare clone).
#   verify_upstream actions/checkout 3d3c42e5aac5ba805825da76410c181273ba90b1
#     =>  PASS actions/checkout@3d3c42e5... (ls-remote ref)
verify_upstream() {
  local repo="$1" sha="$2" safe_repo ls_file bare_dir
  safe_repo="$(printf '%s' "$repo" | tr '/' '_')"
  ls_file="$TMP_ROOT/ls_${safe_repo}.txt"
  bare_dir="$TMP_ROOT/bare_${safe_repo}.git"

  if [ ! -f "$ls_file" ]; then
    if GIT_TERMINAL_PROMPT=0 run_with_timeout git ls-remote "https://github.com/${repo}.git" > "${ls_file}.tmp" 2>/dev/null; then
      mv "${ls_file}.tmp" "$ls_file"
    else
      rm -f "${ls_file}.tmp"
      printf 'FAIL %s@%s (unable to query upstream https://github.com/%s.git)\n' "$repo" "$sha" "$repo"
      return 1
    fi
  fi

  # Fast path: SHA matches a branch, tag, or dereferenced annotated tag (refs/tags/*^{}).
  if awk -v sha="$sha" '$1 == sha && ($2 ~ /^refs\/heads\// || $2 ~ /^refs\/tags\//) { found = 1; exit } END { exit !found }' "$ls_file"; then
    printf 'PASS %s@%s (ls-remote ref)\n' "$repo" "$sha"
    return 0
  fi

  # Fallback path: blobless bare clone to check non-tip commits reachable from any branch or tag.
  if [ ! -d "$bare_dir" ]; then
    if ! GIT_TERMINAL_PROMPT=0 run_with_timeout git clone --quiet --filter=blob:none --bare "https://github.com/${repo}.git" "${bare_dir}.tmp" 2>/dev/null; then
      rm -rf "${bare_dir}.tmp"
      printf 'FAIL %s@%s (unable to clone upstream https://github.com/%s.git)\n' "$repo" "$sha" "$repo"
      return 1
    fi
    mv "${bare_dir}.tmp" "$bare_dir"
  fi

  if [ -n "$(git -C "$bare_dir" branch --contains "$sha" 2>/dev/null || true)" ] ||
     [ -n "$(git -C "$bare_dir" tag --contains "$sha" 2>/dev/null || true)" ]; then
    printf 'PASS %s@%s (reachable in upstream history)\n' "$repo" "$sha"
    return 0
  fi

  printf 'FAIL %s@%s (commit not reachable from any upstream branch or tag)\n' "$repo" "$sha"
  return 1
}

SCAN_DIRS=()
[ -d "$ROOT/.github/workflows" ] && SCAN_DIRS+=("$ROOT/.github/workflows")
[ -d "$ROOT/.github/actions" ] && SCAN_DIRS+=("$ROOT/.github/actions")

if [ ${#SCAN_DIRS[@]} -eq 0 ]; then
  echo "No .github/workflows or .github/actions directories found under $ROOT"
  exit 0
fi

FILES_LIST="$TMP_ROOT/files.txt"
find "${SCAN_DIRS[@]}" -type f \( -name '*.yml' -o -name '*.yaml' \) | sort > "$FILES_LIST"

PAIRS_FILE="$TMP_ROOT/pairs.txt"
: > "$PAIRS_FILE"

while IFS= read -r file; do
  [ -n "$file" ] || continue
  uses_tsv="$TMP_ROOT/uses.tsv"
  parsed_lines="$TMP_ROOT/parsed_lines.txt"
  : > "$parsed_lines"

  if ! extract_uses "$file" > "$uses_tsv"; then
    printf 'FAIL %s (parser error)\n' "$file"
    FAILED=1
    continue
  fi

  while IFS=$'\t' read -r kind src_file line_no repo ref raw_ref; do
    [ -n "$kind" ] || continue
    printf '%s\n' "$line_no" >> "$parsed_lines"
    case "$kind" in
      SKIP) continue ;;
      ERR)
        printf 'FAIL %s:%s %s\n' "$src_file" "$line_no" "$raw_ref"
        FAILED=1
        continue
        ;;
      EXT)
        if ! printf '%s' "$ref" | grep -Eq '^[0-9a-f]{40}$'; then
          printf 'FAIL %s (at %s:%s — ref "%s" is not a 40-char lowercase hex SHA)\n' \
            "$raw_ref" "$src_file" "$line_no" "$ref"
          FAILED=1
          continue
        fi
        if ! printf '%s' "$repo" | grep -Eq '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$'; then
          printf 'FAIL %s (at %s:%s — invalid owner/repo "%s")\n' \
            "$raw_ref" "$src_file" "$line_no" "$repo"
          FAILED=1
          continue
        fi
        printf '%s\t%s\n' "$repo" "$ref" >> "$PAIRS_FILE"
        ;;
    esac
  done < "$uses_tsv"

  verify_no_unparsed_uses "$file" "$parsed_lines"
done < "$FILES_LIST"

UNIQUE_PAIRS="$TMP_ROOT/unique_pairs.txt"
sort -u "$PAIRS_FILE" > "$UNIQUE_PAIRS"

CHECKED=0
while IFS=$'\t' read -r repo sha; do
  [ -n "$repo" ] || continue
  CHECKED=$((CHECKED + 1))
  if ! verify_upstream "$repo" "$sha"; then
    FAILED=1
  fi
done < "$UNIQUE_PAIRS"

if [ "$FAILED" -ne 0 ]; then
  echo "Action SHA verification FAILED." >&2
  exit 1
fi

echo "Verified ${CHECKED} unique external GitHub Action SHA(s)."
