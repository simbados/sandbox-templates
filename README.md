# sandbox-templates

Reusable Docker Sandboxes (`sbx`) base kit (`shell-base/`) and layered `sbxenv.yaml` configs (`envs/`) for Claude Code, Google Antigravity, or future agents, plus a trimmed `sbx-up` for throwaway sealed sandboxes.

## New laptop setup (fish)

1. Install `sbx` (verify with `sbx version`) and disable its local model server once:
   ```fish
   sbx settings set model.server.enabled false
   sbx daemon restart
   ```
2. Clone this repo and put `bin/` on `PATH`:
   ```fish
   git clone git@github.com:simbados/sandbox-templates.git ~/projects/sandbox-templates
   fish_add_path "$HOME/projects/sandbox-templates/bin"
   ```
3. Create `~/.sbxenv.yaml` pointing to `shell-base` with an absolute path (a plain copy of `envs/base.sbxenv.yaml` breaks its relative `../shell-base` path):
   ```yaml
   schemaVersion: "1"
   agent: /Users/me/projects/sandbox-templates/shell-base
   cmd: ["-l"]
   ```
4. *(Optional)* Add `sbx-proj` to `~/.config/fish/functions/sbx-proj.fish` (below) for short multi-layer commands.

## How to use it

Copy `project-template/sbxenv.yaml` (and `.sbx-kits/` if needed) into a project, then run from the project directory. Files merge left-to-right (**base → project → agent layers**):

```fish
# Base (shell-base) + project only — opens bash
sbx env run

# Stack one or more agent/tool layers from envs/ (with sbx-proj)
sbx-proj claude                  # base + project + Claude Code
sbx-proj antigravity             # base + project + Antigravity (agy)
sbx-proj claude antigravity      # stack multiple layers (or future envs/<name>.sbxenv.yaml)
sbx-proj -r claude               # rebuild from updated kits
sbx-proj plan claude             # preview without running
```

Without `sbx-proj`, pass the files directly (explicit paths skip `~/.sbxenv.yaml`, so list it first):
```fish
sbx env run --name my-project-claude ~/.sbxenv.yaml ./sbxenv.yaml ~/projects/sandbox-templates/envs/claude.sbxenv.yaml
```

### Throwaway sealed sandboxes (`sbx-up`)
Runs on an empty `~/.cache/sbx-up/sealed-<flavor>` directory with `--rm` (no project mounted; `sealed` keyword is required so it can't be confused with a project launch):
```fish
sbx-up sealed claude                # removed on exit
sbx-up sealed -c test claude        # named sealed-claude-test
sbx-up sealed -k claude             # keep after exit; -r -k to rebuild
```

## Layout

- `shell-base/` — Debian 13 sandbox (`sbx/shell`) + Docker, `mise` (node, hunk, helix, glow), supply-chain presets, `config/AGENTS.md`, skills, and base network allow list.
- `envs/` — composable `sbxenv.yaml` layers (`base`, `claude`, `antigravity`, `all`). Add a new agent by adding `envs/<name>.sbxenv.yaml` (Renovate keeps digests pinned).
- `project-template/` — starter `sbxenv.yaml` (defaults to `workspace.clone: true` to protect host `.git/`) and `.sbx-kits/`.
- `bin/sbx-up` — launcher for sealed throwaway sandboxes.

After editing `shell-base/template.yaml`, `tools/*.dockerfile`, or `config/`, regenerate with:
```bash
python3 scripts/generate_dockerfile.py shell-base
```

## Optional: `sbx-proj` fish function

Save as `~/.config/fish/functions/sbx-proj.fish`:

```fish
function sbx-proj
  set -l repo "$SBX_TEMPLATES_DIR"
  test -n "$repo"; or set repo "$HOME/projects/sandbox-templates"

  set -l rebuild 0; set -l subcmd run
  while test (count $argv) -gt 0
    switch $argv[1]
      case -r; set rebuild 1; set argv $argv[2..]
      case plan rm; set subcmd $argv[1]; set argv $argv[2..]
      case '*'; break
    end
  end

  set -l layers; set -l passthrough; set -l after_dash 0
  for arg in $argv
    if test $after_dash -eq 1; set -a passthrough $arg
    else if test "$arg" = "--"; set after_dash 1; set -a passthrough $arg
    else; set -a layers $arg; end
  end

  set -l base (string lower -- (basename $PWD) | string replace -ra '[^a-z0-9.-]+' '-' | string trim -c '-')
  test -n "$base"; or set base project
  set -l suffix (string join '-' -- $layers); test -n "$suffix"; or set suffix shell
  set -l name "$base-$suffix"

  set -l files "$repo/envs/base.sbxenv.yaml"
  test -f ./sbxenv.yaml; and set -a files ./sbxenv.yaml
  for layer in $layers
    test "$layer" = shell; and continue
    set -a files "$repo/envs/$layer.sbxenv.yaml"
  end

  if test $rebuild -eq 1 -a "$subcmd" = run
    sbx env rm -f --name $name $files
  end
  sbx env $subcmd --name $name $files $passthrough
end
```
