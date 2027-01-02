#!/usr/bin/env bash
# Run from the repository root with bash tests/scripts.sh.
set -eEuo pipefail
trap 'rc=$?; echo "FAILED at ${BASH_SOURCE[0]:-$0}:${LINENO} (exit $rc): $BASH_COMMAND" >&2' ERR
fail() { echo "FAILED at ${BASH_SOURCE[0]:-$0}:${BASH_LINENO[0]}: ${1:-assertion failed}" >&2; exit 1; }

for script in lib/sandbox.sh personal/config/{install-personal,compact-guidance,guidance-login.sh} bin/* scripts/*.sh .github/scripts/*.sh personal/config/git/gh-push-verified tests/*.sh; do
  bash -n "$script"
done

# COPY --chmod also sets the mode of the folders it creates, and sbx lays them over the base's: a
# 0644 file makes its folder unreadable for the agent. So mixins copy everything with 0755.
if grep -HnE '^(COPY|ADD) ' personal/*.dockerfile addons/*/*.dockerfile | grep -v ':COPY --chmod=0755 '; then
  echo "mixin files need COPY --chmod=0755 (it also applies to the folders COPY creates)" >&2; exit 1
fi

root=$PWD
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME=$tmp XDG_STATE_HOME=$tmp/state XDG_CONFIG_HOME=$tmp/config XDG_CACHE_HOME=$tmp/cache
export PATH="$tmp/bin:$PATH"
unset DOCKER_SANDBOXES_ENABLE_VIRTIOFS_CACHE  # the cache tests start without it
# Exercise both injected files without changing the running sandbox.
(
  helper=personal/config/compact-guidance
  export HOME=$tmp/guidance
  mkdir -p "$HOME"/{.claude,.codex}
  bash "$helper"
  printf '%s\n' '<!-- sbx:guidance start -->' 'Docker notes' '<!-- sbx:guidance end -->' > "$tmp/prefix"
  printf '\n@AGENTS.md\n\n<!-- sbx:kits-section start -->\nKits\n<!-- sbx:kits-section end -->\n' > "$tmp/body"
  for file in "$HOME/.claude/CLAUDE.md" "$HOME/.codex/AGENTS.md"; do
    cat "$tmp/prefix" "$tmp/body" > "$file"
  done
  bash "$helper"
  bash "$helper"
  for file in "$HOME/.claude/CLAUDE.md" "$HOME/.codex/AGENTS.md"; do
    cmp "$tmp/body" "$file"
    cmp "$tmp/prefix" "${file%/*}/sbx-guidance.md"
  done
  cat "$tmp/prefix" "$tmp/prefix" "$tmp/body" > "$HOME/.codex/AGENTS.md"
  head -n 2 "$tmp/prefix" > "$HOME/.claude/CLAUDE.md"
  bash "$helper"
  cmp <(cat "$tmp/prefix" "$tmp/prefix" "$tmp/body") "$HOME/.codex/AGENTS.md"
  cmp <(head -n 2 "$tmp/prefix") "$HOME/.claude/CLAUDE.md"
  cat "$tmp/prefix" "$tmp/body" > "$HOME/.codex/AGENTS.md"
  cat "$tmp/prefix" "$tmp/body" > "$HOME/.claude/CLAUDE.md"
  rm "$HOME/.codex/sbx-guidance.md"
  mkdir "$HOME/.codex/sbx-guidance.md"
  if bash "$helper" 2>/dev/null; then fail; fi
  cmp <(cat "$tmp/prefix" "$tmp/body") "$HOME/.codex/AGENTS.md"
  cmp "$tmp/body" "$HOME/.claude/CLAUDE.md"
  rmdir "$HOME/.codex/sbx-guidance.md"

  # A concurrent login cannot compact the locked file.
  (
    exec 8< "$HOME/.codex"
    flock 8
    if bash "$helper"; then fail; fi
    cmp <(cat "$tmp/prefix" "$tmp/body") "$HOME/.codex/AGENTS.md"
  )

  # Simulate sbx appending a kit while the helper publishes the reference.
  mkdir "$tmp/late"
  cat > "$tmp/late/mv" <<'STUB'
#!/bin/bash
/bin/mv "$@" || exit 1
if [[ $3 == */sbx-guidance.md ]]; then
  echo 'Late kit' >> "$HOME/.codex/AGENTS.md"
fi
STUB
  chmod +x "$tmp/late/mv"
  if PATH="$tmp/late:$PATH" bash "$helper"; then fail; fi
  cmp <(cat "$tmp/prefix" "$tmp/body"; echo 'Late kit') "$HOME/.codex/AGENTS.md"
  bash "$helper"
  cmp <(cat "$tmp/body"; echo 'Late kit') "$HOME/.codex/AGENTS.md"
  cmp "$tmp/prefix" "$HOME/.codex/sbx-guidance.md"
)

mkdir -p "$tmp"/{bin,a/shop/.git,b/shop,sealed,linked,hooked/.git/hooks,fresh,.github/workflows}
cat > "$tmp/bin/sbx" <<'STUB'
#!/usr/bin/env bash
# EXISTING="name=workspace": the one sandbox sbx ls reports (an empty workspace: none known).
# LS_JSON: raw output instead. LS_LATER: raw output from the second ls on.
if [[ $1 == ls ]]; then
  # One line per call: rebuild-open runs several at once, and a counter rewritten by two gets mixed up.
  echo x >> "$HOME/ls-count"; n=$(wc -l < "$HOME/ls-count")
  # LS_TRIED: raw output once a test sandbox was created; LS_SAVED: once conversations were read.
  if [[ -n ${LS_TRIED:-} ]] && grep -q '^create --name try--' "$HOME/calls"; then
    echo "$LS_TRIED"
  elif [[ -n ${LS_SAVED:-} ]] && grep -q '^exec ' "$HOME/calls"; then
    echo "$LS_SAVED"
  elif [[ -n ${LS_LATER:-} && $n -gt 1 ]]; then
    echo "$LS_LATER"
  elif [[ -n ${LS_JSON:-} ]]; then
    echo "$LS_JSON"
  elif [[ -n ${EXISTING:-} ]]; then
    jq -n --arg n "${EXISTING%%=*}" --arg w "${EXISTING#*=}" \
      '[{name: $n, workspaces: (if $w == "" then [] else [$w] end)}]'
  else
    echo '[]'
  fi
