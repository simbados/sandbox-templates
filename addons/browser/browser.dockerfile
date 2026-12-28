# browser add-on: files only, layered by sbx on top of shell-base (see addons/brain/brain.dockerfile
# for why FROM scratch, 0755 and nothing under /home/agent).
FROM scratch
COPY --chmod=0755 skills/page-test /usr/share/browser/skills/page-test
# agy finds skills only in ~/.gemini/config/skills, which shell-base links to this directory.
COPY --chmod=0755 skills/page-test /usr/share/shell-base/agy-skills/page-test
COPY --chmod=0755 image.ref run.py pyproject.toml uv.lock /usr/share/browser/
COPY --chmod=0755 page-test /usr/local/bin/page-test
