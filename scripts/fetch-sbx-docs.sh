#!/usr/bin/env bash
# fetch-sbx-docs.sh - download Docker's sbx CLI reference as Markdown into docs/sbx-cli/ (gitignored),
# so agents and people can read and grep it offline instead of guessing how sbx behaves.
#
# Usage (from anywhere; run again to refresh, the old copy is replaced only once all pages are in):
#   scripts/fetch-sbx-docs.sh            =>  docs/sbx-cli/sbx.md, sbx_port_ls.md, ..., INDEX.md
#   scripts/fetch-sbx-docs.sh /tmp/sbx   =>  the same in /tmp/sbx
#
# The page list comes from docs.docker.com/llms-full.txt, which names every page with its Markdown
# version (https://docs.docker.com/reference/cli/sbx/port/ls.md => sbx_port_ls.md). Only
# docs.docker.com is contacted (no redirects followed); it is on shell-base's allow list. The
# destination must be missing, empty or an earlier copy (its INDEX.md says so): anything else is
# left alone.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out="${1:-$root/docs/sbx-cli}"
out="${out%/}"
base="https://docs.docker.com/reference/cli/"
marker="# sbx CLI reference (cached)"
if [ -e "$out" ] && [ -n "$(ls -A "$out" 2>/dev/null)" ] &&
   [ "$(head -n 1 "$out/INDEX.md" 2>/dev/null)" != "$marker" ]; then
  echo "fetch-sbx-docs: $out is not empty and not an earlier copy (no INDEX.md from this script); left alone" >&2
  exit 1
fi
# Staged next to the destination, so the final moves stay on one filesystem.
mkdir -p "$(dirname "$out")"
tmp="$(mktemp -d "$(dirname "$out")/.sbx-cli.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

curl -sSf --proto '=https' https://docs.docker.com/llms-full.txt -o "$tmp/llms-full.txt"
# Only sbx reference pages on docs.docker.com, and only names made of safe characters (they
# become file names). grep finding none is the error below, not a silent exit.
{ grep -oE 'https://docs\.docker\.com/reference/cli/sbx(/[a-z0-9-]+)*\.md' "$tmp/llms-full.txt" || true; } |
  sort -u >"$tmp/urls"
[ -s "$tmp/urls" ] || { echo "fetch-sbx-docs: no sbx pages listed in llms-full.txt" >&2; exit 1; }

mkdir -p "$tmp/pages"
while IFS= read -r url; do
  name="${url#"$base"}"
  curl -sSf --proto '=https' "$url" -o "$tmp/pages/${name//\//_}"
done <"$tmp/urls"

{
  echo "$marker"
  echo
  echo "Fetched $(date -u +%Y-%m-%dT%H:%MZ) from ${base}sbx/ by scripts/fetch-sbx-docs.sh."
  echo "Docs follow the latest sbx release; compare with \`sbx version\` on the host."
  echo
  for f in "$tmp/pages"/*.md; do
    printf -- '- [%s](%s): %s\n' "$(basename "$f" .md | tr _ ' ')" "$(basename "$f")" \
      "$(sed -n 's/^\*\*Description:\*\* //p' "$f" | head -n 1)"
  done
} >"$tmp/INDEX.md"
mv "$tmp/INDEX.md" "$tmp/pages/INDEX.md"

# Swap in the new copy only now, so a failed run leaves the old one as it was: the old copy moves
# into the staging folder (removed on exit) and comes back if the new one can't take its place.
[ ! -e "$out" ] || mv "$out" "$tmp/previous"
if ! mv "$tmp/pages" "$out"; then
  [ ! -e "$tmp/previous" ] || mv "$tmp/previous" "$out"
  echo "fetch-sbx-docs: cannot put the new copy in $out; the old one stays" >&2
  exit 1
fi
echo "fetch-sbx-docs: $(($(wc -l <"$tmp/urls"))) pages in $out (see INDEX.md)" >&2
