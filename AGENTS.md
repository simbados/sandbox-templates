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

## sbx

- Before relying on how an `sbx` command behaves (flags, output, JSON fields), read its page in
  `docs/sbx-cli/` (`sbx_port_ls.md`; `INDEX.md` lists all). Missing or older than the host's sbx:
  run `scripts/fetch-sbx-docs.sh` first. sbx itself doesn't run inside a sandbox (no KVM).

## Review

- Cross-review (agy and codex) runs for one round per change. Fix its clear findings, run the
  tests, then push without another round, and say in the PR that those fixes weren't re-reviewed.
