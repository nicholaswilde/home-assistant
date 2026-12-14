#!/usr/bin/env bash
set -euo pipefail

# Validate Home Assistant config, optionally create a backup, and safely restart via hass-cli.

if [[ -d "$HOME/.local/bin" && ":$PATH:" != *":$HOME/.local/bin:"* ]]; then
  export PATH="$HOME/.local/bin:$PATH"
fi

DO_BACKUP="false"
BACKUP_ONLY="false"
CHECK_ONLY="false"
DRY_RUN="false"
CLI_TIMEOUT="${HASS_CLI_TIMEOUT:-30}"
BACKUP_TIMEOUT="${HASS_BACKUP_TIMEOUT:-300}"

usage() {
  cat <<'EOF'
Usage: restart-ha.sh [options]

Options:
  --backup       Trigger backup.create after config validation and before restart
  --backup-only  Validate config, trigger backup.create, and exit without restarting
  --check-only   Validate Home Assistant config and exit without backing up or restarting
  --dry-run      Validate config and print planned hass-cli commands without executing them
  -h, --help     Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --backup)
      DO_BACKUP="true"
      shift
      ;;
    --backup-only)
      DO_BACKUP="true"
      BACKUP_ONLY="true"
      shift
      ;;
    --check-only)
      CHECK_ONLY="true"
      shift
      ;;
    --dry-run)
      DRY_RUN="true"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    -*)
      echo "ERROR: Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
    *)
      echo "ERROR: Unexpected argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ "$CHECK_ONLY" == "true" && ( "$DO_BACKUP" == "true" || "$BACKUP_ONLY" == "true" ) ]]; then
  echo "ERROR: --check-only cannot be combined with --backup or --backup-only" >&2
  exit 1
fi

for cmd in hass-cli jq; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: Required command not found: $cmd" >&2
    exit 1
  fi
done

if [[ -z "${HASS_SERVER:-}" || -z "${HASS_TOKEN:-}" ]]; then
  echo "ERROR: HASS_SERVER and HASS_TOKEN must be set and non-empty" >&2
  exit 1
fi

check_json=$(hass-cli --timeout "$CLI_TIMEOUT" -o json raw post /api/config/core/check_config)
result=$(printf '%s\n' "$check_json" | jq -r '.result // "invalid"')
errors=$(printf '%s\n' "$check_json" | jq -r '.errors // empty')
warnings=$(printf '%s\n' "$check_json" | jq -r '.warnings // empty')

if [[ -n "$warnings" ]]; then
  echo "WARNING: Config check warnings:" >&2
  printf '%s\n' "$warnings" >&2
fi

if [[ "$result" != "valid" ]]; then
  echo "ERROR: Home Assistant config check failed (result: $result)" >&2
  if [[ -n "$errors" ]]; then
    printf '%s\n' "$errors" >&2
  fi
  exit 1
fi

echo "Config valid."

if [[ "$CHECK_ONLY" == "true" ]]; then
  exit 0
fi

if [[ "$DO_BACKUP" == "true" ]]; then
  if [[ "$DRY_RUN" == "true" ]]; then
    echo "[dry-run] hass-cli --timeout $BACKUP_TIMEOUT service call backup.create"
  else
    echo "Creating Home Assistant backup..."
    if hass-cli --timeout "$BACKUP_TIMEOUT" service call backup.create >/dev/null; then
      echo "Backup created."
    else
      echo "ERROR: Home Assistant backup failed." >&2
      exit 1
    fi
  fi

  if [[ "$BACKUP_ONLY" == "true" ]]; then
    exit 0
  fi
fi

if [[ "$DRY_RUN" == "true" ]]; then
  echo "[dry-run] hass-cli --timeout $CLI_TIMEOUT service call homeassistant.restart"
else
  if hass-cli --timeout "$CLI_TIMEOUT" service call homeassistant.restart >/dev/null; then
    echo "Home Assistant restart triggered."
  else
    echo "ERROR: Failed to restart Home Assistant." >&2
    exit 1
  fi
fi
