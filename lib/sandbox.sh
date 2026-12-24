# Shared by sbx-up and sbx-work. Sourcing this file never reads host configuration.
# Turns a string into a valid part of an sbx sandbox name (letters, digits, hyphens and periods,
# starting with a letter or digit); prints nothing if no such character is left.
#   My Shop_2  =>  my-shop-2
slug() {
  printf '%s\n' "$1" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9.\n-' '-' | sed 's/^[^a-z0-9]*//; s/-\{2,\}/-/g; s/-$//'
}

# Turns a project directory and flavor into a valid sbx sandbox name.
#   /Users/me/projects/My Shop_2, claude  =>  my-shop-2-claude
sandbox_name() {
  local base
  base="$(slug "$(basename "$1")")"
  [ -n "$base" ] || base="project"
  case "$base" in sealed|sealed-*) base="project-$base" ;; esac
  printf '%s-%s\n' "$base" "$2"
}

# True if folder $1 is folder $2 or inside it. Compares folders, not path strings (test -ef: same
# device and inode), so macOS's case-insensitive names and firmlinks (/System/Volumes/Data/Users
# is /Users) can't slip past.
#   inside /Users/me/projects/shop /Users/me/projects  =>  true
inside() {
  local up="$1"
  [ -e "$2" ] || return 1
  case "$up" in /*) ;; *) return 1 ;; esac
  while :; do
    [ ! "$up" -ef "$2" ] || return 0
    [ "$up" != / ] || return 1
    up="$(dirname "$up")"
  done
}

# True if folder $1 contains folder $2 (or is it), also through macOS's data volume, where
# /Users/me is /System/Volumes/Data/Users/me: walking up from /Users/me never meets that path.
#   contains /System/Volumes/Data /Users/me  =>  true (on macOS)
contains() {
  inside "$2" "$1" || { [ -e "/System/Volumes/Data$2" ] && inside "/System/Volumes/Data$2" "$1"; }
}

# Project files the host trusts, relative to the project: git runs the hooks and obeys config,
# config.worktree and commondir (which can otherwise redirect config/hooks to a writable path),
# and sbx-up builds the next sandbox from .sbx-kits/. Mounted read-only in the sandbox so they
# stay writable on the host without macOS file locks.
PROTECTED_PATHS=(.git/hooks .git/config .git/config.worktree .git/commondir .sbx-kits)

# Populates RO_MOUNTS with the nested :ro mounts for a project (empty for sealed sandboxes).
#   collect_ro_mounts ~/projects/shop  =>  RO_MOUNTS=(.../hooks:ro .../config:ro .../config.worktree:ro .../commondir:ro .../.sbx-kits:ro)
collect_ro_mounts() {
  local project="$1"
  RO_MOUNTS=()
  [ -z "${SEALED:-}" ] || return 0
  if [ -f "$project/.git" ]; then
    RO_MOUNTS+=("$project/.git:ro")
  elif [ -d "$project/.git" ]; then
    RO_MOUNTS+=(
      "$project/.git/hooks:ro"
      "$project/.git/config:ro"
      "$project/.git/config.worktree:ro"
      "$project/.git/commondir:ro"
    )
  fi
  RO_MOUNTS+=("$project/.sbx-kits:ro")
}

# Checks that a project does not overlap the host install, hold symlinks in protected paths, or
# carry an unexpected .git/commondir redirection. A symlink inside a read-only mount still resolves
# to its writable target, so symlinks there are refused.
validate_project_paths() {
  local project="$1" protected path existing=()
  [ -d "$project" ] || { echo "${LAUNCHER:-sbx-up}: not a directory: $project" >&2; exit 1; }
  project="$(cd -P "$project" && pwd && echo x)"
  project="${project%$'\n'x}"
  # Never give a sandbox write access to the installed commands or release store.
  for protected in "$HOME/.local/bin" "$HOME/.local/share/sbx-templates"; do
    if [ -d "$protected" ] && { inside "$project" "$protected" || contains "$project" "$protected"; }; then
      echo "${LAUNCHER:-sbx-up}: refusing workspace overlapping $protected" >&2
      exit 1
    fi
  done
  for path in .git "${PROTECTED_PATHS[@]}"; do
    if [ -L "$project/$path" ]; then
      echo "${LAUNCHER:-sbx-up}: refusing symlink at $project/$path" >&2
      exit 1
    fi
  done
  if [ -d "$project/.git" ] && [ -e "$project/.git/commondir" ]; then
    if [ ! -f "$project/.git/commondir" ] || [ "$(cat "$project/.git/commondir")" != "." ]; then
      echo "${LAUNCHER:-sbx-up}: refusing unexpected $project/.git/commondir (expected '.')" >&2
      exit 1
    fi
  fi
  if [ -f "$project/.git" ]; then existing+=(.git); fi
  for path in "${PROTECTED_PATHS[@]}"; do
    [ ! -e "$project/$path" ] || existing+=("$path")
  done
  if [ ${#existing[@]} -gt 0 ] &&
     [ -n "$(cd "$project" && find "${existing[@]}" -type l -print -quit)" ]; then
    echo "${LAUNCHER:-sbx-up}: refusing symlinks inside ${existing[*]} in $project:" >&2
    (cd "$project" && find "${existing[@]}" -type l) >&2
    exit 1
  fi
}

# Validates protected paths and creates missing .sbx-kits/, .git/hooks/, .git/config,
# .git/config.worktree and .git/commondir (containing '.', since an empty commondir fails git)
# so sbx can mount them read-only and the sandbox cannot create them inside the writable workspace.
prepare_ro_mounts() {
  local project="$1"
  validate_project_paths "$project"
  [ -e "$project/.sbx-kits" ] || run mkdir -p "$project/.sbx-kits" || exit 1
  if [ -d "$project/.git" ]; then
    [ -e "$project/.git/hooks" ] || run mkdir -p "$project/.git/hooks" || exit 1
    [ -e "$project/.git/config" ] || run touch "$project/.git/config" || exit 1
    [ -e "$project/.git/config.worktree" ] || run touch "$project/.git/config.worktree" || exit 1
    if [ ! -e "$project/.git/commondir" ]; then
      if [ -n "$DRY_RUN" ]; then
        printf 'printf .\\n > %q\n' "$project/.git/commondir"
      else
        printf '.\n' > "$project/.git/commondir" || exit 1
      fi
    fi
  fi
}

# Shortens a path under $HOME for display.
#   /Users/me/projects/shop  =>  ~/projects/shop
tilde() {
  case "$1" in
    "$HOME"/*) printf '~%s\n' "${1#"$HOME"}" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

# The nested paths mounted read-only in a project, on one line, as the prompt shows them.
#   ro_list ~/projects/notes (git, no .sbx-kits/)  =>  .git/hooks .git/config .sbx-kits (new, empty)
ro_list() {
  local item rel out=""
  for item in ${RO_MOUNTS[@]+"${RO_MOUNTS[@]}"}; do
    rel="${item#"$1/"}"
    rel="${rel%:ro}"
    if [ ! -e "$1/$rel" ] && [ ! -L "$1/$rel" ]; then
      out+="$rel (new, empty) "
    else
      out+="$rel "
    fi
  done
  printf '%s\n' "${out% }"
}

# Shows what is about to start and asks on the terminal; exits unless the answer is y or yes.
# Skipped with -y and for -n. Reads globals NAME, PROJECT, REPO, KITS, REUSE, EXISTS, SEALED, RO_MOUNTS.
confirm() {
  local action="create" first=1 item answer ro extra
  if [ -n "$REUSE" ]; then
    action="reuse"
  elif [ -n "$EXISTS" ]; then
    action="remove and create again"
  fi
  {
    printf 'sandbox  %s (%s)\n' "$NAME" "$action"
    printf 'mounts   %s\n' "$(tilde "$PROJECT")"
    if [ -n "$REUSE" ]; then extra=(${RECORDED_MOUNTS[@]+"${RECORDED_MOUNTS[@]}"}); else extra=(${MOUNTS[@]+"${MOUNTS[@]}"}); fi
    for item in ${extra[@]+"${extra[@]}"}; do
      case "$item" in
        *:ro) printf '         %s (ro)\n' "$(tilde "${item%:ro}")" ;;
        *) printf '         %s (rw)\n' "$(tilde "$item")" ;;
      esac
    done
    if [ -n "$REUSE" ]; then
      printf "kits     as created (${LAUNCHER:-sbx-up} -r to apply the current ones)\n"
    else
      for item in "$REPO/shell-base" "${KITS[@]}"; do
        [ "$item" != "--kit" ] || continue
        if [ -n "$first" ]; then printf 'kits     %s\n' "$(tilde "$item")"; first=""
        else printf '         %s\n' "$(tilde "$item")"; fi
      done
    fi
    if [ -z "$SEALED" ]; then
      ro="$(ro_list "$PROJECT")"
      [ -z "$ro" ] || printf 'read-only %s\n' "$ro"
    fi
  } >&2
  ask_tty "Start? [y/N] "
}

# Asks on the terminal and exits unless the answer is y or yes.
#   ask_tty "Start? [y/N] "   (answer n)  =>  "${LAUNCHER:-sbx-up}: not started", exit 1
ask_tty() {
  local answer
  printf '%s' "$1" >&2
  if ! { exec 3</dev/tty; } 2>/dev/null; then
    echo >&2
    echo "${LAUNCHER:-sbx-up}: no terminal to confirm on; pass -y to start without asking" >&2
    exit 1
  fi
  read -r answer <&3 || answer=""
  exec 3<&-
  case "$answer" in
    y|Y|yes|YES|Yes) ;;
    *) echo "${LAUNCHER:-sbx-up}: not started" >&2; exit 1 ;;
  esac
}

run() {
  if [ -n "$DRY_RUN" ]; then
    printf '%q ' "$@"
    printf '\n'
  else
    "$@"
  fi
}

# Agents are the agents/<name>.ref files: a pinned mixin (`repo:tag@sha256:...`, the line
# Renovate updates) and a `launch:` line with the command the sandbox starts.
#   agents/antigravity.ref:  sbx/antigravity-mixin:1.5.25@sha256:2f09...  /  launch: agy
#     agent_names              =>  antigravity
#                                  claude
#     agent_ref antigravity    =>  sbx/antigravity-mixin:1.5.25@sha256:2f09...
#     agent_launch antigravity =>  agy
WORK_AGENTS=(antigravity claude codex)
agent_names() {
  local f
  if [ "${LAUNCHER:-}" = sbx-work ]; then
    printf '%s\n' "${WORK_AGENTS[@]}"
    return
  fi
  for f in "$REPO"/agents/*.ref; do
    [ -f "$f" ] || continue
    f="${f##*/}"
    printf '%s\n' "${f%.ref}"
  done
}
agent_ref() {
  sed -n 's/^[[:space:]]*\([^#[:space:]][^[:space:]]*@sha256:[0-9a-f]*\)[[:space:]]*$/\1/p' \
    "$REPO/agents/$1.ref" | head -n 1
}
agent_launch() {
  sed -n 's/^launch:[[:space:]]*//p' "$REPO/agents/$1.ref" | head -n 1
}
# Adds an agent's pinned mixin to KITS.
#   add_agent_kit claude  =>  KITS+=(--kit sbx/claude-mixin:2.1.333@sha256:13d4...)
add_agent_kit() {
  local ref
  ref="$(agent_ref "$1")"
  if [ "${LAUNCHER:-}" = sbx-work ] && ! [[ $ref =~ ^sbx/$1-mixin:[a-zA-Z0-9._-]+@sha256:[0-9a-f]{64}$ ]]; then
    echo "sbx-work: expected a pinned official $1 mixin" >&2
    exit 1
  fi
  [ -n "$ref" ] || { echo "${LAUNCHER:-sbx-up}: no repo:tag@sha256:... reference in $REPO/agents/$1.ref" >&2; exit 1; }
  KITS+=(--kit "$ref")
}

