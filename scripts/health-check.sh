#!/usr/bin/env bash
set -euo pipefail

# Post-deploy Home Assistant health audit and smoke check via hass-cli.

if [[ -d "$HOME/.local/bin" && ":$PATH:" != *":$HOME/.local/bin:"* ]]; then
  export PATH="$HOME/.local/bin:$PATH"
fi

BATTERY_THRESHOLD="${HA_BATTERY_THRESHOLD:-20}"
IGNORE_FILE="${HA_HEALTH_IGNORE_FILE:-}"
CHECK_ERRORS="false"
ERROR_LINES="20"
WAIT_SECONDS="${HA_HEALTH_WAIT:-0}"
STRICT="false"
CLI_TIMEOUT="${HASS_CLI_TIMEOUT:-30}"
IGNORE_PATTERNS=()

usage() {
  cat <<'EOF'
Usage: health-check.sh [options]

Options:
  --battery-threshold <pct>  Report battery sensors below <pct>% (0-100; default: 20 or $HA_BATTERY_THRESHOLD)
  --ignore <regex>           Ignore entities matching regex (repeatable)
  --ignore-file <path>       File of newline-delimited ignore regexes (# comments and blanks ignored)
  --errors                   Inspect recent ERROR/CRITICAL entries from /api/error_log
  --error-lines <n>          Max recent error lines to print (default: 20; implies --errors)
  --wait <seconds>           Poll HA API until reachable, up to <seconds> (default: 0 or $HA_HEALTH_WAIT)
  --strict                   Exit 1 if any findings are reported (default: exit 0)
  -h, --help                 Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --battery-threshold)
      [[ $# -ge 2 ]] || { echo "ERROR: --battery-threshold requires a value" >&2; usage >&2; exit 1; }
      BATTERY_THRESHOLD="$2"
      shift 2
      ;;
    --ignore)
      [[ $# -ge 2 ]] || { echo "ERROR: --ignore requires a value" >&2; usage >&2; exit 1; }
      IGNORE_PATTERNS+=("$2")
      shift 2
      ;;
    --ignore-file)
      [[ $# -ge 2 ]] || { echo "ERROR: --ignore-file requires a value" >&2; usage >&2; exit 1; }
      IGNORE_FILE="$2"
      shift 2
      ;;
    --errors)
      CHECK_ERRORS="true"
      shift
      ;;
    --error-lines)
      [[ $# -ge 2 ]] || { echo "ERROR: --error-lines requires a value" >&2; usage >&2; exit 1; }
      ERROR_LINES="$2"
      CHECK_ERRORS="true"
      shift 2
      ;;
    --wait)
      [[ $# -ge 2 ]] || { echo "ERROR: --wait requires a value" >&2; usage >&2; exit 1; }
      WAIT_SECONDS="$2"
      shift 2
      ;;
    --strict)
      STRICT="true"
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

if ! [[ "$BATTERY_THRESHOLD" =~ ^[0-9]+(\.[0-9]+)?$ ]] || ! awk -v t="$BATTERY_THRESHOLD" 'BEGIN { exit !(t >= 0 && t <= 100) }'; then
  echo "ERROR: --battery-threshold must be a number between 0 and 100 (got: $BATTERY_THRESHOLD)" >&2
  exit 1
fi

if ! [[ "$ERROR_LINES" =~ ^[1-9][0-9]*$ ]]; then
  echo "ERROR: --error-lines must be a positive integer (got: $ERROR_LINES)" >&2
  exit 1
fi

if ! [[ "$WAIT_SECONDS" =~ ^[0-9]+$ ]]; then
  echo "ERROR: --wait must be a non-negative integer (got: $WAIT_SECONDS)" >&2
  exit 1
fi

if [[ -n "$IGNORE_FILE" ]]; then
  if [[ ! -f "$IGNORE_FILE" || ! -r "$IGNORE_FILE" ]]; then
    echo "ERROR: Ignore file missing or unreadable: $IGNORE_FILE" >&2
    exit 1
  fi
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%%#*}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -n "$line" ]] && IGNORE_PATTERNS+=("$line")
  done < "$IGNORE_FILE"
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

if [[ "$WAIT_SECONDS" -gt 0 ]]; then
  deadline=$((SECONDS + WAIT_SECONDS))
  until hass-cli --timeout "$CLI_TIMEOUT" raw get /api/ >/dev/null 2>&1; do
    if [[ "$SECONDS" -ge "$deadline" ]]; then
      echo "ERROR: Home Assistant API unreachable after ${WAIT_SECONDS}s." >&2
      exit 1
    fi
    sleep 5
  done
fi

if [[ ${#IGNORE_PATTERNS[@]} -gt 0 ]]; then
  ignores_json=$(printf '%s\n' "${IGNORE_PATTERNS[@]}" | jq -R . | jq -s .)
else
  ignores_json='[]'
fi

states_json=$(hass-cli --timeout "$CLI_TIMEOUT" -o json state list)

unavail_json=$(printf '%s\n' "$states_json" | jq --argjson ignores "$ignores_json" '
  [
    .[] as $e
    | select($e.state == "unavailable" or $e.state == "unknown")
    | select((any($ignores[]; . as $p | $e.entity_id | test($p))) | not)
    | {entity_id: $e.entity_id, state: $e.state}
  ] | sort_by(.entity_id)
')
unavail_count=$(printf '%s\n' "$unavail_json" | jq 'length')

if [[ "$unavail_count" -eq 0 ]]; then
  echo "Unavailable/unknown entities (0): none"
else
  echo "Unavailable/unknown entities ($unavail_count):"
  printf '%s\n' "$unavail_json" | jq -r '.[] | "  \(.entity_id)\t\(.state)"'
fi

low_batt_json=$(printf '%s\n' "$states_json" | jq \
  --argjson ignores "$ignores_json" \
  --argjson threshold "$BATTERY_THRESHOLD" '
  [
    .[] as $e
    | select($e.entity_id | startswith("sensor."))
    | select(
        (($e.attributes.device_class // "") == "battery")
        or (
          ($e.entity_id | test("battery"; "i"))
          and (($e.attributes.device_class // "") == "")
          and (($e.attributes.unit_of_measurement // "%") == "%")
        )
      )
    | select((any($ignores[]; . as $p | $e.entity_id | test($p))) | not)
    | ($e.state | tonumber?) as $v
    | select($v != null and $v < $threshold)
    | {entity_id: $e.entity_id, state: $e.state, num: $v}
  ] | sort_by(.num, .entity_id)
')
low_batt_count=$(printf '%s\n' "$low_batt_json" | jq 'length')

if [[ "$low_batt_count" -eq 0 ]]; then
  echo "Low battery sensors (<${BATTERY_THRESHOLD}%) (0): none"
else
  echo "Low battery sensors (<${BATTERY_THRESHOLD}%) ($low_batt_count):"
  printf '%s\n' "$low_batt_json" | jq -r '.[] | "  \(.entity_id)\t\(.state)%"'
fi

error_count=0
if [[ "$CHECK_ERRORS" == "true" ]]; then
  error_log=$(hass-cli --timeout "$CLI_TIMEOUT" raw get /api/error_log)
  filtered_errors=$(printf '%s\n' "$error_log" | awk '/^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}[^ ]* (ERROR|CRITICAL) /')
  if [[ -n "$filtered_errors" ]]; then
    error_count=$(printf '%s\n' "$filtered_errors" | awk 'END { print NR }')
    shown_errors=$(printf '%s\n' "$filtered_errors" | tail -n "$ERROR_LINES")
    shown_count=$(printf '%s\n' "$shown_errors" | awk 'END { print NR }')
    echo "Recent HA errors (showing last $shown_count of $error_count):"
    printf '%s\n' "$shown_errors" | sed 's/^/  /'
  else
    echo "Recent HA errors (0): none"
  fi
fi

if [[ "$CHECK_ERRORS" == "true" ]]; then
  echo "Summary: $unavail_count unavailable/unknown, $low_batt_count low battery (<${BATTERY_THRESHOLD}%), $error_count error(s)"
else
  echo "Summary: $unavail_count unavailable/unknown, $low_batt_count low battery (<${BATTERY_THRESHOLD}%)"
fi

if [[ "$STRICT" == "true" ]]; then
  if [[ "$unavail_count" -gt 0 || "$low_batt_count" -gt 0 || ( "$CHECK_ERRORS" == "true" && "$error_count" -gt 0 ) ]]; then
    exit 1
  fi
fi
