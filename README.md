# sandbox-templates

Docker Sandboxes (`sbx`) bases for a shell and coding agents (Claude Code, Antigravity, Codex), and
`sbx-up`, which builds a project's sandbox from them. Run it on the Mac, in a project folder.
Full details: `sbx-up -h`.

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

Both launchers share package hardening, tools, Claude artifact restrictions and the base network
allowlist. Both bundle `scan-dependencies` and require checks before dependency changes.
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
| `github` | a token for this one repo from `sbx-gh-token` |
| `secret` | exact host, request header, variable in the sandbox, Keychain item |

Store a value (it asks for it): `security add-generic-password -a $USER -s shop-api-key -w`. The sandbox
only sees a placeholder in `API_KEY`.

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
| `addons/` | optional mixins (brain) |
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
