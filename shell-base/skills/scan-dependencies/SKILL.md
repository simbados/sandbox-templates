---
name: scan-dependencies
description: >
  CRITICAL: Flags unsafe dependencies via the deps.dev Findings API. MUST be
  called BEFORE any new package or tool is imported, installed, locked, or
  added to dependencies. Also usable to audit existing dependencies.
---

# Scan Dependencies (deps.dev)

Give each dependency a verdict: `ALLOW`, `CAUTION` or `BLOCK`.

## 1. Query

One batch POST for all of them. `system`: `NPM`, `PYPI`, `MAVEN`, `GO`, `CARGO`, `NUGET` or
`RUBYGEMS`. `name`: canonical (Maven `group:artifact`; lowercase for PyPI and NuGet). Exact
version: `versionKey`. Only a range known: `packageKey`, no version.

```bash
curl -s -X POST https://api.deps.dev/v3alpha/findingsbatch \
  -H 'Content-Type: application/json' \
  -d '{
    "requests": [
      { "versionKey": { "system": "NPM", "name": "express", "version": "4.17.1" } },
      { "packageKey": { "system": "PYPI", "name": "requests" } }
    ]
  }'
```

## 2. Release age: 7 days

deps.dev flags versions under 15 days old with a `COOLDOWN` finding. Our limit is 7 days: older,
ignore `COOLDOWN`; younger, `BLOCK`, say when it turns 7 days old, and scan an older version if
there is one. Ages in days:

```bash
# e.g. {"name":"@types/node","version":"26.6.11","ageDays":11.3}  => past 7 days, ignore COOLDOWN
jq -c '.responses[].findings | (.requestedVersion // .defaultVersion) as $v
  | $v.findings[]? | select(.type == "COOLDOWN")
  | {name: $v.versionKey.name, version: $v.versionKey.version,
     ageDays: (((now - ((.cooldownContext.end | sub("\\.[0-9]+"; "") | fromdateiso8601) - 15*86400)) / 86400) * 10 | floor / 10)}'
```

## 3. Verdict

- `ALLOW`: no findings (after step 2).
- `CAUTION`: low or medium findings (deprecation, health warnings). Report them; ask before installing.
- `BLOCK`: a known vulnerability or advisory, malware or high risk, or under 7 days old. Install
  only with the user's approval.

Always say that a clean scan only means no *known* issues, not that the package is safe.