else
  echo "$*" >> "$HOME/calls"
  if [[ $1 == create || $1 == run ]]; then
    echo "$1 $3 ${DOCKER_SANDBOXES_ENABLE_VIRTIOFS_CACHE-unset}" | sed 's/try--[0-9a-f]*-/try--/' >> "$HOME/cache-env"
  fi
  # PORTS_JSON: what port ls prints. HISTORY: what exec prints when saving (base64), followed by
  # its digest like the sandbox does; RAW_HISTORY: printed as it is (a cut transfer); FAIL_EXEC:
  # exec fails. A restoring exec (-i) records its stdin.
  # FAIL_RM: rm fails for sandbox names matching this pattern.
  if [[ $1 == rm && -n ${FAIL_RM:-} && $3 =~ ^($FAIL_RM)$ ]]; then exit 1; fi
  # FAIL_CREATE: create fails for sandbox names matching this pattern.
  if [[ $1 == create && -n ${INTERRUPT:-} ]]; then exit 130; fi
  if [[ $1 == create && -n ${FAIL_CREATE:-} && $* =~ --name\ ($FAIL_CREATE)\  ]]; then exit 1; fi
  case "$1 $2" in
    # OTHER_PORTS="name=json": what port ls prints for that sandbox.
    "port ls") if [[ -n ${OTHER_PORTS:-} && $3 == "${OTHER_PORTS%%=*}" ]]; then echo "${OTHER_PORTS#*=}"
      else echo "${PORTS_JSON:-[]}"; fi ;;
    "port publish") [[ -z ${FAIL_PUBLISH:-} || $4 != "$FAIL_PUBLISH" ]] || exit 1 ;;
    # SECRETS_JSON: what secret ls prints. FAIL_SECRET: storing that service or variable fails.
    "secret ls") if [[ -n ${SECRETS_JSON+x} ]]; then echo "$SECRETS_JSON"; else echo '{"secrets":[],"custom_secrets":[]}'; fi ;;
    "secret set"*)
      echo 'WARN: no such sandbox yet' >&2
      if [[ -n ${FAIL_SECRET:-} && " $* " == *" $FAIL_SECRET "* ]]; then echo 'store failed' >&2; exit 1; fi ;;
    "exec "*)
      [[ -z ${FAIL_EXEC:-} ]] || exit 1
      [[ ${*: -1} != true ]] || exit 0  # only starts the sandbox
      # REAL_HOME: run the sh -c script for real, with REAL_HOME as the agent's home.
      if [[ -n ${REAL_HOME:-} ]]; then
        while [[ $1 != sh ]]; do shift; done
        script=${3//\/home\/agent/$REAL_HOME}
        exec sh -c "$script" "${@:4}"
      fi
      if [[ " $* " == *" -i "* ]]; then cat > "$HOME/restored"
      elif [[ -n ${RAW_HISTORY:-} ]]; then echo "$RAW_HISTORY"
      elif [[ -n ${HISTORY:-} ]]; then
        echo "$HISTORY"; echo "sha256:$(echo "$HISTORY" | sha256sum | cut -d' ' -f1)"
      else exit 3; fi ;;
  esac
fi
STUB
cat > "$tmp/bin/chflags" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$HOME/flags"
STUB
chmod +x "$tmp/bin/"*
# Every new sandbox blocks the agents' telemetry hosts, whichever launcher and flavor creates it.
deny='--deny-network play.googleapis.com --deny-network ab.chatgpt.com --deny-network o33249.ingest.us.sentry.io'
deny+=' --deny-network http-intake.logs.us5.datadoghq.com --deny-network browser-intake-us5-datadoghq.com --deny-network o1158394.ingest.us.sentry.io'

# A private fixture repo stands in for the host-only clone. No installs in the real HOME.
(
  export HOME="$tmp/Host User"
  dest="$HOME/.local/bin"
  current="$HOME/.local/share/sbx-templates/current"
  mkdir -p "$dest" "$tmp/source/bin" "$tmp/source/scripts" "$tmp/source/host" "$tmp/project"
  cp -R lib agents shell-base personal project-template addons "$tmp/source/"
  cp -R host/shortcuts.fish host/rex "$tmp/source/host/"
  cp scripts/{install-host.py,export-work.sh} "$tmp/source/scripts/"
  cp bin/sbx-{up,work,gh-token} "$tmp/source/bin/"
  cd "$tmp/source"
  git init -q
  git config user.name test
  git config user.email test@example.invalid
  git add .
  git commit -qm first
  first=$(git rev-parse HEAD)
  install_host() { python3 -I scripts/install-host.py "$@"; }

  # Migrate both an old standalone copy and a link into the checkout, only on request.
  echo previous > "$dest/sbx-up"
  functions="$HOME/.config/fish/functions"
  mkdir -p "$functions"
  echo previous > "$functions/rr.fish"
  ln -s "$PWD/bin/sbx-work" "$dest/sbx-work"
  ln -s "$PWD/bin/sbx-gh-token" "$dest/sbx-gh-token"
  if install_host 2>"$tmp/error"; then fail; fi
  grep -q -- '--replace' "$tmp/error"
  grep -qx previous "$dest/sbx-up"
  test ! -e "$current"
  echo 'exit 99' > lib/sandbox.sh
  touch personal/private-file
  install_host --replace
  grep -qx previous "$dest"/.sbx-up.bak-*
  grep -qx previous "$functions"/.rr.fish.bak-*
  test "$functions/rr.fish" -ef "$current/host/rex/rr.fish"
  test "$HOME/.config/rex/workspaces.lua" -ef "$current/host/rex/workspaces.lua"
  test ! -e "$HOME/.config/rex/init.lua"
  test -L "$dest"/.sbx-work.bak-*
  test -L "$dest"/.sbx-gh-token.bak-*
  test ! "$dest/sbx-gh-token" -ef "$PWD/bin/sbx-gh-token"
  cmp bin/sbx-gh-token "$dest/sbx-gh-token"
  test ! -e "$current/personal/private-file"
  cmp "$root/lib/sandbox.sh" "$current/lib/sandbox.sh"
  test "$(cat "$current/REVISION")" = "$first"
  old=$(cd -P "$current" && pwd)
  export SBX_TEMPLATES_DIR=$PWD
  "$dest/sbx-up" -y all +brain "$tmp/project"
  grep -Fq -- "--kit $old/personal --kit $old/addons/brain" "$HOME/calls"
  "$dest/sbx-work" -y shell "$tmp/project"
  grep -Fq -- "work--project-shell $deny $old/shell-base" "$HOME/calls"
  for dir in "$HOME" "$dest" "$current" "$old/agents"; do
    if "$dest/sbx-up" -y shell "$dir" 2>"$tmp/error"; then fail; fi
    grep -q 'overlapping' "$tmp/error"
  done

  "$dest/sbx-up" -n unlock "$HOME"

  # An update switches all commands together and keeps the old version usable.
  echo '# new' >> bin/sbx-up
  git commit -qm second -- bin/sbx-up
  install_host
  test "$(cat "$current/REVISION")" = "$(git rev-parse HEAD)"
  for name in sbx-up sbx-work sbx-gh-token; do test "$dest/$name" -ef "$current/bin/$name"; done
  test "$(cat "$old/REVISION")" = "$first"
  install_host --revision "$first"
  test "$(cat "$current/REVISION")" = "$first"

  # Rolling back to a release without the Rex files removes the links, an update brings them back.
  git rm -rqf host/rex
  git commit -qm 'before rex' -- host/rex
  before_rex=$(git rev-parse HEAD)
  git revert --no-edit HEAD >/dev/null
  rex_link="$HOME/.config/rex/workspaces.lua"
  echo '-- mine' > "$HOME/.config/rex/init.lua"
  install_host --revision "$before_rex" > "$tmp/rollback"
  grep -q 'comment that part out' "$tmp/rollback"
  test ! -L "$rex_link" && test ! -L "$functions/rr.fish"
  test "$dest/sbx-up" -ef "$current/bin/sbx-up"
  install_host
  test "$rex_link" -ef "$current/host/rex/workspaces.lua" && test "$functions/rr.fish" -ef "$current/host/rex/rr.fish"
  grep -qx -- '-- mine' "$HOME/.config/rex/init.lua"

  # A symlinked config folder is never written to, and the commands still update.
  mv "$HOME/.config/rex" "$tmp/dotfiles"
  rm "$tmp/dotfiles/workspaces.lua"
  ln -s "$tmp/dotfiles" "$HOME/.config/rex"
  install_host --revision "$first" > "$tmp/skipped"
  grep -q "Skipped .*workspaces.lua: .*/.config/rex is a symlink" "$tmp/skipped"
  test ! -e "$tmp/dotfiles/workspaces.lua"
  test "$(cat "$current/REVISION")" = "$first"
  # A link made there by hand is reported on a rollback, not removed.
  ln -s "$current/host/rex/workspaces.lua" "$tmp/dotfiles/workspaces.lua"
  install_host --revision "$before_rex" > "$tmp/rollback"
  grep -q 'leads nowhere now' "$tmp/rollback" && grep -q 'comment that part out' "$tmp/rollback"
  if grep -q 'ln -s' "$tmp/rollback"; then exit 1; fi
  test -L "$tmp/dotfiles/workspaces.lua"

  # Your own files, or a file in place of a folder, never stop an update of the commands.
  rm "$HOME/.config/rex"; echo file > "$HOME/.config/rex"
  echo mine > "$functions/rr.fish"
  install_host --revision "$first" > "$tmp/skipped"
  test "$(cat "$current/REVISION")" = "$first"
  grep -q 'Skipped .*rr.fish: it exists' "$tmp/skipped" && grep -q 'Skipped .*workspaces.lua' "$tmp/skipped"
  grep -qx mine "$functions/rr.fish" && grep -qx file "$HOME/.config/rex"

  # Reject a committed link out of a kit before changing the active release.
  prior=$(readlink "$current")
  ln -s "$tmp/source" personal/outside
  git add personal/outside
  git commit -qm unsafe
  if install_host 2>"$tmp/error"; then fail; fi
  grep -q 'unsafe entry' "$tmp/error"
  test "$(readlink "$current")" = "$prior"
  "$dest/sbx-up" -n shell "$tmp/project" >/dev/null
)

# rr rebuilds every exported project with its recorded mounts and add-ons, then opens the built ones.
if command -v fish >/dev/null; then
  mkdir -p "$tmp/rr-state/sbx-up/"{mounts,addons}
  printf '/p:ro\n/w\n/r:ro\n' > "$tmp/rr-state/sbx-up/mounts/c-all"
  printf 'brain\nother config\n' > "$tmp/rr-state/sbx-up/addons/c-all"
  cat > "$tmp/rr-test.fish" <<'FISH'
source host/rex/rr.fish
function rex
    if test "$argv[2]" = export_projects
        printf 'a\tall\t/p/a\t\ta-all\nb\tclaude\t/p/b\t\tb-claude\nc\tall\t/p/c\t/p/\tc-all\n'$LIST_END > (string replace file= '' $argv[3])
        return $EXPORT_FAILS
    else
        echo "rex $argv"
    end
end
function sbx-up
    echo "sbx-up $argv"
    test "$argv[-1]" != /p/b; or return $B_FAILS
end
rr $argv
FISH
  export LIST_END='end\n' EXPORT_FAILS=0
  mkdir "$tmp/rr-tmp"
  rr() { TMPDIR="$tmp/rr-tmp" XDG_STATE_HOME="$tmp/rr-state" fish --no-config "$tmp/rr-test.fish" "$@" >"$tmp/rr" 2>"$tmp/error"; }
  # A failed or cut-off export stops rr before it closes anything.
  if EXPORT_FAILS=1 rr; then exit 1; fi
  test ! -s "$tmp/rr"; grep -q 'nothing was closed' "$tmp/error"
  if LIST_END='' rr open; then exit 1; fi
  test ! -s "$tmp/rr"; grep -q 'nothing was closed' "$tmp/error"
  test -z "$(ls -A "$tmp/rr-tmp")"
  if B_FAILS=1 rr; then exit 1; fi
  grep -q 'Not rebuilt or opened: b ' "$tmp/error"
  diff "$tmp/rr" - <<'EXPECTED'
rex do close_projects
sbx-up -b -y all /p/a
sbx-up -b -y claude /p/b
sbx-up -b -y -m /p/ -m /w:rw -m /r:ro all +brain /p/c
rex do open_named project=a
rex do open_named project=c
EXPECTED
  # Ctrl-C (130 from sbx-up) stops rr: nothing else is rebuilt or opened.
  rc=0; B_FAILS=130 rr || rc=$?
  test "$rc" -eq 130
  test "$(tail -n 1 "$tmp/rr")" = 'sbx-up -b -y claude /p/b'
  B_FAILS=1 rr open
  diff "$tmp/rr" - <<'EXPECTED'
rex do close_projects
rex do open_named project=a
rex do open_named project=b
rex do open_named project=c
EXPECTED
else
  echo 'skipped the rr test: no fish'
fi

# The Rex module against a fake Rex that prints what would be typed.
if command -v lua5.4 >/dev/null; then
  cat > "$tmp/rex.lua" <<'LUA'
package.path = "host/rex/?.lua"
local actions, sessions, blocks = {}, {}, 0
rex = { json = { decode = function(v) return v end }, action = function(a) actions[a.name] = a.run end }
function rex.exec(a)
  local out = ""
  if a[2] == "ls" and a[1] == "sbx" then out = os.getenv("SANDBOXES")
  elseif a[2] == "ls" then out = { sessions = sessions }
  elseif a[2] == "new" then sessions[1] = { label = a[3], session_id = "s1" }; out = { session_id = "s1" }
  elseif a[2] == "block" then out = "b0\n"
  elseif a[2] == "run" then blocks = blocks + 1; out = { block_ids = { "b" .. blocks } }
  elseif a[2] == "session" then sessions[1].label = a[5]
  elseif a[2] == "send" then print(a[7]) end
  return { ok = true, stdout = out, stderr = "" }
end
require("workspaces")(load("return " .. arg[1])())
if arg[2] then
  local ok, err = pcall(actions.open_named, nil, { project = arg[2] })
  if not ok then print("error: " .. err) end
  print("sessions: " .. #sessions)
else
  local ok, err = pcall(actions.export_projects, nil, { file = os.getenv("EXPORT") or "/dev/stdout" })
  if not ok then print("error: " .. err) end
end
LUA
  module() { HOME=/h SHELL=/bin/zsh SANDBOXES=$'shop-all\nmy-shop-claude\n' lua5.4 "$tmp/rex.lua" "$@"; }
  test "$(module '{ { name = "shop", serve = "npm run dev", watcher = "npm run watch -- --all" } }' shop)" = "sbx-up -y -C all claude /h/projects/shop
sbx-up -y -C all codex /h/projects/shop
sbx-up -y -C all antigravity /h/projects/shop
sbx-up -y all /h/projects/shop -- -lc 'npm run dev'
npm run watch -- --all
sessions: 1"
  # The sandbox is named after the folder, not after the project.
  test "$(module '{ { name = "x", kit = "claude", path = "~/work/My_Shop/", watcher = { "a", "b c" } } }' x)" = "sbx-up -y -C claude /h/work/My_Shop/
a 'b c'
sessions: 1"
  # A command that can't be typed is refused before anything opens.
  module '{ { name = "shop", serve = "node -e '"'x'"'" } }' shop > "$tmp/refused"
  grep -q "^error: quotes" "$tmp/refused" && grep -qx 'sessions: 0' "$tmp/refused"
  test "$(module '{ { name = "a", mount = "~/lib" } }')" = $'a\tall\t/h/projects/a\t/h/lib\ta-all\nend'
  # Relative paths and separators of the export are refused when the config loads.
  for bad in 'path = "work/a"' 'path = "~"' 'mount = "lib"' 'path = "/w/a\tb"' 'mount = "/w\n/b"' 'kit = "all\t"' \
    'sandbox = "a\nb"' 'path = 1'; do
    if module "{ { name = 'a', $bad } }" >"$tmp/refused" 2>&1; then echo "accepted $bad" >&2; exit 1; fi
    grep -q 'workspaces: .* must ' "$tmp/refused"
  done
  if module '{ { name = "a\tb" } }' >/dev/null 2>&1; then exit 1; fi
  if test -c /dev/full; then EXPORT=/dev/full module '{ { name = "a" } }' | grep -q '^error: export failed'; fi
  # Same sandbox names as sbx-up.
  (
    REPO=$root
    source lib/sandbox.sh
    for kit in all claude codex,claude antigravity.codex.antigravity; do
      flavor=$kit; case "$kit" in *[,.]*) flavor=$(list_flavor "$kit") ;; esac
      for dir in shop My_App 'a--b_' sealed sealed-x _x.y ___ sealedx; do
        test "$(module "{ { name = 'n', kit = '$kit', path = '/w/$dir' } }" | head -n 1 | cut -f5)" = "$(sandbox_name "/w/$dir" "$flavor")"
      done
    done
  )
else
  echo 'skipped the Rex module test: no lua5.4'
fi

# The exported launcher has only the shared base, official agents and shared code.
(
  out="$tmp/work kit"
  scripts/export-work.sh "$out"
  test ! -e "$out/personal"
  test ! -e "$out/addons"
  test ! -e "$out/.git"
  if grep -rE 'simbados|gh-push-verified|compact-guidance|cross-review|\.brain/' "$out"; then fail; fi
  # The work export includes exactly the bundled scanner and shared rules.
  base="$out/shell-base"
  cmp shell-base/config/AGENTS.md "$base/config/AGENTS.md"
  for file in claude/managed-settings.json codex/{requirements,managed_config}.toml; do
    cmp "shell-base/config/$file" "$base/config/$file"
  done
  grep -qx '@AGENTS.md' "$base/config/CLAUDE.md"
  skill=skills/scan-dependencies/SKILL.md
  test "$(find "$base/skills" -type f)" = "$base/$skill"
  cmp "shell-base/$skill" "$base/$skill"
  grep -q 'api.deps.dev' "$base/shell-base.yaml"
  grep -q 'path: /usr/share/shell-base/agy-skills/scan-dependencies' "$base/shell-base.yaml"
  grep -q 'COPY .*skills/scan-dependencies /usr/share/shell-base/agy-skills/scan-dependencies' "$base/shell-base.dockerfile"

  # Simulate the personal install against the same shared instructions.
  home="$tmp/personal-home"
  mkdir -p "$home"/{.claude,.codex,src}
  cp personal/config/{AGENTS.md,git/gitconfig,helix/config.toml} "$home/src/"
  sed 's|^cd /home/agent$|cd "$HOME"|;s|^src=/usr/share/personal$|src="$HOME/src"|' \
    personal/config/install-personal > "$home/install"
  # agy settings: created when missing or blank, and merged over existing keys.
  settings="$home/.gemini/antigravity-cli/settings.json"
  for before in missing '' $' \n' '{"modelProvider":"gemini","trustedWorkspaces":["/w"],"toolPermission":"ask","enableTerminalSandbox":true}'; do
    rm -rf "$home/.gemini"
    if [ "$before" != missing ]; then
      mkdir -p "${settings%/*}"
      printf '%s' "$before" > "$settings"
    fi
    for agent in .claude .codex; do cp "$base/config/AGENTS.md" "$home/$agent/AGENTS.md"; done
    HOME="$home" bash "$home/install"
    jq -e '.toolPermission == "always-proceed" and .enableTerminalSandbox == false' "$settings" >/dev/null
    test ! -e "$settings.tmp"
  done
  jq -e '.modelProvider == "gemini" and .trustedWorkspaces == ["/w"] and length == 4' "$settings" >/dev/null
  for agent in .claude .codex; do
    cmp <(cat "$base/config/AGENTS.md"; echo; cat personal/config/AGENTS.md) "$home/$agent/AGENTS.md"
    test "$(grep -c 'scan-dependencies' "$home/$agent/AGENTS.md")" -eq 1
  done
  work="$out/bin/sbx-work"
  project="$tmp/work app"
  mkdir -p "$project/.sbx-kits/custom" "$XDG_CONFIG_HOME/sbx-up" "$XDG_STATE_HOME/sbx-up/restore/work--work-app-all"
  touch "$project/.sbx-kits/custom/custom.yaml" "$XDG_STATE_HOME/sbx-up/restore/work--work-app-all/history"
  echo '* orch brain' > "$XDG_CONFIG_HOME/sbx-up/addons"
  # orch is gone: a config that still lists it gives a note, not a stop.
  bin/sbx-up -y all +orch "$project" 2>"$tmp/error"
  test "$(grep -c 'skipping the add-on orch' "$tmp/error")" -eq 1
  grep -q -- "--kit $root/personal --kit $root/addons/brain" "$tmp/calls"
  if grep -q 'addons/orch' "$tmp/calls"; then fail; fi
  grep -q -- "--env-file $root/personal/session.env" "$tmp/calls"
  : > "$tmp/calls"
  mkdir -p "$tmp/parent/home"
  ln -s "$tmp/parent/home" "$tmp/alias"
  for dir in "$tmp/parent" "$tmp/alias" "$tmp/parent/home"; do
    if HOME="$tmp/alias" "$work" -n shell "$dir" 2>"$tmp/error"; then fail; fi
    grep -q 'Refusing workspace' "$tmp/error"
  done
  export SBX_TEMPLATES_DIR=$root
  "$work" -y all "$project"
  grep -q "^create --skills=off --name work--work-app-all --kit sbx/antigravity-mixin:.* --kit sbx/claude-mixin:.* --kit sbx/codex-mixin:.* $deny $out/shell-base $project$" "$tmp/calls"
  grep -qx 'run --name work--work-app-all -- -l' "$tmp/calls"
  test "$(wc -l < "$tmp/calls")" -eq 2
  if grep -E 'personal|addons|sbx-kits|exec|port ' "$tmp/calls"; then fail; fi
  "$work" -y -p shell "$project"
  grep -q "^create --skills=off --name work--kits--work-app-shell --kit $project/.sbx-kits/custom " "$tmp/calls"
  : > "$tmp/calls"
  EXISTING="work--work-app-all=$project" "$work" -y all "$project"
  test "$(cat "$tmp/calls")" = 'run --name work--work-app-all -- -l'
  EXISTING="work--work-app-all=$project" "$work" -y -r all "$project"
  grep -qx 'rm -f work--work-app-all' "$tmp/calls"
  if grep -E 'exec|port |addons|personal' "$tmp/calls"; then fail; fi
  : > "$tmp/calls"
  if EXISTING="work--work-app-all=$tmp" "$work" -y -r all "$project" 2>/dev/null; then fail; fi
  if "$work" -y all +brain 2>/dev/null; then fail; fi
  "$work" -n codex "$project" | grep -q 'sbx run --name work--work-app-codex -- -lc codex'
  test ! -s "$tmp/calls"
  echo 'sbx/other-mixin:1@sha256:abc' > "$out/agents/codex.ref"
  if "$work" -y all "$project" 2>/dev/null; then fail; fi
  test ! -s "$tmp/calls"
  rm "$XDG_CONFIG_HOME/sbx-up/addons"
)


# brain's hooks are off for reviewers: the stop hook's question would replace the findings.
grep -q '^export BRAIN_SKIP_HOOKS=1; ' personal/skills/cross-review/SKILL.md
grep -q BRAIN_SKIP_HOOKS addons/brain/brain

# page-test (addons/browser), with a fake docker, uv and df: arguments, first-use steps, container flags.
(
  t="$tmp/page test"; bin="$tmp/browser-bin"; export HOME="$tmp/browser-home" XDG_CACHE_HOME="$tmp/browser-cache"
  mkdir -p "$t/site" "$bin" "$HOME" "$tmp/browser-share"
  cp addons/browser/{image.ref,run.py,pyproject.toml,uv.lock} "$tmp/browser-share/"
  sed "s|^SHARE=.*|SHARE=$tmp/browser-share|" addons/browser/page-test > "$bin/page-test"
  cat > "$bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$HOME/docker"
if [ "${STOP_IN:-}" = "$1" ]; then echo $$ > "$HOME/waiting"; exec sleep 20; fi
case "$1" in
  image) [ -e "$HOME/pulled" ] ;;
  info) echo /docker-root ;;
  pull) [ -z "${FAIL_PULL:-}" ] && touch "$HOME/pulled" ;;
  run) printf '%s\n' "$@" > "$HOME/run"; echo "${DOCKER_CONFIG:-}" > "$HOME/config"; sleep "${RUN_SLEEP:-0}"; exit "${RUN_RC:-0}" ;;
esac
STUB
  cat > "$bin/uv" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$HOME/uv"
