# sandbox-templates

Docker Sandboxes (`sbx`) bases for a shell and coding agents (Claude Code, Antigravity, Codex), and
`sbx-up`, which builds a project's sandbox from them. Run it on the Mac, in a project folder.
Full details: `sbx-up -h`.

## Architecture

`sbx-up` runs on the Mac host, reads host-only config and kits, locks host-trusted project files
with `chflags uchg`, and manages the `sbx` lifecycle (pre-flight test build, conversation/port
carryover, and host-side proxy secrets). `sbx-work` shares `lib/sandbox.sh`, `shell-base/`, and
`agents/*.ref`, but skips personal/host configs and saved state.

```mermaid
flowchart TB
  subgraph ENTRY ["1. Entry points (Mac terminal)"]
    direction LR
    FISH["Fish shortcuts<br/>~/.config/fish/config.fish<br/>sa · sr · sup → sbx-up<br/>se · spp · snet → sbx directly"]
    REX["Rex workspaces<br/>~/.config/rex/init.lua + workspaces.lua<br/>~/.config/fish/functions/rr.fish (rr / rr open)"]
    CLI["sbx-up CLI<br/>~/.local/bin/sbx-up<br/>symlink to current release"]
    FISH -->|"sa · sr · sup"| CLI
    REX --> CLI
  end

  subgraph HOST ["2. Host-only files (never mounted into sandboxes)"]
    direction LR
    RELEASE["Installed release<br/>~/.local/share/sbx-templates/current/<br/>shell-base · agents/*.ref · personal · addons<br/>updated from source/ via install-host.py"]
    CFG["Host config<br/>~/.config/sbx-up/<br/>addons · projects/FOLDER<br/>names only, no secret values"]
    STATE["Saved state<br/>~/.local/state/sbx-up/<br/>mounts/ · addons/ · restore/<br/>0700 rebuild backups (history + ports)"]
  end

  subgraph CORE ["3. What sbx-up does (bin/sbx-up + lib/sandbox.sh)"]
    direction LR
    S1["1. Confirm, verify, lock<br/>resolve kits, mounts, project file<br/>check secrets readable (create / rebuild)<br/>chflags uchg on .git/* + .sbx-kits/"]
    S2["2. Safe rebuild (-r / sr / rr)<br/>test build as try--*<br/>save conversations + ports<br/>sbx rm -f old sandbox"]
    S3["3. Create new sandbox<br/>register proxy secret commands<br/>sbx create / sbx run with kits"]
    S4["4. Restore and attach<br/>unpack history · publish ports<br/>attach shell or agent (reuse skips 2-3)"]
    S1 --> S2 --> S3 --> S4
  end

  subgraph BOUNDARY ["4. Mac host boundary (mounts, Keychain, sbx host proxy)"]
    direction LR
    PROJ["Project folder (~/projects/FOLDER/)<br/>locked read-only: .git/hooks, config,<br/>config.worktree, commondir, .sbx-kits/<br/>writable: code, .worktrees/<br/>sealed uses ~/.cache/sbx-up/sealed-* (-k keeps)"]
    KEYCHAIN["macOS Keychain + sbx-gh-token<br/>API secrets + GitHub App key<br/>mints 1h repo-scoped tokens on host"]
    PROXY["Host-side sbx proxy<br/>network allowlist · localhost ports<br/>injects real secrets on outbound requests"]
    KEYCHAIN -.->|"live header / token injection"| PROXY
  end

  subgraph SBX ["5. Docker Sandbox (sbx VM)"]
    direction LR
    MNT["Mounted workspaces<br/>project (rw; locked paths immutable)<br/>optional -m mounts (ro / rw)"]
    VM["Assembled container<br/>shell-base + agents + personal<br/>+ addons + project .sbx-kits<br/>restored conversations (never logins)<br/>secret placeholders only"]
  end

  CLI --> S1
  RELEASE -->|"kits + session.env"| S1
  CFG -->|"add-ons, ports, secret names"| S1
  STATE <-->|"mounts, addons, rebuild backup"| S2

  S1 -->|"chflags uchg + read .sbx-kits/"| PROJ
  S1 -.->|"verify readable"| KEYCHAIN
  S3 -->|"sbx secret set"| PROXY
  S4 -->|"sbx port publish"| PROXY
  S3 -->|"sbx create / run"| VM
  S4 -->|"restore history + attach"| VM

  PROJ -.->|"mounted (locked paths ro)"| MNT
  PROXY -.->|"filtered egress + ports"| VM

  style SBX stroke-dasharray: 5 5
```

### Where configs and state live

