#!/usr/bin/env bash
# Shared helpers for Auto-Memory scripts.  Source this file; do not execute it.
# Usage: source "$(dirname "$0")/_lib.sh"

# -- Constants ----------------------------------------------------------------

AD_BASE_URL="https://mainnet.auto-drive.autonomys.xyz/api"
# shellcheck disable=SC2034 # used by sourcing scripts
AD_DOWNLOAD_URL="https://public.auto-drive.autonomys.xyz/api"

GREEN='\033[0;32m'
RED='\033[0;31m'
# shellcheck disable=SC2034 # used by sourcing scripts
YELLOW='\033[1;33m'
NC='\033[0m'

# -- Platform / dependency helpers -------------------------------------------

# Print a platform-appropriate install hint for one or more packages.
# Usage: am_install_hint <pkg> [pkg ...]
am_install_hint() {
  case "$(uname -s 2>/dev/null)" in
    Linux*)               echo "  Install: apt install $* (may require elevated privileges)" >&2 ;;
    Darwin*)              echo "  Install: brew install $*" >&2 ;;
    MINGW*|MSYS*|CYGWIN*) echo "  Install: winget install $* OR choco install $*" >&2 ;;
    *)                    echo "  Install: $*" >&2 ;;
  esac
}

# Warn Git Bash / Windows users about potential compatibility issues.
am_warn_git_bash() {
  case "$(uname -s 2>/dev/null)" in
    MINGW*|MSYS*|CYGWIN*)
      echo "Note: Running in Git Bash. For full compatibility, consider using WSL." >&2
      echo "WSL setup: https://learn.microsoft.com/en-us/windows/wsl/install" >&2
      ;;
  esac
}

