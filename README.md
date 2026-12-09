# sandbox-templates (`sbx env` draft)

Reusable Docker Sandboxes (`sbx`) base kit and layered `sbxenv.yaml` overlays for project sandboxes (Claude Code, Google Antigravity, plain shell, or future agents like opencode), plus a trimmed `sbx-up` for anonymous/sealed throwaway sandboxes. Renovate keeps the base image, tool versions, and agent mixin digests up to date.

> **Draft note:** Verify on the host that your `sbx` version supports `sbx env` and accepts a local v3 workload kit in `agent:` with `sbx env plan`.

## Pieces

- `shell-base/`: v3 workload kit on Docker's hardened Debian 13 sandbox ([`sbx/shell`](https://hub.docker.com/r/sbx/shell)) with Docker, mise (node, hunk, helix, glow), supply-chain presets, shared agent guidance (`config/AGENTS.md`), skills (`shell-base/skills/`), and base network allow list.
- `envs/`: layered `sbxenv.yaml` files composed with `sbx env` (Compose-style deep merge):
  - `base.sbxenv.yaml`: `shell-base` workload and default login bash `cmd`.
  - `claude.sbxenv.yaml`: pinned `sbx/claude-mixin` + `claude --permission-mode auto`.
  - `antigravity.sbxenv.yaml`: pinned `sbx/antigravity-mixin` + `agy`.
  - `all.sbxenv.yaml`: every agent mixin + login bash.
  - Adding a new agent (e.g. `opencode`) is just adding one `envs/<agent>.sbxenv.yaml` file.
- `project-template/`: starter `sbxenv.yaml` and `.sbx-kits/` for projects.
- `bin/sbx-up`: kept for **anonymous / sealed** throwaway sandboxes (`sbx run --rm` on an empty cache workspace), reading agent pins from `envs/*.sbxenv.yaml`.

## Setup on a new machine (fish)

1. Clone this repo and put `bin/` on `PATH`:

   ```fish
   git clone git@github.com:simbados/sandbox-templates.git ~/projects/sandbox-templates
   fish_add_path "$HOME/projects/sandbox-templates/bin"
   ```

2. Create `~/.sbxenv.yaml` pointing to `shell-base` (base layer only, no agents):

   ```yaml
   # ~/.sbxenv.yaml
   schemaVersion: "1"
   agent: /Users/me/projects/sandbox-templates/shell-base
   cmd: ["-l"]
   ```

   Use an absolute path here (a plain copy of `envs/base.sbxenv.yaml` would break its relative `../shell-base` path). Alternatively, if you prefer a symlink:
   `ln -s ~/projects/sandbox-templates/envs/base.sbxenv.yaml ~/.sbxenv.yaml`.

## Project sandboxes (`sbx env`)

Each project keeps only its own `sbxenv.yaml` (`workspace: .`, local `./.sbx-kits/project`, extra kits, ports, env)—no agent hardcoded.

```fish
# Plain shell (base + project): auto-merges ~/.sbxenv.yaml + ./sbxenv.yaml
sbx env run

# With one or more layers on top (explicit paths skip ~/.sbxenv.yaml, so list it first)
sbx env run --name (basename $PWD)-claude \
  ~/.sbxenv.yaml \
  ./sbxenv.yaml \
  ~/projects/sandbox-templates/envs/claude.sbxenv.yaml

# Preview changes without applying
sbx env plan --name (basename $PWD)-claude \
  ~/.sbxenv.yaml \
  ./sbxenv.yaml \
  ~/projects/sandbox-templates/envs/claude.sbxenv.yaml
```

### Fish helper function (composable layers)

Put this in `~/.config/fish/functions/sbx-proj.fish` to stack any number of layers from `envs/` (`sbx-proj`, `sbx-proj claude`, `sbx-proj claude opencode`, `sbx-proj -r claude`, `sbx-proj plan claude`):

```fish
function sbx-proj
  set -l repo "$SBX_TEMPLATES_DIR"
  test -n "$repo"; or set repo "$HOME/projects/sandbox-templates"

  set -l rebuild 0
  set -l subcmd run
  while test (count $argv) -gt 0
    switch $argv[1]
      case -r
        set rebuild 1
        set argv $argv[2..]
      case plan rm
        set subcmd $argv[1]
        set argv $argv[2..]
      case '*'
        break
    end
  end

  set -l layers
  set -l passthrough
  set -l after_dash 0
  for arg in $argv
    if test $after_dash -eq 1
      set -a passthrough $arg
    else if test "$arg" = "--"
      set after_dash 1
      set -a passthrough $arg
    else
      set -a layers $arg
    end
  end

  set -l suffix (string join '-' -- $layers)
  test -n "$suffix"; or set suffix shell
  set -l name (string lower -- (basename $PWD))-$suffix

  set -l files "$repo/envs/base.sbxenv.yaml"
  if test -f ./sbxenv.yaml
    set -a files ./sbxenv.yaml
  end
  for layer in $layers
    test "$layer" = shell; and continue
    set -a files "$repo/envs/$layer.sbxenv.yaml"
  end

  if test $rebuild -eq 1
    sbx env rm -f --name $name $files
  end
  sbx env $subcmd --name $name $files $passthrough
end
```

## Anonymous / sealed sandboxes (`sbx-up`)

`bin/sbx-up` is kept specifically for throwaway sandboxes on an empty `~/.cache/sbx-up/sealed-<flavor>` directory with `--rm`:

```fish
sbx-up claude                 # sealed-claude, removed on exit (--rm)
sbx-up -c test claude         # sealed-claude-test alongside it
sbx-up -k claude              # kept after exit; re-run with -k to reattach
sbx-up -r -k claude           # rebuild kept sealed sandbox (keeps workspace)
sbx-up -n claude              # dry run
```

## Changing the bases

`shell-base/shell-base.dockerfile` and `shell-base/shared/` are generated from `shell-base/template.yaml`, `tools/*.dockerfile`, and `config/`. After editing any of those, run:

```bash
python3 scripts/generate_dockerfile.py shell-base
```
