#!/usr/bin/env bash
# Install both skills the way a user gets them, follow the documented setup,
# and check that each one ends up usable.
#
# Usage: install-smoke.sh checkout|clawhub
#   checkout  lay out the skills from this working tree the way ClawHub ships them
#   clawhub   install the currently published versions with `npx clawhub install`
#
# Runs in a throwaway HOME, so real ~/.openclaw state is never touched. Needs no
# secrets: wallet checks use a fresh empty wallet and all chain calls are reads.

set -euo pipefail

SOURCE="${1:-}"
if [[ "$SOURCE" != "checkout" && "$SOURCE" != "clawhub" ]]; then
  echo "Usage: install-smoke.sh checkout|clawhub" >&2
  exit 2
fi

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=SCRIPTDIR/_clawhub-layout.sh
source "$(dirname "${BASH_SOURCE[0]}")/_clawhub-layout.sh"

SMOKE_HOME="$(mktemp -d)"
export HOME="$SMOKE_HOME"
unset AUTO_DRIVE_API_KEY AUTO_RESPAWN_PASSPHRASE AUTO_RESPAWN_PASSPHRASE_FILE \
  AUTO_RESPAWN_NETWORK AUTO_RESPAWN_CONTRACT_ADDRESS OPENCLAW_WORKSPACE OPENCLAW_WORKSPACE_DIR \
  OPENCLAW_DIR OPENCLAW_HOME OPENCLAW_STATE_DIR OPENCLAW_CONFIG_PATH OPENCLAW_PROFILE
WORKSPACE="$HOME/.openclaw/workspace"
mkdir -p "$WORKSPACE"

# Users on macOS run `bash scripts/...` with the system bash 3.2, not a newer
# Homebrew bash that may come first on PATH.
SKILL_BASH="bash"
if [[ "$(uname -s)" == "Darwin" ]]; then
  SKILL_BASH="/bin/bash"
fi

OUT="$SMOKE_HOME/stdout.txt"
ERR="$SMOKE_HOME/stderr.txt"
RC=0
FAILURES=0

section() { echo; echo "=== $*"; }
pass() { echo "PASS  $*"; }
fail() {
  echo "FAIL  $*"
  FAILURES=$((FAILURES + 1))
  sed 's/^/  | /' "$OUT" "$ERR" | tail -40
}

# Run a command from a directory, capturing stdout and stderr; sets RC.
run_in() {
  local dir="$1"
  shift
  set +e
  (cd "$dir" && "$@") >"$OUT" 2>"$ERR"
  RC=$?
  set -e
}

# Live RPC endpoints occasionally drop a connection, so give network reads one retry.
run_in_with_retry() {
  run_in "$@"
  if [[ $RC -ne 0 ]]; then
    echo "  (exit $RC, retrying in 15s)"
    sleep 15
    run_in "$@"
  fi
}

section "Install skills ($SOURCE) into $WORKSPACE/skills"
echo "node $(node --version), npm $(npm --version), $(uname -s)"
if [[ "$SOURCE" == "checkout" ]]; then
  lay_out_like_clawhub "$REPO_ROOT/autonomys/auto-memory" "$WORKSPACE/skills/permanent-memory"
  lay_out_like_clawhub "$REPO_ROOT/autonomys/auto-respawn" "$WORKSPACE/skills/respawn"
  pass "laid out permanent-memory and respawn from the checkout"
else
  for slug in permanent-memory respawn; do
    run_in "$WORKSPACE" npx -y clawhub install "$slug" --no-input
    if [[ $RC -eq 0 ]]; then pass "clawhub install $slug"; else fail "clawhub install $slug"; fi
  done
fi

MEMORY_DIR="$WORKSPACE/skills/permanent-memory"
RESPAWN_DIR="$WORKSPACE/skills/respawn"

section "auto-memory (permanent-memory)"

run_in "$MEMORY_DIR" "$SKILL_BASH" scripts/verify-setup.sh
if [[ $RC -eq 1 ]] && grep -q "AUTO_DRIVE_API_KEY is not set" "$ERR"; then
  pass "verify-setup finds its prerequisites and reports the missing API key"
else
  fail "verify-setup without an API key (exit $RC)"
fi

run_in "$MEMORY_DIR" "$SKILL_BASH" scripts/automemory-download.sh not-a-cid
if [[ $RC -eq 1 ]] && grep -q "Invalid CID format" "$ERR"; then
  pass "download validates its CID argument"
else
  fail "download with an invalid CID (exit $RC)"
fi

run_in "$MEMORY_DIR" "$SKILL_BASH" scripts/automemory-recall-chain.sh
if [[ $RC -eq 1 ]] && grep -q "No CID provided and no state file found" "$ERR"; then
  pass "recall-chain reports that there is no chain yet"
