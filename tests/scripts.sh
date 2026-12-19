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
mkdir -p "$tmp"/{bin,a/shop/.git,b/shop,sealed,linked,.github/workflows}
cat > "$tmp/bin/sbx" <<'STUB'
#!/usr/bin/env bash
# EXISTING="name=workspace": the one sandbox sbx ls reports (an empty workspace: none known).
if [[ $1 == ls ]]; then
  if [[ -n ${EXISTING:-} ]]; then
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
ln -s missing "$tmp/b/shop/.sbx-kits"
refuse shell "$tmp/b/shop"
grep -q 'symlink' "$tmp/error"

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
