#!/usr/bin/env bash
# verify-image-signatures.sh - verify every pinned Docker image (FROM, COPY --from and RUN
# --mount=from in *.dockerfile and Dockerfile*, and the repo:tag@digest line in agents/*.ref) is signed by Docker Hardened Images.
#
# A digest pin already makes the pull content-addressed; this checks the digest is Docker's own
# image and not a look-alike. For each pin, one of the image's cosign signatures (OCI referrers on
# Docker Hub) must:
#   - have a payload whose sha256 matches the layer digest it was fetched by,
#   - name the pinned digest as docker-manifest-digest,
#   - name index.docker.io/dhi/<name> as identity for the pinned sbx/<name>,
#   - verify against .github/keys/dhi.pub (Docker's DHI key from
#     https://registry.scout.docker.com/keyring/dhi/latest.pub, DER sha256
#     118ba556dd52f4aec67018efd316c285c783cd3e54cc0f4527605715c643887c).
# The signatures are also logged in Sigstore's Rekor; this script doesn't check that log.
#
# Uses only bash, curl, jq, openssl and standard Unix utilities (all on ubuntu-latest).
# Fails closed: a pin without a digest, an image outside sbx/, or no valid signature fails.
#
# Usage:
#   .github/scripts/verify-image-signatures.sh [REPO_ROOT]
#     =>  PASS sbx/shell@sha256:c7879526... (signed as index.docker.io/dhi/shell)
set -euo pipefail

ROOT="${1:-.}"
# The key next to this script, not ROOT's: the checked files must not bring their own.
KEY="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/keys/dhi.pub"
REGISTRY="https://registry-1.docker.io"
TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

FAILED=0

