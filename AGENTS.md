# sandbox-templates

Edit `shell-base/shell-base.dockerfile` directly. COPY only what's needed just before use.
Base network rules serve all projects. Put project hosts in mixins.
`personal/config/AGENTS.md` ships in personal sandboxes.

## sbx

Check command behavior against `docs/sbx-cli/INDEX.md` and the linked page.
Run `scripts/fetch-sbx-docs.sh` if missing or outdated. Run sbx on the host.

## Review

Run one cross-review round per change. Fix clear findings, test and push.
Mention any fixes without another review in the PR.