| Location | What it holds | Sandbox access |
|---|---|---|
| `~/.local/share/sbx-templates/source` | Host-only Git clone used to review and install updates | Never mounted |
| `~/.local/share/sbx-templates/current/` | Active release (`bin/`, `lib/`, `shell-base/`, `agents/`, `personal/`, `addons/`, `host/`) | Built into kits; path never mounted |
| `~/.local/bin/` | Symlinks to `sbx-up`, `sbx-work`, `sbx-gh-token` in `current/bin/` | Never mounted |
| `~/.config/sbx-up/addons` | Default add-on names per project or `*` (bare names, e.g. `brain`) | Never mounted |
| `~/.config/sbx-up/projects/<folder>` | Per-project `path`, `port`, `github`, `github-read`, and `secret` names (no values) | Never mounted |
| `~/.config/fish/` & `~/.config/rex/` | Fish shortcuts (`config.fish`), `rr.fish`, Rex `init.lua` and `workspaces.lua` | Never mounted |
| `~/.local/state/sbx-up/` | Recorded `mounts/`, `addons/`, and `0700` rebuild `restore/` backups (conversations + ports) | Never mounted |
| `~/.cache/sbx-up/sealed-*` | Throwaway workspaces for `sbx-up sealed` (kept across sessions and rebuilds with `-k`) | Mounted (`rw`) in sealed sandboxes only |
| macOS Keychain | API secret values and GitHub App credentials (`sbx-gh-app-id`, `sbx-gh-app-key`) | Never mounted; `sbx` proxy injects real values on the host |
| `<project>/.sbx-kits/` | Project mixins (`<name>/<name>.yaml`) and optional `no-cache` marker | Mounted read-only (`chflags uchg`) |
| `<project>/.git/{hooks,config,config.worktree,commondir}` | Host-trusted Git hooks and config (or `.git` file in linked worktrees) | Mounted read-only (`chflags uchg`) |

## Work sandboxes