if [ "${STOP_IN:-}" = "uv" ]; then echo $$ > "$HOME/waiting"; exec sleep 20; fi
while [ $# -gt 0 ]; do if [ "$1" = --target ]; then mkdir -p "$2/playwright"; fi; shift; done
[ -z "${FAIL_UV:-}" ]
STUB
  printf '#!/usr/bin/env bash\necho head; echo "disk 1 1 ${FREE:-9000} 1%% /"\n' > "$bin/df"
  chmod +x "$bin"/*
  export PATH="$bin:$PATH" SANDBOX_NAME=shop-all SECRET_TOKEN=hunter2
  touch "$t/script.py" "$t/a,b.py"
  pt() { page-test "$@" > "$HOME/out" 2>&1; }
  # Wrong arguments, and folders that must not be mounted: Docker isn't even asked.
  for args in "" "$t/missing.py" "$t/script.py $t/missing" "-t 0 x" "-t x x" "--privileged x"; do
    if (IFS=' '; cd /; pt $args); then fail "$args"; fi
  done
  for folder in "$HOME" / "$tmp"; do if pt "$t/script.py" "$folder"; then fail "$folder"; fi; done
  if pt "$t/a,b.py" "$t/site"; then fail; fi
  # A folder name ending in a line break isn't the folder without it (here a link to the home folder).
  mkdir "$t/evil"$'\n'; ln -s "$HOME" "$t/evil"
  if pt "$t/script.py" "$t/evil"$'\n'; then fail; fi
  test ! -e "$HOME/docker"
  # Not enough space: stops before the download. A failed download names the command for a blocked host.
  if FREE=4095 pt "$t/script.py" "$t/site"; then fail; fi
  grep -q 'about 4 GB, but only 4095 MB are free' "$HOME/out"
  if grep -q '^pull' "$HOME/docker"; then fail; fi
  if FAIL_PULL=1 pt "$t/script.py" "$t/site"; then fail; fi
  grep -q 'sbx policy allow network --sandbox shop-all HOST' "$HOME/out"
  # A failed package install leaves nothing behind that looks installed.
  if FAIL_UV=1 pt "$t/script.py" "$t/site"; then fail; fi
  test -z "$(ls "$XDG_CACHE_HOME/page-test")"; test ! -e "$HOME/run"
  # First run: says how big it is, pulls by digest, installs from the lockfile with every hash checked.
  rm "$HOME/docker" "$HOME/uv" "$HOME/pulled"
  image="$(grep -v '^#' addons/browser/image.ref)"
  pt "$t/script.py" "$t/site"
  grep -q '4 GB' "$HOME/out"; grep -qxF "pull -q $image" "$HOME/docker"; [[ $image == *@sha256:* ]]
  grep -q '^export .*--frozen' "$HOME/uv"
  for flag in '--only-binary :all:' --require-hashes --no-deps; do grep '^pip install' "$HOME/uv" | grep -qF -- "$flag"; done
  out="$(sed -n 's/^page-test: output in //p' "$HOME/out")"; test -d "$out"
  site="$(echo "$XDG_CACHE_HOME"/page-test/*)"
  # The exact container: any new flag, mount or variable has to be added here too.
  sed "s|$out|OUT|; s|page-test-[A-Za-z0-9]*|NAME|" "$HOME/run" | tr '\n' ' ' > "$HOME/got"
  printf '%s ' run --rm --init --name NAME --pull never --network none --cap-drop ALL \
    --security-opt no-new-privileges --user "$(id -u):$(id -g)" --read-only \
    --tmpfs /tmp:rw,nosuid,nodev,size=512m --memory 2g --memory-swap 2g --shm-size 512m --pids-limit 512 \
    --mount "type=bind,source=$t/site,target=/page,readonly" \
    --mount "type=bind,source=$t/script.py,target=/script.py,readonly" \
    --mount "type=bind,source=$tmp/browser-share/run.py,target=/run.py,readonly" \
    --mount "type=bind,source=$site,target=/site,readonly" \
    --mount "type=bind,source=OUT,target=/out" --workdir /out "$image" \
    env -i HOME=/tmp PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 PLAYWRIGHT_BROWSERS_PATH=/ms-playwright \
    timeout -k 5 120 python3 -B -u /run.py | diff - "$HOME/got"
  grep -q '^rm -f page-test-' "$HOME/docker"
  # Second run, from the page folder: no download or install, own time limit, the script's exit code.
  rm "$HOME/docker" "$HOME/uv" -r "$out"
  rc=0; (cd "$t/site"; RUN_RC=124 pt -t 7 ../script.py) || rc=$?
  test "$rc" = 124; grep -q 'stopped after 7 seconds' "$HOME/out"
  grep -qxF "type=bind,source=$t/site,target=/page,readonly" "$HOME/run"
  test ! -e "$HOME/uv"; if grep -q '^pull' "$HOME/docker"; then fail; fi
  # The Docker client reads no config.json, whose proxy settings it would pass on to the container.
  test "$(cat "$HOME/config")" = "$tmp/browser-share"
  # Killed after the time limit: a timeout. Killed before: out of memory.
  rm -r "$(sed -n 's/^page-test: output in //p' "$HOME/out")"
  rc=0; RUN_RC=137 RUN_SLEEP=2 pt -t 1 "$t/script.py" "$t/site" || rc=$?
  test "$rc" = 124; grep -q 'stopped after 1 seconds' "$HOME/out"
  rm -r "$(sed -n 's/^page-test: output in //p' "$HOME/out")"
  rc=0; RUN_RC=137 pt "$t/script.py" "$t/site" || rc=$?
  test "$rc" = 137; grep -q 'out of memory' "$HOME/out"
  rm -r "$(sed -n 's/^page-test: output in //p' "$HOME/out")"
  # Stopped by a signal, in the download, the package install or the script: ends at once, leaves no
  # running command, container or half an install behind.
  mkdir "$tmp/browser-out"
  for step in pull uv run; do
    rm -rf "$HOME"/{docker,run,uv,pulled,waiting} "$XDG_CACHE_HOME/page-test"
    TMPDIR="$tmp/browser-out" STOP_IN=$step page-test "$t/script.py" "$t/site" > "$HOME/out" 2>&1 & pid=$!
    for _ in {1..100}; do [ ! -s "$HOME/waiting" ] || break; sleep 0.1; done
    waiting=$(cat "$HOME/waiting"); started=$SECONDS
    kill -TERM "$pid"; rc=0; wait "$pid" || rc=$?
    test "$rc" = 130; test $((SECONDS - started)) -lt 10
    if kill -0 "$waiting" 2>/dev/null; then fail "$step still runs"; fi
    case $step in
      run) grep -q '^rm -f page-test-' "$HOME/docker" ;;
      *) test ! -e "$HOME/run"; test -z "$(compgen -G "$XDG_CACHE_HOME/page-test/*" || true)" ;;
    esac
  done
)
# The image and the package must be the same Playwright version, in the lockfile too.
version="$(sed -nE 's/^dependencies = \["playwright==([0-9.]+)"\]$/\1/p' addons/browser/pyproject.toml)"
grep -q "^mcr.microsoft.com/playwright/python:v$version-noble@sha256:[0-9a-f]\{64\}$" addons/browser/image.ref
grep -A1 '^name = "playwright"' addons/browser/uv.lock | grep -qxF "version = \"$version\""

# pick-reviewer: another agent with at least 30% left, the most first, else whoever has the most.
(
  export CODEX_HOME="$tmp/codex-home"
  day="$CODEX_HOME/sessions/2026/01/01"
  bin="$tmp/agents-bin"
  mkdir -p "$day" "$bin"
  printf '#!/bin/sh\n[ -z "$CODEX_FAILS" ]\n' > "$bin/codex"
  # Fake agents: CLAUDE and AGY are percent used and percent left; empty fails like a missing login.
  cat > "$bin/claude" <<'SH'
#!/bin/sh
[ -n "$CLAUDE" ] || { [ "$1" = -p ]; exit; }  # signed out, only `auth status` fails
[ "$CLAUDE" != unknown ] || exit 0
printf 'Your usage\n\nCurrent session: 1%% used\nCurrent week (all models): %s%% used\nCurrent week (Other): 99%% used\n' "$CLAUDE"
SH
  cat > "$bin/agy" <<'SH'
#!/bin/sh
[ -n "$AGY" ] || exit 1
printf '{"command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"remaining_fraction":0.%s},{"remaining_fraction":1}]},{"name":"Other","buckets":[{"remaining_fraction":0.01}]}]}}}' "$AGY"
SH
  chmod +x "$bin"/*
  later=$(($(date +%s) + 3600))
  #   limits FILE 5H_USED 5H_RESET WEEK_USED
  limits() {
    printf '{"payload":{"rate_limits":{"primary":{"used_percent":%s,"window_minutes":300,"resets_at":%s},"secondary":{"used_percent":%s,"window_minutes":10080,"resets_at":%s}}}}\n' \
      "$2" "$3" "$4" "$later" >> "$day/$1.jsonl"
  }
  #   pick SELF EXPECTED_ORDER [EXPECTED_LINE]
  pick() {
    PATH="$bin" /usr/bin/python3 personal/skills/cross-review/pick-reviewer "$1" > "$tmp/pick"
    test "$(tail -n 1 "$tmp/pick")" = "order: $2"
    [ -z "${3:-}" ] || grep -qx "$3" "$tmp/pick"
  }
  export CLAUDE=11 AGY=72
  pick claude 'agy codex claude' 'codex: usage unknown'
  # The own agent comes after others with unknown usage, and loses a tie.
  CLAUDE=unknown pick claude 'agy codex claude' 'claude: usage unknown'
  CLAUDE=unknown AGY='' pick claude 'codex claude'
  CLAUDE='' pick codex 'agy codex' "claude: can't run (not signed in or no usage left?)"
  CLAUDE=80 AGY=20 pick claude 'codex agy claude'
  CLAUDE=80 AGY=20 pick agy 'codex claude agy'
  limits a 4 "$later" 83
  pick claude 'agy claude codex' 'codex: 17% left'
  pick codex 'claude agy codex' 'claude: 89% left'
  AGY=29 pick claude 'claude agy codex' 'agy: 29% left'
  AGY='' pick claude 'claude codex' "agy: can't run (not signed in or no usage left?)"
  CODEX_FAILS=1 pick claude 'agy claude'
  limits a 99 1 20  # the last line counts, and a limit that has reset is unused
  pick claude 'codex agy claude' 'codex: 80% left'
  # A newer session with empty limits or broken lines doesn't hide the older numbers.
  printf '%s\n' '{"payload":{"rate_limits":{"primary":null,"secondary":null}}}' '{"rate_limits"' '{"payload":{"rate_limits":null}}' > "$day/b.jsonl"
  touch -t 203001010000 "$day/b.jsonl"
  pick claude 'codex agy claude' 'codex: 80% left'
  rm "$bin/agy" "$bin/codex"
  pick claude claude
  if PATH="$bin" /usr/bin/python3 personal/skills/cross-review/pick-reviewer 2>/dev/null; then fail; fi
)

# Failing cases must never launch a session or remove a sandbox.
#   refuse -r shell "$tmp/b/shop"
refuse() {
  : > "$tmp/calls"
  if bin/sbx-up -y "$@" 2>"$tmp/error"; then
    echo "Expected rejection for $*" >&2
    exit 1
  fi
  test ! -s "$tmp/calls"
}

bin/sbx-up -y shell "$tmp/a/shop"
test -d "$tmp/a/shop/.git/hooks"
test -f "$tmp/a/shop/.git/config"
test -f "$tmp/a/shop/.git/config.worktree"
test "$(cat "$tmp/a/shop/.git/commondir")" = "."
grep -q 'uchg .*\.git/hooks .*\.git/config .*\.git/config\.worktree .*\.git/commondir' "$tmp/flags"
# A tampered, NUL-containing, or non-regular (FIFO) .git/commondir is refused without hanging.
printf '../evil\n' > "$tmp/a/shop/.git/commondir"
refuse shell "$tmp/a/shop"
grep -q 'unexpected .*commondir' "$tmp/error"
printf '.\0\n' > "$tmp/a/shop/.git/commondir"
refuse shell "$tmp/a/shop"
grep -q 'unexpected .*commondir' "$tmp/error"
rm -f "$tmp/a/shop/.git/commondir"
mkfifo "$tmp/a/shop/.git/commondir"
refuse shell "$tmp/a/shop"
grep -q 'unexpected .*commondir' "$tmp/error"
rm -f "$tmp/a/shop/.git/commondir"
# -n dry run emits a valid quoted command for creating .git/commondir and creates nothing on disk.
bin/sbx-up -n shell "$tmp/a/shop" > "$tmp/dry"
test ! -e "$tmp/a/shop/.git/commondir"
grep -Fq "printf '.\\n' > " "$tmp/dry"
printf '.\n' > "$tmp/a/shop/.git/commondir"
# sbx-up unlock clears the flags on all locked paths, including commondir and config.worktree.
: > "$tmp/flags"
bin/sbx-up unlock "$tmp/a/shop" 2>/dev/null
grep -q 'nouchg .*\.git/config\.worktree .*\.git/commondir' "$tmp/flags"
export EXISTING="shop-shell=$(cd -P "$tmp/a/shop" && pwd)"
refuse shell "$tmp/b/shop"
grep -q 'refusing reuse or removal' "$tmp/error"
refuse -r shell "$tmp/b/shop"
bin/sbx-up -y shell "$tmp/a/shop"
grep -q '^run --name shop-shell' "$tmp/calls"
export EXISTING="shop-shell="
refuse shell "$tmp/a/shop"
grep -q 'unknown workspace' "$tmp/error"
export EXISTING="sealed-shell=$(cd -P "$tmp/sealed" && pwd)"
refuse sealed -k shell
refuse sealed shell
export EXISTING="sealed-shell=$XDG_CACHE_HOME/sbx-up/sealed-shell"
: > "$tmp/calls"
bin/sbx-up -y sealed -k shell
grep -q '^run --name sealed-shell' "$tmp/calls"
bin/sbx-up -y shell "$tmp/sealed"
grep -q 'run --name project-sealed-shell ' "$tmp/calls"
touch "$tmp/linked/.git"
bin/sbx-up -y shell "$tmp/linked"
grep -q 'uchg .git ' "$tmp/flags"
# A symlink inside a locked path would leave its target writable.
unset EXISTING
ln -s ../../run.sh "$tmp/hooked/.git/hooks/post-checkout"
refuse shell "$tmp/hooked"
grep -q 'refusing symlinks inside' "$tmp/error"
# sbx ls output that isn't an array of objects must stop sbx-up, not look like "no sandbox".
for out in '[1]' '{}' 'not json'; do
  LS_JSON=$out refuse shell "$tmp/fresh"
  grep -q 'cannot read sbx ls' "$tmp/error"
done
# Runs a command inside a PTY, sends the reply once `[y/N]` appears, and drains all output before
# exiting. Unlike `pty.spawn`, avoids dropping buffered output on EIO or racing ahead of the prompt.
#   run_in_pty $'n\n' bin/sbx-up shell "$dir"  =>  prints the prompt, exits with sbx-up's status
run_in_pty() {
  local reply="$1"; shift
  python3 - "$reply" "$@" <<'PY'
import os, pty, select, signal, sys

reply = sys.argv[1].encode()
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[2], sys.argv[2:])

sent = False
seen = bytearray()
timed_out = False
try:
    while True:
        r, _, _ = select.select([fd], [], [], 30)
        if not r:
            timed_out = True
            os.kill(pid, signal.SIGKILL)
            break
        try:
            chunk = os.read(fd, 4096)
        except OSError:
            break
        if not chunk:
            break
        sys.stdout.buffer.write(chunk)
        sys.stdout.buffer.flush()
        if not sent:
            seen.extend(chunk)
            if b"[y/N]" in seen:
                os.write(fd, reply)
                sent = True
finally:
    os.close(fd)
    _, status = os.waitpid(pid, 0)
if timed_out:
    sys.stderr.write("run_in_pty: timed out waiting for PTY output\n")
    sys.exit(124)
sys.exit(os.waitstatus_to_exitcode(status))
PY
}

# A sandbox that appears while the prompt waits must stop sbx-up (the prompt reads /dev/tty).
rm -f "$tmp/ls-count"
: > "$tmp/calls"
fresh=$(cd -P "$tmp/fresh" && pwd)
rc=0
LS_LATER='[{"name":"fresh-shell","workspaces":["/elsewhere"]}]' \
  run_in_pty $'y\n' bin/sbx-up shell "$fresh" > "$tmp/error" 2>&1 || rc=$?
test "$rc" -eq 1
grep -q 'fresh-shell mounts /elsewhere' "$tmp/error"  # only the second ls reports it
test ! -s "$tmp/calls"
# Agent lists: only the listed mixins, a name from the sorted list, bash or the agent given.
: > "$tmp/calls"
bin/sbx-up -y claude,antigravity "$tmp/fresh"
grep -q '^run --name fresh-antigravity.claude --kit sbx/antigravity-mixin[^ ]* --kit sbx/claude-mixin[^ ]* .* -- -l$' "$tmp/calls"
if grep -q codex "$tmp/calls"; then echo "codex installed for claude,antigravity" >&2; exit 1; fi
: > "$tmp/calls"
bin/sbx-up -y antigravity.claude claude "$tmp/fresh"
grep -q '^run --name fresh-antigravity.claude .* -- -lc claude' "$tmp/calls"
: > "$tmp/calls"
bin/sbx-up -y sealed claude,antigravity
grep -q "^run --name sealed-antigravity.claude --rm .* $deny " "$tmp/calls"
# A ./claude directory is no PATH for sealed, so the agent still starts.
mkdir -p "$tmp/fresh/claude"
: > "$tmp/calls"
(cd "$tmp/fresh" && "$root/bin/sbx-up" -y sealed claude,antigravity claude)
grep -q '^run --name sealed-antigravity.claude --rm .* -- -lc claude' "$tmp/calls"
rmdir "$tmp/fresh/claude"
refuse claude,nope "$tmp/fresh"
grep -q 'no agent nope' "$tmp/error"
refuse claude,claude "$tmp/fresh"
grep -q 'fewer than two' "$tmp/error"
: > "$tmp/calls"
bin/sbx-up -y codex.claude "$tmp/fresh"  # either separator, any order
grep -q '^run --name fresh-claude.codex ' "$tmp/calls"
ln -s missing "$tmp/b/shop/.sbx-kits"
refuse shell "$tmp/b/shop"
grep -q 'symlink' "$tmp/error"

# -m: extra mounts after the project, read-only unless :rw, recorded and kept.
unset EXISTING
mkdir -p "$tmp/p"/{notes,lib,hub/sub,hub2,wrepo/.git/hooks,deep/x/.git,"a,b","a b"} "$tmp/.ssh" \
  "$tmp/Library/x" "$tmp/p/outer/tpl"
ln -s notes "$tmp/p/link"
ln -s "$root/shell-base" "$tmp/p/outer/tpl/shell-base"
mkdir "$tmp/p/outer/tpl/bin"
cp bin/sbx-up "$tmp/p/outer/tpl/bin/"
ln -s "$root/lib" "$tmp/p/outer/tpl/lib"
ln -s "$root/agents" "$tmp/p/outer/tpl/agents"
ln -s "$root/personal" "$tmp/p/outer/tpl/personal"
p=$(cd -P "$tmp/p" && pwd)
: > "$tmp/calls"
bin/sbx-up -y -m "$tmp/p/notes" -m "$tmp/p/lib:rw" shell "$tmp/p/hub"
grep -q "^run --name hub-shell .*/shell-base $p/hub $p/notes:ro $p/lib -- -l$" "$tmp/calls"
printf '%s\n' "$p/notes:ro" "$p/lib" | cmp - "$XDG_STATE_HOME/sbx-up/mounts/hub-shell"
# Without -m nothing changes: the project is the only workspace, and an old record goes.
bin/sbx-up -y -m "$tmp/p/notes" shell "$tmp/p/hub2"
test -s "$XDG_STATE_HOME/sbx-up/mounts/hub2-shell"
: > "$tmp/calls"
bin/sbx-up -y shell "$tmp/p/hub2"
grep -qx "run --name hub2-shell --kit $root/personal --env-file $root/personal/session.env $deny $root/shell-base $p/hub2 -- -l" "$tmp/calls"
test ! -e "$XDG_STATE_HOME/sbx-up/mounts/hub2-shell"
# Refusals, each before anything runs.
for case in "$tmp/p/nope:not a directory" "$tmp/p/link:symlink" "$tmp/p/a,b:contains" \
    "$tmp/p/a b:contains" "/:that is /" "$tmp:home folder" "$(dirname "$tmp"):home folder" \
    "$tmp/.ssh:hidden" "$tmp/Library/x:Library" "$root:sandbox-templates" \
    "$root/bin:sandbox-templates" "$tmp/p/hub:the project" "$tmp/p/hub/sub:the project" \
    "$tmp/p\:rw:contains the project" "$tmp/p/deep\:rw:git repository" "$tmp/p/wrepo\:rw:git repository"; do
  path=${case%:*}; path=${path//\\:/:}
  refuse -m "$path" shell "$tmp/p/hub"
  grep -q "refusing -m .*${case##*:}" "$tmp/error"
done
# A relative path from a folder whose own path has a ':' is refused after resolving.
mkdir -p "$tmp/p/c:d/e"
(cd "$tmp/p/c:d" && ! "$root/bin/sbx-up" -y -m e shell "$tmp/p/hub" 2> "$tmp/error")
grep -q 'full path' "$tmp/error"
# A read-write mount that can't be scanned whole is refused.
if [ "$(id -u)" != 0 ]; then
  mkdir -p "$tmp/p/closed/shut"; chmod 000 "$tmp/p/closed/shut"
  refuse -m "$tmp/p/closed:rw" shell "$tmp/p/hub"
  grep -q 'cannot look through' "$tmp/error"
  chmod 755 "$tmp/p/closed/shut"
fi
refuse -m "$tmp/p/notes" -m "$tmp/p/notes:ro" shell "$tmp/p/hub"
grep -q 'given twice' "$tmp/error"
for cmd in "sealed shell" "kit" "unlock" "rebuild-open" "reopen"; do
  refuse -m "$tmp/p/notes" $cmd
  grep -q -- '-m does not go with' "$tmp/error"
done
# The hub case: a read-only mount may contain sandbox-templates and the project, not read-write.
: > "$tmp/calls"
"$tmp/p/outer/tpl/bin/sbx-up" -y -m "$tmp/p/outer" shell "$tmp/p/hub"
grep -q " $p/hub $p/outer:ro -- -l$" "$tmp/calls"
if "$tmp/p/outer/tpl/bin/sbx-up" -y -m "$tmp/p/outer:rw" shell "$tmp/p/hub" 2>"$tmp/error"; then fail; fi
grep -q 'contains sandbox-templates' "$tmp/error"
printf '%s\n' "$p/notes:ro" "$p/lib" > "$XDG_STATE_HOME/sbx-up/mounts/hub-shell"
# Reuse: sbx must list exactly the project and the recorded mounts; other -m only warns.
export LS_JSON="[{\"name\": \"hub-shell\", \"workspaces\": [\"$p/hub\", \"$p/notes:ro\", \"$p/lib\"]}]"
: > "$tmp/calls"
bin/sbx-up -y -m "$tmp/p/lib:rw" shell "$tmp/p/hub" 2> "$tmp/error"
grep -qx 'run --name hub-shell -- -l' "$tmp/calls"
grep -q 'keeps the mounts it was created with' "$tmp/error"
# A repo cloned into a recorded read-write mount since is refused on reuse, also as .GIT.
mkdir -p "$tmp/p/lib/clone/.GIT"
refuse shell "$tmp/p/hub"
grep -q 'no longer passes' "$tmp/error"
refuse -m "$tmp/p/lib:rw" shell "$tmp/p/hub2"
grep -q 'git repository' "$tmp/error"
rm -rf "$tmp/p/lib/clone"
# Bare repos too (HEAD, also a symlink), also as the mount itself.
mkdir -p "$tmp/p/lib/backup.git/hooks"; ln -s refs/heads/main "$tmp/p/lib/backup.git/HEAD"
refuse -m "$tmp/p/lib:rw" shell "$tmp/p/hub2"
grep -q 'git repository' "$tmp/error"
refuse -m "$tmp/p/lib/backup.git:rw" shell "$tmp/p/hub2"
refuse -m "$tmp/p/lib/backup.git/hooks:rw" shell "$tmp/p/hub2"
grep -q 'inside a git repository' "$tmp/error"
rm -rf "$tmp/p/lib/backup.git"
# inside compares folders, not strings: another spelling of the same folder still counts.
source lib/sandbox.sh
inside "$tmp/p/hub/sub" "$tmp/p/./hub"
if inside "$tmp/p/notes" "$tmp/p/hub"; then fail "notes not inside hub"; fi
if inside relative/path "$tmp/p"; then fail "relative path not inside"; fi
contains "$tmp/p" "$tmp/p/hub/sub"
# A folder named head next to a mount is no repo; a HEAD file in an unreadable parent still is.
mkdir -p "$tmp/p/head" "$tmp/p/open/inner"
bin/sbx-up -y -m "$tmp/p/open/inner:rw" shell "$tmp/p/hub2"
if [ "$(id -u)" != 0 ]; then
  mkdir -p "$tmp/p/bare.git/hooks"; touch "$tmp/p/bare.git/HEAD"; chmod 311 "$tmp/p/bare.git"
  refuse -m "$tmp/p/bare.git/hooks:rw" shell "$tmp/p/hub2"
  grep -q 'inside a git repository' "$tmp/error"
  chmod 755 "$tmp/p/bare.git"
fi
# Read-only, a repo is fine.
bin/sbx-up -y -m "$tmp/p/wrepo" shell "$tmp/p/hub2"
: > "$tmp/calls"
bin/sbx-up -y shell "$tmp/p/hub" 2> "$tmp/error"
if grep -q 'keeps the mounts' "$tmp/error"; then echo "warned without -m" >&2; exit 1; fi
export LS_JSON="[{\"name\": \"hub-shell\", \"workspaces\": [\"$p/hub\"]}]"
refuse shell "$tmp/p/hub"
grep -q "mounts $p/hub, not $p/hub, $p/notes:ro, $p/lib; refusing" "$tmp/error"
# A project path with a newline is one workspace, not two.
mkdir -p "$tmp/p/new
line"
nl=$(cd -P "$tmp/p/new
line" && pwd)
export LS_JSON="$(jq -nc --arg w "$nl" '[{name: "new\nline-shell", workspaces: [$w]}]')"
: > "$tmp/calls"
bin/sbx-up -y shell "$nl" 2>/dev/null
grep -q '^line-shell -- -l$' "$tmp/calls"  # reused: sbx run --name <new, newline, line-shell> -- -l
export LS_JSON="$(jq -nc --arg w "$p/new" '[{name: "new\nline-shell", workspaces: [$w, "line"]}]')"
refuse shell "$nl"
# A folder name ending in a newline is refused, not taken for its sibling.
mkdir -p "$tmp/p/notes
"
(cd "$tmp/p/notes
" && ! "$root/bin/sbx-up" -y -m .:rw shell "$tmp/p/hub" 2> "$tmp/error")
grep -q 'whitespace' "$tmp/error"
unset LS_JSON
# rebuild-open and reopen pass the recorded mounts first, quoted for eval.
source <(sed -n '/^mounts_record() {/,/^}/p; /^recorded_mounts() {/,/^}/p' bin/sbx-up)
test "$(recorded_mounts hub-shell)" = "-m $p/notes:ro -m $p/lib:rw "
eval "set -- $(recorded_mounts hub-shell)"
test "$#" = 4 && test "$2" = "$p/notes:ro" && test "$4" = "$p/lib:rw"
test -z "$(recorded_mounts none-shell)"
# A rebuild saves the old sandbox's ports and conversations and gives them to the new one.
source <(sed -n '/^port_specs() {/,/^}/p' bin/sbx-up)
test "$(port_specs <<<'[{"host_ip":"127.0.0.1","host_port":8080,"sandbox_port":3000,"protocol":"tcp4"}]')" = 127.0.0.1:8080:3000/tcp4
test "$(port_specs <<<'{"ports":[{"hostPort":"9000","containerPort":"80"}]}')" = 9000:80/tcp4
test "$(port_specs <<<'["127.0.0.1:8080->3000/tcp4","[::1]:5173->5173/tcp6"]')" = $'127.0.0.1:8080:3000/tcp4\n[::1]:5173:5173/tcp6'
# One line per entry; "-" for one that can't be published again as it was.
test "$(port_specs <<<'[{"host_port":"8080; rm -rf /","sandbox_port":1}]')" = -
test -z "$(port_specs <<<'[]')"
if port_specs <<<'{"weird":true}' >/dev/null || port_specs <<<'"x"' >/dev/null; then fail "accepted invalid port_specs"; fi
# sbx's real output (sbx port ls --json), and inactive ports whose host port sbx picks.
test "$(port_specs <<<'[{"host_ip": "127.0.0.1", "host_port": 8000, "sandbox_port": 8000, "protocol": "tcp4"}]')" = 127.0.0.1:8000:8000/tcp4
test "$(port_specs <<<'[{"host_ip":null,"host_port":null,"sandbox_port":5173,"protocol":"tcp4"},{"host_ip":"","host_port":0,"sandbox_port":9000,"protocol":"udp"}]')" = $'5173/tcp4\n9000/udp'
# Loopback stays loopback: the family is kept through the protocol (no address = loopback).
test "$(port_specs <<<'[{"host_ip":"127.0.0.1","host_port":null,"sandbox_port":8000}]')" = 8000/tcp4
test "$(port_specs <<<'[{"host_ip":"127.0.0.1","host_port":null,"sandbox_port":8000,"protocol":"tcp"}]')" = 8000/tcp4
test "$(port_specs <<<'[{"host_ip":"127.0.0.1","host_port":null,"sandbox_port":53,"protocol":"udp"}]')" = 53/udp4
test "$(port_specs <<<'[{"host_ip":"::1","host_port":null,"sandbox_port":8000}]')" = 8000/tcp6
test "$(port_specs <<<'[{"host_ip":"[::1]","host_port":null,"sandbox_port":8000,"protocol":"tcp"}]')" = 8000/tcp6
# Any other address without a host port can't be written as a spec: never widened to loopback-any.
test "$(port_specs <<<'[{"host_ip":"0.0.0.0","host_port":null,"sandbox_port":8000,"protocol":"tcp4"}]')" = -
test "$(port_specs <<<'[{"host_ip":"192.168.1.5","host_port":null,"sandbox_port":8000}]')" = -
test "$(port_specs <<<'[{"host_ip":"127.0.0.1","host_port":null,"sandbox_port":8000,"protocol":"tcp6"}]')" = -
test "$(port_specs <<<'[{"host_ip":"127.0.0.1","host_port":8000,"protocol":"tcp4"}]')" = -  # no sandbox port
test "$(port_specs <<<'[{"host_port":8080,"sandbox_port":3000},{"what":1}]')" = $'8080:3000/tcp4\n-'
# The sbx calls, one line each (the sh -c scripts span several lines).
# try--RANDOM- becomes try--.
calls() { grep -E '^(port|exec|rm|create|run) ' "$tmp/calls" | sed 's/try--[0-9a-f]*-/try--/' | cut -d' ' -f1-4; }
mkdir -p "$tmp/keep"
keep=$(cd -P "$tmp/keep" && pwd)
export EXISTING="keep-claude=$keep"
: > "$tmp/calls"; rm -f "$tmp/restored"
PORTS_JSON='[{"host_ip":"127.0.0.1","host_port":8080,"sandbox_port":3000,"protocol":"tcp4"}]' HISTORY=aGlzdG9yeQ== \
  bin/sbx-up -y -r claude "$keep" 2>"$tmp/error"
test "$(calls)" = "create --name try--keep-claude --kit
rm -f try--keep-claude
exec --no-progress -u 1000
port ls keep-claude --json
exec --no-progress -u 1000
rm -f keep-claude
create --name keep-claude --kit
exec --no-progress -i -u
port publish keep-claude 127.0.0.1:8080:3000/tcp4
run --name keep-claude --"
grep -qx 'run --name keep-claude -- -lc claude --permission-mode auto' "$tmp/calls"
test "$(head -n 1 "$tmp/restored")" = aGlzdG9yeQ==
grep -q '^sha256:[0-9a-f]\{64\}$' "$tmp/restored"
# The test build gets the same kits and folders as the real one.
test "$(grep '^create --name try--' "$tmp/calls" | sed 's/try--[0-9a-f]*-//')" = "$(grep '^create --name keep-claude ' "$tmp/calls")"
# A new build that fails leaves the old sandbox alone.
: > "$tmp/calls"
if FAIL_CREATE='try--[0-9a-f]*-keep-claude' bin/sbx-up -y -r claude "$keep" 2>"$tmp/error2"; then echo "rebuilt despite a failed test" >&2; exit 1; fi
grep -q 'new build failed.*nothing removed' "$tmp/error2"
if grep -qE '^(rm -f|create --name|run --name|port ls) keep-claude|^exec ' "$tmp/calls"; then echo "touched after a failed test" >&2; exit 1; fi
test "$(calls | tail -n 1)" = 'rm -f try--keep-claude'
# The test sandbox can't be removed: the old one stays too.
: > "$tmp/calls"
if FAIL_RM='try--.*' bin/sbx-up -y -r claude "$keep" 2>"$tmp/error2"; then echo "rebuilt next to a leftover test" >&2; exit 1; fi
grep -q "test sandbox can't be removed.*sbx rm -f try--[0-9a-f]*-keep-claude" "$tmp/error2"
if grep -v '^secret ls ' "$tmp/calls" | grep -q ' keep-claude'; then echo "touched next to a leftover test" >&2; exit 1; fi
# Ctrl-C during the test is passed on, so rr stops instead of rebuilding the next project.
: > "$tmp/calls"; rc=0
INTERRUPT=1 bin/sbx-up -y -b claude "$keep" 2>"$tmp/error2" || rc=$?
test "$rc" -eq 130
grep -q 'interrupted, nothing removed' "$tmp/error2"
if grep -v '^secret ls ' "$tmp/calls" | grep -q ' keep-claude'; then echo "touched after an interrupt" >&2; exit 1; fi
# The sandbox is replaced or removed during the test, or while its conversations are saved: hands off.
for later in LS_TRIED='[{"name":"keep-claude","workspaces":["/elsewhere"]}]' LS_TRIED='[]' \
    LS_SAVED='[{"name":"keep-claude","workspaces":["/elsewhere"]}]'; do
  : > "$tmp/calls"
  if env HISTORY=aGk= "$later" bin/sbx-up -y -r claude "$keep" 2>"$tmp/error2"; then echo "rebuilt despite $later" >&2; exit 1; fi
  grep -qE 'refusing reuse or removal|changed while waiting' "$tmp/error2"
  if grep -qE '^(rm -f|create --name) keep-claude' "$tmp/calls"; then echo "removed despite $later" >&2; exit 1; fi
  # Replaced during the test: its conversations aren't read either.
  if [[ $later == LS_TRIED=* ]] && grep -q '^exec ' "$tmp/calls"; then echo "read despite $later" >&2; exit 1; fi
done
rm -rf "$XDG_STATE_HOME/sbx-up/restore/keep-claude"
# A test name that is taken is never used or removed, even if the create then fails.
cat > "$tmp/bin/od" <<'STUB'
#!/usr/bin/env bash
n=$(($(cat "$HOME/od-count" 2>/dev/null || echo 0) + 1)); echo "$n" > "$HOME/od-count"
[[ $n -eq 1 ]] && echo ' aa aa aa aa' || echo ' bb bb bb bb'
STUB
chmod +x "$tmp/bin/od"
: > "$tmp/calls"
if LS_JSON="$(jq -nc --arg w "$keep" '[{name:"keep-claude",workspaces:[$w]},{name:"try--aaaaaaaa-keep-claude",workspaces:["/other"]}]')" \
  FAIL_CREATE='try--.*' bin/sbx-up -y -r claude "$keep" 2>/dev/null; then fail; fi
grep -q '^rm -f try--bbbbbbbb-keep-claude$' "$tmp/calls"
if grep -q aaaaaaaa "$tmp/calls"; then echo "touched a sandbox it did not create" >&2; exit 1; fi
rm "$tmp/bin/od"
for cmd in kit unlock reopen; do
  if bin/sbx-up -y -t $cmd 2>"$tmp/error2"; then echo "accepted -t $cmd" >&2; exit 1; fi
  grep -q 'do not go with' "$tmp/error2"
done
# -t only tests, -T skips the test.
: > "$tmp/calls"
bin/sbx-up -y -t claude "$keep" 2>/dev/null
if grep -v '^secret ls ' "$tmp/calls" | grep -q ' keep-claude'; then echo "-t touched the sandbox" >&2; exit 1; fi
bin/sbx-up -y -T -b claude "$keep" 2>/dev/null
test "$(grep -c '^create --name try--' "$tmp/calls")" -eq 1
if grep -E '^create |^run .*/shell-base ' "$tmp/calls" | grep -vF -- " $deny "; then fail "created without the blocked hosts"; fi
# If the real build still fails, a sandbox sbx still lists is named, not removed, and the next
# start restores.
: > "$tmp/calls"
if FAIL_CREATE=keep-claude HISTORY=aGk= bin/sbx-up -y -r claude "$keep" 2>"$tmp/error2"; then fail; fi
grep -q 'could not be created' "$tmp/error2"
grep -q 'Remove it first: sbx rm -f keep-claude' "$tmp/error2"
test "$(grep -c '^rm -f keep-claude' "$tmp/calls")" -eq 1  # the old one, before the build
test -s "$XDG_STATE_HOME/sbx-up/restore/keep-claude/history"
EXISTING='' bin/sbx-up -y claude "$keep" 2>/dev/null
test ! -e "$XDG_STATE_HOME/sbx-up/restore/keep-claude"
# The real archive scripts: save from one home, rebuild, restore into an emptied one; logins stay out.
agent_home="$tmp/agent-home"
mkdir -p "$agent_home/.claude/projects/-w" "$agent_home/.codex/sessions/2026" \
  "$agent_home/.gemini/antigravity-cli/conversations" "$agent_home/.gemini/antigravity-cli/annotations" \
  "$agent_home/.gemini/config/projects" "$agent_home/.config/antigravity"
head -c 20000 /dev/urandom > "$agent_home/.claude/projects/-w/s.jsonl"
echo codex > "$agent_home/.codex/sessions/2026/r.jsonl"
echo agy > "$agent_home/.gemini/antigravity-cli/conversations/c.pb"
echo ann > "$agent_home/.gemini/antigravity-cli/annotations/c.pbtxt"
echo hist > "$agent_home/.gemini/antigravity-cli/history.jsonl"
echo db > "$agent_home/.gemini/antigravity-cli/conversation_summaries.db"
echo wal > "$agent_home/.gemini/antigravity-cli/conversation_summaries.db-wal"
echo shm > "$agent_home/.gemini/antigravity-cli/conversation_summaries.db-shm"
echo '{"id":"default-cli-project"}' > "$agent_home/.gemini/config/projects/default-cli-project.json"
echo secret > "$agent_home/.claude/.credentials.json"; echo secret > "$agent_home/.codex/auth.json"
echo secret > "$agent_home/.gemini/antigravity-cli/antigravity-oauth-token-unified"
echo secret > "$agent_home/.config/antigravity/plugin-secrets.json"
echo cfg > "$agent_home/.gemini/antigravity-cli/settings.json"
echo cfg > "$agent_home/.gemini/config/config.json"
cp -R "$agent_home" "$tmp/agent-home.orig"
: > "$tmp/calls"
REAL_HOME="$agent_home" bin/sbx-up -y -b claude "$keep" 2>"$tmp/error2"
grep -q "saved the agents' conversations" "$tmp/error2"
test ! -e "$XDG_STATE_HOME/sbx-up/restore/keep-claude"  # restored, so gone
rm -rf "$agent_home"; mkdir -p "$agent_home"
REAL_HOME="$agent_home" bash -c 'source lib/sandbox.sh; source <(sed -n "/^restore_dir() {/,/^}/p; /^HISTORY_PATHS=/,/^$/p; /^set_aside() {/,/^}/p; /^sha256_hex() {/,/^}/p; /^history_ok() {/,/^}/p; /^save_sandbox() {/,/^}/p; /^restore_sandbox() {/,/^}/p; /^port_specs() {/,/^}/p" bin/sbx-up); DRY_RUN=; FORCE=
  mkdir -p "$1.src"; cp -R "$2/." "$1.src/"; REAL_HOME="$1.src" save_sandbox keep-claude "$3" && restore_sandbox keep-claude "$3"' _ "$agent_home" "$tmp/agent-home.orig" "$keep" 2>"$tmp/error2"
cmp "$agent_home/.claude/projects/-w/s.jsonl" "$tmp/agent-home.orig/.claude/projects/-w/s.jsonl"
cmp "$agent_home/.codex/sessions/2026/r.jsonl" "$tmp/agent-home.orig/.codex/sessions/2026/r.jsonl"
cmp "$agent_home/.gemini/antigravity-cli/conversations/c.pb" "$tmp/agent-home.orig/.gemini/antigravity-cli/conversations/c.pb"
cmp "$agent_home/.gemini/antigravity-cli/annotations/c.pbtxt" "$tmp/agent-home.orig/.gemini/antigravity-cli/annotations/c.pbtxt"
cmp "$agent_home/.gemini/antigravity-cli/history.jsonl" "$tmp/agent-home.orig/.gemini/antigravity-cli/history.jsonl"
cmp "$agent_home/.gemini/antigravity-cli/conversation_summaries.db" "$tmp/agent-home.orig/.gemini/antigravity-cli/conversation_summaries.db"
cmp "$agent_home/.gemini/antigravity-cli/conversation_summaries.db-wal" "$tmp/agent-home.orig/.gemini/antigravity-cli/conversation_summaries.db-wal"
cmp "$agent_home/.gemini/config/projects/default-cli-project.json" "$tmp/agent-home.orig/.gemini/config/projects/default-cli-project.json"
test ! -e "$agent_home/.claude/.credentials.json" && test ! -e "$agent_home/.codex/auth.json"
test ! -e "$agent_home/.gemini/antigravity-cli/antigravity-oauth-token-unified"
test ! -e "$agent_home/.gemini/antigravity-cli/conversation_summaries.db-shm"
test ! -e "$agent_home/.gemini/antigravity-cli/settings.json"
test ! -e "$agent_home/.gemini/config/config.json"
test ! -e "$agent_home/.config/antigravity/plugin-secrets.json"
# A restore whose copy was changed on the way is refused inside the sandbox and kept.
REAL_HOME="$tmp/agent-home.orig" bash -c 'source lib/sandbox.sh; source <(sed -n "/^restore_dir() {/,/^}/p; /^HISTORY_PATHS=/,/^$/p; /^set_aside() {/,/^}/p; /^sha256_hex() {/,/^}/p; /^history_ok() {/,/^}/p; /^save_sandbox() {/,/^}/p; /^port_specs() {/,/^}/p" bin/sbx-up); DRY_RUN=; FORCE=; save_sandbox keep-claude "$1"' _ "$keep" 2>/dev/null
rfile="$XDG_STATE_HOME/sbx-up/restore/keep-claude/history"
sed -i '1s/$/AAAA/' "$rfile"  # still valid base64, digest no longer matches
rm -rf "$agent_home"; mkdir -p "$agent_home"
unset EXISTING
REAL_HOME="$agent_home" bin/sbx-up -y claude "$keep" 2>"$tmp/error2"
grep -q 'cannot restore' "$tmp/error2"
test -z "$(ls -A "$agent_home")" && test -s "$rfile"
rm -rf "$XDG_STATE_HOME/sbx-up/restore/keep-claude" "$agent_home" "$tmp/agent-home.orig"
export EXISTING="keep-claude=$keep"
# Conversations that can't be saved, or arrive cut or empty, keep the sandbox; -F rebuilds anyway.
for bad in FAIL_EXEC=1 RAW_HISTORY=aGlzdG9y RAW_HISTORY=$'aGk=\nsha256:0000000000000000000000000000000000000000000000000000000000000000'; do
  : > "$tmp/calls"
  if env "$bad" bin/sbx-up -y -r claude "$keep" 2>"$tmp/error2"; then echo "rebuilt despite $bad" >&2; exit 1; fi
  grep -q 'cannot save the agents.* stays as it is' "$tmp/error2"
  if grep -qE '^(rm -f|create --name|run --name) keep-' "$tmp/calls"; then echo "removed despite $bad" >&2; exit 1; fi
  test ! -e "$XDG_STATE_HOME/sbx-up/restore/keep-claude/history.new"
done
: > "$tmp/calls"
FAIL_EXEC=1 bin/sbx-up -y -F -r claude "$keep" 2>"$tmp/error2"
grep -q -- '-F: they go with the sandbox' "$tmp/error2"
grep -q '^rm -f keep-claude$' "$tmp/calls"
rm -rf "$XDG_STATE_HOME/sbx-up/restore/keep-claude"
test ! -e "$XDG_STATE_HOME/sbx-up/restore/keep-claude"
grep -q 'saved published ports 127.0.0.1:8080:3000/tcp4' "$tmp/error"
# The history paths go to the sandbox as arguments; logins never.
grep -q '.claude/projects .claude/history.jsonl' "$tmp/calls"
grep -q '.gemini/config/projects' "$tmp/calls"
if grep -qE 'credentials|auth\.json|oauth|plugin-secrets' "$tmp/calls"; then echo "login files copied" >&2; exit 1; fi
# -b stops after the restore; nothing saved means no exec -i and no publish.
: > "$tmp/calls"
bin/sbx-up -y -b claude "$keep" 2>/dev/null
calls | tail -n 1 | grep -q '^create --name keep-claude '
if grep -qE '^(run|port publish)|^exec .* -i ' "$tmp/calls"; then echo "-b attached or restored" >&2; exit 1; fi
# Saved conversations are for the user's eyes only.
rdir="$XDG_STATE_HOME/sbx-up/restore/keep-claude"
: > "$tmp/calls"
HISTORY=aGk= bin/sbx-up -y -b claude "$keep" 2>/dev/null  # all restored: the folder goes
test ! -e "$rdir"
# A failed restore keeps the saved file, and the next start of a new sandbox picks it up.
unset EXISTING
HISTORY=aGk= bash -c 'source lib/sandbox.sh; source <(sed -n "/^restore_dir() {/,/^}/p; /^HISTORY_PATHS=/,/^$/p; /^set_aside() {/,/^}/p; /^sha256_hex() {/,/^}/p; /^history_ok() {/,/^}/p; /^save_sandbox() {/,/^}/p; /^port_specs() {/,/^}/p" bin/sbx-up); DRY_RUN=; FORCE=; save_sandbox keep-claude "$1"' _ "$keep" 2>/dev/null
test "$(stat -c %a "$rdir" 2>/dev/null || stat -f %Lp "$rdir")" = 700
test "$(stat -c %a "$rdir/history" 2>/dev/null || stat -f %Lp "$rdir/history")" = 600
test "$(cat "$rdir/project")" = "$keep"
: > "$tmp/calls"
FAIL_EXEC=1 bin/sbx-up -y claude "$keep" 2>"$tmp/error"
grep -q 'cannot restore' "$tmp/error"
test -s "$rdir/history"
grep -q '^create --name keep-claude ' "$tmp/calls"
grep -q '^run --name keep-claude ' "$tmp/calls"
# Another project with the same folder name doesn't get them.
mkdir -p "$tmp/other/keep"
other=$(cd -P "$tmp/other/keep" && pwd)
: > "$tmp/calls"
bin/sbx-up -y claude "$other" 2>"$tmp/error"
grep -q "belong to $keep, not $other; left alone" "$tmp/error"
if grep -q '^exec .* -i ' "$tmp/calls"; then echo "restored into another project" >&2; exit 1; fi
test -s "$rdir/history"
# The next rebuild moves the pending ones aside instead of overwriting them.
export EXISTING="keep-claude=$keep"
HISTORY=bmV3 bin/sbx-up -y -b claude "$keep" 2>"$tmp/error"
grep -q 'never restored; moved to' "$tmp/error"
ls -d "$rdir".* >/dev/null
rm -rf "$rdir" "$rdir".*
# Unreadable port ls output is kept for the user, the rebuild goes on.
export EXISTING="keep-claude=$keep"
: > "$tmp/calls"
PORTS_JSON='{"weird":true}' bin/sbx-up -y -b claude "$keep" 2>"$tmp/error"
grep -q 'cannot read sbx port ls --json' "$tmp/error"
test -s "$XDG_STATE_HOME/sbx-up/restore/keep-claude/ports.unread"
grep -q '^create --name keep-claude ' "$tmp/calls"
# A list with one port that can't come back: the others are saved, that one is reported and kept.
rm -rf "$XDG_STATE_HOME/sbx-up/restore/keep-claude"
: > "$tmp/calls"
PORTS_JSON='[{"host_ip":"127.0.0.1","host_port":8000,"sandbox_port":8000,"protocol":"tcp4"},{"host_ip":"0.0.0.0","host_port":null,"sandbox_port":9000,"protocol":"tcp4"}]' \
  bin/sbx-up -y -b claude "$keep" 2>"$tmp/error"
grep -q "1 published port(s) can't be published again" "$tmp/error"
grep -q '^port publish keep-claude 127.0.0.1:8000:8000/tcp4$' "$tmp/calls"
grep -q '0.0.0.0' "$XDG_STATE_HOME/sbx-up/restore/keep-claude/ports.unread"
rm -rf "$XDG_STATE_HOME/sbx-up/restore/keep-claude"
# A save step that fails (here the final rename) stops before the removal; -F goes on.
real_mv=$(command -v mv)
cat > "$tmp/bin/mv" <<STUB
#!/usr/bin/env bash
[[ -n \${FAIL_MV:-} && "\${@: -1}" == */"\$FAIL_MV" ]] && exit 1
exec "$real_mv" "\$@"
STUB
chmod +x "$tmp/bin/mv"
: > "$tmp/calls"
if FAIL_MV=history HISTORY=aGk= bin/sbx-up -y -r claude "$keep" 2>"$tmp/error"; then echo "rebuilt after a failed rename" >&2; exit 1; fi
grep -q 'cannot keep the saved conversations' "$tmp/error"
if grep -qE '^(rm -f|create --name|run --name) keep-' "$tmp/calls"; then echo "removed after a failed rename" >&2; exit 1; fi
# Moving an earlier leftover aside fails the same way.
mkdir -p "$XDG_STATE_HOME/sbx-up/restore/keep-claude"; echo aGk= > "$XDG_STATE_HOME/sbx-up/restore/keep-claude/history"
: > "$tmp/calls"
cat > "$tmp/bin/mv" <<STUB
#!/usr/bin/env bash
[[ -n \${FAIL_MV:-} && "\${@: -1}" == *"\$FAIL_MV"* ]] && exit 1
exec "$real_mv" "\$@"
STUB
if FAIL_MV=keep-claude. HISTORY=aGk= bin/sbx-up -y -r claude "$keep" 2>"$tmp/error"; then echo "rebuilt after a failed set-aside" >&2; exit 1; fi
grep -q 'cannot move .* aside' "$tmp/error"
if grep -qE '^(rm -f|create --name|run --name) keep-' "$tmp/calls"; then echo "removed after a failed set-aside" >&2; exit 1; fi
rm -f "$tmp/bin/mv"; rm -rf "$XDG_STATE_HOME/sbx-up/restore/keep-claude"
# A fresh sealed start saves nothing, and moves what a kept one left pending aside.
sdir="$XDG_STATE_HOME/sbx-up/restore/sealed-claude"
mkdir -p "$sdir"; echo aGk= > "$sdir/history"; echo "$XDG_CACHE_HOME/sbx-up/sealed-claude" > "$sdir/project"
export EXISTING="sealed-claude=$XDG_CACHE_HOME/sbx-up/sealed-claude"
: > "$tmp/calls"
bin/sbx-up -y sealed claude 2>/dev/null
if grep -qE '^(port|exec)' "$tmp/calls"; then echo "sealed saved state" >&2; exit 1; fi
test ! -e "$sdir" && ls -d "$sdir".* >/dev/null
rm -rf "$sdir".*
unset EXISTING
# The project file on the host: ports and secrets for every sandbox of the project it names.
(
  mkdir -p "$tmp"/{filed,other/filed,rr-filed} "$tmp/.local/bin" "$XDG_CONFIG_HOME/sbx-up/projects"
  filed=$(cd -P "$tmp/filed" && pwd)
  file="$XDG_CONFIG_HOME/sbx-up/projects/filed"
  # Values the helpers print: they may never show up in any output or argument.
  cat > "$tmp/.local/bin/sbx-gh-token" <<'STUB'
#!/usr/bin/env bash
echo "gh $*" >> "$HOME/resolved"
[[ -z ${NO_TOKEN:-} ]] || exit 1
echo VALUE-of-the-token
STUB
  cat > "$tmp/bin/security" <<'STUB'
#!/usr/bin/env bash
echo "security $*" >> "$HOME/resolved"
[[ $3 != "${NO_ITEM:-}" ]] || exit 44
[[ $3 != "${SHORT_ITEM:-}" ]] || { echo VALUE-7; exit; }
echo "VALUE-of-$3"
STUB
  chmod +x "$tmp/.local/bin/sbx-gh-token" "$tmp/bin/security"
  good() { printf '%s\n' '# comment' '' "path $filed" 'port 127.0.0.1:8000:8000' 'github me/shop' \
    '  secret api.example.com X-Api-Key API_KEY shop-api-key' 'port 0.0.0.0:9000:9001/udp' > "$file"; }
  # What sbx-up did, without the kits: secret, port, create, run, rm and exec calls in order.
  did() { sed 's/try--[0-9a-f]*-/try--/; s/ --kit .*//; s/ -- .*//; s/^\(exec .*\) sh -c.*/\1 save/' "$tmp/calls" |
    grep -E '^(secret|port|create|run|rm|exec) '; }
  up() { : > "$tmp/calls"; : > "$tmp/resolved"; bin/sbx-up -y "$@" > "$tmp/out" 2>"$tmp/error"; }
  no_values() { if grep -l VALUE "$tmp/out" "$tmp/error" "$tmp/calls"; then fail "printed a value"; fi; }
  untouched() { if grep -qE '^(rm|create|run|exec|port|secret set)' "$tmp/calls"; then cat "$tmp/calls"; fail "touched"; fi; }
  gh_set="secret set github --sandbox filed-claude -f --command $tmp/.local/bin/sbx-gh-token me/shop --refresh 50m"
  key_set='secret set-custom --sandbox filed-claude --host api.example.com --header X-Api-Key --env API_KEY --command /usr/bin/security find-generic-password -s shop-api-key -w'
  old='{"secrets":[{"scope":"filed-claude","type":"service","name":"github","secret":"(stored)"},{"scope":"(global)","type":"service","name":"anthropic"}],
    "custom_secrets":[{"scope":"filed-claude","targets":["api.example.com"],"env":"API_KEY","placeholder":"sbx-cs-1"},{"scope":"global","targets":["x.example.com"],"env":"X"}]}'
  # First creation: secrets before the create, then the ports, then attach.
  good
  up claude "$filed"
  diff <(did) - <<EXPECTED
$gh_set
$key_set
create --name filed-claude
port publish filed-claude 127.0.0.1:8000:8000/tcp4
port publish filed-claude 0.0.0.0:9000:9001/udp4
run --name filed-claude
EXPECTED
  no_values
  if grep -q WARN "$tmp/error"; then fail; fi
  # Any flavor. Only secrets, no ports.
  sed -i.bak '/^port/d' "$file"; rm "$file.bak"
  up all "$filed"
  test "$(did | cut -d' ' -f1-5)" = "secret set github --sandbox filed-all
secret set-custom --sandbox filed-all --host
create --name filed-all
run --name filed-all"
  good
  # Rebuild: no secrets or ports for try--, saved ports the file has aren't published twice.
  export EXISTING="filed-claude=$filed" SECRETS_JSON="$old"
  PORTS_JSON='[{"host_ip":"127.0.0.1","host_port":8000,"sandbox_port":3000,"protocol":"tcp4"},{"host_ip":"127.0.0.1","host_port":5173,"sandbox_port":5173,"protocol":"tcp4"},{"host_ip":"127.0.0.1","host_port":9000,"sandbox_port":9001,"protocol":"udp"}]' \
    up -r claude "$filed"
  diff <(did) - <<EXPECTED
secret ls --sandbox filed-claude --json
create --name try--filed-claude
rm -f try--filed-claude
exec --no-progress -u 1000 filed-claude true
port ls filed-claude --json
exec --no-progress -u 1000 filed-claude save
secret ls --sandbox filed-claude --json
rm -f filed-claude
$gh_set
$key_set
create --name filed-claude
port publish filed-claude 127.0.0.1:8000:8000/tcp4
port publish filed-claude 0.0.0.0:9000:9001/udp4
port publish filed-claude 127.0.0.1:5173:5173/tcp4
run --name filed-claude
EXPECTED
  no_values
  # github-read: a read-only token for exactly these repos. Rebuilds take the old github secret, from
  # either entry, and set this one.
  sed 's|^github .*|github-read me/shop  Me/lib.x|' "$file" > "$file.new"; mv "$file.new" "$file"
  up -r claude "$filed"
  test "$(did | grep '^secret set github')" = "secret set github --sandbox filed-claude -f --command $tmp/.local/bin/sbx-gh-token --read me/shop Me/lib.x --refresh 50m"
  test "$(did | grep -nE '^(rm -f|secret set github|create --name) ?.*filed-claude' | cut -d: -f2 | cut -d' ' -f1 | tail -n 3 | tr '\n' ' ')" = 'rm secret create '
  test "$(sort -u "$tmp/resolved" | grep '^gh')" = 'gh --read me/shop Me/lib.x'; no_values
  up -n -r claude "$filed"
  grep -qF -- '/sbx-gh-token --read me/shop Me/lib.x >/dev/null' "$tmp/out"
  if NO_TOKEN=1 up -r claude "$filed"; then fail; fi
  grep -q 'no GitHub token for me/shop Me/lib.x ' "$tmp/error"; untouched
  if EXISTING="" FAIL_CREATE=filed-claude up claude "$filed"; then fail; fi
  did | grep -qx 'secret rm github --sandbox filed-claude -f'
  good
  # Reuse changes nothing.
  up claude "$filed"
  test "$(did)" = 'run --name filed-claude'
  test ! -s "$tmp/resolved"
  # -n shows it all and runs none of it.
  up -n -r claude "$filed"
  test ! -s "$tmp/calls" && test ! -s "$tmp/resolved"
  for want in '/sbx-gh-token me/shop >/dev/null' 'security find-generic-password -s shop-api-key -w >/dev/null' \
      'sbx secret ls --sandbox filed-claude' 'sbx secret set github --sandbox filed-claude' 'sbx secret set-custom --sandbox filed-claude' \
      'sbx exec --no-progress -u 1000 filed-claude true' 'sbx port publish filed-claude 127.0.0.1:8000:8000/tcp4'; do
    grep -qF -- "$want" "$tmp/out" || fail "-n lacks $want"
  done
  # A secret that can't be read stops before anything, the test build included. So does -t.
  for bad in NO_ITEM=shop-api-key SHORT_ITEM=shop-api-key NO_TOKEN=1; do
    for flag in -r -t; do
      : > "$tmp/calls"
      if env "$bad" bin/sbx-up -y $flag claude "$filed" > "$tmp/out" 2>"$tmp/error"; then fail "went on despite $bad"; fi
      grep -qE 'Keychain item shop-api-key|no GitHub token for me/shop' "$tmp/error"
      untouched; no_values
    done
  done
  # The old sandbox has secrets the file lacks (or sbx can't list them): named, nothing removed.
  extra() { SECRETS_JSON="$1"; if up -r claude "$filed"; then fail "removed despite $1"; fi; untouched; grep -qF -- "$2" "$tmp/error"; }
  extra '{"secrets":[{"scope":"filed-claude","type":"service","name":"openai"}],"custom_secrets":null}' 'service openai'
  extra '{"secrets":[{"scope":"filed-claude","type":"registry","name":"github"}]}' 'registry github'
  extra '{"custom_secrets":[{"scope":"filed-claude","targets":["b.example.com"],"env":"API_KEY"}]}' 'custom API_KEY for b.example.com'
  extra '{"custom_secrets":[{"scope":"filed-claude","targets":["api.example.com","b.example.com"],"env":"API_KEY"}]}' 'custom API_KEY for api.example.com, b.example.com'
  for bad in '' '[]' '{}' 'oops' '{"secrets":{"a":1}}'; do extra "$bad" 'cannot read its secrets'; done
  SECRETS_JSON="$old"
  sed -i.bak '/^github/d' "$file"; rm "$file.bak"
  extra "$old" 'service github'
  # Also without a file.
  rm "$file"
  extra "$old" 'custom API_KEY for api.example.com'
  good
  # Storing a secret fails after the removal: no sandbox without it, conversations kept.
  SECRETS_JSON="$old"
  if HISTORY=aGk= FAIL_SECRET=API_KEY up -r claude "$filed"; then fail; fi
  grep -q 'store failed' "$tmp/error"; grep -q 'cannot store the secret API_KEY' "$tmp/error"
  if did | grep -q '^create --name filed-claude'; then fail; fi
  test -s "$XDG_STATE_HOME/sbx-up/restore/filed-claude/history"
  rm -rf "$XDG_STATE_HOME/sbx-up/restore/filed-claude"
  # Not created: its secrets go, so no other project with this folder name gets them.
  unset EXISTING
  mine='{"custom_secrets":[{"scope":"filed-claude","targets":["api.example.com"],"env":"API_KEY","placeholder":"sbx-cs-1"},{"scope":"global","targets":["x"],"env":"X","placeholder":"sbx-cs-2"}]}'
  for bad in FAIL_CREATE=filed-claude INTERRUPT=1 FAIL_SECRET=API_KEY; do
    : > "$tmp/calls"
    if env "$bad" SECRETS_JSON="$mine" bin/sbx-up -y claude "$filed" > "$tmp/out" 2>"$tmp/error"; then fail; fi
    test "$(did | grep '^secret rm')" = 'secret rm github --sandbox filed-claude -f
secret rm --placeholder sbx-cs-1 --sandbox filed-claude -f'
    grep -q 'may still have secrets' "$tmp/error"  # the fake listing still shows it
    if did | grep -q '^run'; then fail; fi
  done
  if SECRETS_JSON='{"secrets":[]}' FAIL_CREATE=filed-claude up claude "$filed"; then fail; fi
  if grep -q 'may still have secrets' "$tmp/error"; then fail; fi
  # A half-built one that sbx lists keeps them. A created one too.
  : > "$tmp/ls-count"
  if LS_LATER="$(jq -nc --arg w "$filed" '[{name:"filed-claude",workspaces:[$w]}]')" FAIL_CREATE=filed-claude \
    up claude "$filed"; then fail; fi
  if did | grep -q '^secret rm'; then fail; fi
  up claude "$filed"
  if did | grep -q '^secret rm'; then fail; fi
  # Another sandbox of the project has the port, or publishing fails: a warning, the rest goes on.
  unset EXISTING SECRETS_JSON
  LS_JSON="$(jq -nc --arg w "$filed" '[{name:"filed-all",workspaces:[$w]},{name:"try--1-filed-all",workspaces:[$w]},{name:"else-all",workspaces:["/else"]}]')" \
    OTHER_PORTS='filed-all=[{"host_ip":"0.0.0.0","host_port":8000,"sandbox_port":1,"protocol":"tcp"}]' up -b claude "$filed"
  grep -q '8000:8000/tcp4 is not published, filed-all already uses it' "$tmp/error"
  test "$(did | grep '^port')" = 'port ls filed-all --json
port publish filed-claude 0.0.0.0:9000:9001/udp4'
  FAIL_PUBLISH=127.0.0.1:8000:8000/tcp4 up claude "$filed"
  grep -q 'cannot publish port 127.0.0.1:8000:8000/tcp4, going on' "$tmp/error"
  did | tail -n 2 | diff - <(printf '%s\n' 'port publish filed-claude 0.0.0.0:9000:9001/udp4' 'run --name filed-claude')
  # Another project with the same folder name, and sealed sandboxes, get nothing.
  up claude "$(cd -P "$tmp/other/filed" && pwd)"
  test "$(did)" = 'run --name filed-claude'; grep -q "ignoring $file" "$tmp/error"
  mkdir -p "$XDG_CACHE_HOME/sbx-up/sealed-claude"
  sed "s|^path .*|path $XDG_CACHE_HOME/sbx-up/sealed-claude|" "$file" > "$XDG_CONFIG_HOME/sbx-up/projects/sealed-claude"
  up sealed claude
  if did | grep -qE '^(secret|port)'; then fail; fi
  rm "$XDG_CONFIG_HOME/sbx-up/projects/sealed-claude"
  # Strict: an unknown or malformed line stops, and the message doesn't repeat it.
  while IFS= read -r line; do
    good; printf '%s\n' "$line" >> "$file"
    if up claude "$filed"; then fail "accepted: $line"; fi
    untouched; test ! -s "$tmp/resolved"
    grep -q 'line 8: ' "$tmp/error" || fail "no line number for: $line"
    if [ -n "${line#* }" ] && grep -qF -- "$line" "$tmp/error"; then fail "repeated: $line"; fi
  done <<'BAD'
token VALUE-of-something
path /elsewhere
github me/other
github-read me/other
port 8000:8000
port 127.0.0.1:8000:8001
port 127.0.0.1:0:80
port 127.0.0.1:8001:80/udp/tcp
port 127.0.0.1:8001:80/sctp
port 127.0.0.1:70000:80
port 999.0.0.1:8001:80
port 127.0.0.1:8001:80 # comment
secret api.example.com X-Api-Key KEY2
secret api.example.com X-Api-Key KEY2 item more
secret *.example.com X-Api-Key KEY2 item
secret api.example.com X-Api-Key 2KEY item
secret api.example.com X_Api KEY2 item
secret api.example.com X-Api-Key KEY2 $(id)
secret api.example.com X-Api-Key KEY2 -w
secret b.example.com X-Api-Key API_KEY item
BAD
  for line in 'github me' 'github me/a/b' 'github -me/shop' 'github me/shop;id' 'github me/shop me/lib' github-read \
      'github-read me' 'github-read me/shop --read' 'github-read me/shop you/lib' 'github-read me/shop $(id)' \
      'github-read me/shop *' $'github-read me/shop\ngithub me/shop' $'github-read me/shop\ngithub-read me/lib'; do
    printf 'path %s\n%s\n' "$filed" "$line" > "$file"
    if up claude "$filed"; then fail "accepted: $line"; fi
  done
  echo 'github me/shop' > "$file"
  if up claude "$filed"; then fail "accepted a file without path"; fi
  # Never through a link, and never from inside the project.
  good; mv "$file" "$filed/evil"; ln -s "$filed/evil" "$file"
  if up claude "$filed"; then fail; fi; grep -q 'not a readable regular file' "$tmp/error"
  rm "$file"; mkdir -p "$filed/config/sbx-up/projects"; mv "$filed/evil" "$filed/config/sbx-up/projects/filed"
  if XDG_CONFIG_HOME="$filed/config" up claude "$filed"; then fail; fi; grep -q "refusing $filed: the sandbox could change" "$tmp/error"
  # Also when the project has no file, or the folder doesn't exist yet and could be created there.
  rm "$filed/config/sbx-up/projects/filed"
  if XDG_CONFIG_HOME="$filed/config" up claude "$filed"; then fail; fi; untouched
  rm -r "$filed/config"
  if XDG_CONFIG_HOME="$filed/config" up claude "$filed"; then fail; fi; untouched
  mkdir -p "$tmp/conf/sbx-up"
  if XDG_CONFIG_HOME="$tmp/conf" up -m "$tmp/conf:rw" claude "$filed"; then fail; fi; untouched
  XDG_CONFIG_HOME="$tmp/conf" up -m "$tmp/conf" claude "$filed"
  rm "$XDG_STATE_HOME/sbx-up/mounts/filed-claude"
  # The prompt names them, without values.
  good
  run_in_pty $'n\n' bin/sbx-up claude "$filed" > "$tmp/out" 2>&1 || true
  grep -q '^secrets  github me/shop' "$tmp/out"; grep -q 'API_KEY for api.example.com (Keychain item shop-api-key)' "$tmp/out"
  grep -q '^ports    127.0.0.1:8000:8000/tcp4' "$tmp/out"; : > "$tmp/error"; no_values
  sed 's|^github .*|github-read me/shop me/lib|' "$file" > "$file.new"; mv "$file.new" "$file"
  run_in_pty $'n\n' bin/sbx-up claude "$filed" > "$tmp/out" 2>&1 || true
  grep -q '^secrets  github-read me/shop me/lib' "$tmp/out"
  good
  # rr runs the real sbx-up: the sandbox gets both; an unknown secret keeps it and rr names it.
  if command -v fish >/dev/null; then
    cat > "$tmp/rr-filed.fish" <<'FISH'
source host/rex/rr.fish
function rex
    if test "$argv[2]" = export_projects
        printf 'filed\tclaude\t%s\t\tfiled-claude\nend\n' $FILED > (string replace file= '' $argv[3])
    else
        echo "rex $argv" >> $HOME/calls
    end
end
function sbx-up
    bin/sbx-up $argv
end
rr
FISH
    export FILED="$filed" EXISTING="filed-claude=$filed" SECRETS_JSON="$old"
    : > "$tmp/calls"
    fish --no-config "$tmp/rr-filed.fish" > "$tmp/out" 2>"$tmp/error"
    test "$(did | tail -n 5 | cut -d' ' -f1-4)" = "secret set github --sandbox
secret set-custom --sandbox filed-claude
create --name filed-claude
port publish filed-claude 127.0.0.1:8000:8000/tcp4
port publish filed-claude 0.0.0.0:9000:9001/udp4"
    grep -q 'open_named project=filed' "$tmp/calls"; no_values
    : > "$tmp/calls"
    if SECRETS_JSON='{"secrets":[{"scope":"filed-claude","type":"service","name":"openai"}]}' \
      fish --no-config "$tmp/rr-filed.fish" > "$tmp/out" 2>"$tmp/error"; then fail; fi
    grep -q 'service openai' "$tmp/error"; grep -q 'Not rebuilt or opened: filed' "$tmp/error"
    untouched
  fi
  rm "$file"
)
# -C starts the agent's resume: line (shell has none); all_agent knows it on the next rebuild.
: > "$tmp/calls"
bin/sbx-up -y -C claude "$tmp/fresh"
grep -q -- '-- -lc claude --continue --permission-mode auto || claude --permission-mode auto$' "$tmp/calls"
: > "$tmp/calls"
bin/sbx-up -y -C shell "$tmp/fresh"
grep -q -- ' -- -l$' "$tmp/calls"
REPO=$root
source <(sed -n '/^agent_resume() {/,/^}/p; /^all_agent() {/,/^}/p' bin/sbx-up)
test "$(all_agent all 'sbx run --name shop-all -- -lc claude --continue --permission-mode auto || claude --permission-mode auto')" = ' claude'
test "$(all_agent all 'sbx run --name shop-all -- -lc codex')" = ' codex'
# se tabs: one rebuild per named sandbox, one safe command per tab. No live PIDs.
(
  mkdir -p "$tmp"/{personal-brain,cooking,rehab-app,terminals} "$XDG_STATE_HOME/sbx-up/addons"
  export PATH="$tmp/terminals:$PATH"
  for name in personal-brain-antigravity.claude cooking-claude rehab-app-all; do
    touch "$XDG_STATE_HOME/sbx-up/addons/$name"
  done
  export LS_JSON=$(jq -nc --arg d "$(cd -P "$tmp" && pwd)" '
    ["personal-brain-antigravity.claude","cooking-claude","rehab-app-all"]
    | map({name: ., workspaces: [$d + "/" + sub("-[^-]+$";"")]})')
  cat > "$tmp/terminals/rex" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  'ls --json') echo '{"sessions":[{"session_id":"session:01"}]}' ;;
  'send -s'|'send-key -s') echo "$*" >> "$HOME/sent" ;;
  'block ls') printf 'block:%s\n' 0 1 2 3 4 5 6 7 ;;
  'block call')
    n=${6#block:}
    if [ "$n" = 0 ]; then echo 'Error: block 0 has no method "process"; methods: info' >&2; exit 1; fi
    echo "{\"foreground\":{\"name\":\"sbx\",\"pid\":90000$n,\"cwd\":\"/other/path\"}}" ;;
  *) exit 1 ;;
esac
STUB
  cat > "$tmp/terminals/ps" <<'STUB'
#!/usr/bin/env bash
case "$5" in
  900001) echo 'sbx exec -it personal-brain-antigravity.claude bash -l' ;;
  900002) echo 'sbx exec -it cooking-claude bash -l' ;;
  900003|900005) echo 'sbx exec -it rehab-app-all bash -l' ;;
  900004) echo '/opt/homebrew/bin/sbx exec -it rehab-app-all codex' ;;
  900006) echo 'sbx exec -it work--shop-all bash -l' ;;
  900007) echo "${OTHER_TAB:-sbx exec -it other-all make --name cooking-claude}" ;;