else
  fail "recall-chain with no state (exit $RC)"
fi

# An invalid key gets the request rejected by Auto Drive, which is enough to prove
# save-memory can hand off to the upload script on a fresh install.
run_in "$MEMORY_DIR" env AUTO_DRIVE_API_KEY=install-smoke-invalid-key \
  "$SKILL_BASH" scripts/automemory-save-memory.sh "install smoke test"
if grep -q "Creating upload for" "$ERR" && [[ $RC -ne 0 && $RC -ne 126 && $RC -ne 127 ]]; then
  pass "save-memory reaches the upload step"
else
  fail "save-memory did not reach the upload step (exit $RC)"
fi

# Behaviour newer than the published release. Move these out of the block once
# ClawHub serves it, or the nightly install of the published skills would fail.
if [[ "$SOURCE" == "checkout" ]]; then
  # Larger than the 128 KiB Linux allows in one argument.
  awk 'BEGIN { print "# Soul\n"; for (i = 1; i <= 6000; i++) print "Install smoke test, line " i "." }' >"$SMOKE_HOME/soul.md"
  run_in "$MEMORY_DIR" env AUTO_DRIVE_API_KEY=install-smoke-invalid-key \
    "$SKILL_BASH" scripts/automemory-save-memory.sh "$SMOKE_HOME/soul.md"
  if grep -q "Creating upload for" "$ERR" && [[ $RC -ne 0 && $RC -ne 126 && $RC -ne 127 ]]; then
    pass "save-memory accepts a Markdown file over 128 KiB"
  else
    fail "save-memory with a Markdown file did not reach the upload step (exit $RC)"
  fi

  mkdir -p "$HOME/.openclaw"
  echo "AUTO_DRIVE_API_KEY='install-smoke-invalid-key'" >"$HOME/.openclaw/.env"
  run_in "$MEMORY_DIR" "$SKILL_BASH" scripts/verify-setup.sh
  if [[ $RC -eq 1 ]] && grep -q "read from $HOME/.openclaw/.env" "$OUT" && grep -q "API key verification failed" "$ERR"; then
    pass "verify-setup uses the key setup saved in ~/.openclaw/.env"
  else
    fail "verify-setup with the key only in ~/.openclaw/.env (exit $RC)"
  fi
  rm -f "$HOME/.openclaw/.env"

  echo '- **Name:** Smoke Agent' > "$WORKSPACE/IDENTITY.md"
  run_in "$MEMORY_DIR" env AUTO_DRIVE_API_KEY=install-smoke-invalid-key \
    "$SKILL_BASH" scripts/automemory-save-memory.sh "install smoke test"
  if grep -q "Creating upload for 'auto-memory-SmokeAgent-" "$ERR"; then
    pass "save-memory names the upload after the agent in IDENTITY.md"
  else
    fail "save-memory did not take the agent name from IDENTITY.md (exit $RC)"
  fi

  # The skill installed in an agent workspace other than the default one, and a
  # chain whose state an earlier version kept in ~/.openclaw/workspace.
  LOOKUP_HOME="$SMOKE_HOME/lookup-home"
  LOOKUP_WORKSPACE="$LOOKUP_HOME/agent-workspace"
  LEGACY_STATE="$LOOKUP_HOME/.openclaw/workspace/memory/automemory-state.json"
  lay_out_like_clawhub "$REPO_ROOT/autonomys/auto-memory" "$LOOKUP_WORKSPACE/skills/permanent-memory"
  mkdir -p "$(dirname "$LEGACY_STATE")"
  echo '- **Name:** Lookup Agent' > "$LOOKUP_WORKSPACE/IDENTITY.md"
  echo '{"lastCid": "bafkr6iesmoketestaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "chainLength": 1}' >"$LEGACY_STATE"
  run_in "$LOOKUP_WORKSPACE/skills/permanent-memory" env HOME="$LOOKUP_HOME" \
    AUTO_DRIVE_API_KEY=install-smoke-invalid-key \
    "$SKILL_BASH" scripts/automemory-save-memory.sh "install smoke test"
  if grep -q "Creating upload for 'auto-memory-LookupAgent-" "$ERR"; then
    pass "save-memory uses the workspace the skill is installed in"
  else
    fail "save-memory did not use the workspace the skill is installed in (exit $RC)"
  fi
  if grep -qF "continuing from $LEGACY_STATE" "$ERR"; then
    pass "save-memory continues a chain from the state an earlier version kept"
  else
    fail "save-memory did not continue the chain from the earlier state (exit $RC)"
  fi

  # Once an agent works in ~/.openclaw/workspace, that state is its own.
  touch "$LOOKUP_HOME/.openclaw/workspace/AGENTS.md"
  run_in "$LOOKUP_WORKSPACE/skills/permanent-memory" env HOME="$LOOKUP_HOME" \
    AUTO_DRIVE_API_KEY=install-smoke-invalid-key \
    "$SKILL_BASH" scripts/automemory-save-memory.sh "install smoke test"
  if grep -q "Creating upload for" "$ERR" && ! grep -q "continuing from" "$ERR"; then
    pass "save-memory leaves the default workspace's chain to the agent working there"
  else
    fail "save-memory continued the chain of the agent in the default workspace (exit $RC)"
  fi
