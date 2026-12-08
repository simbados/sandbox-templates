---
name: scan-dependencies
description: >
  CRITICAL: Flags unsafe dependencies via the deps.dev Findings API. MUST be
  called BEFORE any new package or tool is imported, installed, locked, or
  added to dependencies. Also usable to audit existing dependencies.
---

# Scan Dependencies (deps.dev Findings API)

Audit packages via Open Source Insights (`deps.dev`) and output a clear verdict (`ALLOW`, `CAUTION`, or `BLOCK`).

## Inputs

For each dependency:
- `system`: uppercase ecosystem — `NPM`, `PYPI`, `MAVEN`, `GO`, `CARGO`, `NUGET`, or `RUBYGEMS`.
- `name`: canonical package name (e.g. `org.apache.logging.log4j:log4j-core` for Maven; lowercase for PyPI/NuGet).
- `version`: exact version string only (use `versionKey`). Omit and use `packageKey` if only a range like `^1.0.0` is known.

## Step 1: Query deps.dev

Send all target dependencies in one batch POST:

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

## Step 2: Apply the 7-day minimum release age

`deps.dev` adds a `COOLDOWN` finding (`RISK_HIGH`) to versions released < 15 days ago (`cooldownContext.end` = release time + 15 days). Our policy is **7 days**, overriding the 15-day default:

- **≥ 7 days old** (or no `COOLDOWN` finding): ignore `COOLDOWN`.
- **< 7 days old:** `BLOCK` this version, state when it becomes usable (release time + 7 days), and suggest/scan an older version past 7 days if one exists.

To compute each version's age in days, pipe the response through:

```bash
# e.g. {"name":"@types/node","version":"26.6.11","ageDays":11.3}  => past 7 days, ignore COOLDOWN
jq -c '.responses[].findings | (.requestedVersion // .defaultVersion) as $v
  | $v.findings[]? | select(.type == "COOLDOWN")
  | {name: $v.versionKey.name, version: $v.versionKey.version,
     ageDays: (((now - ((.cooldownContext.end | sub("\\.[0-9]+"; "") | fromdateiso8601) - 15*86400)) / 86400) * 10 | floor / 10)}'
```

## Step 3: Verdict

- **`ALLOW`**: No findings (after applying the 7-day rule).
- **`CAUTION`**: Low/medium non-blocking findings (e.g. deprecation, minor metadata/health warnings). Report clearly and ask before installing.
- **`BLOCK`**: Known vulnerability/advisory, malware/high-risk finding, or release age < 7 days. Do not install without explicit user approval.

CRITICAL: A clean scan means **unknown risk**, not proven safety. Always state clearly that the scanner only detects known issues and cannot guarantee security.