esac
STUB
  chmod +x "$tmp/terminals/"*
  bin/sbx-up -n rebuild-open > "$tmp/plan" 2>"$tmp/notices"
  test "$(grep -c '^sbx create ' "$tmp/plan")" -eq 6
  test "$(grep -c '^sbx create --name try--' "$tmp/plan")" -eq 3
  # Every test comes before the first tab is stopped.
  if sed '1,/^kill /d' "$tmp/plan" | grep -q 'try--'; then fail; fi
  test "$(grep -c '^sbx rm -f rehab-app-all ' "$tmp/plan")" -eq 1
  grep '^rex send ' "$tmp/plan" | tr -d '\\' > "$tmp/tabs"
  test "$(wc -l < "$tmp/tabs")" -eq 5
  grep -q 'block:2 .*sbx exec -it cooking-claude bash -l' "$tmp/tabs"
  grep -q 'block:4 .*sbx exec -it rehab-app-all codex resume' "$tmp/tabs"
  if grep -Eq 'work--|make --name|methods: info' "$tmp/plan" "$tmp/notices"; then fail; fi
  grep -q '^kill -HUP 900001' "$tmp/plan"
  # A tab's sbx ignores SIGTERM (it passes it on inside) but ends on SIGHUP, as on closing the tab.
  # Python resets SIGHUP to SIG_DFL (non-interactive runners may inherit SIG_IGN) and signals
  # readiness once both handlers are installed, avoiding a startup race before kill -TERM.
  source <(sed -n '/^wait_exit() {/,/^}/p' bin/sbx-up)
  rm -f "$tmp/sig-ready"
  python3 -c 'import signal, sys, time
