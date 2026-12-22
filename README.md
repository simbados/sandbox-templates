# sandbox-templates

Reusable Docker Sandboxes (`sbx`) bases for a shell and coding agents (Claude Code, Google
Antigravity, OpenAI Codex), plus `sbx-up`, which recreates a project's sandbox from them with the project's own
additions. Renovate keeps the base image, tool versions and the agent mixins up to date.

## Pieces

- `shell-base/`: v3 workload kit. Docker's hardened Debian 13 sandbox
  ([`sbx/shell`](https://hub.docker.com/r/sbx/shell)) with Docker, fish,
  mise (node, helix), supply-chain presets for npm/pnpm/yarn/bun, uv/pip and cargo, the shared agent guidance
  (`shell-base/config/AGENTS.md`), a default helix config (`shell-base/config/helix/`), Claude Code managed settings that block claude.ai artifacts (`shell-base/config/claude/`), the agent skills (`shell-base/skills/`)
  and a base network allow list. sbx builds it from this directory.
  Project-specific tools such as pnpm or uv go in the project's `.sbx-kits/`.
- `agents/`: one `<agent>.ref` per coding agent: Docker's mixin for it, pinned by digest, and a
  `launch:` line with the command its sandbox starts. Adding a file adds a flavor to `sbx-up`.
  - `claude.ref`: [`sbx/claude-mixin`](https://hub.docker.com/r/sbx/claude-mixin) adds Claude
    Code, API key / subscription sign-in through the sbx proxy (real credentials stay on the host),
    session volumes and Claude's allow list on top of shell-base.
  - `antigravity.ref`: [`sbx/antigravity-mixin`](https://hub.docker.com/r/sbx/antigravity) adds
    Google Antigravity (`agy`) and Google's allow list. With `sbx secret set google` it uses a
    Gemini API key through the proxy; without one, `agy` signs in with a Google account
    (subscription), and that login is stored inside the sandbox.
  - `codex.ref`: [`sbx/codex-mixin`](https://hub.docker.com/r/sbx/codex-mixin) adds OpenAI Codex
    (`codex`) and OpenAI's allow list. With `sbx secret set openai` it uses an API key or ChatGPT
    sign-in through the proxy; without one, `codex` asks you to log in inside the sandbox. The
    mixin runs codex without approvals or its own sandbox (the sbx sandbox is the boundary).
- `addons/`: optional mixins that most sandboxes don't need, added with `sbx-up ... +NAME`.
  `addons/orch/` is orch and the `cross-review` skill, `addons/brain/` the `brain` command and
  skill (see below).
- `bin/sbx-up`: composes shell-base, the agent mixins and the add-ons asked for with a project's mixins and (re)creates the sandbox.
- `project-template/`: a starting `.sbx-kits/` for projects.
- `scripts/harden-package-managers.sh`: standalone POSIX `sh` script that applies `shell-base`'s package-manager hardening to images or containers not built from `shell-base` (see below).

## Setup

On the host (macOS), where `sbx` runs; `sbx-up` doesn't work inside a sandbox.

1. Check that `sbx` works: `sbx version` and `sbx ls`.
2. Clone this repo. `sbx-up` finds `shell-base/` and `agents/` through its own
   location, so the clone can live anywhere:

   ```bash
   git clone git@github.com:simbados/sandbox-templates.git ~/projects/sandbox-templates
   ```

3. Put `sbx-up` on `PATH`, either as a symlink into a directory already on it:

   ```bash
   mkdir -p ~/.local/bin
   ln -s ~/projects/sandbox-templates/bin/sbx-up ~/.local/bin/sbx-up
   # only if ~/.local/bin isn't on PATH yet (zsh):
   echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc && source ~/.zshrc
   ```

   or with the repo's `bin/` on `PATH`:
   `echo 'export PATH="$HOME/projects/sandbox-templates/bin:$PATH"' >> ~/.zshrc`.
   Don't copy it: a copy can't find the repo and stops with an error. If you must, set
   `SBX_TEMPLATES_DIR` to the clone (e.g. `export SBX_TEMPLATES_DIR=~/projects/sandbox-templates`).
4. Check: `sbx-up -h` prints the usage, and `sbx-up -n shell` in any directory prints the `sbx`
   commands it would run without running them.
5. For Claude Code, optionally store an API key once: `sbx secret set anthropic`. Without one,
   use `/login` inside Claude Code; the sbx proxy keeps the real tokens on the host either way.
6. Turn off sbx's model server. This is an sbx setting on the host, so it only needs to be set once:

   ```bash
   sbx settings set model.server.enabled false
   sbx daemon restart   # the setting only applies after a daemon restart
   ```

7. In each project, copy the template mixin and commit it with the project:

   ```bash
   sbx-up kit            # copies project-template/.sbx-kits/ into the current directory
   ```

   Make sure `.sbx-kits` isn't matched by a global gitignore (`git check-ignore -v .sbx-kits`).

To update the bases later, `git -C ~/projects/sandbox-templates pull`, then `sbx-up -r` in a
project rebuilds its sandbox from them (sbx reuses its build cache when nothing changed).

## Usage

From a project directory, on the host:

```bash
sbx-up shell          # shell-base + the project's .sbx-kits/ mixins, opens bash
sbx-up claude         # ... + claude-mixin, starts Claude Code in auto mode
sbx-up antigravity    # ... + antigravity-mixin, starts agy
sbx-up codex          # ... + codex-mixin, starts codex
sbx-up all            # ... + every agent in agents/, opens bash with claude, agy and codex installed
sbx-up all claude     # the same <project>-all sandbox, started with claude instead of bash
sbx-up claude,antigravity  # like all, with only these agents (<project>-antigravity.claude)
sbx-up -r claude      # rebuild: remove the sandbox and create it from the current kits
sbx-up -y claude      # start without the confirmation prompt
sbx-up -n claude      # print the sbx commands instead of running them
sbx-up -C claude      # continue Claude Code's last conversation (claude --continue)
sbx-up -m ~/projects claude ~/docs/hub  # also mount ~/projects, read-only; see below
sbx-up shell ~/projects/x -- -lc 'make test'   # other directory, own launch arguments
sbx-up sealed claude  # throwaway sandbox, see below
sbx-up sealed -c test claude  # another one next to it, named sealed-claude-test
sbx-up sealed -k claude  # sealed, but kept after the session; run again to reattach
sbx-up kit [PATH]     # copy project-template/.sbx-kits/ into a project
sbx-up unlock [PATH]  # make the locked project files writable again, see below
sbx-up rebuild-open   # in Rex or tmux: rebuild every open sandbox and reattach its tab
sbx-up reopen -- brew upgrade sbx  # update sbx, then reattach every open tab (no rebuild)
```

### Shortcuts

Add these functions to the host's `~/.config/fish/config.fish`. Run `se` to open a shell or
`se git status` to run a command. It looks for an existing sandbox whose first workspace is
the current Git repo's main checkout (or the current directory outside Git). It prefers
`<project>-all`, uses a sole match, and lists ambiguous matches. `spp` still targets `<project>-all`.

```fish
function sa  --description 'sbx-up all (sa -r rebuilds, sa claude starts claude in it)'
    set -l flags
    while set -q argv[1]; and string match -qr -- '^(-[a-z]|--help)$' $argv[1]
        set -a flags $argv[1]; set -e argv[1]
        # -m takes a path
        if test "$flags[-1]" = -m; and set -q argv[1]
            set -a flags $argv[1]; set -e argv[1]
        end
    end
    sbx-up $flags all $argv
end
function sr  --description 'sbx-up rebuild-open (sr -n dry-runs)'
    sbx-up $argv rebuild-open
end
function sup --description 'update sbx and reattach every open sandbox tab (sup -n dry-runs)'
    sbx-up $argv reopen -- brew upgrade sbx
end
function __sbx_project
    # The main checkout, also from a worktree in .worktrees/<name>; outside git, the current dir.
    set -l dir (git rev-parse --path-format=absolute --git-common-dir 2>/dev/null | string replace -rf '/\.git$' '')
    test -n "$dir"; and echo "$dir"; or pwd -P
end
function __sbx_all
    set -l dir (__sbx_project)
    # Same name as sbx-up's slug: lowercase, other characters to -, no leading/double/trailing -.
    set -l name (basename $dir | string lower | string replace -ra '[^a-z0-9.-]' - \
        | string replace -r '^[^a-z0-9]*' '' | string replace -ra -- '-{2,}' - | string replace -r -- '-$' '')
    test -n "$name"; or set name project
    if string match -qr '^sealed(-|$)' -- $name
        set name project-$name
    end
    echo $name-all
end
# Example: se git status
function se --description 'open an existing sandbox for this project'
    set -l dir (__sbx_project)
    set -l preferred (__sbx_all)
    set -l listing (sbx ls --json | string collect)
    test $pipestatus[1] -eq 0; or return 1
    set -l names (echo "$listing" | jq -r --arg dir "$dir" '.[] | select(.workspaces[0] == $dir) | .name')
    or return 1
    if contains -- "$preferred" $names
        set names "$preferred"
    else if test (count $names) -eq 0
        echo "No sandbox for $dir. Run sa to start one." >&2
        return 1
    else if test (count $names) -gt 1
        echo "Multiple sandboxes for $dir. Choose one with sbx exec -it NAME bash -l" >&2
        printf '  %s\n' $names >&2
        return 1
    end
    test (count $argv) -gt 0; or set argv bash -l
    set -l flags -i
    isatty stdin; and isatty stdout; and set flags -it
    sbx exec $flags $names[1] $argv
end
function spp --description 'publish ports of <project>-all, e.g. spp 8080'
    sbx port publish (__sbx_all) $argv
end
```

**Workspace identity.** Names come from the folder name, so `/a/shop` and `/b/shop` both map to
`shop-<flavor>`. Before reusing or removing a sandbox, `sbx-up` checks with `sbx ls --json` that it
mounts this project, and stops otherwise. Give such projects distinct folder names. A project named
`sealed` or `sealed-…` gets a `project-` prefix, so it can't take a sealed session's name; its old
sandbox, if any, is left behind (`sbx rm` it).

`sbx-up rebuild-open` (run on the host, `-n` for a dry run) finds the
[Rex](https://www.superlogical.com/rex/docs) terminals that run `sbx-up shell|all|<agent>`, or, when
`rex` isn't installed, the tmux panes that do (all sessions of the default tmux server). It asks
once, then stops each `sbx` and builds every sandbox once (`sbx-up -b`, which runs `sbx create`):
the first alone, so the shared shell-base layers are built once, the rest in parallel. Then it
types `sbx-up -y <flavor> <project>` into the shell left in each tab or pane, which reattaches to
the rebuilt sandbox (`all claude` for a tab started with `sbx-up all claude`); tabs whose build failed stay at the prompt. Running sessions end, but an agent tab gets `-C` and continues its last conversation. Sealed
sandboxes kept with `-k` are rebuilt too (keeping their workspace); sealed ones without `-k` are
skipped, since they start fresh anyway.

**What a rebuild keeps.** Any rebuild (`-r`, and so `rebuild-open`) saves the old sandbox's
published ports and the agents' conversations (`~/.claude/projects`, `~/.codex/sessions` and the
like, never logins or settings) under `~/.local/state/sbx-up/`, and gives them to the new sandbox
before it attaches. The conversations are checked by digest before the old sandbox goes; if they
can't be saved, the rebuild stops and the sandbox stays (`-F` rebuilds anyway and loses them).
`sbx-up -C claude` (or `all claude`) starts the agent with its `resume:` line
from `agents/*.ref` (`claude --continue`, `codex resume --last`, `agy --continue`), falling back to a
new conversation. Running processes can't come along: list servers and scripts as `startup` hooks
in the project's mixin (see `project-template/.sbx-kits/project/project.yaml`), which sbx runs on
every boot.

`sbx-up reopen -- brew upgrade sbx` (`sup`) does the same without the rebuild, for when sbx itself
has to restart: it stops the sessions, runs the command, then reattaches every tab or pane. The
sandboxes keep their files and Claude Code history (`/resume`); only the running sessions end.

Before it changes anything, `sbx-up` shows the sandbox name, whether it creates, reuses or
recreates it, the directory it mounts and the kits it applies, then waits for `y`:

```
sandbox  shop-claude (create)
mounts   ~/projects/shop
kits     ~/projects/sandbox-templates/shell-base
         sbx/claude-mixin:2.1.330@sha256:ae80...
         ~/projects/shop/.sbx-kits/project
locks    .git/hooks .git/config .sbx-kits
Start? [y/N]
```

Any other answer stops it. `-y` skips the question (it's required in scripts, where there is no
terminal to ask on); `-n` never asks.

The project is mounted writable, so before every start `sbx-up` locks the files the host trusts
with macOS's immutable flag (`chflags -R uchg`): `.git/hooks` and `.git/config`, which git on the
Mac would run or obey, and `.sbx-kits/`, which the next sandbox is built from. The flag holds
through the mount, so nothing in the sandbox can change them; if `chflags` fails, the sandbox
doesn't start. The Mac can't write them either: to edit a mixin or run something like
`git push -u`, run `sbx-up unlock` first, and the next start locks them again. While they are
unlocked, a running sandbox can write them too. A project without `.sbx-kits/` gets an empty one,
locked as well, so the sandbox can't create one with its own mixins for the next start to use
(`sbx-up kit` unlocks it to copy the template in). The lock doesn't stop the sandbox from renaming
`.git` itself and creating a new one, so look at `git status` on the Mac if anything seems off.

The sandbox is named `<project>-<flavor>`, e.g. `<project>-shell` or `<project>-claude`. If it already exists, `sbx-up`
starts it again (`sbx run --name`, which also restarts a stopped one) and attaches to it; it only
creates a sandbox when none exists. A sandbox keeps the kits it was created with, so after
`git pull` here or an edit in `.sbx-kits/`, run `sbx-up -r`: that removes the sandbox and creates
it from the current kits. Anything installed by hand in the old sandbox is gone then, and so is
everything else `sbx rm` removes with it ("all associated resources"); put lasting setup in
`.sbx-kits/`.

`-m PATH[:ro|:rw]` (repeatable, among the leading flags) mounts another host folder at the same
path, read-only unless it ends in `:rw`. sbx-up refuses `/`, your home folder or anything containing
it, hidden folders (`~/.ssh`, `~/.config`, ...), `~/Library`, symlinks, paths with `:`, `,` or
whitespace, sandbox-templates and the project itself (or anything inside them), and, read-write
only, anything containing sandbox-templates, the project or any git repo (also bare, also at its
top), since the host runs a repo's hooks. sealed, `kit`, `unlock`, `rebuild-open` and `reopen` take no
`-m`. The prompt lists the mounts. sbx-up records them in
`~/.local/state/sbx-up/mounts/<sandbox>`: a reused sandbox keeps its mounts (sbx-up warns when `-m`
asks for others; change them with `-r`), and `rebuild-open` and `reopen` pass them on. An existing
sandbox must mount the project plus exactly its recorded mounts; without a record (no `-m` when it
was created), only the project, as before.

`sbx-up sealed shell|all|<agent>` starts a throwaway sandbox named `sealed-<flavor>`.
It mounts an empty directory (`~/.cache/sbx-up/sealed-<flavor>`) instead of a project and adds no
project mixins. It runs `sbx run --rm` (sbx 0.47.0 or later), so sbx removes the sandbox when the
session ends. A sandbox left behind by an interrupted run is removed, and the directory emptied, at
the next sealed start. Only one of each name can run at a time, since a new one replaces the old;
`-c NAME` gives a sealed sandbox its own name and directory (`sbx-up sealed -c test claude` runs
`sealed-claude-test` on `~/.cache/sbx-up/sealed-claude-test`), so several can run side by side.
`-k` keeps the sandbox and its directory when the session ends (no `--rm`); the next
`sbx-up sealed -k` with the same flavor and `-c` name reattaches to it, and `sbx-up -r sealed -k`
rebuilds it from the current kits but keeps its directory. A sealed start without `-k` still replaces it, so give kept ones a `-c` name if you
also use plain sealed sandboxes of that flavor.

The agent skills in `shell-base/skills/` ship inside shell-base as bundled skills
(`com.docker.sandbox/agent-skill@1`, sbx 0.48.0 or later), and sbx exposes them at
`~/.claude/skills` in Claude sandboxes. Like the rest of the kit, a changed skill reaches a sandbox
with `sbx-up -r`. sbx skips a bundled skill when its host skills store (`sbx skills ls`) already
holds one of the same name, so remove the copies the old `bin/install-skills` put there once, with `sbx skills rm scan-dependencies`
(and `sbx skills rm hunk-diff`: that skill is gone, but an old copy there still reaches sandboxes).

### Cross-agent reviews (orch add-on)

orch is an add-on (`addons/orch/`), not part of shell-base. Add it to a start with
`sbx-up all +orch` (or `sbx-up claude +orch`, `sbx-up sealed all +orch`), or to every start of a
project in `~/.config/sbx-up/addons` on the host, one line per project, `*` for all of them:

```
~/projects/shop   orch
```

The path ends at the first space, so a project path with spaces needs a `*` line.

A sandbox keeps the kits it was created with, so adding orch to an existing one needs `-r`
(sbx-up warns when you ask for it without). `rebuild-open` and `reopen` keep the add-ons given
as `+ADDON` and read the config again for the rest, so one removed from the config stays gone.

In such a sandbox, the global guidance runs cross-review automatically before pushing (0 rounds
for small/trivial changes, 1 for medium, up to 2 for large features; falling back to a fresh,
context-free read-only subagent when no other agent is installed). You can also invoke or override
it manually with `/cross-review` (one round) or `/cross-review 3` (up to three rounds) in claude,
agy or codex. The skill runs `orch`, which:

- snapshots the current work, uncommitted and new files included, without touching it;
- runs every other agent headless and read-only, in parallel, each in its own detached worktree;
- checks afterwards that no reviewer changed its copy;
- lets one agent group duplicate findings, but Python keeps every finding and decides the verdict
  (`approved`, `changes`, `needs_decision`, `incomplete`).

The driver then fixes what is clearly right, skips what is wrong and collects the unsure findings
for you, reported once at the end. Details: [`addons/orch/orch/README.md`](addons/orch/orch/README.md).

### Project tasks and docs (brain add-on)

`brain` is an add-on (`addons/brain/`), so the base image stays free of it. Add it to every
sandbox with a `*` line in `~/.config/sbx-up/addons`, or to one start with `+brain`:

```
*   brain
```

It keeps a project's tasks and docs in `.brain/` at the project root:

```
.brain/project.json          {"schema": 1, "name": "...", "summary": "..."}
.brain/tasks.json            the tasks
.brain/archive/YYYY-MM.json  done tasks older than 48 hours
.brain/docs/index.html       the project's docs, self-contained HTML
```

- `brain init [--name N] [--summary S]` creates it, in the main checkout also when run from a
  worktree. Its `.gitignore` is `*`: none of `.brain/` is in git.
- `brain add TITLE [--note N] [--needs ID...] [--doc PATH]` adds a task to inbox and prints its
  id. `by` is `agent@$SANDBOX_NAME`, or `me` outside a sandbox.
- `brain doc ID PATH` sets or changes the docs section a task belongs to. `PATH` is relative to
  `.brain/`, like `docs/week-1.html#notes`: it must start with `docs/`, with no `..`, `://`,
  spaces or hidden segments. A missing file only warns; the board shows `doc` as a link.
- `brain move ID STATE`, `start ID`, `wait ID --on X`, `done ID` move it through
  inbox, next, doing, waiting and done.
- `brain ls [--all]` lists open tasks by state, each with its doc.
- `brain path` prints the `.brain/` folder in use.
- `brain check [--json] [PATH]` validates `.brain/` (exit 1 on errors) and only reads, so it
  works on a read-only mount. `--json` prints `{"ok": bool, "errors": [{"file", "task",
  "field", "message"}]}`; `task` and `field` are `null` when they don't apply.

Only `brain` writes the JSON files: each write locks `.brain/.lock`, re-reads, and replaces the
file atomically, then archives old done tasks. `.brain/` stays out of git, so no branch switch or
merge changes it: a project has one `.brain/`, in the main checkout, and its worktrees use that.
`brain check` reports files in `.brain/` that git tracks (also on a worktree's branch) and a
`.gitignore` that isn't exactly `*`. An older branch that still tracks `.brain/` overwrites it when
checked out: untrack it there from a worktree first (`git rm -r --cached .brain`, commit that, then
delete the worktree's leftover `.brain/`). The `brain` skill tells agents to record their work
this way whenever a project has `.brain/`; agents plan their own tasks.

`sbx-up kit` copies the template into a project's `.sbx-kits/` and leaves mixins the project
already has alone.

Claude Code signs in with `/login` inside the sandbox (the proxy keeps the real tokens on the
host) or with an API key stored once on the host: `sbx secret set anthropic`.

## Project additions

Copy `project-template/.sbx-kits/` into a project with `sbx-up kit`. Each `.sbx-kits/<name>/<name>.yaml` is a v3 mixin:
allow-listed hosts, install commands and files, and optionally a `<name>.dockerfile` for tools
that are better built once. See `project-template/README.md`.

## Hardening other images

For images or containers that are not built from `shell-base`,
[`scripts/harden-package-managers.sh`](scripts/harden-package-managers.sh) applies the same
package-manager supply-chain hardening (POSIX `sh`, no extra dependencies, idempotent):

- user-level release-age and hardening configs for `npm`, `pnpm`, `uv`, `pip`, `cargo`, `yarn`,
  `bun`, and `mise` (default: 7 days, preserving unrelated existing settings);
- `/etc/profile.d/99-harden-package-managers.sh` (and `/etc/fish/conf.d/` when fish is installed)
  for `NPM_CONFIG_*` and `YARN_ENABLE_SCRIPTS=false`;
- `apt` hardening when `apt` is present: `Acquire::Retries "0";` and rewriting active sources
  (`sources.list`, `*.sources`, `*.list`) from `http://` to `https://` after verifying
  `ca-certificates`.

In a Dockerfile (running as `root`, targeting a non-root user such as `node`):

```dockerfile
COPY scripts/harden-package-managers.sh /tmp/harden-package-managers.sh
RUN /tmp/harden-package-managers.sh --user node && rm /tmp/harden-package-managers.sh
```

A `RUN` script cannot set Docker image `ENV` metadata, so for non-login / non-interactive processes
to also inherit `NPM_CONFIG_*` and `YARN_ENABLE_SCRIPTS=false` (preventing a project's `.npmrc` or
`.yarnrc.yml` from loosening them), paste the block printed by:

```bash
./scripts/harden-package-managers.sh --print-env
```

Common flags (`--help` lists all of them):

- `--user USER`: write user configs to `USER`'s home as `USER` (via `setpriv`/`sudo`/`su`).
- `--home DIR`: target a specific home directory instead of `$HOME`.
- `--user-only`: write only user-level configs (skips `/etc/profile.d` and `apt`; works without root/`sudo`).
- `--skip-apt` / `--skip-apt-https`: skip all `apt` changes, or keep `Acquire::Retries "0"` without rewriting `http://` sources (useful on mirrors without HTTPS).
- `--min-age-days N`: override the 7-day minimum release age.

## sbx CLI reference

`scripts/fetch-sbx-docs.sh` downloads Docker's sbx CLI reference (every `sbx` command and flag,
as Markdown) into `docs/sbx-cli/`, which git ignores. Start at `docs/sbx-cli/INDEX.md`; pages are
named after the command (`sbx_port_ls.md`). Run the script again after an sbx update: the docs follow
the latest release, so compare with `sbx version`. Only docs.docker.com is contacted.

## Changing the base

Edit `shell-base/shell-base.dockerfile`, `shell-base/shell-base.yaml`, `shell-base/mise.toml`,
`shell-base/config/`, or `shell-base/skills/` directly—there is no Dockerfile generator step.
After changing tool versions in `shell-base/mise.toml`, refresh `shell-base/mise.lock` with
`mise lock --platform linux-x64,linux-arm64` inside `shell-base/`.

## Known limits

- v3 kits can't be combined with v1/v2 kits in one sandbox.
- Every component of a kit set (`kind: set`) must be a published registry reference, so local
  kits like these can't be bundled into one.
