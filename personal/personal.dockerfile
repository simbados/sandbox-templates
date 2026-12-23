# Stage files outside /home so a scratch layer cannot change the home directory's owner.
FROM scratch
COPY --chmod=0644 config/AGENTS.md config/CLAUDE.md config/git/gitconfig config/helix/config.toml /usr/share/personal/
COPY --chmod=0755 config/compact-guidance config/install-personal config/git/gh-push-verified /usr/local/bin/
COPY --chmod=0644 config/guidance-login.sh /etc/profile.d/sbx-guidance.sh
COPY --chmod=0755 skills /usr/share/shell-base/agy-skills