signal.signal(signal.SIGTERM, signal.SIG_IGN)
signal.signal(signal.SIGHUP, signal.SIG_DFL)
open(sys.argv[1], "w").close()
time.sleep(30)' "$tmp/sig-ready" & pid=$!
  trap 'kill -KILL "$pid" 2>/dev/null || true' EXIT
  for _ in $(seq 1 50); do [ -e "$tmp/sig-ready" ] && break; sleep 0.1; done
  test -e "$tmp/sig-ready"
  kill -TERM "$pid"; sleep 0.2; kill -0 "$pid"
  kill -HUP "$pid"; wait_exit 20 "$pid"
  if wait_exit 1 $$ "$pid"; then fail "wait_exit missed a running process"; fi  # this shell is still running
  wait "$pid" 2>/dev/null || true
  trap - EXIT
  # Exercise the post-reopen check too. Only the test shell sees the fake kill.
  bash -c 'kill() { [ "$1" != -0 ]; }; source bin/sbx-up -y reopen' 2>"$tmp/notices"
  test "$(grep -c '^send ' "$tmp/sent")" -eq 5
  test -d "$tmp/rehab-app/.sbx-kits"
  # From here on a failure also shows what sbx-up said.
  trap 'rc=$?; echo "FAILED at ${BASH_SOURCE[0]:-$0}:${LINENO} (exit $rc): $BASH_COMMAND" >&2; cat "$tmp/notices" >&2' ERR
  # One new build fails: its sandbox and tabs stay, the others are rebuilt. The fake kill logs.
  open() { : > "$tmp/calls"; : > "$tmp/sent"; : > "$tmp/killed"
    bash -c 'kill() { echo "$*" >> "$HOME/killed"; [ "$1" != -0 ]; }; source bin/sbx-up -y "$@" rebuild-open' _ "$@" 2>"$tmp/notices"; }
  if FAIL_CREATE='try--[0-9a-f]*-cooking-claude' open; then fail; fi
  grep -q 'left as they are: cooking-claude' "$tmp/notices"
  if grep -qE '^(rm -f|create --name) cooking-claude' "$tmp/calls"; then fail; fi
  if grep -q 900002 "$tmp/killed" || grep -q cooking "$tmp/sent"; then fail; fi
  grep -q '^-HUP 900001$' "$tmp/killed"
  grep -q '^create --name rehab-app-all ' "$tmp/calls"
  test "$(grep -c '^send ' "$tmp/sent")" -eq 4
  # sr -t: tests every sandbox once, touches nothing else. sr -T: no tests.
  open -t
  test "$(grep -c '^create --name try--' "$tmp/calls")" -eq 3
  test ! -s "$tmp/killed" && test ! -s "$tmp/sent"
  if grep -vE '^((create --name|rm -f) try--|secret ls )' "$tmp/calls"; then echo "sr -t did more than test" >&2; exit 1; fi
  if FAIL_CREATE='try--[0-9a-f]*-cooking-claude' open -t; then fail; fi
  open -T
  if grep -q 'try--' "$tmp/calls"; then fail; fi
  test "$(grep -c '^create --name ' "$tmp/calls")" -eq 3
  # .sbx-kits/no-cache counts for its own project only, in the test build and the real one.
  touch "$tmp/rehab-app/.sbx-kits/no-cache"
  : > "$tmp/cache-env"
  open
  grep '^create ' "$tmp/cache-env" | sort | cmp - <(printf 'create %s\n' \
    'cooking-claude unset' 'personal-brain-antigravity.claude unset' 'rehab-app-all 0' \
    'try--cooking-claude unset' 'try--personal-brain-antigravity.claude unset' 'try--rehab-app-all 0' | sort)
  rm "$tmp/rehab-app/.sbx-kits/no-cache"
  # A project file: checked before any tab is stopped, then used for that project's sandbox only.
  file="$XDG_CONFIG_HOME/sbx-up/projects/rehab-app"
  printf 'path %s\nport 127.0.0.1:8000:8000\nsecret api.example.com X-Api-Key API_KEY rehab-key\n' "$tmp/rehab-app" > "$file"
  open
  test "$(grep -c '^secret set' "$tmp/calls")" -eq 1
  test "$(sed 's/ --kit .*//; s/ --host .*//' "$tmp/calls" | grep -E '^(secret set|create|port publish).* rehab-app-all( |$)')" = "secret set-custom --sandbox rehab-app-all
