# brain add-on: files only, layered by sbx on top of shell-base, like orch.dockerfile (see there
# why FROM scratch, --chmod and nothing under /home/agent). brain runs with the system Python.
FROM scratch
COPY --chmod=0755 skills/brain /usr/share/brain/skills/brain
# agy finds skills only in ~/.gemini/config/skills, which shell-base links to this directory.
COPY --chmod=0755 skills/brain /usr/share/shell-base/agy-skills/brain
COPY --chmod=0755 brain /usr/local/bin/brain
# Hooks: tasks at session start, a reminder after commits (brain hook). Claude Code reads drop-ins
# from managed-settings.d (it must stay root-owned 0755), next to the kits' own user hooks. Codex
# trusts the system hooks.json without review. agy reads ~/.gemini/config/hooks.json, which
# shell-base links to /usr/share/shell-base/agy-hooks.json (empty there; this replaces it).
COPY --chmod=0644 hooks/claude.json /etc/claude-code/managed-settings.d/brain.json
COPY --chmod=0644 hooks/codex.json /etc/codex/hooks.json
COPY --chmod=0644 hooks/agy.json /usr/share/shell-base/agy-hooks.json
