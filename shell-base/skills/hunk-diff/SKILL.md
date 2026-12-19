---
name: hunk-diff
description: >
  Review changes with Hunk, the terminal diff viewer. Use when asked to review a diff, a branch
  or pending changes with hunk, or to answer the user's notes and replies in a Hunk review.
---

Load Hunk's own skill for the review: `hunk skill path` prints where it is.

## Answer the user's notes while the review is open

Hunk doesn't tell you when the user adds a note or replies (`R`). So after posting your comments:

1. Check existing notes once: `hunk session comment list --repo . --type user`.
2. Run the script below as a background watch (e.g. Claude's Monitor tool, 30-minute timeout),
   from the review's repo. It prints one JSON line per new or edited user note.
3. Answer each note in its thread: `hunk session comment add --repo . --reply-to <id> --summary "…"`.
   If it asks for a code change, make it and say so.
4. When the watch expires, restart it, until the user ends the review or the script exits
   (window closed). Don't poll with a recurring agent loop like `/loop`: it costs a turn a minute.

```bash
# Prints each new or edited user note in the live Hunk session as one JSON line, e.g.
#   {"id":"user:5f2c…","parentId":"…","summary":"Why not reuse the helper here?",…}
# Exits with a message after 3 failed polls in a row (window closed, daemon gone).
list() { hunk session comment list --repo . --type user --json 2>&1; }
notes() { jq -c '.comments[]?' <<<"$1" | sort; }
out=$(list) || { echo "hunk session unavailable: $out"; exit 1; }
prev=$(notes "$out"); fails=0
while true; do
  sleep 3
  if out=$(list); then
    fails=0
    cur=$(notes "$out")
    comm -13 <(printf '%s\n' "$prev") <(printf '%s\n' "$cur") | grep -v '^$'
    prev=$cur
  else
    fails=$((fails + 1))
    [ "$fails" -lt 3 ] || { echo "hunk session unavailable: $out"; exit 1; }
  fi
done
```