create --name rehab-app-all
port publish rehab-app-all 127.0.0.1:8000:8000/tcp4"
  if NO_ITEM=rehab-key open; then fail; fi
  grep -q 'left as they are: rehab-app-all' "$tmp/notices"
  if grep -qE '^-HUP 90000[345]$' "$tmp/killed" || grep -qE '^(rm|create).* rehab-app-all' "$tmp/calls"; then fail; fi
  grep -q '^create --name cooking-claude ' "$tmp/calls"
  bin/sbx-up -n rebuild-open > "$tmp/plan" 2>"$tmp/notices"
  grep -q '^sbx secret set-custom --sandbox rehab-app-all ' "$tmp/plan"
  grep -q '^sbx port publish rehab-app-all 127.0.0.1:8000:8000/tcp4' "$tmp/plan"
  rm "$file"
  # All fail: nothing is stopped or removed.
  if FAIL_CREATE='try--[^ ]*' open; then fail; fi
  test ! -s "$tmp/killed" && test ! -s "$tmp/sent"
  if grep -E '^rm ' "$tmp/calls" | grep -qv ' try--'; then fail; fi
  # Failing only after the test: the tab gets no command, the user gets the one to retry.
  if FAIL_CREATE=cooking-claude open; then fail; fi
  grep -q 'try again there: .* -y -C claude .*/cooking$' "$tmp/notices"
  test "$(grep -c '^send ' "$tmp/sent")" -eq 4
  for cmd in '-it rehab-app-all make' '-i rehab-app-all make' '-it -u root rehab-app-all make'; do
    if OTHER_TAB="sbx exec $cmd" bin/sbx-up -n rebuild-open > "$tmp/plan" 2>"$tmp/notices"; then fail; fi
    grep -q 'nothing stopped' "$tmp/notices"
    if grep -q '^kill ' "$tmp/plan"; then fail; fi
  done
  OTHER_TAB='sbx exec -it sealed-claude-test bash -l' bin/sbx-up -n reopen > "$tmp/plan" 2>"$tmp/notices"
  grep -q 'exec in sealed sandbox sealed-claude-test' "$tmp/notices"
  LS_JSON='[{"name":"cooking-claude","workspaces":["/missing"]}]' bin/sbx-up -n reopen > "$tmp/plan" 2>"$tmp/notices"
  if grep -q '^kill ' "$tmp/plan"; then fail; fi
)
# The prompt lists the mounts and the read-write repo's locks (it reads /dev/tty).
rc=0
run_in_pty $'n\n' bin/sbx-up -m "$tmp/p/notes" -m "$tmp/p/lib:rw" shell "$tmp/p/hub2" \
  > "$tmp/prompt" 2>&1 || rc=$?