# Example: FLAVOR=all ALL_AGENT=claude agent_kits
agent_kits() {
  local agent
  KITS=()
  LAUNCH_AGENT=""
  case "$FLAVOR" in
    shell) ;;
    all|*.*)
      # Every agent's mixin (or the listed ones), in agents/ order.
      while IFS= read -r agent; do add_agent_kit "$agent"; done < <(flavor_agents "$FLAVOR")
      LAUNCH_AGENT="$ALL_AGENT"
      ;;
    *)
      add_agent_kit "$FLAVOR"
      LAUNCH_AGENT="$FLAVOR"
      ;;
  esac
}

# True for the flavors sbx-up starts: shell, all, every agent, and agent lists in their sorted
# form (antigravity.claude, see list_flavor).
is_flavor() {
  case "$1" in
    shell|all) return 0 ;;
    *.*) [ "$(list_flavor "$1" 2>/dev/null)" = "$1" ]; return ;;
    ""|*/*) return 1 ;;
  esac
  [ -f "$REPO/agents/$1.ref" ]
}

# Turns an agent list into its flavor: the agents sorted and joined with periods, which sbx
# allows in names. Fails, saying why, on an unknown agent or fewer than two different ones.
#   list_flavor claude,antigravity  =>  antigravity.claude
list_flavor() {
  local agent agents=()
  while IFS= read -r agent; do
    case "$agent" in
      ""|*/*|.*) echo "${LAUNCHER:-sbx-up}: not an agent list: $1" >&2; return 1 ;;
    esac
    if [ ! -f "$REPO/agents/$agent.ref" ]; then
      echo "${LAUNCHER:-sbx-up}: no agent $agent in $1 (agents: $(agent_names | tr '\n' ' ' | sed 's/ $//; s/ /, /g'))" >&2
      return 1
    fi
    agents+=("$agent")
  done < <(tr ',.' '\n\n' <<<"$1" | LC_ALL=C sort -u)
  if [ ${#agents[@]} -lt 2 ]; then
    echo "${LAUNCHER:-sbx-up}: $1 names fewer than two agents; for one, use sbx-up ${agents[0]:-AGENT}" >&2
    return 1
  fi
  (IFS=.; printf '%s\n' "${agents[*]}")
}

# Prints the agents a flavor installs, one per line: none for shell, every agent for all.
#   flavor_agents antigravity.claude  =>  antigravity
#                                         claude
flavor_agents() {
  case "$1" in
    shell) ;;
    all) agent_names ;;
    *.*) tr . '\n' <<<"$1" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

