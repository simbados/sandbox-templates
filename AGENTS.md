# sandbox-templates

Guidance for agents working on this repo. `shell-base/config/AGENTS.md` is not for this repo: it is
the agent guidance shipped inside the base image (`~/.claude/AGENTS.md` in every sandbox).

## Dockerfile

- Edit `shell-base/shell-base.dockerfile` directly (alongside `shell-base/config/`, `shell-base/keys/`,
  and `shell-base/skills/`). There is no Dockerfile generator or `shared/` copy step.
- When adding or changing layers, always consider the build cache: a change to one layer rebuilds
  it and every layer after it. Put slow, rarely changing steps (apt, mise, `mise install`) first and
  small, often edited files (config, agent guidance, skills) last. `COPY` only the files a step
  needs, right before that step.

## Base kit

- `shell-base/shell-base.yaml` holds the sandbox's network allow list: hosts every project needs.
  Project-specific hosts belong in a project mixin.

## Git

- Never commit directly to `main`. Work in a git worktree on a new branch and open a pull request:
  `git fetch origin && git worktree add -b <branch> .worktrees/<name> origin/main`. Use a flat
  `<name>` without slashes (e.g. `feat-shortcuts` for `feat/shortcuts`), so removing the worktree
  leaves no empty parent directory.
- Ask the user before pushing the branch and opening the pull request.
