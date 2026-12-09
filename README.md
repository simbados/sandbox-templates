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
3. Create `~/.sbxenv.yaml` pointing to `shell-base` (use an absolute path; a plain copy of `envs/base.sbxenv.yaml` breaks `../shell-base`):
   ```yaml
   schemaVersion: "1"
   agent: /Users/me/projects/sandbox-templates/shell-base
   cmd: ["-l"]
   ```
   *(Or symlink it: `ln -s ~/projects/sandbox-templates/envs/base.sbxenv.yaml ~/.sbxenv.yaml`.)*
4. *(Optional)* Add `sbx-proj` to `~/.config/fish/functions/sbx-proj.fish` (below) for short multi-layer commands.

## How to use it

Copy `project-template/sbxenv.yaml` (and `.sbx-kits/` if needed) into a project, then run from the project directory:

```fish
# Base (shell-base) + project only — opens bash
sbx env run

# Stack one or more agent/tool layers from envs/ (with sbx-proj)
sbx-proj claude              # base + project + Claude Code
sbx-proj antigravity         # base + project + Antigravity (agy)
sbx-proj claude opencode     # stack multiple layers
sbx-proj -r claude           # rebuild from updated kits
sbx-proj plan claude         # preview without running
```

Without `sbx-proj`, pass the files directly (explicit paths skip `~/.sbxenv.yaml`, so list it first):
```fish
sbx env run --name (basename $PWD)-claude ~/.sbxenv.yaml ./sbxenv.yaml ~/projects/sandbox-templates/envs/claude.sbxenv.yaml
```

### Throwaway sealed sandboxes (`sbx-up`)
Runs on an empty `~/.cache/sbx-up/sealed-<flavor>` directory with `--rm` (no project mounted):
```fish
sbx-up claude                # removed on exit
sbx-up -c test claude        # named sealed-claude-test
sbx-up -k claude             # keep after exit; -r -k to rebuild
```

## Layout

- `shell-base/` — Debian 13 sandbox (`sbx/shell`) + Docker, `mise` (node, hunk, helix, glow), supply-chain presets, `config/AGENTS.md`, skills, and base network allow list.
- `envs/` — composable `sbxenv.yaml` layers (`base`, `claude`, `antigravity`, `all`). Add a new agent by adding `envs/<name>.sbxenv.yaml` (Renovate keeps digests pinned).
- `project-template/` — starter `sbxenv.yaml` and `.sbx-kits/`.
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

  set -l suffix (string join '-' -- $layers); test -n "$suffix"; or set suffix shell
  set -l name (string lower -- (basename $PWD))-$suffix
  set -l files "$repo/envs/base.sbxenv.yaml"
  test -f ./sbxenv.yaml; and set -a files ./sbxenv.yaml
  for layer in $layers
    test "$layer" = shell; and continue
    set -a files "$repo/envs/$layer.sbxenv.yaml"
  end

  test $rebuild -eq 1; and sbx env rm -f --name $name $files
  sbx env $subcmd --name $name $files $passthrough
end
```
