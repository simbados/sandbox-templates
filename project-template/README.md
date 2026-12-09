# Project template (`sbx env`)

Copy `sbxenv.yaml` (and `.sbx-kits/` if you need custom local mixins) into a project, edit them, then run from the project directory using `sbx env` (merge order: base → project → agent layers):

```fish
# Preview what will be provisioned / mounted
sbx env plan --name my-project-claude \
  ~/.sbxenv.yaml \
  ./sbxenv.yaml \
  ~/projects/sandbox-templates/envs/claude.sbxenv.yaml

# Start or reattach
sbx env run --name my-project-claude \
  ~/.sbxenv.yaml \
  ./sbxenv.yaml \
  ~/projects/sandbox-templates/envs/claude.sbxenv.yaml
```

*(See the repo `README.md` for the `sbx-proj` fish helper that handles slugging and layer paths automatically.)*

## What goes where

| Need | Where |
| --- | --- |
| Remote kits (e.g. `registry.example.invalid/playwright:1.0`) | `kits:` in `sbxenv.yaml` |
| Env vars, ports, `workspace.clone: true` | `sbxenv.yaml` |
| Hosts the project reaches | `.sbx-kits/<name>/<name>.yaml` (`network-policy@1` → `runtime.allow`) |
| apt packages, `mise use`, small setup | `.sbx-kits/<name>/<name>.yaml` (`lifecycle@1` → `install`) |
| Config files | `.sbx-kits/<name>/<name>.yaml` (`lifecycle@1` → `files`) |
| Standalone binaries, slow installs | `.sbx-kits/<name>/<name>.dockerfile` (built once, cached) |

A mixin's Dockerfile only contributes the files it produces. Download in a build stage and copy the result into an empty image:

```dockerfile
# .sbx-kits/project/project.dockerfile
FROM debian:trixie-slim AS build
ARG TARGETARCH
RUN apt-get update && apt-get install -y --no-install-recommends curl ca-certificates \
 && mkdir -p /out/usr/local/bin \
 && curl -fsSL "https://downloads.example.invalid/tool-linux-${TARGETARCH}" -o /out/usr/local/bin/tool \
 && chmod 0755 /out/usr/local/bin/tool
FROM scratch
COPY --from=build /out/ /
```

Downloads in a Dockerfile use the build machine's network, so they need no allow rule.
