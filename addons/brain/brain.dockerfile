# brain add-on: files only, layered by sbx on top of shell-base. FROM scratch has no shell, so
# nothing runs here and modes come from --chmod (COPY would keep the checkout's). Nothing goes
# under /home/agent: a layer from scratch would bring its own (root-owned) parent directories.
# brain runs with the system Python.
FROM scratch
COPY --chmod=0755 skills/brain /usr/share/brain/skills/brain
# agy finds skills only in ~/.gemini/config/skills, which shell-base links to this directory.
COPY --chmod=0755 skills/brain /usr/share/shell-base/agy-skills/brain
COPY --chmod=0755 brain /usr/local/bin/brain
# Hooks: tasks at session start, a reminder after commits (brain hook). Claude Code reads drop-ins
# from managed-settings.d (it must stay root-owned 0755), next to the kits' own user hooks. Codex
# trusts the system hooks.json without review. agy reads ~/.gemini/config/hooks.json through
# the symlink shell-base creates to /usr/share/shell-base/agy-hooks.json.
# 0755, not 0644: --chmod also sets the mode of the folders COPY creates, and sbx lays them over
# the base's. A 0644 /etc/claude-code hides all managed settings, deny rules included.
COPY --chmod=0755 hooks/claude.json /etc/claude-code/managed-settings.d/brain.json
COPY --chmod=0755 hooks/codex.json /etc/codex/hooks.json
COPY --chmod=0755 hooks/agy.json /usr/share/shell-base/agy-hooks.json
