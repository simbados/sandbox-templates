# sandbox-templates (`sbx env` draft)

Reusable Docker Sandboxes (`sbx`) base kit and layered `sbxenv.yaml` overlays for project sandboxes (Claude Code, Google Antigravity, plain shell), plus a trimmed `sbx-up` for anonymous/sealed throwaway sandboxes. Renovate keeps the base image, tool versions, and agent mixin digests up to date.

> **Draft note:** Verify on the Mac mini host that your `sbx` version supports `sbx env` and accepts a local v3 workload kit in `envs/base.sbxenv.yaml` (`agent: ../shell-base`) with `sbx env plan`.

## Pieces

- `shell-base/`: v3 workload kit on Docker's hardened Debian 13 sandbox ([`sbx/shell`](https://hub.docker.com/r/sbx/shell)) with Docker, mise (node, hunk, helix, glow), supply-chain presets, shared agent guidance (`config/AGENTS.md`), skills (`shell-base/skills/`), and base network allow list.
- `envs/`: layered `sbxenv.yaml` files composed with `sbx env` (Compose-style deep merge):
  - `base.sbxenv.yaml`: `shell-base` workload and default login bash `cmd`.
  - `claude.sbxenv.yaml`: pinned `sbx/claude-mixin` + `claude --permission-mode auto`.
  - `antigravity.sbxenv.yaml`: pinned `sbx/antigravity-mixin` + `agy`.
  - `all.sbxenv.yaml`: every agent mixin + login bash.
- `project-template/`: starter `sbxenv.yaml` and `.sbx-kits/` for projects.
- `bin/sbx-up`: kept for **anonymous / sealed** throwaway sandboxes (`sbx run --rm` on an empty cache workspace), reading agent pins from `envs/*.sbxenv.yaml`.

## Project sandboxes (`sbx env`)

From a project directory containing `sbxenv.yaml`, pass the layers in order:

```fish
# Preview changes (no side effects)
sbx env plan --name (basename $PWD)-claude \
  $SBX_TEMPLATES_DIR/envs/base.sbxenv.yaml \
  $SBX_TEMPLATES_DIR/envs/claude.sbxenv.yaml \
  ./sbxenv.yaml

# Create/start and attach
sbx env run --name (basename $PWD)-claude \
  $SBX_TEMPLATES_DIR/envs/base.sbxenv.yaml \
  $SBX_TEMPLATES_DIR/envs/claude.sbxenv.yaml \
  ./sbxenv.yaml

# Rebuild from updated kits
sbx env rm -f --name (basename $PWD)-claude ./sbxenv.yaml
sbx env run ...
```

### Fish helper function

Put this in `~/.config/fish/functions/sbx-proj.fish` for short commands (`sbx-proj claude`, `sbx-proj -r claude`, `sbx-proj plan claude`):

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

  set -l flavor $argv[1]
  test -n "$flavor"; or set flavor shell
  set -l rest $argv[2..]

  set -l name (string lower -- (basename $PWD))-$flavor
  set -l files "$repo/envs/base.sbxenv.yaml"
  if test "$flavor" != shell
    set -a files "$repo/envs/$flavor.sbxenv.yaml"
  end
  if test -f ./sbxenv.yaml
    set -a files ./sbxenv.yaml
  end

  if test $rebuild -eq 1
    sbx env rm -f --name $name $files
  end
  sbx env $subcmd --name $name $files $rest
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
