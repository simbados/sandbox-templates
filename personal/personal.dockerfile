# Stage files outside /home so a scratch layer cannot change the home directory's owner.
# Always 0755: --chmod also sets the mode of the folders COPY creates. With 0644 nobody but root
# can open them, and sbx lays them over the base's folders.
FROM scratch
COPY --chmod=0755 config/AGENTS.md config/git/gitconfig config/helix/config.toml /usr/share/personal/
COPY --chmod=0755 config/codex/config.toml /etc/codex/config.toml
COPY --chmod=0755 config/compact-guidance config/install-personal config/git/gh-push-verified /usr/local/bin/
COPY --chmod=0755 skills/cross-review /usr/share/personal/skills/cross-review
# agy finds skills only in ~/.gemini/config/skills, which shell-base links to this directory.
COPY --chmod=0755 skills/cross-review /usr/share/shell-base/agy-skills/cross-review
COPY --chmod=0755 config/guidance-login.sh /etc/profile.d/sbx-guidance.sh
