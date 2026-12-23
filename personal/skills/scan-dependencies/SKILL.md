---
name: scan-dependencies
description: >
  CRITICAL: Flags unsafe dependencies via the deps.dev Findings API. MUST be
  called BEFORE a new or changed dependency is imported, installed, locked, or
  added. Also usable to audit existing dependencies. Scans direct npm, PyPI,
  Cargo, Go and Maven dependencies; says what to check instead for transitive
  ones, apt, binaries, images and other system dependencies.
---

# Scan Dependencies (deps.dev)

Verdict per dependency: `ALLOW`, `CAUTION`, `BLOCK` or `NOT COVERED`.

## Private dependencies

Never send private package names to deps.dev or other external services.
If public status is uncertain, keep checks local. Treat private or unconfirmed
packages as `NOT COVERED`. Check local provenance and integrity, then ask
before installing if verification is unavailable.

## What to scan

Only new or changed **direct** dependencies, at the exact version that will install (for a new
mise tool, `mise latest <tool>@<spec>`). Update them one at a time to an exact, scanned version.
Transitive dependencies aren't scanned:

- **npm, PyPI, Cargo**: the package managers' 7-day age gate in this image covers them. When a
  lockfile changes, run the query below for only the versions that changed (a lockfile skips the
  gate).
  Never weaken the gate settings (`min-release-age`, `exclude-newer`, ...); report a project that
  does.
- **Go**: a module only requires versions older than itself. No `go get -u` and no `@latest`:
  `go get example.com/pkg@v1.4.2`, and run it before `go mod tidy` (which fetches the newest
  version of an import no module provides yet).
- **Maven**: exact versions only. A version range (`[1.0,)`) or a Gradle dynamic version (`1.+`,
  `latest.release`) resolves to the newest release: report it.

Query deps.dev only for npm, PyPI, Cargo, Go and Maven (also mise `npm:`, `pipx:`, `cargo:` and
`go:` tools that name a registry package). Never anything else or an invented `system`. Everything
else is `NOT COVERED`; check it without deps.dev:

- **apt**: the configured sources only, no downloaded `.deb` or added repository.
- **Release binaries, downloads, mise `aqua:`/`github:`/`ubi:`/core tools**: the SHA-256 or
  signature the publisher gives, pinned (a `mise.lock` checksum alone isn't enough).
- **Git sources** (also mise tools from a git URL): a full commit SHA.
- **Docker images, GitHub Actions**: a digest or full commit SHA.

## Query

One call for all of them. `system`: `NPM`, `PYPI`, `CARGO`, `GO` or `MAVEN`. `name` canonical
(Maven `group:artifact`, lowercase for PyPI).
Always pipe through the `jq` below: never print the raw JSON.

```bash
curl -s -X POST https://api.deps.dev/v3alpha/findingsbatch -H 'Content-Type: application/json' \
  -d '{"requests": [
        {"versionKey": {"system": "NPM", "name": "express", "version": "4.17.1"}},
        {"versionKey": {"system": "PYPI", "name": "requests", "version": "2.32.3"}}]}' |
jq -r '.responses[] | .request as $r | .findings
  | (.requestedVersion // (if $r.packageKey then .defaultVersion else null end)) as $v
  | if $v == null then "\($r | .versionKey // .packageKey | [.system, .name, .version // ""] | join(" ")): NOT FOUND"
    else "\($v.versionKey | [.system, .name, .version] | join(" ")): "
      + ([$v.findings[]?, .packageFindings[]?] | map(.type) | unique | join(",") | if . == "" then "no findings" else . end)
      + (if $v.cooldownEnd then ", \((now - ($v.cooldownEnd | sub("\\.[0-9]+"; "") | fromdateiso8601) + 15*86400) / 86400 | floor) days old" else "" end)
    end'
# NPM express 4.17.1: no findings, 2766 days old
# NPM request 2.88.2: DEPRECATED, 2504 days old
```

## Verdict

- `ALLOW`: no findings. `COOLDOWN` alone is fine from 7 days old.
- `CAUTION`: deprecation or health warnings. Report them; ask before installing.
- `BLOCK`: a vulnerability, advisory or malware finding, or under 7 days old (say when it turns 7
  days; offer an older version). Only with the user's approval.
- `NOT COVERED`: `NOT FOUND`/`NOT_FOUND` after fixing the name, or not in deps.dev at all. Name the
  check you did instead; passed, install as for `ALLOW`; no check possible, ask.

A clean scan means no *known* issues, not that the package is safe.
