#!/usr/bin/env bash
# Exercise the full resurrection loop against live services: save two memories
# to Auto Drive, anchor the head CID on the Chronos MemoryChain contract, then
# wipe the machine, recover both memories from the wallet alone with no Auto
# Drive key, and check that the next memory saved continues the recovered chain.
#
# Env (skips cleanly when either is missing, e.g. on forks):
#   AUTO_DRIVE_API_KEY_CI        API key of a dedicated CI Auto Drive account
#   CHRONOS_CI_WALLET_MNEMONIC   recovery phrase of a dedicated Chronos-only wallet
#
# Runs in a throwaway HOME, so real ~/.openclaw state is never touched. The only
# chain write is one anchor on Chronos; nothing is ever sent to mainnet.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=SCRIPTDIR/_clawhub-layout.sh
source "$(dirname "${BASH_SOURCE[0]}")/_clawhub-layout.sh"
NETWORK="chronos"
WALLET="ci"
AGENT_NAME_CI="resurrection-loop-ci"
WARN_BALANCE="0.05"
# About two anchors at the max fee Chronos quoted in Dec 2026 (~93k gas at
# 0.5 gwei). The anchor command also checks its own exact estimate.
MIN_BALANCE="0.0001"

gh_annotation() {
  if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
    echo "::$1 title=$2::$3"
  fi
}

missing=""
[[ -n "${AUTO_DRIVE_API_KEY_CI:-}" ]] || missing="$missing AUTO_DRIVE_API_KEY_CI"
[[ -n "${CHRONOS_CI_WALLET_MNEMONIC:-}" ]] || missing="$missing CHRONOS_CI_WALLET_MNEMONIC"
if [[ -n "$missing" ]]; then
  message="Missing secret(s):$missing. Add them to run the live test; see README.md, Nightly resurrection loop."
  echo "SKIP  $message"
  gh_annotation notice "Resurrection loop skipped" "$message"
  exit 0
fi

# Keep both secrets out of the environment so npm install scripts and the tsx
# runtime never inherit them. The API key is passed only to auto-memory's
# scripts, and the recovery phrase only on wallet import's stdin. Unset the
# holding names first: one the caller already exported would stay exported.
unset API_KEY MNEMONIC
API_KEY="$AUTO_DRIVE_API_KEY_CI"
MNEMONIC="$CHRONOS_CI_WALLET_MNEMONIC"
unset AUTO_DRIVE_API_KEY_CI CHRONOS_CI_WALLET_MNEMONIC AUTO_DRIVE_API_KEY

# Join the phrase onto one line so it is masked as a single value.
set -f
# shellcheck disable=SC2206
words=($MNEMONIC)
set +f
MNEMONIC="${words[*]:-}"
unset words

if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
  echo "::add-mask::$API_KEY"
  echo "::add-mask::$MNEMONIC"
fi

unset AUTO_RESPAWN_PASSPHRASE AUTO_RESPAWN_PASSPHRASE_FILE AUTO_RESPAWN_CONTRACT_ADDRESS \
  OPENCLAW_DIR OPENCLAW_WORKSPACE OPENCLAW_WORKSPACE_DIR AGENT_NAME \
  OPENCLAW_HOME OPENCLAW_STATE_DIR OPENCLAW_CONFIG_PATH OPENCLAW_PROFILE
export AUTO_RESPAWN_NETWORK="$NETWORK"

LOG_DIR="$(mktemp -d)"
OUT="$LOG_DIR/stdout.txt"
ERR="$LOG_DIR/stderr.txt"
: >"$OUT"
: >"$ERR"
RC=0
RUN_HOME=""
cleanup() {
  rm -rf "$LOG_DIR"
  if [[ -n "$RUN_HOME" ]]; then rm -rf "$RUN_HOME"; fi
}
trap cleanup EXIT

