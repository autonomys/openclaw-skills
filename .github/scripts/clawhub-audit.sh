#!/usr/bin/env bash
# Check ClawHub's security audit of a published skill version. Passes only on
# the best rating: audit status clean with no scanner warnings, and a clean
# moderation verdict for the skill. Needs no token.
#
# ClawHub audits a version after it is published, so this waits up to
# CLAWHUB_AUDIT_WAIT_MINUTES (default 45) for the audit to finish.
#
# Usage: clawhub-audit.sh <owner>/<slug> [<version>]   (default: latest version)

set -euo pipefail

REF="${1:-}"
VERSION="${2:-}"
if [[ "$REF" != */* ]]; then
  echo "Usage: clawhub-audit.sh <owner>/<slug> [<version>]" >&2
  exit 2
fi
WAIT_MINUTES="${CLAWHUB_AUDIT_WAIT_MINUTES:-45}"
PAGE="https://clawhub.ai/${REF%%/*}/skills/${REF#*/}"
CLAWHUB=(npx --yes clawhub@0.27.0)

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

if [[ -z "$VERSION" ]]; then
  "${CLAWHUB[@]}" inspect "$REF" --json >"$WORK/skill.json"
  VERSION="$(jq -r '.latestVersion.version' "$WORK/skill.json")"
fi

deadline=$((SECONDS + WAIT_MINUTES * 60))
until "${CLAWHUB[@]}" inspect "$REF" --version "$VERSION" --json >"$WORK/version.json" 2>"$WORK/inspect.err" \
  && jq -e '.version.security.hasScanResult == true' "$WORK/version.json" >/dev/null; do
  if ((SECONDS >= deadline)); then
    echo "FAIL  $REF@$VERSION has no ClawHub audit result after $WAIT_MINUTES minutes: $PAGE" >&2
    tail -5 "$WORK/inspect.err" >&2
    exit 1
  fi
  echo "Waiting for ClawHub to finish auditing $REF@$VERSION"
  sleep 60
done

# Moderation is per skill, so read it after the version's audit has finished.
"${CLAWHUB[@]}" inspect "$REF" --json >"$WORK/skill.json"

echo "ClawHub audit of $REF@$VERSION ($PAGE)"
jq -r '
  .version.security
  | "Status: \(.status), warnings: \(.hasWarnings)",
    (.scanners // {} | to_entries[]
      | "  \(.key): \(.value.status)"
        + (if .value.recommendation then ", \(.value.recommendation)" else "" end)
        + (if .value.issueCount then ", \(.value.issueCount) issues" else "" end)),
    (.scanners.llm.dimensions // [] | .[] | select(.rating != "ok")
      | "  - \(.label) (\(.rating)): \(.detail)"),
    (.scanners.llm.summary // empty | "  Summary: \(.)")
' "$WORK/version.json"
jq -r 'if .moderation == null then "Moderation: no flags"
  else .moderation | "Moderation: \(.verdict), suspicious: \(.isSuspicious), malware blocked: \(.isMalwareBlocked)" end' \
  "$WORK/skill.json"

if jq -e '.version.security.status == "clean" and .version.security.hasWarnings == false' "$WORK/version.json" >/dev/null \
  && jq -e '.moderation == null
      or (.moderation.verdict == "clean" and .moderation.isSuspicious == false and .moderation.isMalwareBlocked == false)' \
    "$WORK/skill.json" >/dev/null; then
  echo "PASS  $REF@$VERSION"
else
  echo "FAIL  $REF@$VERSION is not rated clean without warnings"
  exit 1
fi
