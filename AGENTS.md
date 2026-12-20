# sandbox-templates

Guidance for agents working on this repo. `shell-base/config/AGENTS.md` is not for this repo: it is
the agent guidance shipped inside the base image (`~/.claude/AGENTS.md` in every sandbox).

## Dockerfile

- Edit `shell-base/shell-base.dockerfile` directly (alongside `shell-base/config/`, `shell-base/keys/`,
  and `shell-base/skills/`). There is no Dockerfile generator or `shared/` copy step.
- Mind the build cache (see the Dockerfile's header): `COPY` only the files a step needs, right
  before that step.

## Base kit

- `shell-base/shell-base.yaml` holds the sandbox's network allow list: hosts every project needs.
  Project-specific hosts belong in a project mixin.
