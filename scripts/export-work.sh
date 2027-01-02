#!/usr/bin/env bash
# Usage: scripts/export-work.sh ~/work-tools (a new directory)
set -eo pipefail
unset CDPATH
[ "$#" -eq 1 ] || { echo "Usage: $0 NEW_DIRECTORY" >&2; exit 2; }
mkdir -- "$1"
out=$(cd -P "$1" && pwd)
cd "$(dirname "$0")/.."
source lib/sandbox.sh
files=(bin/sbx-work lib/sandbox.sh shell-base/shell-base.{dockerfile,yaml}
       shell-base/config/{AGENTS,CLAUDE}.md shell-base/skills/scan-dependencies/SKILL.md
       shell-base/config/claude/managed-settings.json
       shell-base/config/codex/{requirements,managed_config}.toml shell-base/keys/mise-release.asc
       shell-base/mise.{toml,lock})
for agent in "${WORK_AGENTS[@]}"; do files+=("agents/$agent.ref"); done
# No repository metadata, local configuration or unlisted files.
for file in "${files[@]}"; do
  [ -f "$file" ] && [ ! -L "$file" ] || { echo "Expected a regular file: $file" >&2; exit 1; }
done
COPYFILE_DISABLE=1 tar -cf - "${files[@]}" | tar -xf - -C "$out"
