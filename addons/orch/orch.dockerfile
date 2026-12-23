# orch add-on: files only, layered by sbx on top of shell-base. FROM scratch has no shell, so
# nothing runs here and modes come from --chmod (COPY would keep the checkout's modes; a 600
# file there would be unreadable for the agent user). Everything is root-owned, so the tool that
# judges an agent's work isn't writable without sudo. Nothing goes under /home/agent: a layer
# from scratch would bring its own (root-owned) parent directories.
FROM scratch
COPY --chmod=0755 orch/orch orch/agents.toml /usr/share/orch/
COPY --chmod=0755 orch/orch_lib /usr/share/orch/orch_lib
COPY --chmod=0755 orch/prompts /usr/share/orch/prompts
COPY --chmod=0755 orch/schemas /usr/share/orch/schemas
COPY --chmod=0755 skills/cross-review /usr/share/orch/skills/cross-review
# agy finds skills only in ~/.gemini/config/skills, which the personal mixin links to this directory.
COPY --chmod=0755 skills/cross-review /usr/share/shell-base/agy-skills/cross-review
COPY --chmod=0755 bin/orch /usr/local/bin/orch
