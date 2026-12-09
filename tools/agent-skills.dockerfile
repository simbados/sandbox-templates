# Ships this repo's agent skills (shell-base/skills/<name>/SKILL.md) in the image. shell-base.yaml
# declares one com.docker.sandbox/agent-skill@1 entry per skill, and sbx exposes each at
# <destination>/<name> in every skills directory a kit in the sandbox declares
# (agent-skills@1; claude-mixin declares /home/agent/.claude/skills). The sources stay outside
# any discovery directory, since sbx assembles those itself.
COPY shell-base/skills /usr/share/shell-base/skills

# Antigravity (agy) does not declare com.docker.sandbox/agent-skills@1, so sbx only exposes the
# bundled skills above to Claude (~/.claude/skills). Symlink them into agy's global skills
# directory (~/.gemini/config/skills) so agy discovers them too.
RUN mkdir -p /home/agent/.gemini/config && \
    ln -sfn /usr/share/shell-base/skills /home/agent/.gemini/config/skills