# Prints every pinned image reference as `<file>:<line>\t<ref>`, from FROM lines in Dockerfiles
# (FROM scratch skipped), images used directly with --from= or --mount=...,from= (earlier build
# stages skipped; an unpinned one or a variable fails later) and from agents/*.ref (comment, `launch:` and `resume:` lines skipped).
#   list_pins .  =>  ./shell-base/shell-base.dockerfile:4	sbx/shell:1.1.0@sha256:c787...
list_pins() {
  local file
  while IFS= read -r file; do
    # FROM scratch is an empty base, not an image: nothing is pulled, so nothing to verify.
    # Reads the file like BuildKit: continuation lines joined first, then the flags right after the
    # instruction. Whatever is unclear is printed as a pin too, so it fails as unpinned: quotes or
    # backslashes in a flag, and syntax/escape directives (another frontend image, another joining).
    awk -v f="$file" '
      function pin(ref) { printf "%s:%d\t%s\n", f, NR, (ref == "" ? "(empty)" : ref) }
      function image(ref) { if (!(tolower(ref) in stage) && ref !~ /^[0-9]+$/) pin(ref) }
      function instruction(line,   w, n, i, k, name, flag, opt, m, isfrom) {
        n = split(line, w, /[[:space:]]+/); i = (w[1] == "" ? 2 : 1)
        if (toupper(w[i]) == "ONBUILD") i++
        name = toupper(w[i++])
        if (name !~ /^(FROM|COPY|ADD|RUN)$/) return
        for (; i <= n && w[i] ~ /^--/; i++) {
          flag = w[i]
          if (flag ~ /["\047\\]/) { pin("unclear:" flag); continue }
          if (tolower(flag) ~ /^--from(=|$)/) image(substr(flag, 8))
          else if (tolower(flag) ~ /^--mount=/) {
            m = split(substr(flag, 9), opt, ",")
            for (k = 1; k <= m; k++) if (tolower(opt[k]) ~ /^from(=|$)/) image(substr(opt[k], 6))
          }
        }
        if (name != "FROM") return
        # A FROM inside a heredoc is only text, so no stage names count once a file uses heredocs.
        if (toupper(w[i + 1]) == "AS" && !heredoc) stage[tolower(w[i + 2])] = 1
        if (tolower(w[i]) != "scratch") pin(w[i])
      }
      { sub(/\r$/, "") }
      tolower($0) ~ /^[[:space:]]*(#|\/\/)[[:space:]]*(syntax|escape)[[:space:]]*=/ || /^[[:space:]]*\{[[:space:]]*"/ { pin("unclear:directive"); next }
      /^[[:space:]]*(#|$)/ { next }
      {
        if (/<</) heredoc = 1
        joined = joined $0
        if (joined ~ /\\[[:space:]]*$/) { sub(/\\[[:space:]]*$/, "", joined); next }
        instruction(joined); joined = ""
      }
      END { if (joined != "") instruction(joined) }' "$file"
  done < <(find "$1" \( -name .git -o -name .worktrees \) -prune -o -type f \
             \( -name '*.dockerfile' -o -name 'Dockerfile*' \) -print | sort)
  for file in "$1"/agents/*.ref; do
    [ -f "$file" ] || continue
    awk -v f="$file" '/^[[:space:]]*(#|$)/ || /^(launch|resume):/ { next } { printf "%s:%d\t%s\n", f, NR, $1 }' "$file"
  done
}

# Runs curl with retries and a timeout, failing on HTTP errors.
fetch() {
  curl -fsSL --retry 3 --max-time 60 "$@"
}

# Verifies one sbx/<name>@sha256:<digest> pin against its cosign signatures on Docker Hub.
#   verify_pin sbx/shell sha256:c7879526...  =>  PASS sbx/shell@sha256:c7879526... (...)
verify_pin() {
  local repo="$1" digest="$2" token auth sig layer payload_digest signed identity
  local want_identity="index.docker.io/dhi/${repo#sbx/}"
  local dir="$TMP_ROOT/${repo//\//_}-${digest#sha256:}"
  mkdir -p "$dir"

  if ! token="$(fetch "https://auth.docker.io/token?service=registry.docker.io&scope=repository:${repo}:pull" | jq -er .token)"; then
    printf 'FAIL %s@%s (no registry token)\n' "$repo" "$digest"
    return 1
  fi
  auth="Authorization: Bearer $token"

  if ! fetch -H "$auth" "$REGISTRY/v2/$repo/referrers/$digest" > "$dir/referrers.json"; then
    printf 'FAIL %s@%s (cannot list signatures; does the digest exist?)\n' "$repo" "$digest"
    return 1
  fi

  while IFS= read -r sig; do
    [ -n "$sig" ] || continue
    fetch -H "$auth" -H 'Accept: application/vnd.oci.image.manifest.v1+json' \
      "$REGISTRY/v2/$repo/manifests/$sig" > "$dir/sig.json" || continue
    layer="$(jq -r '.layers[0] | select(.mediaType == "application/vnd.dev.cosign.simplesigning.v1+json") | .digest' "$dir/sig.json")"
    [[ "$layer" =~ ^sha256:[0-9a-f]{64}$ ]] || continue
    jq -r '.layers[0].annotations["dev.cosignproject.cosign/signature"] // empty' "$dir/sig.json" \
      | base64 -d > "$dir/sig.der" 2>/dev/null || continue
    fetch -H "$auth" "$REGISTRY/v2/$repo/blobs/$layer" > "$dir/payload.json" || continue

    payload_digest="sha256:$(sha256sum "$dir/payload.json" | cut -d' ' -f1)"
    [ "$payload_digest" = "$layer" ] || continue
    signed="$(jq -r '.critical.image["docker-manifest-digest"] // empty' "$dir/payload.json")"
    identity="$(jq -r '.critical.identity["docker-reference"] // empty' "$dir/payload.json")"
    [ "$signed" = "$digest" ] && [ "$identity" = "$want_identity" ] || continue
    if openssl dgst -sha256 -verify "$KEY" -signature "$dir/sig.der" "$dir/payload.json" >/dev/null 2>&1; then
      printf 'PASS %s@%s (signed as %s)\n' "$repo" "$digest" "$identity"
      return 0
    fi
  done < <(jq -r '.manifests[]? | select(.artifactType == "application/vnd.dev.cosign.artifact.sig.v1+json") | .digest' "$dir/referrers.json")

  printf 'FAIL %s@%s (no signature by the DHI key for %s)\n' "$repo" "$digest" "$want_identity"
  return 1
}

[ -f "$KEY" ] || { echo "FAIL missing $KEY" >&2; exit 1; }

COUNT=0
while IFS=$'\t' read -r where ref; do
  [ -n "$ref" ] || continue
  COUNT=$((COUNT + 1))
  name="${ref%@*}"
  digest="${ref#*@}"
  if [ "$name" = "$ref" ] || ! [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]]; then
    printf 'FAIL %s (at %s - not pinned to a sha256 digest)\n' "$ref" "$where"
    FAILED=1
    continue
  fi
  repo="${name%:*}"
  repo="${repo#docker.io/}"
  repo="${repo#index.docker.io/}"
  if ! [[ "$repo" =~ ^sbx/[a-z0-9._-]+$ ]]; then
    printf 'FAIL %s (at %s - only sbx/* Docker Hardened Images are supported)\n' "$ref" "$where"
    FAILED=1
    continue
  fi
  verify_pin "$repo" "$digest" || FAILED=1
done < <(list_pins "$ROOT")

if [ "$COUNT" -eq 0 ]; then
  echo "FAIL no pinned images found under $ROOT"
  exit 1
fi
exit "$FAILED"
