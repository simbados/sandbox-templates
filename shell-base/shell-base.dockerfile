# Docker's hardened shell sandbox (Debian 13, Docker engine included): https://hub.docker.com/r/sbx/shell
# Layer order is build-cache order: slow, rarely changing steps (apt, mise, mise install) come first,
# and small, often edited files (config, agent guidance, skills) come last.
FROM sbx/shell:1.1.0@sha256:f75a445b85f15e0713b935c684c37b90acfa25569b0c1e095d28a9b6612adbe6

# The base image ships the agent user; switch to it before ~ is touched below.
# Idempotent if an earlier fragment already switched to agent.
USER agent

# npm presets as environment variables, so they apply to every user and every HOME. npm finds the
# ~/.npmrc below only through $HOME, and its global npmrc location depends on which npm runs (the
# mise shim picks mise's npm only with the agent's HOME).
# Environment variables beat every .npmrc, so a project's .npmrc cannot loosen them; pass a flag
# such as --ignore-scripts=false on the command line for a one-off exception.
# Only npm 11+ knows min-release-age; older npm versions ignore it silently. allow-git=root: only
# the project's own package.json may use git dependencies (npm 11 defaults to all, npm 12 to none).
ENV NPM_CONFIG_MIN_RELEASE_AGE=7 \
    NPM_CONFIG_IGNORE_SCRIPTS=true \
    NPM_CONFIG_UPDATE_NOTIFIER=false \
    NPM_CONFIG_ALLOW_GIT=root \
    NPM_CONFIG_ALLOW_DIRECTORY=root \
    NPM_CONFIG_ALLOW_FILE=root \
    NPM_CONFIG_ALLOW_REMOTE=root

# YARN_ENABLE_SCRIPTS=false is yarn's (4+, Berry) default; set as an environment variable anyway,
# like npm's ignore-scripts above, so a project's .yarnrc.yml can't turn install scripts on.
ENV YARN_ENABLE_SCRIPTS=false

# The same 7-day minimum release age for every package manager a project may bring in through its
# mixin, as user-level config files only, so a project's own config can still set its own value
# (e.g. a fixed date for reproducible resolution, or a shorter age for an urgent fix). Each file
# applies only with the agent's HOME, like ~/.npmrc. All of them in one layer:
# - ~/.npmrc: npm's presets above, for tools other than npm that read only the file.
# - pnpm: minimumReleaseAge in minutes (10080 = 7 days); pnpm-workspace.yaml overrides it.
# - uv: a project's pyproject.toml or uv.toml overrides it. A uv.lock made without exclude-newer
#   (e.g. on the host) counts as outdated here; `UV_EXCLUDE_NEWER=false uv sync --locked`
#   installs it anyway, or set exclude-newer in the project and run `uv lock`.
# - pip (26.1+; the base image ships 26.3): only files uploaded at least 7 days ago. pip has no
#   project config file; a venv's pip.conf or --uploaded-prior-to overrides it. pip 26.0 knows
#   the option but not the P<n>D form and fails, so recreate venvs that pin it.
# - cargo (Rust 1.100+; none in the image, so untested here): $CARGO_HOME/config.toml, ~/.cargo
#   by default; a project's .cargo/config.toml overrides it. Versions published less than 7 days
#   ago are ignored unless already in Cargo.lock.
# - yarn (4.12+, Berry; Classic 1.x has no age gate; none in the image, so untested here): the
#   ~/.yarnrc.yml in the home folder; a project's .yarnrc.yml overrides it.
# - bun (1.3+): minimumReleaseAge in seconds (604800 = 7 days); a project's bunfig.toml overrides it.
RUN <<'SH'
set -eu
mkdir -p ~/.config/pnpm ~/.config/uv ~/.config/pip ~/.cargo
cat <<'EOF' >> ~/.npmrc
min-release-age=7
ignore-scripts=true
update-notifier=false
allow-git=root
allow-directory=root
allow-file=root
allow-remote=root
EOF
cat <<'EOF' > ~/.config/pnpm/config.yaml
minimumReleaseAge: 10080

