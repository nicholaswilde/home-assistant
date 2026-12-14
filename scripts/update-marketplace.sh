#!/usr/bin/env bash
set -euo pipefail

# List or install pending Home Assistant Marketplace (and update.*) updates via hass-cli.

if [[ -d "$HOME/.local/bin" && ":$PATH:" != *":$HOME/.local/bin:"* ]]; then
  export PATH="$HOME/.local/bin:$PATH"
fi

INSTALL="false"
INCLUDE_ALL="false"
FILTER_REGEX=""
EXCLUDE_REGEX=""
NOTIFY_SERVICE=""
JSON_OUTPUT="false"
INSTALL_TIMEOUT="${HASS_CLI_TIMEOUT:-120}"

usage() {
  cat <<'EOF'
Usage: update-marketplace.sh [options]

Options:
  --install            Install matched pending updates via update.install (default: list only)
  --all                Include all update.* entities instead of Marketplace only
  --filter <regex>     Case-insensitive regex matching entity_id or friendly_name
  --exclude <regex>    Case-insensitive regex excluding entity_id or friendly_name
  --notify <service>   Send summary via HA notify.<service> when pending updates exist
  --json               Output matched pending updates JSON array on stdout
  -h, --help           Show this help message
EOF
}

log_msg() {
  if [[ "$JSON_OUTPUT" == "true" ]]; then
    printf '%s\n' "$*" >&2
  else
    printf '%s\n' "$*"
  fi
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --install)
      INSTALL="true"
      shift
      ;;
    --all)
      INCLUDE_ALL="true"
      shift
      ;;
    --filter)
      [[ $# -ge 2 ]] || { echo "ERROR: --filter requires a value" >&2; usage >&2; exit 1; }
      FILTER_REGEX="$2"
      shift 2
      ;;
    --exclude)
      [[ $# -ge 2 ]] || { echo "ERROR: --exclude requires a value" >&2; usage >&2; exit 1; }
      EXCLUDE_REGEX="$2"
      shift 2
      ;;
    --notify)
      [[ $# -ge 2 ]] || { echo "ERROR: --notify requires a value" >&2; usage >&2; exit 1; }
      NOTIFY_SERVICE="$2"
      shift 2
      ;;
    --json)
      JSON_OUTPUT="true"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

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

states_json=$(hass-cli -o json state list 'update.*')

if [[ "$INCLUDE_ALL" == "true" ]]; then
  mp_ids_json='[]'
else
  mp_ids_json=$(hass-cli -o json raw post /api/template --json '{"template": "{{ integration_entities('\''marketplace'\'') | select('\''match'\'', '\''^update[.]'\'') | list | to_json }}"}')
fi

pending_json=$(printf '%s\n' "$states_json" | jq \
  --argjson mp "$mp_ids_json" \
  --arg all "$INCLUDE_ALL" \
  --arg filter "$FILTER_REGEX" \
  --arg exclude "$EXCLUDE_REGEX" '
    ($mp | map({(.): true}) | add // {}) as $allow |
    [
      .[]
      | select(.state == "on")
      | select($all == "true" or ($allow[.entity_id] // false))
      | select($filter == "" or (.entity_id | test($filter; "i")) or ((.attributes.friendly_name // .attributes.title // "") | test($filter; "i")))
      | select($exclude == "" or (((.entity_id | test($exclude; "i")) or ((.attributes.friendly_name // .attributes.title // "") | test($exclude; "i"))) | not))
      | {
          entity_id,
          name: (.attributes.friendly_name // .attributes.title // .entity_id),
          installed_version: (.attributes.installed_version // "unknown"),
          latest_version: (.attributes.latest_version // "unknown"),
          in_progress: (.attributes.in_progress // false)
        }
    ]
  ')

count=$(printf '%s\n' "$pending_json" | jq 'length')

if [[ "$JSON_OUTPUT" == "true" ]]; then
  printf '%s\n' "$pending_json"
fi

if [[ "$count" -eq 0 ]]; then
  if [[ "$JSON_OUTPUT" != "true" ]]; then
    echo "No pending updates found."
  fi
  exit 0
fi

if [[ "$JSON_OUTPUT" != "true" ]]; then
  echo "Pending updates ($count):"
  printf '%s\n' "$pending_json" | jq -r '.[] | "  \(.entity_id)  \(.name)  (\(.installed_version) -> \(.latest_version))\(if .in_progress then " [in_progress]" else "" end)"'
fi

installed=0
skipped=0
failed=0
summary_lines=()

while IFS=$'\t' read -r entity_id name installed_ver latest_ver in_progress; do
  if [[ "$INSTALL" == "true" ]]; then
    if [[ "$in_progress" == "true" ]]; then
      log_msg "Skipping $entity_id ($name): update already in progress"
      skipped=$((skipped + 1))
      summary_lines+=("skipped: $name ($installed_ver -> $latest_ver)")
      continue
    fi
    log_msg "Installing $entity_id ($name: $installed_ver -> $latest_ver)..."
    if hass-cli --timeout "$INSTALL_TIMEOUT" service call update.install --arguments "entity_id=${entity_id}" >/dev/null; then
      installed=$((installed + 1))
      summary_lines+=("installed: $name ($installed_ver -> $latest_ver)")
    else
      echo "ERROR: Failed to install $entity_id" >&2
      failed=$((failed + 1))
      summary_lines+=("failed: $name ($installed_ver -> $latest_ver)")
    fi
  else
    summary_lines+=("$name ($installed_ver -> $latest_ver)")
  fi
done < <(printf '%s\n' "$pending_json" | jq -r '.[] | [.entity_id, .name, .installed_version, .latest_version, (.in_progress | tostring)] | @tsv')

if [[ "$INSTALL" == "true" ]]; then
  log_msg "Installed: $installed, Skipped: $skipped, Failed: $failed"
fi

if [[ -n "$NOTIFY_SERVICE" ]]; then
  notify_target="${NOTIFY_SERVICE#notify.}"
  if [[ "$INSTALL" == "true" ]]; then
    notify_title="Home Assistant Updates ($installed installed, $failed failed)"
  else
    notify_title="Home Assistant Updates ($count pending)"
  fi
  notify_msg=$(printf '%s\n' "${summary_lines[@]}")
  payload=$(jq -nc --arg title "$notify_title" --arg message "$notify_msg" '{title: $title, message: $message}')
  if ! hass-cli raw post "/api/services/notify/${notify_target}" --json "$payload" >/dev/null; then
    echo "WARNING: Failed to send notification via notify.${notify_target}" >&2
    exit 1
  fi
fi

if [[ "$failed" -gt 0 ]]; then
  exit 1
fi
