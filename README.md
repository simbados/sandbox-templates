# sandbox-templates

Docker Sandboxes (`sbx`) bases for a shell and coding agents (Claude Code, Antigravity, Codex), and
`sbx-up`, which builds a project's sandbox from them. Run it on the Mac, in a project folder.
Full details: `sbx-up -h`.

## Work sandboxes

Run `bin/sbx-work` directly or export a standalone copy from this checkout on the Mac.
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

Copy them from [`host/shortcuts.fish`](host/shortcuts.fish) into `~/.config/fish/config.fish`.

| | |
|---|---|
| `sa [-r] [claude]` | `sbx-up all` for this project |
| `sr` / `sup` | `rebuild-open` / update sbx and `reopen` |
| `se [cmd]` | shell or command in this project's sandbox |
| `spp 8080` | publish a port of this project's sandbox (prefers `<project>-all`) |
| `snet pypi.org` | allow hosts for this project's sandbox only |

### Rebuilding open tabs

Preview with `sr -n`. For personal sandboxes created with `sbx-up`, `sr` and `sup` recognize
`se`, `se codex` and `se claude`. Shell tabs return to Bash. Agent tabs opened through `se`
show a conversation picker because the process list lacks session IDs. Close tabs running
other commands before rebuilding. Several tabs on one sandbox share one rebuild.

## Good to know

- **After `git pull` here or an edit in `.sbx-kits/`:** `sbx-up -r <flavor>` (e.g. `-r all`). A sandbox keeps the kits it was
  created with; anything installed by hand in it is gone after a rebuild.
- **A rebuild keeps** published ports and agent conversations, never logins. Running servers don't
  survive: put them in the project mixin as `startup` hooks
  ([example](project-template/.sbx-kits/project/project.yaml)).
- **Locked files:** every start makes `.git/hooks`, `.git/config` and `.sbx-kits/` read-only (also
  for the Mac). `sbx-up unlock` before `git push -u` or editing a mixin, ideally with the sandbox
  stopped: until the next start, a running sandbox can change them too.
- **Names** come from the folder name: `/a/shop` and `/b/shop` both map to `shop-<flavor>`, and
  `sbx-up` refuses the second. Give projects distinct folder names.
- **Saved state** is in `~/.local/state/sbx-up/` (mounts, add-ons, restore).

## Add-ons

`+orch` (cross-agent review, `/cross-review`; [README](addons/orch/orch/README.md)) and `+brain`
(project tasks in `.brain/`, `brain --help`). Add to one start (`sbx-up all +orch`) or to every
start in `~/.config/sbx-up/addons` (a new add-on needs `-r`):

```
~/projects/shop   orch
*                 brain
```

brain's hooks show the open tasks when a session starts and ask once per commit to update them.
Claude Code and Codex get them; agy gets only the skill text (its hook format isn't documented).

## Setup (once)

1. `sbx version` works; clone this repo, e.g. to `~/projects/sandbox-templates`.
2. `mkdir -p ~/.local/bin && ln -s ~/projects/sandbox-templates/bin/sbx-up ~/.local/bin/sbx-up`
   Keep `~/.local/bin` on `PATH`. Test with `sbx-up -n shell`.
   A symlink keeps the launcher and library in sync. For a copied launcher, set
   `set -gx SBX_TEMPLATES_DIR ~/projects/sandbox-templates` in `~/.config/fish/config.fish`. Use a trusted absolute
   path because the launcher loads `lib/sandbox.sh` from there when its own copy is missing.
3. `sbx settings set model.server.enabled false && sbx daemon restart`
4. Optional: `sbx secret set anthropic` (else `/login` in Claude Code).
5. Per project: `sbx-up kit`, then commit `.sbx-kits/`.

## Where things are

| Path | What |
|---|---|
| `shell-base/` | base kit: Debian, Docker, fish, mise, hardened package managers, dependency scanning, allow list |
| `personal/` | sbx-up mixin for Git, Helix and personal agent guidance |
| `agents/*.ref` | agent mixins (pinned), `launch:` and `resume:` commands |
| `addons/` | optional mixins (orch, brain) |
| `project-template/` | starting `.sbx-kits/` ([README](project-template/README.md)) |
| `scripts/harden-package-managers.sh` | the same hardening for other images (`--help`) |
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
