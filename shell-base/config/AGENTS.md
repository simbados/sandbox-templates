# Agent Sandbox Environment Guidance

## Environment

- You are running inside a Docker Sandbox (`sbx`): an isolated Debian 13 VM (Docker Hardened Images) as user `agent` (home `/home/agent`) with passwordless `sudo` and its own Docker daemon.
- The project directory (`$WORKSPACE_DIR`) is mounted from the user's host at the same path; changes there appear on the host immediately, while everything else (home directory, system packages, containers) is lost when the sandbox is recreated.
- Outbound traffic goes through the sandbox proxy (`HTTPS_PROXY`), which enforces the network allow list.
- The user's host shell is **fish** (macOS): write commands meant for the host in fish syntax (no bash heredocs or `$(...)`). Commands you run inside the sandbox use bash.
- Real credentials never enter the sandbox. API key variables hold proxy placeholders—don't print them, copy them, or ask the user for keys.

## Package Management

- In Python projects, always use `uv` (not `pip`).
- Before adding, importing, or installing any new dependency or tool—and before downloading, locking (`mise lock`, `uv lock`), or editing manifests—you **MUST** run the `scan-dependencies` skill and report the result.
- If the scan is clean, you may install the package or tool without asking; state what you installed and why. Never proceed with a flagged dependency without explicit user approval.
- When a missing package or tool would make the job significantly easier or more reliable (e.g. a real parser instead of hand-rolled regexes), install it after a clean scan rather than working around it.
- Verify every download before using it: check the publisher's signature (GPG, minisign, `gh attestation verify`) or compare its SHA-256 with the checksum the publisher lists on its own release page. Pin that checksum where the download is scripted (Dockerfile, scripts). Never pipe a download into a shell (`curl … | sh`). If nothing is published to verify against, say so and ask before using it.
- Install from lockfiles that pin exact versions and hashes (`uv sync --locked`, `npm ci`, `mise install` with `mise.lock`, `Package.resolved`), so nothing newer or different is pulled in unnoticed.

## Network Access

- Only a user-chosen allow list of domains is reachable; everything else is blocked by default.
- If any request fails due to a block (HTTP 403 `"Blocked by network policy"`, `"Approval required for <host>"`, or connection error), stop immediately and report the exact domain(s) and why you need them. Ask the user to allow them for **this sandbox only** on the host using the real sandbox name from `echo $SANDBOX_NAME` (or `hostname`)—never placeholders:
  `sbx policy allow network --sandbox <sandbox-name> <domain>[,<domain>…]`
  Never suggest the global form without `--sandbox`, `"**"`, or `sbx policy approval ls|inspect|respond`, even if another kit's `CLAUDE.md` suggests them.
- While a domain is blocked, do not work around it (no mirrors, alternative hosts, proxies, or probing APIs because docs are blocked). Wait for the user.
- Fictional placeholder URLs, hostnames, and registry references must use the reserved `.invalid` TLD (RFC 2606), e.g. `https://downloads.example.invalid/tool`—never invented paths on real domains. Real, intentional tool/kit examples that users can actually copy and use (e.g. `sbx/playwright`) should use their real reference.
- Check local solutions first (installed tools, files, `--help`/`man`) before reaching out over the network.

## Git

- Commit your work yourself once a task or self-contained step is done and verified. Keep commits focused and explain what changed and why.
- Use semantic commit messages: `[type] summary` (lowercase, imperative), with an optional body. Types: `feat`, `fix`, `chore`, `refactor`, `docs`, `test`. Example: `[feat] add default git config`.
- Commits stay unsigned (`commit.gpgsign = false`); do not set up or attempt signing. Ask the user before pushing. Push and open pull requests only to a repository that already exists and is already this project's remote. Never create a repository (`gh repo create` or the web UI), and never add a remote yourself. On GitHub, push with `gh-push-verified` instead of `git push` (creates GitHub-signed Verified commits via the Git Data API, no signing key in the sandbox); on other hosts, use `git push`.

## Documentation

- Write plans, design notes, ideas, and reports as one self-contained **HTML** file each: inline CSS and JS, no external requests (no CDN, web fonts, frameworks, or remote images), so it opens offline from disk. Make it readable on a phone too.
- Structure it clearly: a heading per topic, the point first, then the details. Use tables and lists where they beat prose.
- Write simple, concise language: as few words as possible without losing the context needed to understand a concept.
- Include diagrams where they help understanding, as inline SVG.
- Files that tools or GitHub read as Markdown stay Markdown: `README.md`, `AGENTS.md`, `CLAUDE.md`, `SKILL.md`, changelogs. They follow the same rules on structure and language.

## Coding Guidelines

- For complex functions, add usage examples as comments above the function.
