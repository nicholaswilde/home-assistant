#!/usr/bin/env bash
set -euo pipefail

# Send a Home Assistant push notification via hass-cli (notify.*).
# Gracefully skips when target, hass-cli, jq, or HASS_SERVER/HASS_TOKEN is unavailable (unless --strict).

if [[ -d "$HOME/.local/bin" && ":$PATH:" != *":$HOME/.local/bin:"* ]]; then
  export PATH="$HOME/.local/bin:$PATH"
fi

NOTIFY_TARGET="${HA_NOTIFY_TARGET:-}"
TITLE=""
MESSAGE=""
MESSAGE_SET="false"
DRY_RUN="false"
STRICT="false"
CLI_TIMEOUT="${HASS_CLI_TIMEOUT:-30}"
POSITIONAL_ARGS=()

usage() {
  cat <<'EOF'
Usage: notify-ha.sh [options] [message...]

Options:
  -t, --target <service>   Target notify.* service (with or without notify. prefix; default: $HA_NOTIFY_TARGET)
      --title <text>       Optional notification title
  -m, --message <text>     Notification message text ('-' reads from stdin)
      --dry-run            Print planned hass-cli command and JSON payload without sending
      --strict             Exit 1 instead of skipping when target, HASS_SERVER/HASS_TOKEN, hass-cli, or jq is unavailable
  -h, --help               Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -t|--target)
      [[ $# -ge 2 ]] || { echo "ERROR: $1 requires a value" >&2; usage >&2; exit 1; }
      NOTIFY_TARGET="$2"
      shift 2
      ;;
    --title)
      [[ $# -ge 2 ]] || { echo "ERROR: --title requires a value" >&2; usage >&2; exit 1; }
      TITLE="$2"
      shift 2
      ;;
    -m|--message)
      [[ $# -ge 2 ]] || { echo "ERROR: $1 requires a value" >&2; usage >&2; exit 1; }
      MESSAGE="$2"
      MESSAGE_SET="true"
      shift 2
      ;;
    --dry-run)
      DRY_RUN="true"
      shift
      ;;
    --strict)
      STRICT="true"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      while [[ $# -gt 0 ]]; do
        POSITIONAL_ARGS+=("$1")
        shift
      done
      ;;
    -)
      POSITIONAL_ARGS+=("-")
      shift
      ;;
    -*)
      echo "ERROR: Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
    *)
      POSITIONAL_ARGS+=("$1")
      shift
      ;;
  esac
done

if [[ ${#POSITIONAL_ARGS[@]} -gt 0 ]]; then
  if [[ "$MESSAGE_SET" == "true" ]]; then
    echo "ERROR: Cannot specify both --message and positional message arguments" >&2
    usage >&2
    exit 1
  fi
  MESSAGE="${POSITIONAL_ARGS[*]}"
  MESSAGE_SET="true"
fi

if [[ "$MESSAGE_SET" == "true" && "$MESSAGE" == "-" ]]; then
  MESSAGE=$(cat)
fi

if [[ "$MESSAGE_SET" != "true" || -z "$MESSAGE" ]]; then
  echo "ERROR: Notification message is required" >&2
  usage >&2
  exit 1
fi

if ! [[ "$CLI_TIMEOUT" =~ ^[1-9][0-9]*$ ]]; then
  echo "ERROR: HASS_CLI_TIMEOUT must be a positive integer (got: $CLI_TIMEOUT)" >&2
  exit 1
fi

skip_or_fail() {
  local reason="$1"
  if [[ "$STRICT" == "true" ]]; then
    echo "ERROR: $reason" >&2
    exit 1
  fi
  echo "Skipping HA notification: $reason" >&2
  exit 0
}

if [[ -z "$NOTIFY_TARGET" ]]; then
  skip_or_fail "HA_NOTIFY_TARGET is not set"
fi

target="${NOTIFY_TARGET#notify.}"
if [[ -z "$target" || ! "$target" =~ ^[a-z0-9_]+$ ]]; then
  echo "ERROR: Invalid notify target: $NOTIFY_TARGET (expected notify.<service> or <service> matching [a-z0-9_]+)" >&2
  exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
  skip_or_fail "required command 'jq' not found"
fi

payload=$(jq -nc \
  --arg title "$TITLE" \
  --arg message "$MESSAGE" \
  'if $title != "" then {title: $title, message: $message} else {message: $message} end')

if [[ "$DRY_RUN" == "true" ]]; then
  echo "[dry-run] hass-cli --timeout $CLI_TIMEOUT raw post /api/services/notify/${target} --json $payload"
  exit 0
fi

if ! command -v hass-cli >/dev/null 2>&1; then
  skip_or_fail "required command 'hass-cli' not found"
fi

if [[ -z "${HASS_SERVER:-}" || -z "${HASS_TOKEN:-}" ]]; then
  skip_or_fail "HASS_SERVER or HASS_TOKEN is not set"
fi

if hass-cli --timeout "$CLI_TIMEOUT" raw post "/api/services/notify/${target}" --json "$payload" >/dev/null; then
  echo "Sent notification via notify.${target}."
else
  echo "ERROR: Failed to send notification via notify.${target}" >&2
  exit 1
fi