minimumReleaseAgeStrict: true

trustPolicy: no-downgrade

blockExoticSubdeps: true
EOF
cat <<'EOF' > ~/.config/uv/uv.toml
exclude-newer = "7 days"
EOF
cat <<'EOF' > ~/.config/pip/pip.conf
[global]
uploaded-prior-to = P7D
EOF
cat <<'EOF' > ~/.cargo/config.toml
[registry]
global-min-publish-age = "7 days"
EOF
cat <<'EOF' > ~/.yarnrc.yml
npmMinimalAgeGate: 7d
EOF
cat <<'EOF' > ~/.bunfig.toml
[install]
minimumReleaseAge = 604800
EOF
SH

# apt over HTTPS and without retries. The base image (sbx/shell, Debian 13) lists Debian's archive
# and Docker's hardened package repo (dhi.io) as http:// sources in /etc/apt/sources.list.d/*.sources.
# apt checks package signatures either way; HTTPS keeps a man-in-the-middle from serving anything
# at all, and no retries closes the hole where apt trusted a tampered package on a retried
# download. Changing APT_BUMP_DATE re-runs this step and the ones after it.
# The check after the sed fails the build if any source still uses http://, also in a
# sources.list or *.list file the sed doesn't touch (a future base image could add one), or if
# grep can't read them (only exit status 1, no match, passes).
ARG APT_BUMP_DATE=2026-11-22
RUN echo 'Acquire::Retries "0";' | sudo tee /etc/apt/apt.conf.d/99-no-retries && \
    dpkg -s ca-certificates >/dev/null && \
    sudo sed -i 's|http://|https://|g' /etc/apt/sources.list.d/*.sources && \
    grep -h '^URIs' /etc/apt/sources.list.d/*.sources && \
    { grep -RniE '^[^#]*http://' /etc/apt/sources.list.d $(ls -d /etc/apt/sources.list 2>/dev/null); \
      [ $? -eq 1 ] || { echo "apt sources above still use http:// (or can't be read)" >&2; exit 1; }; } && \
    apt-config dump | grep Acquire::Retries

# libatomic1 is a runtime library mise's node binaries need ("libatomic.so.1: cannot open shared
# object file") that the minimal base image leaves out. The base image installs packages without
# running their setup scripts, so /etc/shells is missing (fish's postinst runs add-shell and fails
# without it; update-shells creates it from /usr/share/debianutils/shells*), and so are the links
# those scripts normally register: vim/vi (vim is shipped only as /usr/bin/vim.basic) and `pager`,
# a link to less that Debian's git (and man) page through; without it `git diff` fails with
# "cannot run pager".
RUN sudo update-shells && \
    sudo apt-get update && \
    sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends libatomic1 fish && \
    sudo rm -rf /var/lib/apt/lists/* && \
    sudo ln -sf /usr/bin/vim.basic /usr/local/bin/vim && \
    sudo ln -sf /usr/bin/vim.basic /usr/local/bin/vi && \
    sudo ln -sf /usr/bin/less /usr/local/bin/pager

# Upgrades the base image's packages to the current Debian and DHI updates (security fixes
# published since the image was built). Like every layer it is cached: it only re-runs when an
# earlier layer changes, e.g. a base image bump. Noninteractive and keeping existing config
# files, so a changed conffile can't stall the build. Change APT_UPGRADE_DATE to force a fresh
# upgrade: a changed ARG invalidates the cache from this step on (a comment doesn't, Docker
# ignores comments when matching layers).
ARG APT_UPGRADE_DATE=2026-11-22
RUN sudo apt-get update && \
    sudo env DEBIAN_FRONTEND=noninteractive apt-get upgrade -y \
      -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold && \
    sudo rm -rf /var/lib/apt/lists/*

# mise (https://mise.jdx.dev) installs the image's tools, configured via shell-base/mise.toml.
# mise itself comes from GitHub Releases, GPG-verified against mise's release-signing key -
# deliberately not `curl | sh`.
#
# keys/mise-release.asc fingerprint 24853EC9F655CE80B48E6C3A8B81C9D17413A06D - confirmed against
# two independent sources: https://mise.jdx.dev/installing-mise.html quotes this exact fingerprint
# for verifying the mise.run install script, and it matches the key ID computed locally from the
# "Release gpg key" block published in https://github.com/jdx/mise/blob/main/SECURITY.md ("used to
# sign deb releases and the SHASUMS files contained within releases").
#
# Each release's SHASUMS256.asc is a GPG clearsigned checksum manifest (not a detached signature
# over a separate file), so `gpg --verify` on it alone is both correct and sufficient - the
# checksum lines are read from `gpg --decrypt`'s output, which holds only the signed body, so text
# outside the clearsigned block can't inject a hash (same as .github/workflows/update-hashes.yml). See
# https://mise.jdx.dev/installing-mise.html#github-releases. A hardcoded MISE_SHA256 pin below is
# checked in addition to the live GPG verification,
# so a build always gets the exact same reviewed bytes rather than "whatever is currently signed".
#
# Requires curl and gnupg, which the base image ships. --proto '=https' also covers GitHub's
# redirect to its download host, so neither download can be downgraded to plain HTTP.
COPY --chown=agent:agent keys/mise-release.asc /tmp/mise-release.asc

RUN set -eu; \
    MISE_VERSION=2026.12.10; \
    case "$(uname -m)" in \
        x86_64) MISE_PLATFORM=linux-x64; MISE_SHA256=9de5b9bcd0b7e06762581ec0294a6b3bca49da30833a63256287a6ef87572470 ;; \
        aarch64) MISE_PLATFORM=linux-arm64; MISE_SHA256=c24055395affb92b0382529f5761fe3bb825094b03a5aaca37b91f47d2ba2de5 ;; \
        *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;; \
    esac; \
    MISE_ASSET="mise-v${MISE_VERSION}-${MISE_PLATFORM}"; \
    curl -fsSL --proto '=https' --tlsv1.2 -o /tmp/mise "https://github.com/jdx/mise/releases/download/v${MISE_VERSION}/${MISE_ASSET}"; \
    curl -fsSL --proto '=https' --tlsv1.2 -o /tmp/SHASUMS256.asc "https://github.com/jdx/mise/releases/download/v${MISE_VERSION}/SHASUMS256.asc"; \
    export GNUPGHOME="$(mktemp -d)"; \
    gpg --batch --import /tmp/mise-release.asc; \
    gpg --batch --yes --output /tmp/SHASUMS256.txt --decrypt /tmp/SHASUMS256.asc; \
    rm -rf "$GNUPGHOME" /tmp/mise-release.asc /tmp/SHASUMS256.asc; \
    LIVE_SHA256="$(awk -v f="./${MISE_ASSET}" '$2 == f {print $1}' /tmp/SHASUMS256.txt)"; \
    rm /tmp/SHASUMS256.txt; \
    if [ "$LIVE_SHA256" != "$MISE_SHA256" ]; then \
        echo "mise ${MISE_VERSION} ${MISE_PLATFORM}: GPG-verified checksum ${LIVE_SHA256} does not match pinned ${MISE_SHA256}" >&2; \
        exit 1; \
    fi; \
    echo "${MISE_SHA256}  /tmp/mise" | sha256sum -c -; \
    mkdir -p ~/.local/bin; \
    install -m 755 /tmp/mise ~/.local/bin/mise; \
    rm /tmp/mise

# mise's shim directory just needs to be on PATH for every shell - interactive and
# non-interactive bash alike. The shims are static files, so this one ENV line
# needs no per-shell activation hook. See
# https://mise.jdx.dev/dev-tools/shims.html.
ENV PATH="/home/agent/.local/share/mise/shims:/home/agent/.local/bin:$PATH"

# Installs this image's tools as declared in shell-base/mise.toml. shell-base/mise.lock pins exact
# reviewed checksums/provenance so `mise install` doesn't re-resolve against live upstream
# metadata on every build; .github/workflows/update-hashes.yml keeps it refreshed going forward.
#
# Installed as mise's *global* config (~/.config/mise/config.toml), not as ~/mise.toml: a
# ~/mise.toml is a project config that only applies when the cwd is under /home/agent, so in a
# workspace elsewhere (e.g. /Users/...) no version was active and the shims fell through to the
# base image's own node/npm. The global config
# applies from every directory, is implicitly trusted (no `mise trust`), and its settings
# (minimum_release_age) also become the floor for ad-hoc `mise use`/`mise install` runs in a live
# sandbox. The lockfile must sit next to it as mise.lock (mise ignores config.lock there);
# `--locked` fails the build if mise isn't actually installing from it. See
# https://mise.jdx.dev/configuration.html#configuration-hierarchy and
# https://mise.jdx.dev/dev-tools/mise-lock.html.
# mkdir first so ~/.config/mise is agent-owned rather than created root-owned by COPY.
RUN mkdir -p ~/.config/mise
COPY --chown=agent:agent mise.toml /home/agent/.config/mise/config.toml
COPY --chown=agent:agent mise.lock /home/agent/.config/mise/mise.lock

RUN mise install --locked

# The user-level config directories the COPYs below fill, created first so they are agent-owned
# rather than created root-owned by COPY. ~/.local/bin already exists (mise step).
RUN mkdir -p ~/.claude ~/.codex ~/.config/helix ~/.config/git

# Claude Code's classic renderer instead of its fullscreen one, which became the default when the
# `tui` setting is unset. Fullscreen captures the mouse, so drags no longer reach tmux copy mode
# on the host, and its own copy (OSC 52) does not arrive through sbx and tmux: copy-paste breaks.
# Same as `"tui": "default"` in settings.json, which claude-mixin seeds; the variable beats the
# setting, so `/tui fullscreen` only lasts with CLAUDE_CODE_NO_FLICKER=1 set for that session.
ENV CLAUDE_CODE_NO_FLICKER=0

# Ships a default helix config (theme) as the user-level config in ~/.config/helix/, so it applies
# in every project; a project's own .helix/ still overrides it.
COPY --chown=agent:agent config/helix/config.toml /home/agent/.config/helix/config.toml

# Make helix (installed via mise, see shell-base/mise.toml) the default editor for git, sudoedit
# etc. A Docker ENV rather than an `export` in ~/.bashrc, so it reaches every
# shell - interactive and non-interactive bash alike - like mise's PATH does.
ENV EDITOR=hx VISUAL=hx

# Ships a default git config (identity, unsigned commits, aliases) as the user-level config. It goes
# to git's XDG path ~/.config/git/config rather than ~/.gitconfig, so anything that writes
# ~/.gitconfig at runtime cannot replace it (values set there still win).
COPY --chown=agent:agent config/git/gitconfig /home/agent/.config/git/config
COPY --chown=agent:agent --chmod=0755 config/git/gh-push-verified /home/agent/.local/bin/gh-push-verified

# Ships the global agent guidance (package-manager and network-access rules) so it applies
# regardless of which project directory a session starts in. The rules live in AGENTS.md so
# other agents can read them too; CLAUDE.md only imports it (`@AGENTS.md`, resolved relative to
# CLAUDE.md), which is why both files must land in the same directory.
COPY --chown=agent:agent config/CLAUDE.md config/AGENTS.md /home/agent/.claude/

# Claude Code's managed settings: the highest-priority settings file, which user and project
# settings can't override, root-owned so the agent can't edit it without sudo. Its deny rules
# block publishing claude.ai artifacts (the claude-artifacts connector and the built-in Artifact
# tools): a sandbox's work must not leave it as a page on claude.ai. Deny rules also hold in
# bypassPermissions mode.
COPY config/claude/managed-settings.json /etc/claude-code/managed-settings.json

# The same guidance for Codex, which reads ~/.codex/AGENTS.md and has no import syntax, so it gets
# a copy. codex-mixin adds its own context to that file (agent-context), as claude-mixin does to
# ~/.claude/CLAUDE.md, where sbx keeps the file's own content and adds a marked block.
COPY --chown=agent:agent config/AGENTS.md /home/agent/.codex/AGENTS.md

# Keep Docker troubleshooting available on demand, including after late injection.
COPY --chmod=0755 config/compact-guidance /usr/local/bin/compact-guidance
COPY config/guidance-login.sh /etc/profile.d/sbx-guidance.sh

# Ships this repo's agent skills (shell-base/skills/<name>/SKILL.md) in the image. shell-base.yaml
# declares one com.docker.sandbox/agent-skill@1 entry per skill, and sbx exposes each at
# <destination>/<name> in every skills directory a kit in the sandbox declares
# (agent-skills@1; claude-mixin declares /home/agent/.claude/skills, codex-mixin
# /home/agent/.agents/skills). The sources stay outside
# any discovery directory, since sbx assembles those itself.
COPY skills /usr/share/shell-base/skills

# Antigravity (agy) does not declare com.docker.sandbox/agent-skills@1, so sbx only exposes the
# bundled skills above to Claude and Codex. agy's global skills directory (~/.gemini/config/skills)
# links to /usr/share/shell-base/agy-skills, which holds a link per bundled skill. Add-ons
# (addons/, layered on top by sbx) put their skills there too: they can't create links or write
# under /home/agent themselves.
# agy also gets no guidance from sbx. It reads global rules from ~/.gemini/AGENTS.md, so that links
# to Codex's file: the same rules, plus the sbx block when codex-mixin is loaded (sbx adds it there
# at start). Without codex-mixin agy gets the rules only.
# agy's global hooks (~/.gemini/config/hooks.json) link to /usr/share/shell-base/agy-hooks.json,
# empty here; an add-on with hooks (brain) replaces that file in its layer. Only one add-on can.
# sudo for /usr/share (root-owned); ~/.gemini stays the agent's own.
RUN sudo mkdir -p /usr/share/shell-base/agy-skills && \
    for skill in /usr/share/shell-base/skills/*/; do \
      sudo ln -sfn "${skill%/}" /usr/share/shell-base/agy-skills/; \
    done && \
    echo '{}' | sudo tee /usr/share/shell-base/agy-hooks.json > /dev/null && \
    mkdir -p /home/agent/.gemini/config && \
    ln -sfn /usr/share/shell-base/agy-skills /home/agent/.gemini/config/skills && \
    ln -sfn /usr/share/shell-base/agy-hooks.json /home/agent/.gemini/config/hooks.json && \
    ln -sfn /home/agent/.codex/AGENTS.md /home/agent/.gemini/AGENTS.md

# Kit templates only (their descriptor declares com.docker.sandbox/sbx@1). sbx launches the
# workload with the image's ENTRYPOINT plus any arguments after `--`. sbx/shell's own entrypoint
# is `bash -c 'exec "$@"' bash`, which expects a whole command, but sbx-up passes bash options
# (`-l`, `-lc 'claude ...'`). So use a plain bash entrypoint, like Docker's
# example shell kit (sandbox-kit-spec examples/shell): no arguments give a login shell, and
# sbx-up's arguments run inside one. Setting ENTRYPOINT clears the inherited CMD, hence both lines.
ENTRYPOINT ["bash"]
CMD ["-l"]