The [Mac installation](#mac-installation) includes `sbx-work`. For work only, export from a trusted host-only clone instead.
The export needs a new directory. Keep it outside mounted workspaces.

```fish
scripts/export-work.sh ~/work-tools
fish_add_path ~/work-tools/bin
cd ~/projects/shop
sbx-work -n all           # preview the kits, project and locks
sbx-work codex            # also shell, claude, antigravity or all
sbx-work -p shell         # opt into this project's .sbx-kits/ in a separate sandbox
sbx-work -r codex         # discard this sandbox and recreate it
sbx-work unlock           # release the same macOS file locks as sbx-up
```

Both launchers share package hardening, tools, Claude artifact and telemetry restrictions, and
the base network allowlist. Both bundle `scan-dependencies` and require checks before dependency changes.
The skill queries `api.deps.dev` for public packages. Private or uncertain names stay local.
Only `sbx-up` adds personal Git and editor settings, additional agent rules and add-ons.
Work disables Docker's shared skills store on creation. Reserve `work--` names for this launcher.
It reuses the matching workspace and flavor. Rebuilding loses history, ports and scoped secrets.
Personal shortcuts skip work sessions. Copy the updated shortcuts again if already installed.

The launcher cannot isolate Docker's global credentials, policies, agent accounts or synced
skills. Use a work account and work-approved host settings. The mounted project remains visible,
including its own instructions. Only use `-p` with trusted kits, which can run install commands.

## Personal commands

```bash
sbx-up shell                 # bash, with the project's .sbx-kits/
sbx-up claude                # Claude Code (also: antigravity, codex)
sbx-up all                   # bash with claude, agy and codex      -> <project>-all
sbx-up all claude            # the same sandbox, starts claude
sbx-up claude,codex          # only these agents                     -> <project>-claude.codex
sbx-up -r claude             # rebuild from the current kits (keeps ports and conversations)
sbx-up -C claude             # continue the last conversation
sbx-up -y | -n ...           # no prompt | print the sbx commands only
sbx-up -t claude             # only test that a rebuild would work; keeps the sandbox
sbx-up -T -r claude          # rebuild without that test (faster, no safety net)
sbx-up -F -r claude          # rebuild even if conversations can't be saved (loses them)
sbx-up -m ~/notes[:rw] ...   # also mount a folder (read-only unless :rw)
sbx-up shell . -- -lc 'make test'   # own launch command
sbx-up sealed claude         # throwaway, empty folder (-c NAME: several, -k: keep it;
                             #   a later start without -k empties a kept one)
sbx-up rebuild-open          # rebuild every sandbox open in Rex/tmux and reattach the tabs
sbx-up reopen -- brew upgrade sbx   # same without rebuild (after an sbx update)
sbx-up kit                   # copy the project template into .sbx-kits/
sbx-up unlock                # unlock .git/hooks, .git/config, .sbx-kits (relocked on next start)
```

## Shortcuts (fish)

Copy them from `~/.local/share/sbx-templates/current/host/shortcuts.fish` into `~/.config/fish/config.fish`.

| | |
|---|---|
| `sa [-r] [claude]` | `sbx-up all` for this project |
| `sr` / `sup` | `rebuild-open` / update sbx and `reopen` |
| `se [cmd]` | shell or command in this project's sandbox |
| `spp 8080` | publish a port of this project's sandbox (prefers `<project>-all`) |
| `snet pypi.org` | allow hosts for this project's sandbox only |

### Rex workspaces

`rr` rebuilds every project's sandbox and opens each project in its Rex layout. `rr open` only opens
them, for example after a restart.

Both start **without asking** and first close every project session, including agents still at work.
`rr` also ends everything else running in those sandboxes, such as an `se` tab. So run it outside
the project sessions. Ctrl-C during a test build stops `rr` and keeps that sandbox.

A rebuild keeps the mounts and add-ons a sandbox was created with. To drop one, rebuild that
sandbox yourself once without it: `sbx-up -r all`.

The installer links `workspaces.lua` and `rr.fish` into `~/.config`. The project list stays yours, in
`~/.config/rex/init.lua` (all options are at the top of `host/rex/workspaces.lua`):

```lua
require("workspaces")({
  { name = "shop" },
  { name = "blog", serve = "npm run dev" },
})
rex.bind("alt+cmd+o", "open_project")
```

Then `rex config check; and rex config reload`, also after each update of this repo.

- **Symlinked `~/.config`, `~/.config/rex` or `~/.config/fish`** (dotfile managers): the installer
  skips the link and prints the command to make it yourself. Remove it yourself on a rollback.
- **Your own `rr.fish` or `workspaces.lua`** stays, unless you install with `--replace` (backed up).
- **Rolling back to a release without `host/rex`** removes both links. Rex then can't load its config
  until you comment out the `require("workspaces")` part of `init.lua`.

### Rebuilding open tabs

A rebuild first creates a second sandbox (`try--<random>-<name>`) from the current kits and removes it again.
If that fails, the old sandbox and its tabs stay as they are and `sr` goes on with the others.
Your tabs keep running until all tests are done. `sr -t` runs only the tests, `sr -T` skips them. The project's install and startup hooks run
once more for the test, next to the open sandbox.

Preview with `sr -n`. For personal sandboxes created with `sbx-up`, `sr` and `sup` recognize
`se`, `se codex` and `se claude`. Shell tabs return to Bash. Agent tabs opened through `se`
show a conversation picker because the process list lacks session IDs. Close tabs running
other commands before rebuilding. Several tabs on one sandbox share one rebuild.

## Good to know

- **After installing an update or an edit in `.sbx-kits/`:** `sbx-up -r <flavor>` (e.g. `-r all`). A sandbox keeps the kits it was
  created with; anything installed by hand in it is gone after a rebuild.
- **A rebuild keeps** published ports and agent conversations, never logins. Running servers don't
  survive: put them in the project mixin as `startup` hooks
  ([example](project-template/.sbx-kits/project/project.yaml)).
- **Locked files:** every start makes `.git/hooks`, `.git/config`, `.git/config.worktree`,
  `.git/commondir` (or `.git` in a linked worktree) and `.sbx-kits/` read-only (also for the Mac).
  Run host `git` from the main checkout rather than inside sandbox-writable subdirectories like
  `.worktrees/`. `sbx-up unlock` before `git push -u` or editing a mixin, ideally with the sandbox
  stopped: until the next start, a running sandbox can change them too.
- **Sandbox shows stale files?** If something else (the Mac, another sandbox) writes project files
  while the sandbox runs, turn off its file cache: `sbx-up unlock`, `touch .sbx-kits/no-cache`, then
  `sbx-up -r <flavor>`. File access gets slower. The setting is fixed when a sandbox is created, so
  removing the file needs a rebuild too.
- **Secrets and ports per project:** see [Project file](#project-file).
- **Names** come from the folder name: `/a/shop` and `/b/shop` both map to `shop-<flavor>`, and
  `sbx-up` refuses the second. Give projects distinct folder names.
- **Saved state** is in `~/.local/state/sbx-up/` (mounts, add-ons, restore).

## Telemetry

Every sandbox, personal, work and sealed, starts with the agents' telemetry, analytics, crash reports and
surveys off. Projects, user settings and the agents can't switch them on again without `sudo`.

| Agent | Switched off in | Blocked hosts |
|---|---|---|
| Claude Code | `/etc/claude-code/managed-settings.json` | `http-intake.logs.us5.datadoghq.com`, `browser-intake-us5-datadoghq.com`, `o1158394.ingest.us.sentry.io` |
| Codex | `/etc/codex/requirements.toml`, `managed_config.toml` | `ab.chatgpt.com`, `o33249.ingest.us.sentry.io` |
| agy | survey only, in its `settings.json`, which agy can change | `play.googleapis.com` |

- **Do once for agy:** start it, open `/config` and turn off **Enable Telemetry**. Google saves that with your
  account, so no file here can do it, and it may also send data through hosts agy needs.
- **Model training** is also an account setting, at Anthropic, OpenAI and Google. Check it there.
- **Your own OpenTelemetry collector** doesn't get anything from Claude Code or Codex either.
- **The hosts are blocked** when `sbx-up` or `sbx-work` creates a sandbox, so older ones need `-r`. See them with
  `sbx policy ls NAME`. The list is `TELEMETRY_HOSTS` in `lib/sandbox.sh`.

## Project file

`~/.config/sbx-up/projects/<folder name>` on the Mac gives every `sbx-up` sandbox of a project its own
secrets and ports, also after a rebuild. It holds names only, no values. Not for sealed sandboxes.

```text
path ~/projects/shop
port 127.0.0.1:8000:8000
github me/shop
secret api.example.com X-Api-Key API_KEY shop-api-key
```

| Line | What |
|---|---|
| `path` | the project; for any other folder the file is ignored |
| `port` | `IPV4:HOST_PORT:SANDBOX_PORT`, with `/udp` for UDP |
| `github` | a token for this one repo from `sbx-gh-token`, which can write (contents, pull requests, issues) |
| `github-read` | instead of `github`: a token that can only read the code of the listed repos, `github-read me/shop me/lib` |
| `secret` | exact host, request header, variable in the sandbox, Keychain item |

Store a value (it asks for it): `security add-generic-password -a $USER -s shop-api-key -w`. The sandbox
only sees a placeholder in `API_KEY`.

- **`github-read`:** the sandbox can clone and fetch these repos, but not push or open pull requests. It also
  can't read issues, pull requests or checks of private repos. All repos need the same owner, and the GitHub App must be
  installed on each. Use either `github` or `github-read`; to switch, change the line and rebuild.
- **After a change:** `sbx-up -r <flavor>`. `sbx-up -n -r <flavor>` shows what it would do.
- **A rebuild stops before removing anything** if a secret can't be read, or if the old sandbox has a
  secret of its own that isn't in the file (removing a sandbox deletes those). This also applies to
  projects without a file: add the secret, or delete it with `sbx secret rm --sandbox NAME`.
- **Two sandboxes of one project** can't share a port: the second starts without it, with a warning.
- **Removing a port:** take it out of the file and run `sbx port unpublish NAME 8000:8000`.
- **The test build** (`try--`) gets neither, so install and startup hooks can't rely on them there.

## Add-ons

`+brain` keeps project tasks in `.brain/` (`brain --help`). Add it to one start (`sbx-up all +brain`)
or to every start in `~/.config/sbx-up/addons` (a new add-on needs `-r`):

```
~/projects/shop   brain
```

The first field is a project, or `*` for all of them.

brain's hooks show the open tasks when a session starts and ask once per commit to update them.
Claude Code, Codex and agy all get them. Rebuild shell-base too: agy's hooks file links through it.

### Browser tests (`+browser`)

`page-test SCRIPT.py [FOLDER]` runs a [Playwright](https://playwright.dev/python/) script against local
pages in Chromium and WebKit, Safari's engine. The `page-test` skill shows agents how. WebKit here is
close to Safari, but doesn't replace a check on a real iPhone.

- **Disk space:** the first run downloads about 1 GB, which takes about 4 GB in the sandbox. After a
  rebuild it may have to be downloaded again.
- **Locked down:** the script's container has no network, no secrets and no rights. It can read FOLDER
  and write only to one output folder, whose path is printed. It stops after 120 seconds (`-t` changes that).
- **Nothing is installed in it:** `uv` installs the Python package in the sandbox, checked against
  `addons/browser/uv.lock`, and the container gets it read-only.
- **Blocked download:** Microsoft's registry uses a different host in each region, and the add-on allows only
  the one for western Europe. Elsewhere, allow the host named in the error:
  `sbx policy allow network --sandbox NAME REGION.data.mcr.microsoft.com`.

## Reviews

`/cross-review` has another agent review the work before a push. It is part of `personal/`.

- **By default one reviewer:** of the other agents, the one with the most usage left. If all of them
  have less than 30% left, whichever agent has the most, a fresh Claude included. If the reviewer
  fails, the next one takes over. Codex only reports its usage after a request, so
  the check sends it a tiny one.
- **Or name them:** "review with agy and codex" runs exactly those.
- **Reviewers run in normal mode** in their own worktree, so they can run tests. Afterwards the
  main agent checks that its files, branch and remote branch are unchanged. That finds mistakes in
  Git, not changes elsewhere.

This replaces the `+orch` add-on. `sbx-up` skips `orch` in your add-ons with a note; remove it from
`~/.config/sbx-up/addons`. Old reviews in a project's `.orch/` can be deleted.

## Mac installation

Use Git, Python 3, jq and a working `sbx version`. Keep the installer, release store,
`~/.local/bin`, `~/.config/rex` and `~/.config/fish` outside all sandbox mounts. A sandbox that can
edit a launcher, its library or these configs can run code on your Mac. Never run the installer from a sandbox-writable checkout.

Remove the development checkout's `bin` from your fish PATH and any old `SBX_TEMPLATES_DIR` setting.
Make a separate host-only clone and check the full commit ID against the reviewed revision.

```fish
git clone https://github.com/simbados/sandbox-templates.git ~/.local/share/sbx-templates/source
cd ~/.local/share/sbx-templates/source
git log -1 --format='%H %s'
```

For a fresh install run `python3 -I scripts/install-host.py`. To migrate a copied launcher
or old symlink, inspect the entries first. The installer prints the hidden backup paths.

```fish
ls -l ~/.local/bin/sbx-up ~/.local/bin/sbx-work ~/.local/bin/sbx-gh-token
python3 -I scripts/install-host.py --replace
```

The install includes the Keychain helper `sbx-gh-token`. It never runs the helper or configures secrets.
Check which commands fish will run and preview from a project you trust.
Personal launches load project kits, which can run install commands.

```fish
fish_add_path --move --prepend ~/.local/bin
type -a sbx-up sbx-work sbx-gh-token
cd ~/projects/shop
sbx-up -n shell
```

### Updates and rollback

All three commands and the Rex files use one release under `~/.local/share/sbx-templates/current`.
Installation copies committed files only. It leaves existing sandboxes and old releases alone.
Record the previous ID, fetch and inspect the new revision.

```fish
cd ~/.local/share/sbx-templates/source
set previous (cat ../current/REVISION)
git fetch origin
git diff $previous origin/main
git log -1 --format='%H %s' origin/main
```

After reviewing the changes, update the host-only clone and run its matching installer.

```fish
git merge --ff-only origin/main
python3 -I scripts/install-host.py
```

To roll back in the same shell, run `python3 -I scripts/install-host.py --revision $previous`.

### Personal setup

1. `sbx settings set model.server.enabled false && sbx daemon restart`
2. Optional: `sbx secret set anthropic` (else `/login` in Claude Code).
3. Per project: `sbx-up kit`, then commit `.sbx-kits/`.

## Where things are

| Path | What |
|---|---|
| `shell-base/` | base kit: Debian, Docker, fish, mise, hardened package managers, dependency scanning, allow list |
| `personal/` | sbx-up mixin for Git, Helix, terminal settings for Claude Code and Codex, personal agent guidance and the cross-review skill |
| `agents/*.ref` | agent mixins (pinned), `launch:` and `resume:` commands |
| `addons/` | optional mixins (brain, browser) |
| `project-template/` | starting `.sbx-kits/` ([README](project-template/README.md)) |
| `scripts/fetch-sbx-docs.sh` | sbx CLI reference into `docs/sbx-cli/` (gitignored, start at `INDEX.md`) |

Changing the base: edit `shell-base/` directly; after `mise.toml` changes, run
`mise lock --platform linux-x64,linux-arm64` in `shell-base/`.

## Known limits

- v3 kits can't be mixed with v1/v2 kits, and a kit set needs published registry references.
- If `sbx skills ls` on the host still lists `scan-dependencies` or `hunk-diff`, remove them
  (`sbx skills rm NAME`): they hide the bundled skills.

## Agent guidance

At startup, the personal mixin saves Docker's guidance beside each agent's instructions as
`~/.codex/sbx-guidance.md` or `~/.claude/sbx-guidance.md`. Antigravity shares Codex's file.
A Bash login retries if Docker adds the block later. Only a complete, marked prefix moves.
Both launchers load `shell-base/config/AGENTS.md`. The personal mixin appends `personal/config/AGENTS.md`.
Rebuild existing sandboxes to pick up the change.