section() { echo; echo "=== $*"; }
pass() { echo "PASS  $*"; }
die() {
  echo "FAIL  $*"
  gh_annotation error "Resurrection loop failed" "$*"
  sed 's/^/  | /' "$OUT" "$ERR" | tail -40
  exit 1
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

# Live services occasionally drop a request or lag behind a write, so retry up
# to three times until the command succeeds and the named check function passes.
attempt() {
  local check="$1" n
  shift
  for n in 1 2 3; do
    run_in "$@"
    if [[ $RC -eq 0 ]] && "$check"; then return 0; fi
    if [[ $n -lt 3 ]]; then
      echo "  (attempt $n did not pass, exit $RC; retrying in 20s)"
      sleep 20
    fi
  done
  return 1
}

respawn() { npx --no-install tsx auto-respawn.ts "$@"; }
memory() {
  local script="$1"
  shift
  AUTO_DRIVE_API_KEY="$API_KEY" bash "scripts/$script" "$@"
}
save_key_like_setup() { AUTO_DRIVE_API_KEY="$API_KEY" bash scripts/update-api-key.sh </dev/null; }
import_wallet() {
  printf '%s\n' "$MNEMONIC" | respawn wallet import --name "$WALLET" --mnemonic-stdin
}

fresh_home() {
  if [[ -n "$RUN_HOME" ]]; then rm -rf "$RUN_HOME"; fi
  RUN_HOME="$(mktemp -d)"
  export HOME="$RUN_HOME"
  WORKSPACE="$HOME/.openclaw/workspace"
  MEMORY_DIR="$WORKSPACE/skills/permanent-memory"
  RESPAWN_DIR="$WORKSPACE/skills/respawn"
  mkdir -p "$WORKSPACE"
}

install_skills() {
  lay_out_like_clawhub "$REPO_ROOT/autonomys/auto-memory" "$MEMORY_DIR"
  lay_out_like_clawhub "$REPO_ROOT/autonomys/auto-respawn" "$RESPAWN_DIR"
  run_in "$RESPAWN_DIR" bash setup.sh
  [[ $RC -eq 0 ]] || die "auto-respawn setup.sh (exit $RC)"
  pass "laid out permanent-memory and respawn like ClawHub and ran setup.sh"
}

imported_ok() {
  jq -e '(.address | startswith("su")) and (.evmAddress | test("^0x[0-9a-fA-F]{40}$"))' "$OUT" >/dev/null 2>&1
}

import_ci_wallet() {
  run_in "$RESPAWN_DIR" import_wallet
  if [[ $RC -ne 0 ]] || ! imported_ok; then
    die "wallet import --mnemonic-stdin (exit $RC)"
  fi
}

balance_ok() { jq -e '.balance | tonumber >= 0' "$OUT" >/dev/null 2>&1; }
saved_ok() { jq -e '.cid | test("^baf[a-z2-7]+$")' "$OUT" >/dev/null 2>&1; }
anchored_ok() {
  jq -e --arg cid "$HEAD_CID" --arg net "$NETWORK" \
    '.success == true and .cid == $cid and .network == $net' "$OUT" >/dev/null 2>&1
}
head_ok() {
  jq -e --arg cid "$HEAD_CID" --arg evm "$EVM_ADDRESS" --arg net "$NETWORK" \
    '.cid == $cid and .evmAddress == $evm and .network == $net' "$OUT" >/dev/null 2>&1
}
chain_ok() {
  jq -s -e --arg first "$FIRST" --arg second "$SECOND" --arg cid1 "$FIRST_CID" '
    length == 2
    and .[0].data.content == $second and .[0].header.previousCid == $cid1
    and .[1].data.content == $first and .[1].header.previousCid == null
  ' "$OUT" >/dev/null 2>&1
}
continued_ok() {
  jq -e --arg head "$HEAD_CID" --arg soul "$SOUL" '
    .header.previousCid == $head and .data.filename == "soul.md" and .data.content == $soul
  ' "$OUT" >/dev/null 2>&1
}
key_saved_ok() { grep -q '^AUTO_DRIVE_API_KEY=' "$HOME/.openclaw/.env"; }
below() { jq -n -e --arg a "$1" --arg b "$2" '($a | tonumber) < ($b | tonumber)' >/dev/null; }

RUN_TAG="${GITHUB_RUN_ID:-local}.${GITHUB_RUN_ATTEMPT:-1}-$(date -u +%Y%m%dT%H%M%SZ)-$RANDOM"
FIRST="resurrection-loop $RUN_TAG memory 1"
SECOND="resurrection-loop $RUN_TAG memory 2"
SOUL="# Soul

resurrection-loop $RUN_TAG memory 3, saved after recovery
"
SOUL_FILE="$LOG_DIR/soul.md"
printf '%s' "$SOUL" >"$SOUL_FILE"

section "Install both skills into a throwaway HOME"
echo "node $(node --version), npm $(npm --version), $(uname -s), run $RUN_TAG"
fresh_home
install_skills

section "Import the CI wallet and check its Chronos EVM balance"
import_ci_wallet
CONSENSUS_ADDRESS="$(jq -r '.address' "$OUT")"
EVM_ADDRESS="$(jq -r '.evmAddress' "$OUT")"
pass "imported wallet $WALLET ($CONSENSUS_ADDRESS, $EVM_ADDRESS)"

attempt balance_ok "$RESPAWN_DIR" respawn evm-balance "$WALLET" --network "$NETWORK" ||
  die "evm-balance on $NETWORK (exit $RC)"
BALANCE="$(jq -r '.balance' "$OUT")"
echo "EVM balance on $NETWORK: $BALANCE tAI3"
TOP_UP="Top up: request tAI3 at https://autonomysfaucet.xyz/ (it pays the browser wallet you connect, on Auto-EVM; GitHub or Discord login, once per 24h), then send it to $EVM_ADDRESS on Auto-EVM. See README.md, Nightly resurrection loop."
if below "$BALANCE" "$MIN_BALANCE"; then
  die "CI wallet holds $BALANCE tAI3 on its EVM address, below the $MIN_BALANCE needed to anchor. $TOP_UP"
elif below "$BALANCE" "$WARN_BALANCE"; then
  echo "WARN  CI wallet balance is low ($BALANCE tAI3). $TOP_UP"
  gh_annotation warning "CI wallet balance is low" "$BALANCE tAI3 left on $EVM_ADDRESS. $TOP_UP"
else
  pass "balance covers the anchor"
fi

section "auto-memory: save two memories"
attempt saved_ok "$MEMORY_DIR" memory automemory-save-memory.sh "$FIRST" --agent-name "$AGENT_NAME_CI" ||
  die "save-memory (first memory, exit $RC)"
FIRST_CID="$(jq -r '.cid' "$OUT")"
jq -e '.chainLength == 1 and .previousCid == null' "$OUT" >/dev/null ||
  die "first memory should start a new chain"
pass "saved memory 1 as $FIRST_CID"

attempt saved_ok "$MEMORY_DIR" memory automemory-save-memory.sh "$SECOND" --agent-name "$AGENT_NAME_CI" ||
  die "save-memory (second memory, exit $RC)"
HEAD_CID="$(jq -r '.cid' "$OUT")"
jq -e --arg cid1 "$FIRST_CID" '.chainLength == 2 and .previousCid == $cid1' "$OUT" >/dev/null ||
  die "second memory should link to the first"
pass "saved memory 2 as $HEAD_CID, linked to memory 1"

attempt chain_ok "$MEMORY_DIR" memory automemory-recall-chain.sh ||
  die "recall-chain from local state should return memory 2 then memory 1, and nothing else"
pass "recall-chain from local state returns both memories, newest first"

section "auto-respawn: anchor the head CID on $NETWORK"
attempt anchored_ok "$RESPAWN_DIR" respawn anchor --from "$WALLET" --cid "$HEAD_CID" --network "$NETWORK" ||
  die "anchor on $NETWORK (exit $RC)"
TX_HASH="$(jq -r '.txHash' "$OUT")"
pass "anchored $HEAD_CID in tx $TX_HASH (gas used $(jq -r '.gasUsed' "$OUT"))"

section "Wipe the throwaway HOME and reinstall from scratch"
fresh_home
install_skills
import_ci_wallet
jq -e --arg evm "$EVM_ADDRESS" '.evmAddress == $evm' "$OUT" >/dev/null ||
  die "re-imported wallet has a different EVM address"
pass "re-imported wallet $WALLET on a clean machine"

section "Recover both memories from the wallet alone"
attempt head_ok "$RESPAWN_DIR" respawn gethead "$WALLET" --network "$NETWORK" ||
  die "gethead on $NETWORK should return $HEAD_CID (if it returned another CID, the CI wallet was used elsewhere)"
RECOVERED_CID="$(jq -r '.cid' "$OUT")"
pass "gethead returns the anchored CID"

attempt chain_ok "$MEMORY_DIR" bash scripts/automemory-recall-chain.sh "$RECOVERED_CID" --restore-state ||
  die "recall-chain from the anchored CID, with no API key, should return memory 2 then memory 1, and nothing else"
pass "recall-chain from the anchored CID returns both memories with no API key, and restores local state"

section "Continue the recovered chain"
# Save the key the way setup-auto-memory.sh does; the save below must find it
# in ~/.openclaw/.env on its own, as on a machine where the gateway has not restarted.
attempt key_saved_ok "$MEMORY_DIR" save_key_like_setup ||
  die "update-api-key.sh should save the key to ~/.openclaw/.env (exit $RC)"
attempt saved_ok "$MEMORY_DIR" bash scripts/automemory-save-memory.sh "$SOUL_FILE" --agent-name "$AGENT_NAME_CI" ||
  die "save-memory after recovery, with the key only in ~/.openclaw/.env (exit $RC)"
jq -e --arg head "$HEAD_CID" '.chainLength == 3 and .previousCid == $head' "$OUT" >/dev/null ||
  die "the first memory saved after recovery should link to the recovered head $HEAD_CID"
SOUL_CID="$(jq -r '.cid' "$OUT")"
pass "saved soul.md after recovery as $SOUL_CID, linked to the recovered head, with the key read from ~/.openclaw/.env"

attempt continued_ok "$MEMORY_DIR" bash scripts/automemory-recall-chain.sh --limit 1 ||
  die "recall-chain from local state should return soul.md as the newest memory, linked to $HEAD_CID"
pass "recall-chain returns soul.md as the newest memory of the continued chain"

section "Result"
echo "Resurrection loop passed: head $HEAD_CID anchored on $NETWORK in $TX_HASH"
if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  {
    echo "### Resurrection loop passed"
    echo
    echo "| | |"
    echo "|---|---|"
    echo "| Run marker | \`$RUN_TAG\` |"
    echo "| Head CID | \`$HEAD_CID\` |"
    echo "| Anchor tx ($NETWORK) | \`$TX_HASH\` |"
    echo "| CI wallet EVM address | \`$EVM_ADDRESS\` |"
    echo "| EVM balance before anchor | $BALANCE tAI3 |"
  } >>"$GITHUB_STEP_SUMMARY"
fi
