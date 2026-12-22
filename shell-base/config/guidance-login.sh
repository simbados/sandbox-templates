# sbx-up launches agents with bash -lc. Skip the helper on ordinary logins.
if [ "${HOME:-}" = /home/agent ] && [ "${UID:-}" = 1000 ]; then
  for sbx_file in "$HOME/.codex/AGENTS.md" "$HOME/.claude/CLAUDE.md"; do
    if [ -f "$sbx_file" ] && IFS= read -r sbx_line < "$sbx_file" &&
       [ "$sbx_line" = '<!-- sbx:guidance start -->' ]; then
      /usr/local/bin/compact-guidance || echo 'Could not shorten sbx guidance' >&2
      break
    fi
  done
  unset sbx_file sbx_line
fi
