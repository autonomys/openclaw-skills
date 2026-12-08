#!/usr/bin/env bash
# Scan both skills with the scanner Hermes Agent runs before installing a skill
# (tools/skills_guard.py), on copies laid out the way ClawHub ships them and at
# the community trust level that a ClawHub install gets.
#
# Fails when Hermes would block the install, or on any finding above LOW. LOW
# findings are informational and allowed: the one on the `allowed-tools:` line,
# for example, stays because ClawHub's audit asks for that declaration.
#
# Usage: hermes-skill-scan.sh <hermes-agent docker image>

set -euo pipefail

IMAGE="${1:-}"
if [[ -z "$IMAGE" ]]; then
  echo "Usage: hermes-skill-scan.sh <hermes-agent docker image>" >&2
  exit 2
fi

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=SCRIPTDIR/_clawhub-layout.sh
source "$(dirname "${BASH_SOURCE[0]}")/_clawhub-layout.sh"

SCAN_DIR="$(mktemp -d)"
trap 'rm -rf "$SCAN_DIR"' EXIT
lay_out_like_clawhub "$REPO_ROOT/autonomys/auto-memory" "$SCAN_DIR/permanent-memory"
lay_out_like_clawhub "$REPO_ROOT/autonomys/auto-respawn" "$SCAN_DIR/respawn"

# The scanner is a module inside the Hermes install, not a command.
read -r -d '' SCANNER <<'PY' || true
import sys
sys.path.insert(0, "/opt/hermes")
from pathlib import Path
from tools.skills_guard import SCANNER_VERSION, format_scan_report, scan_skill, should_allow_install

print(f"Hermes scanner {SCANNER_VERSION}")
failed = False
for skill in sorted(Path("/skills").iterdir()):
    result = scan_skill(skill, source="clawhub")
    allowed, reason = should_allow_install(result)
    above_low = [f for f in result.findings if f.severity != "low"]
    print()
    print(format_scan_report(result))
    if allowed is True and not above_low:
        print(f"PASS  {skill.name}")
    else:
        failed = True
        print(f"FAIL  {skill.name}: install {'allowed' if allowed else 'not allowed'}, "
              f"{len(above_low)} finding(s) above LOW")
sys.exit(1 if failed else 0)
PY

docker run --rm --network none \
  --volume "$SCAN_DIR:/skills:ro" \
  --entrypoint python3 \
  "$IMAGE" -I -c "$SCANNER"