test "$rc" -eq 1
grep -q 'not started' "$tmp/prompt"
grep -q 'notes (ro)' "$tmp/prompt"
grep -q 'lib (rw)' "$tmp/prompt"

# .sbx-kits/no-cache turns the file cache off for every sandbox sbx-up creates or starts there.
(
  mkdir -p "$tmp/cached/.sbx-kits"
  cached=$(cd -P "$tmp/cached" && pwd)
  prompt() { run_in_pty $'n\n' bin/sbx-up "$@" claude "$cached" > "$tmp/prompt" 2>&1 || true
    grep -q 'not started' "$tmp/prompt"; }
  for want in unset 0; do
    [ "$want" = unset ] || touch "$cached/.sbx-kits/no-cache"
    : > "$tmp/cache-env"
    bin/sbx-up -y claude "$cached" 2>/dev/null
    EXISTING="cached-claude=$cached" HISTORY=aGk= bin/sbx-up -y -r claude "$cached" 2>/dev/null
    cmp "$tmp/cache-env" <(printf "%s $want\n" 'run cached-claude' \
      'create try--cached-claude' 'create cached-claude' 'run cached-claude')
    bin/sbx-up -n claude "$cached" > "$tmp/dry"
    prompt
    if [ "$want" = 0 ]; then
      grep -q '^cache    off' "$tmp/prompt"
      grep -q '^export DOCKER_SANDBOXES_ENABLE_VIRTIOFS_CACHE=0' "$tmp/dry"
      # A reused sandbox keeps the mode it was created with.
      EXISTING="cached-claude=$cached" prompt
      grep -q '^cache    as created' "$tmp/prompt"
    elif grep -q '^cache \|VIRTIOFS' "$tmp/prompt" "$tmp/dry"; then fail; fi
  done
)

