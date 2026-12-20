# brain add-on: files only, layered by sbx on top of shell-base, like orch.dockerfile (see there
# why FROM scratch, --chmod and nothing under /home/agent). brain runs with the system Python.
FROM scratch
COPY --chmod=0755 skills/brain /usr/share/brain/skills/brain
# agy finds skills only in ~/.gemini/config/skills, which shell-base links to this directory.
COPY --chmod=0755 skills/brain /usr/share/shell-base/agy-skills/brain
COPY --chmod=0755 brain /usr/local/bin/brain
