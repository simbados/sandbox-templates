#!/usr/bin/env bash
# Run from the repository root with bash tests/scripts.sh.
set -euo pipefail

for script in bin/* scripts/*.sh .github/scripts/*.sh shell-base/config/git/gh-push-verified tests/*.sh; do
  bash -n "$script"
done

root=$PWD
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME=$tmp XDG_STATE_HOME=$tmp/state XDG_CONFIG_HOME=$tmp/config XDG_CACHE_HOME=$tmp/cache
export PATH="$tmp/bin:$PATH"
mkdir -p "$tmp"/{bin,a/shop/.git,b/shop,sealed,linked,hooked/.git/hooks,fresh,.github/workflows}
cat > "$tmp/bin/sbx" <<'STUB'
#!/usr/bin/env bash
# EXISTING="name=workspace": the one sandbox sbx ls reports (an empty workspace: none known).
# LS_JSON: raw output instead. LS_LATER: raw output from the second ls on.
if [[ $1 == ls ]]; then
  n=$(($(cat "$HOME/ls-count" 2>/dev/null || echo 0) + 1)); echo "$n" > "$HOME/ls-count"
  if [[ -n ${LS_LATER:-} && $n -gt 1 ]]; then
    echo "$LS_LATER"
  elif [[ -n ${LS_JSON:-} ]]; then
    echo "$LS_JSON"
  elif [[ -n ${EXISTING:-} ]]; then
    jq -n --arg n "${EXISTING%%=*}" --arg w "${EXISTING#*=}" \
      '[{name: $n, workspaces: (if $w == "" then [] else [$w] end)}]'
  else
    echo '[]'
  fi
else echo "$*" >> "$HOME/calls"; fi
STUB
cat > "$tmp/bin/chflags" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$HOME/flags"
STUB
chmod +x "$tmp/bin/"*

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
grep -q '.git/hooks' "$tmp/flags"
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
# A sandbox that appears while the prompt waits must stop sbx-up (the prompt reads /dev/tty).
rm -f "$tmp/ls-count"
: > "$tmp/calls"
fresh=$(cd -P "$tmp/fresh" && pwd)
if printf 'y\n' | LS_LATER='[{"name":"fresh-shell","workspaces":["/elsewhere"]}]' \
   python3 -c 'import pty, sys; sys.exit(pty.spawn(sys.argv[1:]) >> 8)' bin/sbx-up shell "$fresh" \
   > "$tmp/error" 2>&1; then
  echo "Expected rejection after the prompt" >&2; exit 1
fi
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
grep -q '^run --name sealed-antigravity.claude --rm ' "$tmp/calls"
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
ln -s "$root/agents" "$tmp/p/outer/tpl/agents"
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
grep -q "^run --name hub2-shell --kit [^ ]* $root/shell-base $p/hub2 -- -l$\\|^run --name hub2-shell $root/shell-base $p/hub2 -- -l$" "$tmp/calls"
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
SBX_TEMPLATES_DIR="$tmp/p/outer/tpl" bin/sbx-up -y -m "$tmp/p/outer" shell "$tmp/p/hub"
grep -q " $p/hub $p/outer:ro -- -l$" "$tmp/calls"
SBX_TEMPLATES_DIR="$tmp/p/outer/tpl" refuse -m "$tmp/p/outer:rw" shell "$tmp/p/hub"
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
source <(sed -n '/^inside() {/,/^}/p' bin/sbx-up)
inside "$tmp/p/hub/sub" "$tmp/p/./hub"
! inside "$tmp/p/notes" "$tmp/p/hub"
! inside relative/path "$tmp/p"
source <(sed -n '/^contains() {/,/^}/p' bin/sbx-up)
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
# Characters the shell would act on survive the eval: quote, $, ;, glob, backslash.
odd="$tmp/p/it's\$HOME;*\\x"
mkdir -p "$odd"
odd=$(cd -P "$odd" && pwd)
: > "$tmp/calls"
bin/sbx-up -y -m "$odd" shell "$tmp/p/hub2"
grep -qF " $odd:ro -- -l" "$tmp/calls"
eval "set -- $(recorded_mounts hub2-shell)"
test "$#" = 2 && test "$2" = "$odd:ro"
# The prompt lists the mounts and the read-write repo's locks (it reads /dev/tty).
printf 'n\n' | python3 -c 'import pty, sys; sys.exit(pty.spawn(sys.argv[1:]) >> 8)' \
  bin/sbx-up -m "$tmp/p/notes" -m "$tmp/p/lib:rw" shell "$tmp/p/hub2" > "$tmp/prompt" 2>&1 || true
grep -q 'notes (ro)' "$tmp/prompt"
grep -q 'lib (rw)' "$tmp/prompt"

echo '  - uses: docker://registry.example.invalid/tool:latest' > "$tmp/.github/workflows/test.yml"
if bash .github/scripts/verify-action-shas.sh "$tmp" > "$tmp/result" 2>&1; then exit 1; fi
grep -q 'unsupported container action' "$tmp/result"

# Simulate a refreshed lockfile. A failed gate must stop all API calls.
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
echo 'exit 0' > .github/scripts/verify-action-shas.sh
echo 'exit 1' > .github/scripts/verify-image-signatures.sh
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
if bash "$root/scripts/commit_via_api.sh"; then exit 1; fi
test ! -e api
echo 'exit 0' > .github/scripts/verify-image-signatures.sh
if bash "$root/scripts/commit_via_api.sh"; then exit 1; fi
grep -q "$EXPECTED_SHA" commit
grep -q 'force=false' api
if grep -q statuses api; then exit 1; fi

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
  */git/ref/*) exit 1 ;;
  */git/commits/*) echo tree ;;
  */git/blobs) cat >/dev/null; echo blob ;;
  */git/trees) cat > "$HOME/tree"; echo tree ;;
  */git/commits) cat >/dev/null; echo '{"sha":"new","verification":{"verified":true}}' ;;
  */git/refs) exit 0 ;;
  *) echo main ;;
esac
STUB
cd sub
GIT_ALLOW_PROTOCOL=file bash "$root/shell-base/config/git/gh-push-verified" --base HEAD~1 -m test > "$tmp/output" 2>&1
jq -e '.tree[0].mode == "100755" and .tree[0].path == "sub/tool"' "$tmp/tree" >/dev/null
grep -q 'did not sync' "$tmp/output"
if grep -q 'git reset' "$tmp/output"; then exit 1; fi

# A dummy bearer value must arrive only on stdin.
curl() {
  [[ "$*" != *dummy-jwt* ]] || return 1
  grep -qx 'Authorization: Bearer dummy-jwt'
}
source <(sed -n '/^gh_app_api() {/,/^}/p' "$root/bin/sbx-gh-token")
JWT=dummy-jwt gh_app_api https://api.example.invalid >/dev/null
