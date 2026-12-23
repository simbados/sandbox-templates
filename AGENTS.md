# sandbox-templates

Edit `shell-base/shell-base.dockerfile` directly. COPY only what's needed just before use.
Base network rules serve all projects. Put project hosts in mixins.
Shared rules: `shell-base/config/AGENTS.md`. Personal additions: `personal/config/AGENTS.md`.

## sbx

Check commands via `docs/sbx-cli/INDEX.md` and linked pages.
Run `scripts/fetch-sbx-docs.sh` if missing or outdated. Run sbx on the host.

## Review

Cross-review once. Fix clear findings, test and push.
Mention any fixes without another review in the PR.
