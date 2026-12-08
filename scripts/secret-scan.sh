#!/usr/bin/env bash
# Scans for keys and tokens with the pinned gitleaks: every commit on every branch and tag the clone has, then the
# working tree (tracked files and new files Git does not ignore; bin/, .cache/, .kube/ and .venv/ are ignored).
# Exits non-zero on any finding. Findings are printed redacted.
source "$(dirname "$0")/lib.sh"

log "gitleaks ${GITLEAKS_VERSION}: the Git history, all refs"
gitleaks git --log-opts=--all --redact --no-banner --no-color --verbose .

log "gitleaks ${GITLEAKS_VERSION}: the working tree"
tree=$(mktemp -d)
trap 'rm -rf "$tree"' EXIT
git ls-files -z --cached --others --exclude-standard \
  | while IFS= read -r -d '' file; do [[ -f "$file" ]] && printf '%s\0' "$file"; done \
  | xargs -0r cp --parents -t "$tree"
gitleaks dir --redact --no-banner --no-color --verbose "$tree"
echo "    no secrets found"