fi

section "auto-respawn (respawn)"

run_in "$RESPAWN_DIR" "$SKILL_BASH" setup.sh
if [[ $RC -eq 0 ]]; then
  pass "setup.sh"
else
  fail "setup.sh (exit $RC)"
fi

PASSPHRASE_FILE="$HOME/.openclaw/auto-respawn/.passphrase"
if [[ -s "$PASSPHRASE_FILE" && -n "$(find "$PASSPHRASE_FILE" -perm 600)" ]]; then
  pass "setup.sh generated a private passphrase file"
else
  fail "passphrase file missing, empty, or readable by others"
fi

respawn() { node --import tsx auto-respawn.ts "$@"; }

run_in "$RESPAWN_DIR" respawn wallet create --name smoke </dev/null
EVM_ADDRESS="$(jq -r '.evmAddress // empty' "$OUT" 2>/dev/null || true)"
if [[ $RC -eq 0 ]] &&
  jq -e '(.address | startswith("su")) and (.evmAddress | test("^0x[0-9a-fA-F]{40}$")) and (has("mnemonic") | not)' "$OUT" >/dev/null 2>&1; then
  pass "wallet create works without a terminal and keeps the recovery phrase off stdout"
else
  # stderr holds the recovery phrase of this throwaway wallet; show only error lines.
  echo "FAIL  wallet create (exit $RC)"
  FAILURES=$((FAILURES + 1))
  sed 's/^/  | /' "$OUT"
  grep -i "error" "$ERR" | sed 's/^/  | /' || true
fi

run_in "$RESPAWN_DIR" respawn wallet list
if [[ $RC -eq 0 ]] && jq -e 'any(.wallets[]; .name == "smoke")' "$OUT" >/dev/null 2>&1; then
  pass "wallet list"
else
  fail "wallet list (exit $RC)"
fi

run_in "$RESPAWN_DIR" respawn wallet info --name smoke
if [[ $RC -eq 0 && -n "$EVM_ADDRESS" ]] && jq -e --arg evm "$EVM_ADDRESS" '.evmAddress == $evm' "$OUT" >/dev/null 2>&1; then
  pass "wallet info"
else
  fail "wallet info (exit $RC)"
fi

# Behaviour newer than the published release (respawn 1.4.2). Move it out of
# the block once ClawHub serves it, or the nightly install would fail.
if [[ "$SOURCE" == "checkout" ]]; then
  mv "$PASSPHRASE_FILE" "$PASSPHRASE_FILE.kept"
  run_in "$RESPAWN_DIR" "$SKILL_BASH" setup.sh
  if [[ $RC -eq 0 && ! -e "$PASSPHRASE_FILE" ]] && grep -q "generated none" "$ERR"; then
    pass "setup.sh rerun with a wallet but no passphrase generates none"
  else
    fail "setup.sh rerun with a wallet but no passphrase (exit $RC, or it generated a passphrase the wallet cannot use)"
  fi
  mv "$PASSPHRASE_FILE.kept" "$PASSPHRASE_FILE"
fi

for network in chronos mainnet; do
  run_in_with_retry "$RESPAWN_DIR" respawn balances smoke --network "$network"
  if [[ $RC -eq 0 ]] &&
    jq -e --arg n "$network" '.network == $n and .consensus.free == "0" and (.evm.balance | tonumber) == 0' "$OUT" >/dev/null 2>&1; then
    pass "balances on $network"
  else
    fail "balances on $network (exit $RC)"
  fi

  run_in_with_retry "$RESPAWN_DIR" respawn gethead smoke --network "$network"
  if [[ $RC -eq 0 ]] && jq -e --arg n "$network" --arg evm "$EVM_ADDRESS" '.network == $n and .evmAddress == $evm' "$OUT" >/dev/null 2>&1; then
    pass "gethead on $network"
  else
    fail "gethead on $network (exit $RC)"
  fi
done

section "Result"
if [[ $FAILURES -gt 0 ]]; then
  echo "$FAILURES check(s) failed"
  exit 1
fi
echo "All checks passed"
