#!/usr/bin/env bash
# Builds every kit from its descriptor, as sbx does, stacks the mixins on shell-base and checks the
# result as the agent user. Needs Docker and network. Run from the repository root:
#   bash tests/images.sh             => builds sbt-*:latest images for this machine's architecture
#   bash tests/images.sh --no-cache  => arguments go to `docker build`
set -euo pipefail

build() { # NAME DIR [docker build arguments]
  local name=$1 dir=$2
  shift 2
  echo "== build $name"
  docker build --progress=plain "$@" -t "sbt-$name" -f "$dir/$(basename "$dir").yaml" "$dir"
}
# The quick mixins first: a broken descriptor fails before the slow base build.
build personal personal "$@"
build brain addons/brain "$@"
build browser addons/browser "$@"
build project project-template/.sbx-kits/project "$@"
build shell-base shell-base "$@"

echo "== stack the mixins on shell-base"
docker build -q -t sbt-stack - <<'EOF'
FROM sbt-shell-base
COPY --from=sbt-personal / /
COPY --from=sbt-brain / /
COPY --from=sbt-browser / /
EOF

echo "== check"
want() { sed -nE "s/^$1 = \"([^\"]+)\".*/\1/p" shell-base/mise.toml; }
# -i: the script comes from stdin. No network: nothing may be fetched at this point.
docker run --rm -i --network none -e NODE="$(want node)" -e HELIX="$(want helix)" sbt-stack -l <<'EOF'
set -eEuo pipefail
trap 'echo "FAILED: $BASH_COMMAND" >&2' ERR
cd /
test "$(id -un)" = agent
test -n "$NODE" && test "$(node --version)" = "v$NODE"
test -n "$HELIX" && [[ "$(hx --version)" == "helix $HELIX "* ]]
for tool in mise uv npm fish jq git gh vim pager python3 gpg docker; do command -v "$tool" >/dev/null; done
fish -c true

# Package hardening reaches the tools.
test "$(npm config get ignore-scripts)" = true
test "$(npm config get min-release-age)" = 7
if grep -RnE '^[^#]*http://' /etc/apt/sources.list.d; then false; fi

# Mixins must not hide the base's folders or take over the home directory.
jq -e '.permissions.deny | length > 0' /etc/claude-code/managed-settings.json >/dev/null
jq -e '.env | .CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC == "1" and .DISABLE_TELEMETRY == "1" and .DISABLE_ERROR_REPORTING == "1"
  and .CLAUDE_CODE_ENABLE_TELEMETRY == "0"' /etc/claude-code/managed-settings.json >/dev/null
jq -e .hooks /etc/claude-code/managed-settings.d/brain.json >/dev/null
test -r /etc/codex/config.toml
# Telemetry is off, next to the personal mixin's Codex config, and agent can't change that.
test "$DO_NOT_TRACK" = 1
python3 - <<'PY'
import tomllib
need = tomllib.load(open("/etc/codex/requirements.toml", "rb"))
assert need["feedback"]["enabled"] is False
assert {need["otel"][k] for k in ("exporter", "trace_exporter", "metrics_exporter")} == {"none"}
assert need["features"]["statsig_gates"] is False
assert tomllib.load(open("/etc/codex/managed_config.toml", "rb")) == {"analytics": {"enabled": False}}
PY
for file in /etc/claude-code/managed-settings.json /etc/codex/{requirements,managed_config}.toml; do test ! -w "$file"; done
jq -e '.showFeedbackSurvey == false' ~/.gemini/antigravity-cli/settings.json >/dev/null
jq -e . /etc/codex/hooks.json >/dev/null
test -z "$(find /home/agent -maxdepth 2 ! -user agent -print -quit)"

# agy finds the skills and hooks through shell-base's links.
for skill in scan-dependencies cross-review brain page-test; do test -r ~/.gemini/config/skills/$skill/SKILL.md; done
jq -e 'length > 0' ~/.gemini/config/hooks.json >/dev/null
brain --help >/dev/null

# page-test: its files are there, and the lockfile matches. The browsers are pulled on first use, not here.
page-test -h >/dev/null
test -r /usr/share/browser/skills/page-test/SKILL.md && test -r /usr/share/browser/run.py
grep -q '@sha256:' /usr/share/browser/image.ref
uv export -q --project /usr/share/browser --frozen --offline --no-python-downloads --no-emit-project | grep -q '^playwright=='

# The personal install hook works on the real base.
install-personal
jq -e '.showFeedbackSurvey == false and .toolPermission == "always-proceed"' ~/.gemini/antigravity-cli/settings.json >/dev/null
for file in ~/.claude/AGENTS.md ~/.codex/AGENTS.md; do
  grep -q scan-dependencies "$file"
  tail -n 1 "$file" | cmp - <(tail -n 1 /usr/share/personal/AGENTS.md)
done
echo "image checks passed ($(uname -m))"
EOF