# Sets FLAVOR from an argument, turning an agent list into its flavor; prints the usage otherwise.
#   set_flavor claude,antigravity  =>  FLAVOR=antigravity.claude
set_flavor() {
  case "$1" in
    *,*|*.*) FLAVOR="$(list_flavor "$1")" || exit 2 ;;
    *) is_flavor "$1" || usage; FLAVOR="$1" ;;
  esac
}

# Example: PROJECT=/projects/shop project_kits
project_kits() {
  local dir
  if [ -d "$PROJECT/.sbx-kits" ]; then
    for dir in "$PROJECT"/.sbx-kits/*/; do
      [ -d "$dir" ] || continue
      dir="${dir%/}"
      if [ -f "$dir/$(basename "$dir").yaml" ]; then
        KITS+=(--kit "$dir")
      else
        echo "${LAUNCHER:-sbx-up}: skipping $dir (no $(basename "$dir").yaml inside)" >&2
      fi
    done
  fi

}

# Sets EXISTS=1 if sandbox NAME exists, else EXISTS="". Names come from the folder name only, so
# /a/shop and /b/shop both map to shop-claude, and reuse and removal act on the name: so an
# existing sandbox must mount PROJECT, its nested RO_MOUNTS, and no other, or sbx-up stops. Fails
# closed: if sbx can't list its sandboxes (e.g. still restarting after an update), an existing one
# would look missing and be created again from scratch.
#   sbx ls --json  =>  [{"name": "shop-claude", "workspaces": ["/Users/me/projects/shop", ".../.sbx-kits:ro"], ...}]
# Besides PROJECT and RO_MOUNTS it must mount exactly the extra mounts recorded for it (-m), in order.
check_workspace() {
  local list workspace expected rec_json record line
  list="${2:-}"
  [ -n "$list" ] || list="$(sbx ls --json)" || { echo "${LAUNCHER:-sbx-up}: sbx ls failed, is sbx running?" >&2; exit 1; }
  command -v jq >/dev/null 2>&1 || { echo "${LAUNCHER:-sbx-up}: jq not found (part of macOS 15+)" >&2; exit 1; }
  list="$(jq -c '. // [] | if type == "array" and all(.[]; type == "object") then . else error end' \
    <<<"$list" 2>/dev/null)" || { echo "${LAUNCHER:-sbx-up}: cannot read sbx ls --json output" >&2; exit 1; }
  EXISTS=""
  RECORDED_MOUNTS=()
  [ -n "$list" ] || { echo "Empty sbx listing" >&2; exit 1; }
  jq -e --arg n "$NAME" 'any(.[]; .name == $n)' <<<"$list" >/dev/null || return 0
  EXISTS=1
  record="${1:-}"
  if [ -f "$record" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      [ -z "$line" ] || RECORDED_MOUNTS+=("$line")
    done <"$record"
  fi
  expected="$(jq -nc '$ARGS.positional' --args "$PROJECT" \
    ${RO_MOUNTS[@]+"${RO_MOUNTS[@]}"} ${RECORDED_MOUNTS[@]+"${RECORDED_MOUNTS[@]}"})"
  if jq -e --arg n "$NAME" --argjson w "$expected" \
       'first(.[] | select(.name == $n)) | .workspaces == $w' <<<"$list" >/dev/null; then
    return 0
  fi
  # A sandbox created before nested :ro mounts or before a project's Git layout changed still
  # mounts PROJECT, a subset of its known protected :ro paths, and RECORDED_MOUNTS. Allow
  # rebuilding (-r/-b) or test-building (-t) it, but refuse reusing it without matching protection.
  if [ ${#RO_MOUNTS[@]} -gt 0 ]; then
    rec_json="$(jq -nc '$ARGS.positional' --args ${RECORDED_MOUNTS[@]+"${RECORDED_MOUNTS[@]}"})"
    if jq -e --arg n "$NAME" --arg p "$PROJECT" --argjson rec "$rec_json" '
         first(.[] | select(.name == $n)) | .workspaces as $w |
         ($w | type == "array") and
         ($w | length >= (1 + ($rec | length))) and
         ($w[0] == $p) and
         ($w[($w | length) - ($rec | length):] == $rec) and
         ($w[1:($w | length) - ($rec | length)] | all(
           . == ($p + "/.git:ro") or . == ($p + "/.git/hooks:ro") or
           . == ($p + "/.git/config:ro") or . == ($p + "/.git/config.worktree:ro") or
           . == ($p + "/.git/commondir:ro") or . == ($p + "/.sbx-kits:ro")
         ))
       ' <<<"$list" >/dev/null; then
      [ -z "${REBUILD:-}${TRY_ONLY:-}" ] || return 0
      echo "${LAUNCHER:-sbx-up}: $NAME's read-only mounts for .git/.sbx-kits don't match this project anymore; rebuild it once with -r" >&2
      exit 1
    fi
  fi
  workspace="$(jq -r --arg n "$NAME" 'first(.[] | select(.name == $n)) | .workspaces
    | if type == "array" and all(.[]; type == "string") then join(", ") else "" end' <<<"$list")"
  echo "${LAUNCHER:-sbx-up}: $NAME mounts ${workspace:-an unknown workspace}, not $(jq -r 'join(", ")' <<<"$expected"); refusing reuse or removal" >&2
  exit 1
}
# Append the same kit stack and workspaces to create and run.
# Example: CMD=(sbx create --name "$NAME"); append_workspace
append_workspace() {
  [ ${#KITS[@]} -eq 0 ] || CMD+=("${KITS[@]}")
  CMD+=("$REPO/shell-base" "$PROJECT")
  [ ${#RO_MOUNTS[@]} -eq 0 ] || CMD+=("${RO_MOUNTS[@]}")
  [ ${#MOUNTS[@]} -eq 0 ] || CMD+=("${MOUNTS[@]}")
}

# Example: ARGS=(-l); attach_sandbox
attach_sandbox() {
  CMD=(sbx run --name "$NAME")
  [ ${#ARGS[@]} -eq 0 ] || CMD+=(-- "${ARGS[@]}")
  if [ -n "$DRY_RUN" ]; then
    run "${CMD[@]}"
    exit 0
  fi
  exec "${CMD[@]}"
}

# Leave caller-supplied arguments intact. Example: ARGS=(); LAUNCH_AGENT=codex; default_args
default_args() {
  local launch
  DEFAULT_AGENT=""
  [ ${#ARGS[@]} -eq 0 ] || return 0
  ARGS=(-l)
  [ -n "$LAUNCH_AGENT" ] || return 0
  launch="$(agent_launch "$LAUNCH_AGENT")"
  [ -n "$launch" ] || { echo "Missing launch command for $LAUNCH_AGENT" >&2; exit 1; }
  ARGS=(-lc "$launch")
  DEFAULT_AGENT=1
}