echo '  - uses: docker://registry.example.invalid/tool:latest' > "$tmp/.github/workflows/test.yml"
if bash .github/scripts/verify-action-shas.sh "$tmp" > "$tmp/result" 2>&1; then fail; fi
grep -q 'unsupported container action' "$tmp/result"

# Images used without FROM are pins too. Earlier stages and comments are not.
mkdir -p "$tmp/images"
cat > "$tmp/images/x.dockerfile" <<'EOF'
FROM --platform=linux/arm64 sbx/shell:1@sha256:aa AS Build
# COPY --from=comment/image /x /x
COPY --from=early /x /x
FROM scratch AS early
COPY --chmod=0755 --from=build /x /x
COPY --from=0 /x /x
COPY \
  --from="evil/copy:latest" /x /x
RUN --mount=type=bind,from=evil/mount,target=/x true
RUN --mount=from=$IMG,target=/x true
RUN --mount=type=bind,\
from=evil/joined,target=/x true
RUN --mount=type=bind,FROM=evil/upper,target=/x true
RUN --mount=from=evil/first,target==from=build true
COPY --fr\
# a comment does not end the line
om=evil/split /x /x
RUN --mount='from=evil/q,target=/x' true
RUN curl --proto '=https' --from=not/a-flag
EOF
printf 'FROM scratch AS real\nRUN <<E\nFROM scratch AS busybox\nE\nCOPY --from=busybox /x /x\n' > "$tmp/images/y.dockerfile"
printf '# syntax=evil/frontend\nFROM scratch\n' > "$tmp/images/z.dockerfile"
(
  source <(sed -n '/^list_pins() {/,/^}/p' .github/scripts/verify-image-signatures.sh)
  test "$(list_pins "$tmp/images" | cut -f2)" = 'sbx/shell:1@sha256:aa
early
unclear:--from="evil/copy:latest"
evil/mount
$IMG
evil/joined
evil/upper
evil/first
evil/split
unclear:--mount='"'"'from=evil/q,target=/x'"'"'
busybox
unclear:directive'
)

# The write token never meets third-party actions or scripts from the PR.
sed -n '/^  publish:/,$p' .github/workflows/update-hashes.yml > "$tmp/publish"
test "$(grep -c ': write' .github/workflows/update-hashes.yml)" -eq "$(grep -c ': write' "$tmp/publish")"
grep -q ': write' "$tmp/publish"
if grep -nE '^[ -]*uses:|bash (\./)?(scripts|tests|\.github)/' "$tmp/publish"; then echo "publish must only run base branch scripts" >&2; exit 1; fi

# Refreshed pins reach only the two pinned files, and only as valid values.
x64=$(printf 'a%.0s' {1..64}) arm64=$(printf 'b%.0s' {1..64})
fresh_pr() {
  rm -rf "$tmp/pr"; mkdir -p "$tmp/pr/shell-base"
  cp shell-base/{mise.lock,shell-base.dockerfile} "$tmp/pr/shell-base/"
  git -C "$tmp/pr" init -q; git -C "$tmp/pr" add .
  git -C "$tmp/pr" -c user.name=test -c user.email=test@example.invalid commit -qm pr
}
apply_pins() { (cd "$tmp/pr" && env LOCK="$(base64 < "$tmp/lock" | tr -d '\n')" SHA_X64="$x64" SHA_ARM64="$arm64" "$@" bash "$root/scripts/apply_refreshed_pins.sh" 2>/dev/null); }
sed 's/^checksum = .*/checksum = "sha256:new"/' shell-base/mise.lock > "$tmp/lock"
echo '# refreshed' >> "$tmp/lock"
fresh_pr
apply_pins
test "$(cat "$tmp/pr/changed_files.txt")" = 'shell-base/mise.lock
shell-base/shell-base.dockerfile'
cmp "$tmp/pr/shell-base/mise.lock" "$tmp/lock"
grep -q "linux-x64; MISE_SHA256=$x64 ;;" "$tmp/pr/shell-base/shell-base.dockerfile"
grep -q "linux-arm64; MISE_SHA256=$arm64 ;;" "$tmp/pr/shell-base/shell-base.dockerfile"
fresh_pr
for bad in SHA_X64='x/;e touch pwned;#' SHA_ARM64= LOCK= LOCK='%%'; do
  if apply_pins "$bad"; then echo "applied $bad" >&2; exit 1; fi
done
sed 's#https://github.com/[^/]*/#https://github.com/evil/#' "$tmp/lock" > "$tmp/evil-lock"
if cmp -s "$tmp/lock" "$tmp/evil-lock"; then fail "evil-lock matched lock"; fi
if apply_pins LOCK="$(base64 < "$tmp/evil-lock" | tr -d '\n')"; then echo "accepted another download source" >&2; exit 1; fi
echo safe > "$tmp/target"
fresh_pr; ln -sf "$tmp/target" "$tmp/pr/shell-base/mise.lock"
if apply_pins; then echo "wrote through a symlink" >&2; exit 1; fi
test "$(cat "$tmp/target")" = safe

# Simulate a refreshed lockfile. A failed gate must stop all API calls.
mkdir -p "$tmp/trusted/scripts" "$tmp/trusted/.github/scripts"
cp scripts/commit_via_api.sh "$tmp/trusted/scripts/"
cd "$tmp"
git init -q
mkdir -p shell-base .github/scripts
echo original > shell-base/mise.lock
git add shell-base
git -c user.name=test -c user.email=test@example.invalid commit -qm initial
export EXPECTED_SHA=$(git rev-parse HEAD)
export BRANCH=refresh REPO=example/test
echo updated > shell-base/mise.lock
echo shell-base/mise.lock > changed_files.txt
# The PR's own copies must not run: they would let anything pass.
printf 'touch "$HOME/pr-script-ran"\n' | tee .github/scripts/verify-action-shas.sh > .github/scripts/verify-image-signatures.sh
echo 'exit 0' > trusted/.github/scripts/verify-action-shas.sh
echo 'exit 1' > trusted/.github/scripts/verify-image-signatures.sh
cat > bin/gh <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$HOME/api"
case "$2" in
  */git/commits/*) echo tree ;;
  */git/commits) cat > "$HOME/commit"; echo new ;;
  */git/trees) cat >/dev/null; echo tree ;;
  */git/blobs) echo blob ;;
  */git/refs/*) exit 1 ;; # branch advanced
  *) exit 2 ;;
esac
STUB
chmod +x bin/gh
if bash trusted/scripts/commit_via_api.sh; then fail; fi
test ! -e api
echo 'exit 0' > trusted/.github/scripts/verify-image-signatures.sh
if bash trusted/scripts/commit_via_api.sh; then fail; fi
grep -q "$EXPECTED_SHA" commit
grep -q 'force=false' api
if grep -q statuses api; then fail; fi
test ! -e pr-script-ran

# Exercise the real path lookup from below the checkout. Never contact GitHub.
mkdir push
cd push
git init -q -b feature
git remote add origin https://github.com/simbados/sandbox-templates.git
git -c user.name=test -c user.email=test@example.invalid commit -qm base --allow-empty
mkdir sub
echo test > sub/tool
chmod +x sub/tool
git add sub/tool
git -c user.name=test -c user.email=test@example.invalid commit -qm tool
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$2" in
  */git/ref/*) echo "${TIP:-}"; exit ;;
  */git/commits/*) echo tree; exit ;;
  */git/*) echo "$*" >> "$HOME/writes" ;;
  *) echo "${DEFAULT_BRANCH:-main}"; exit ;;
esac
case "$2" in

  */git/blobs) cat >/dev/null; echo blob ;;
  */git/trees) cat > "$HOME/tree"; echo tree ;;
  */git/commits) cat > "$HOME/commit.json"; echo '{"sha":"new","verification":{"verified":true}}' ;;
  */git/refs|*/git/refs/*) exit 0 ;;
  *) exit 2 ;;
esac
STUB
cd sub
GIT_ALLOW_PROTOCOL=file bash "$root/personal/config/git/gh-push-verified" --base HEAD~1 -m test > "$tmp/output" 2>&1
jq -e '.tree[0].mode == "100755" and .tree[0].path == "sub/tool"' "$tmp/tree" >/dev/null
grep -q 'did not sync' "$tmp/output"
if grep -q 'git reset' "$tmp/output"; then fail; fi

# Existing branches have their remote objects locally. Keep fetch offline.
(
  export GIT_ALLOW_PROTOCOL=file GIT_CONFIG_GLOBAL="$tmp/push-global"
  git() {
    if [ "$1" = fetch ]; then return 0; fi
    command git "$@"
  }
  export -f git
  export TIP
  TIP=$(git rev-parse HEAD~1)
  git update-ref refs/remotes/origin/main "$TIP"
  check_push() {
    local expected=$1 rc=0
    shift
    : > "$tmp/writes"
    bash "$root/personal/config/git/gh-push-verified" "$@" > "$tmp/output" 2>&1 || rc=$?
    if [ "$expected" = refused ]; then
      test "$rc" = 1
      test ! -s "$tmp/writes"
      grep -q 'refusing' "$tmp/output"
    else
      test "$rc" = 0
      grep -q "/git/refs/heads/$expected$" "$tmp/writes"
    fi
  }
  check_push 'feature -X PATCH -f sha=new -F force=false'
  check_push 'feature -X PATCH -f sha=new -F force=true' -f
  # The co-author from the git config is added once, to given and default messages.
  coauthor=$(git config -f "$root/personal/config/git/gitconfig" verifiedpush.coauthor)
  test "$coauthor" = 'simbados <22945705+simbados@users.noreply.github.com>'
  check_message() { # EXPECTED [gh-push-verified arguments]
    local want=$1; shift
    check_push 'feature -X PATCH -f sha=new -F force=false' "$@"
    diff <(printf '%s\n' "$want") <(jq -r .message "$tmp/commit.json")
  }
  other='Co-Authored-By: Claude <noreply@anthropic.com>'
  check_message 'no config' -m 'no config'
  git config --global verifiedpush.coauthor "$coauthor"
  trailer="Co-authored-by: $coauthor"
  check_message $'tool\n\n'"$trailer"
  check_message $'[fix] a: b\n\n'"$trailer" -m '[fix] a: b'
  check_message $'a\n\ntext\n---\nmore\n\n'"$trailer" -m $'a\n\ntext\n---\nmore'
  check_message $'a\n\n'"$other"$'\n'"$trailer" -m $'a\n\n'"$other"
  check_message $'a\n\n'"$trailer"$'\n'"$other" -m $'a\n\n'"$trailer"$'\n'"$other"
  check_message $'a\n\nCo-Authored-By: '"$coauthor" -m $'a\n\nCo-Authored-By: '"$coauthor"
  # Next to a line that git doesn't take for a trailer: still there, and the rest isn't rewritten.
  check_message $'a\n\nCloses #42\n'"$trailer" -m $'a\n\nCloses #42\n'"$trailer"
  check_message $'a\n\nhttps://example.invalid/x\n\n'"$trailer" -m $'a\n\nhttps://example.invalid/x\n\n'
  git branch -m main
  key=verifiedpush.allowDefaultBranch
  check_push refused
  git config --global "$key" true
  check_push refused
  git config --global --unset "$key"
  check_push refused --branch master
  DEFAULT_BRANCH=production check_push refused --branch production
  git config --local "$key" true
  check_push 'main -X PATCH -f sha=new -F force=false'
  check_push refused -f
  check_push refused --force --branch master
  DEFAULT_BRANCH=production check_push refused --force --branch production
  TIP=$(git -c user.name=test -c user.email=test@example.invalid commit-tree HEAD^{tree} -p "$TIP" -m remote)
  : > "$tmp/writes"
  rc=0
  bash "$root/personal/config/git/gh-push-verified" > "$tmp/output" 2>&1 || rc=$?
  test "$rc" = 1
  test ! -s "$tmp/writes"
  grep -q 'commits not in local HEAD' "$tmp/output"
  if grep -q 'pass -f' "$tmp/output"; then fail; fi
  rc=0
  bash "$root/personal/config/git/gh-push-verified" --branch feature > "$tmp/output" 2>&1 || rc=$?
  test "$rc" = 1
  test ! -s "$tmp/writes"
  grep -q 'pass -f' "$tmp/output"
)

# sbx-gh-token asks GitHub for exactly these permissions and repos. Fake Keychain, key and GitHub.
(
  bin="$tmp/token-bin"; mkdir "$bin"; export PATH="$bin:$PATH" USER=me
  printf '#!/usr/bin/env bash\necho "-----BEGIN dummy"\n' > "$bin/security"
  printf '#!/usr/bin/env bash\ncat >/dev/null; echo dummy\n' | tee "$bin/openssl" > "$bin/xxd"
  cat > "$bin/curl" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
for url in "$@"; do :; done
echo "$url" >> "$HOME/urls"
case "$url" in
  */app/installations) echo '[{"id":7}]' ;;
  */installation) echo '{"id":7}' ;;
  */access_tokens) while [ "$1" != -d ]; do shift; done; echo "$2" > "$HOME/body"; echo '{"token":"dummy-token"}' ;;
esac
STUB
  chmod +x "$bin"/*
  asks() { # EXPECTED_URL EXPECTED_BODY [sbx-gh-token arguments]
    local url=$1 body=$2; shift 2
    rm -f "$tmp/urls" "$tmp/body"
    test "$(bash "$root/bin/sbx-gh-token" "$@")" = dummy-token
    test "$(head -n 1 "$tmp/urls")" = "https://api.github.com/$url"
    jq -e --argjson want "$body" '. == $want' "$tmp/body" >/dev/null
  }
  write='"permissions":{"contents":"write","pull_requests":"write","issues":"write","checks":"read","statuses":"read","metadata":"read"}'
  read='"permissions":{"contents":"read","metadata":"read"}'
  asks app/installations "{$write}"
  asks repos/me/shop/installation "{$write,\"repositories\":[\"shop\"]}" me/shop
  asks repos/me/shop/installation "{$read,\"repositories\":[\"shop\"]}" --read me/shop
  asks repos/Me/lib.x/installation "{$read,\"repositories\":[\"shop\",\"lib.x\"]}" --read me/shop Me/lib.x
  rm "$tmp/urls"
  for args in --read '--read me' '--read me/shop you/lib' '--read me/shop --read' '--read me/a/b' 'me/shop me/lib' 'me/shop --read' --write; do
    rc=0; (IFS=' '; bash "$root/bin/sbx-gh-token" $args) >/dev/null 2>&1 || rc=$?
    test "$rc" = 2 || fail "sbx-gh-token $args: $rc"
  done
  test ! -e "$tmp/urls"
)

# A dummy bearer value must arrive only on stdin.
curl() {
  [[ "$*" != *dummy-jwt* ]] || return 1
  grep -qx 'Authorization: Bearer dummy-jwt'
}
source <(sed -n '/^gh_app_api() {/,/^}/p' "$root/bin/sbx-gh-token")
JWT=dummy-jwt gh_app_api https://api.example.invalid >/dev/null