# Check that all listed commands exist; exit 1 with install hint if any are missing.
# Usage: am_require_tools curl jq
am_require_tools() {
  local _missing=()
  local _cmd
  for _cmd in "$@"; do
    command -v "$_cmd" &>/dev/null || _missing+=("$_cmd")
  done
  if [[ ${#_missing[@]} -gt 0 ]]; then
    echo -e "${RED}Error: Missing required tools: ${_missing[*]}${NC}" >&2
    am_install_hint "${_missing[@]}"
    exit 1
  fi
}

# -- Validation helpers ------------------------------------------------------

# Autonomys CID format: base32-encoded, starting with "baf".
AM_CID_RE='^baf[a-z2-7]{50,100}$'

# Return 0 if the argument looks like a valid Autonomys CID, 1 otherwise.
# Usage: am_valid_cid "$CID"
am_valid_cid() { [[ "${1:-}" =~ $AM_CID_RE ]]; }

# -- OpenClaw paths -----------------------------------------------------------

# Print path $1 with a leading ~ replaced by home directory $2.
am_expand_tilde() {
  case "$1" in
    \~) printf '%s\n' "$2" ;;
    \~/*) printf '%s\n' "$2/${1#\~/}" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

# OpenClaw's config file and .env, found the way OpenClaw finds them, so setup
# saves the API key where the gateway reads it: $OPENCLAW_HOME stands in for
# $HOME, $OPENCLAW_STATE_DIR replaces ~/.openclaw, and $OPENCLAW_CONFIG_PATH
# names the config file, whose directory then holds .env unless the state dir
# is set. OpenClaw's --profile sets these for everything it runs.
# $OPENCLAW_DIR, this skill's own override, puts both files in one directory.
AM_OPENCLAW_HOME="$(am_expand_tilde "${OPENCLAW_HOME:-$HOME}" "$HOME")"
if [[ -n "${OPENCLAW_DIR:-}" ]]; then
  AM_CONFIG_FILE="$OPENCLAW_DIR/openclaw.json"
  AM_ENV_FILE="$OPENCLAW_DIR/.env"
else
  _am_state_dir="$(am_expand_tilde "${OPENCLAW_STATE_DIR:-}" "$AM_OPENCLAW_HOME")"
  _am_config_path="$(am_expand_tilde "${OPENCLAW_CONFIG_PATH:-}" "$AM_OPENCLAW_HOME")"
  AM_CONFIG_FILE="${_am_config_path:-${_am_state_dir:-$AM_OPENCLAW_HOME/.openclaw}/openclaw.json}"
  if [[ -z "$_am_state_dir" && -n "$_am_config_path" ]]; then
    AM_ENV_FILE="$(dirname "$_am_config_path")/.env"
  else
    AM_ENV_FILE="${_am_state_dir:-$AM_OPENCLAW_HOME/.openclaw}/.env"
  fi
  unset _am_state_dir _am_config_path
fi

# -- Workspace ----------------------------------------------------------------

# Print the agent workspace, found the way OpenClaw finds its default agent's:
# that agent's workspace in openclaw.json, then agents.defaults.workspace, then
# $OPENCLAW_WORKSPACE_DIR, then .openclaw/workspace in OpenClaw's home, or
# workspace-<name> under $OPENCLAW_PROFILE. $OPENCLAW_WORKSPACE overrides all
# of these, for other agents and setups this can't see.
# Usage: WORKSPACE="$(am_workspace_dir)"
am_workspace_dir() {
  if [[ -n "${OPENCLAW_WORKSPACE:-}" ]]; then
    printf '%s\n' "$OPENCLAW_WORKSPACE"
    return
  fi
  local dir="" profile="${OPENCLAW_PROFILE:-}"
  if [[ -f "$AM_CONFIG_FILE" ]]; then
    dir=$(jq -r '
      def path_value: if type == "string" then gsub("^\\s+|\\s+$"; "") | select(. != "") else empty end;
      ((.agents.list // []) | if type == "array" then map(objects) else [] end) as $list
      | ([$list[] | select(.default)][0] // $list[0] // {}) as $default
      | ($default.workspace | path_value) // (.agents.defaults.workspace | path_value) // ""
    ' "$AM_CONFIG_FILE" 2>/dev/null || true)
    dir="$(am_expand_tilde "$dir" "$AM_OPENCLAW_HOME")"
  fi
  [[ -n "$dir" ]] || dir="${OPENCLAW_WORKSPACE_DIR:-}"
  if [[ -z "$dir" ]]; then
    if [[ -n "$profile" && "$(printf '%s' "$profile" | tr '[:upper:]' '[:lower:]')" != default ]]; then
      dir="$AM_OPENCLAW_HOME/.openclaw/workspace-$profile"
    else
      dir="$AM_OPENCLAW_HOME/.openclaw/workspace"
    fi
  fi
  printf '%s\n' "$dir"
}

# Earlier versions kept chain state here whatever workspace OpenClaw used.
AM_LEGACY_STATE_FILE="$HOME/.openclaw/workspace/memory/automemory-state.json"

# Print the state file to read the chain head from: the given one, or the
# legacy one when only that exists, so an existing chain keeps growing after
# the workspace lookup moved its state. The next save writes the given one.
# Usage: am_state_file_to_read "$WORKSPACE/memory/automemory-state.json"
am_state_file_to_read() {
  if [[ ! -f "$1" && -f "$AM_LEGACY_STATE_FILE" ]]; then
    echo "Note: no chain state in $1 yet; continuing from $AM_LEGACY_STATE_FILE" >&2
    printf '%s\n' "$AM_LEGACY_STATE_FILE"
  else
    printf '%s\n' "$1"
  fi
}

# -- Functions ----------------------------------------------------------------

# Verify an API key against the Auto Drive accounts endpoint.
# On success, sets AM_VERIFY_BODY with the JSON response.
# On failure, prints an error to stderr and returns 1.
# Usage: automemory_verify_key "$API_KEY"
automemory_verify_key() {
  local key="$1"
  echo "Verifying API key..."
  local response http_code body
  response=$(curl -sS -w "\n%{http_code}" "$AD_BASE_URL/accounts/@me" \
    -H "Authorization: Bearer $key" \
    -H "X-Auth-Provider: apikey")
  http_code=$(echo "$response" | tail -1)
  body=$(echo "$response" | sed '$d')

  if [[ "$http_code" -lt 200 || "$http_code" -ge 300 ]]; then
    echo -e "${RED}Error: API key verification failed (HTTP $http_code).${NC}" >&2
    echo "$body" >&2
    return 1
  fi
  # shellcheck disable=SC2034 # used by sourcing scripts
  AM_VERIFY_BODY="$body"
  echo -e "${GREEN}✓ API key verified${NC}"
}

# Save an API key to $AM_CONFIG_FILE and $AM_ENV_FILE, creating their
# directories if needed and keeping the .env directory private.
# Temp files are cleaned up on exit via trap.
# Usage: automemory_save_key "$API_KEY"
automemory_save_key() {
  local key="$1"

  mkdir -p "$(dirname "$AM_CONFIG_FILE")" "$(dirname "$AM_ENV_FILE")"
  chmod 700 "$(dirname "$AM_ENV_FILE")"

  # Collect temp files for cleanup
  _AM_TMPS=()
  trap 'rm -f "${_AM_TMPS[@]}"' EXIT

  # --- openclaw.json ---------------------------------------------------------
  # Write to .apiKey (not .env.AUTO_DRIVE_API_KEY) — the skill declares
  # primaryEnv: AUTO_DRIVE_API_KEY, so the gateway maps .apiKey to that
  # env var automatically.  This matches the documented config path:
  # skills.entries.auto-memory.apiKey
  if [[ ! -f "$AM_CONFIG_FILE" ]]; then
    local newtmp
    newtmp=$(mktemp)
    _AM_TMPS+=("$newtmp")
    jq -n --arg key "$key" \
      '{"skills": {"entries": {"auto-memory": {"enabled": true, "apiKey": $key}}}}' \
      > "$newtmp" && mv "$newtmp" "$AM_CONFIG_FILE"
    chmod 600 "$AM_CONFIG_FILE"
  else
    local jsontmp
    jsontmp=$(mktemp)
    _AM_TMPS+=("$jsontmp")
    jq --arg key "$key" \
      '.skills //= {} | .skills.entries //= {} | .skills.entries["auto-memory"] //= {} | .skills.entries["auto-memory"].apiKey = $key | .skills.entries["auto-memory"].enabled = true' \
      "$AM_CONFIG_FILE" > "$jsontmp" && mv "$jsontmp" "$AM_CONFIG_FILE"
    chmod 600 "$AM_CONFIG_FILE"
  fi
  echo -e "${GREEN}✓ Saved to $AM_CONFIG_FILE${NC}"

  # --- .env ------------------------------------------------------------------
  # Remove any existing AUTO_DRIVE_API_KEY lines first to prevent duplicates,
  # then append exactly one entry.
  if [[ -f "$AM_ENV_FILE" ]]; then
    local sedtmp
    sedtmp=$(mktemp)
    _AM_TMPS+=("$sedtmp")
    sed '/^AUTO_DRIVE_API_KEY=/d' "$AM_ENV_FILE" > "$sedtmp" && mv "$sedtmp" "$AM_ENV_FILE"
  fi
  # Single-quote the value so characters like #, $, and backticks are
  # preserved literally when the .env file is later sourced by bash.
  local safe_key="${key//\'/\'\\\'\'}"
  echo "AUTO_DRIVE_API_KEY='${safe_key}'" >> "$AM_ENV_FILE"
  chmod 600 "$AM_ENV_FILE"
  echo -e "${GREEN}✓ Saved to $AM_ENV_FILE${NC}"
}
