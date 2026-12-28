#!/usr/bin/env bash
# Runs the browser add-on's page-test for real: downloads the browser image (about 1 GB, 4 GB on disk)
# and the playwright package, tests a page in both engines and tries to break out of the container.
# Needs Docker and network. Run from the repository root: bash tests/page-test.sh
set -eEuo pipefail
trap 'echo "FAILED at tests/page-test.sh:$LINENO: $BASH_COMMAND" >&2' ERR

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/share" "$tmp/cache" "$tmp/out" "$tmp/my page"
export PATH="$tmp/bin:$PATH" XDG_CACHE_HOME="$tmp/cache" TMPDIR="$tmp/out"
cp addons/browser/{image.ref,run.py,pyproject.toml,uv.lock} "$tmp/share/"
sed "s|^SHARE=.*|SHARE=$tmp/share|" addons/browser/page-test > "$tmp/bin/page-test"

# Without uv (GitHub's runners): the one in our pinned base image, which can only reach $tmp.
if ! command -v uv >/dev/null; then
  base=$(sed -n 's/^FROM \(sbx\/shell:[^ ]*@sha256:[0-9a-f]*\).*/\1/p' shell-base/shell-base.dockerfile)
  test -n "$base"
  cat > "$tmp/bin/uv" <<STUB
#!/usr/bin/env bash
exec docker run --rm --user "\$(id -u):\$(id -g)" -e HOME="$tmp/cache" -v "$tmp:$tmp" --entrypoint uv "$base" "\$@"
STUB
fi
chmod +x "$tmp/bin"/*

cat > "$tmp/my page/index.html" <<'HTML'
<!doctype html><html lang="en"><meta name="viewport" content="width=device-width">
<style>@media (prefers-color-scheme: dark) { body { background: #111; color: #eee } }</style>
<h1>Shopping</h1><button onclick="localStorage.n = +(localStorage.n || 0) + 1; n.textContent = localStorage.n">Add</button>
<b id="n">0</b></html>
HTML

echo "== the example in the skill"
awk '/^```python/ { f = 1; next } /^```/ { if (f) exit } f' addons/browser/skills/page-test/SKILL.md > "$tmp/example.py"
rc=0; page-test "$tmp/example.py" "$tmp/my page" > "$tmp/log" || rc=$?
cat "$tmp/log"

echo "== the image's Python is the one the package is installed for"
want=$(sed -nE 's/^requires-python = "==([0-9]+\.[0-9]+)\.\*".*/\1/p' addons/browser/pyproject.toml)
got=$(docker run --rm --pull never --network none "$(grep -v '^#' addons/browser/image.ref)" \
  python3 -c 'import sys; print("%d.%d" % sys.version_info[:2])')
if [ "$got" != "$want" ] || ! grep -qF -- "--python-version $want " addons/browser/page-test; then
  echo "the image has Python $got: change pyproject.toml ($want), uv.lock and --python-version in page-test" >&2; exit 1
fi
# Only now: with another Python the example fails too, with a message that doesn't say why.
test "$rc" = 0
out=$(sed -n 's/^page-test: output in //p' "$tmp/log")
for shot in {chromium,webkit}-{light,dark}.png; do test -s "$out/$shot"; done

echo "== no way out of the container"
cat > "$tmp/breakout.py" <<'PY'
import os
import socket
from playwright.sync_api import sync_playwright


def refused(what, action):
    try:
        action()
    except Exception as e:
        print(f"refused: {what} ({str(e).splitlines()[0][:80]})")
    else:
        raise SystemExit(f"NOT REFUSED: {what}")


refused("connect to 1.1.1.1", lambda: socket.create_connection(("1.1.1.1", 443), 5))
refused("resolve example.com", lambda: socket.getaddrinfo("example.com", 443))
refused("write to FOLDER", lambda: open("/page/x", "w"))
refused("delete in FOLDER", lambda: os.remove("/page/index.html"))
refused("write to the package", lambda: open("/site/x", "w"))
refused("change the system", lambda: open("/x", "w"))
assert os.listdir("/sys/class/net") == ["lo"], "has a network interface"
assert os.getuid() != 0, "runs as root"
status = open("/proc/self/status").read()
assert "CapBnd:\t0000000000000000" in status and "NoNewPrivs:\t1" in status, status
assert not os.path.exists("/var/run/docker.sock"), "Docker's socket is there"
# PID 1 has what Docker passed in, the script only what page-test sets.
assert "dummy-password" not in open("/proc/1/environ").read() + str(os.environ), "sees the proxy settings"

with sync_playwright() as p:
    for engine in (p.chromium, p.webkit):
        browser = engine.launch()
        page = browser.new_page()
        refused(f"{engine.name} opens example.com", lambda: page.goto("https://example.com", timeout=10000))
        a, b = browser.new_context().new_page(), browser.new_context().new_page()
        a.goto(PAGE_URL)
        b.goto(PAGE_URL)
        a.get_by_role("button", name="Add").click()
        assert (a.inner_text("#n"), b.inner_text("#n")) == ("1", "0"), "the contexts share storage"
        browser.close()
PY
mkdir "$tmp/docker-config"
echo '{"proxies":{"default":{"httpProxy":"http://u:dummy-password@proxy.invalid:1"}}}' > "$tmp/docker-config/config.json"
DOCKER_CONFIG="$tmp/docker-config" page-test "$tmp/breakout.py" "$tmp/my page"
test "$(ls -A "$tmp/my page")" = index.html

echo "== time limit"
echo 'import time; time.sleep(60)' > "$tmp/slow.py"
rc=0; page-test -t 2 "$tmp/slow.py" "$tmp/my page" || rc=$?
test "$rc" = 124
echo "page-test works ($(uname -m))"
