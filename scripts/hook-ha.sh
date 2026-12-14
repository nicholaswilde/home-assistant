#!/usr/bin/env bash
set -euo pipefail

# Workstation presence and desktop keybinding hooks via hass-cli.
# Supports toggling lights/entities, activating scenes, firing custom events,
# and reporting lock/unlock or systemd sleep/wake presence events.

if [[ -n "${HOME:-}" && -d "$HOME/.local/bin" && ":$PATH:" != *":$HOME/.local/bin:"* ]]; then
  export PATH="$HOME/.local/bin:$PATH"
fi

OPT_ENV_FILE=""
EVENT_DATA=""
DATA_SET="false"
OPT_EVENT=""
OPT_SCENE=""
CLI_TIMEOUT="${HASS_CLI_TIMEOUT:-10}"
TIMEOUT_SET="false"
DRY_RUN="false"
BEST_EFFORT="false"
COMMAND=""
ARGS=()

usage() {
  cat <<'EOF'
Usage: hook-ha.sh [options] <command> [args...]

Commands:
  toggle <entity_id...>               Toggle one or more Home Assistant entities
  on|turn-on|turn_on <entity_id...>   Turn one or more entities on
  off|turn-off|turn_off <entity_id...>
                                      Turn one or more entities off
  scene <scene>                       Activate a scene (adds scene. prefix if omitted)
  event <event_name> [json]           Fire a custom Home Assistant event
  presence <lock|unlock|sleep|wake|pre|post> [mode]
                                      Fire workstation presence event (normalizes pre->sleep, post->wake)

Options:
  -e, --env-file <path>               Env file with HASS_SERVER/HASS_TOKEN and hook config
  -d, --data <json>                   JSON payload for 'event' command
      --event <name>                  Override event name for 'presence' (default: $HA_HOOK_EVENT or workstation_presence)
      --scene <name>                  Companion scene for 'presence' (overrides HA_HOOK_<STATE>_SCENE)
      --timeout <sec>                 Override hass-cli timeout in seconds (default: $HASS_CLI_TIMEOUT or 10)
      --dry-run                       Print planned hass-cli command(s) without executing
      --best-effort                   Log runtime failures to stderr and exit 0 (safe for sleep/lock hooks)
  -h, --help                          Show this help message
EOF
}

validate_positive_int() {
  local name="$1"
  local val="$2"
  if ! [[ "$val" =~ ^[1-9][0-9]*$ ]]; then
    echo "ERROR: $name must be a positive integer (got: $val)" >&2
    exit 1
  fi
}

validate_entity_id() {
  local entity="$1"
  if ! [[ "$entity" =~ ^[a-z0-9_]+\.[a-z0-9_]+$ ]]; then
    echo "ERROR: Invalid entity_id: '$entity' (expected <domain>.<object_id>)" >&2
    exit 1
  fi
}

normalize_scene_id() {
  local raw="$1"
  local normalized="scene.${raw#scene.}"
  if ! [[ "$normalized" =~ ^scene\.[a-z0-9_]+$ ]]; then
    echo "ERROR: Invalid scene: '$raw' (expected scene.<name> or <name>)" >&2
    exit 1
  fi
  printf '%s' "$normalized"
}

validate_event_name() {
  local name="$1"
  if ! [[ "$name" =~ ^[a-z0-9_]+$ ]]; then
    echo "ERROR: Invalid event name: '$name' (expected [a-z0-9_]+)" >&2
    exit 1
  fi
}

print_dry_run() {
  printf '[dry-run]'
  for arg in "$@"; do
    printf ' %q' "$arg"
  done
  printf '\n'
}

fail_or_skip() {
  local reason="$1"
  if [[ "$BEST_EFFORT" == "true" ]]; then
    echo "WARNING: $reason" >&2
    exit 0
  fi
  echo "ERROR: $reason" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -e|--env-file)
      [[ $# -ge 2 ]] || { echo "ERROR: $1 requires a file path" >&2; usage >&2; exit 1; }
      OPT_ENV_FILE="$2"
      shift 2
      ;;
    -d|--data)
      [[ $# -ge 2 ]] || { echo "ERROR: $1 requires a JSON payload" >&2; usage >&2; exit 1; }
      EVENT_DATA="$2"
      DATA_SET="true"
      shift 2
      ;;
    --event)
      [[ $# -ge 2 ]] || { echo "ERROR: --event requires an event name" >&2; usage >&2; exit 1; }
      OPT_EVENT="$2"
      shift 2
      ;;
    --scene)
      [[ $# -ge 2 ]] || { echo "ERROR: --scene requires a scene name" >&2; usage >&2; exit 1; }
      OPT_SCENE="$2"
      shift 2
      ;;
    --timeout)
      [[ $# -ge 2 ]] || { echo "ERROR: --timeout requires a positive integer" >&2; usage >&2; exit 1; }
      validate_positive_int "--timeout" "$2"
      CLI_TIMEOUT="$2"
      TIMEOUT_SET="true"
      shift 2
      ;;
    --dry-run)
      DRY_RUN="true"
      shift
      ;;
    --best-effort)
      BEST_EFFORT="true"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      while [[ $# -gt 0 ]]; do
        if [[ -z "$COMMAND" ]]; then
          COMMAND="$1"
        else
          ARGS+=("$1")
        fi
        shift
      done
      ;;
    -*)
      echo "ERROR: Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
    *)
      if [[ -z "$COMMAND" ]]; then
        COMMAND="$1"
      else
        ARGS+=("$1")
      fi
      shift
      ;;
  esac
done

if [[ -z "$COMMAND" ]]; then
  echo "ERROR: Missing command" >&2
  usage >&2
  exit 1
fi

case "$COMMAND" in
  toggle|on|turn-on|turn_on|off|turn-off|turn_off|scene|event|presence) ;;
  *)
    echo "ERROR: Unknown command: $COMMAND" >&2
    usage >&2
    exit 1
    ;;
esac

if [[ "$DATA_SET" == "true" && "$COMMAND" != "event" ]]; then
  echo "ERROR: -d/--data is only valid with the 'event' command" >&2
  exit 1
fi

if [[ -n "$OPT_EVENT" && "$COMMAND" != "presence" ]]; then
  echo "ERROR: --event is only valid with the 'presence' command" >&2
  exit 1
fi

if [[ -n "$OPT_SCENE" && "$COMMAND" != "presence" ]]; then
  echo "ERROR: --scene is only valid with the 'presence' command" >&2
  exit 1
fi

# Validate command-specific CLI arguments before credential loading so syntax
# errors always fail with exit 1 even under --best-effort.
PRESENCE_STATE=""
PRESENCE_MODE=""
SCENE_ENTITY=""
EVENT_NAME=""

case "$COMMAND" in
  toggle|on|turn-on|turn_on|off|turn-off|turn_off)
    if [[ ${#ARGS[@]} -lt 1 ]]; then
      echo "ERROR: '$COMMAND' requires at least one entity_id" >&2
      usage >&2
      exit 1
    fi
    for entity in "${ARGS[@]}"; do
      validate_entity_id "$entity"
    done
    ;;
  scene)
    if [[ ${#ARGS[@]} -ne 1 ]]; then
      echo "ERROR: 'scene' requires exactly one scene name or entity_id" >&2
      usage >&2
      exit 1
    fi
    SCENE_ENTITY=$(normalize_scene_id "${ARGS[0]}")
    ;;
  event)
    if [[ ${#ARGS[@]} -lt 1 || ${#ARGS[@]} -gt 2 ]]; then
      echo "ERROR: 'event' requires <event_name> and optional [json]" >&2
      usage >&2
      exit 1
    fi
    EVENT_NAME="${ARGS[0]}"
    validate_event_name "$EVENT_NAME"
    if [[ ${#ARGS[@]} -eq 2 ]]; then
      if [[ "$DATA_SET" == "true" ]]; then
        echo "ERROR: Cannot combine -d/--data with positional JSON argument" >&2
        exit 1
      fi
      EVENT_DATA="${ARGS[1]}"
      DATA_SET="true"
    fi
    if [[ "$DATA_SET" == "true" ]]; then
      if [[ -z "$EVENT_DATA" ]]; then
        echo "ERROR: JSON payload for 'event' cannot be empty" >&2
        exit 1
      fi
      if command -v jq >/dev/null 2>&1; then
        if ! printf '%s' "$EVENT_DATA" | jq -e . >/dev/null 2>&1; then
          echo "ERROR: Invalid JSON payload for 'event'" >&2
          exit 1
        fi
      fi
    fi
    ;;
  presence)
    if [[ ${#ARGS[@]} -lt 1 || ${#ARGS[@]} -gt 2 ]]; then
      echo "ERROR: 'presence' requires <lock|unlock|sleep|wake|pre|post> and optional [mode]" >&2
      usage >&2
      exit 1
    fi
    case "${ARGS[0]}" in
      lock|unlock|sleep|wake) PRESENCE_STATE="${ARGS[0]}" ;;
      pre) PRESENCE_STATE="sleep" ;;
      post) PRESENCE_STATE="wake" ;;
      *)
        echo "ERROR: Invalid presence state: '${ARGS[0]}' (expected lock, unlock, sleep, wake, pre, or post)" >&2
        exit 1
        ;;
    esac
    if [[ ${#ARGS[@]} -eq 2 ]]; then
      PRESENCE_MODE="${ARGS[1]}"
    fi
    if [[ -n "$OPT_EVENT" ]]; then
      validate_event_name "$OPT_EVENT"
    fi
    if [[ -n "$OPT_SCENE" ]]; then
      SCENE_ENTITY=$(normalize_scene_id "$OPT_SCENE")
    fi
    ;;
esac

is_allowed_env_key() {
  case "$1" in
    HASS_SERVER|HASS_TOKEN|HASS_CLI_TIMEOUT|HA_HOOK_EVENT|HA_HOOK_HOST|HA_HOOK_LOCK_SCENE|HA_HOOK_UNLOCK_SCENE|HA_HOOK_SLEEP_SCENE|HA_HOOK_WAKE_SCENE|HA_PASS_SERVER|HA_PASS_TOKEN)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

load_env_file() {
  local file="$1"
  local perm line key val

  perm=$(stat -c '%a' "$file" 2>/dev/null || true)
  if [[ "$perm" =~ ^[0-7]+$ ]] && (( (8#$perm & 077) != 0 )); then
    echo "WARNING: Env file $file has permissive mode $perm; recommend chmod 600" >&2
  fi

  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -z "$line" || "$line" == \#* ]] && continue

    if [[ "$line" == export[[:space:]]* ]]; then
      line="${line#export}"
      line="${line#"${line%%[![:space:]]*}"}"
    fi

    [[ "$line" == *=* ]] || continue
    key="${line%%=*}"
    val="${line#*=}"

    key="${key#"${key%%[![:space:]]*}"}"
    key="${key%"${key##*[![:space:]]}"}"
    val="${val#"${val%%[![:space:]]*}"}"

    if [[ ${#val} -ge 2 ]]; then
      if [[ ( "$val" == \"*\" ) || ( "$val" == \'*\' ) ]]; then
        val="${val:1:${#val}-2}"
      fi
    fi

    is_allowed_env_key "$key" || continue

    # Inherited process environment always takes precedence over env file values.
    if [[ -z "${!key:-}" ]]; then
      printf -v "$key" '%s' "$val"
      if [[ "$key" == "HASS_SERVER" || "$key" == "HASS_TOKEN" ]]; then
        export "${key?}"
      fi
    fi
  done < "$file"
}

load_pass_secret() {
  local var_name="$1"
  local entry="$2"
  local secret_val

  if ! command -v pass >/dev/null 2>&1; then
    fail_or_skip "required command 'pass' not found to load $var_name"
  fi
  if ! secret_val=$(pass show "$entry" 2>/dev/null | head -n 1) || [[ -z "$secret_val" ]]; then
    fail_or_skip "failed to load $var_name from pass entry '$entry'"
  fi
  printf -v "$var_name" '%s' "$secret_val"
  export "${var_name?}"
}

load_credentials() {
  local env_file=""
  local explicit_env="false"

  if [[ -n "$OPT_ENV_FILE" ]]; then
    env_file="$OPT_ENV_FILE"
    explicit_env="true"
  elif [[ -n "${HA_ENV_FILE:-}" ]]; then
    env_file="$HA_ENV_FILE"
    explicit_env="true"
  elif [[ -n "${HOME:-}" ]]; then
    env_file="${XDG_CONFIG_HOME:-$HOME/.config}/hass-cli/env"
  else
    env_file="/etc/hass-cli/env"
  fi

  if [[ "$explicit_env" == "true" ]]; then
    if [[ ! -f "$env_file" || ! -r "$env_file" ]]; then
      fail_or_skip "env file not found or unreadable: $env_file"
    fi
    load_env_file "$env_file"
  elif [[ -f "$env_file" && -r "$env_file" ]]; then
    load_env_file "$env_file"
  fi

  if [[ "$DRY_RUN" != "true" ]]; then
    if [[ -z "${HASS_SERVER:-}" && -n "${HA_PASS_SERVER:-}" ]]; then
      load_pass_secret "HASS_SERVER" "$HA_PASS_SERVER"
    fi
    if [[ -z "${HASS_TOKEN:-}" && -n "${HA_PASS_TOKEN:-}" ]]; then
      load_pass_secret "HASS_TOKEN" "$HA_PASS_TOKEN"
    fi
  fi
}

load_credentials

if [[ "$TIMEOUT_SET" != "true" ]]; then
  CLI_TIMEOUT="${HASS_CLI_TIMEOUT:-10}"
fi
validate_positive_int "HASS_CLI_TIMEOUT" "$CLI_TIMEOUT"

run_cmd() {
  if [[ "$DRY_RUN" == "true" ]]; then
    print_dry_run "$@"
    return 0
  fi
  if ! command -v hass-cli >/dev/null 2>&1; then
    fail_or_skip "required command 'hass-cli' not found"
  fi
  if [[ -z "${HASS_SERVER:-}" || -z "${HASS_TOKEN:-}" ]]; then
    fail_or_skip "HASS_SERVER and HASS_TOKEN must be set (export them, configure an env file, or set HA_PASS_SERVER/HA_PASS_TOKEN)"
  fi
  if ! "$@"; then
    fail_or_skip "hass-cli command failed: $1 ${2:-}"
  fi
}

json_escape_fallback() {
  local v="$1"
  v="${v//\\/}"
  v="${v//\"/}"
  v="${v//$'\n'/}"
  v="${v//$'\r'/}"
  v="${v//$'\t'/}"
  printf '%s' "$v"
}

build_presence_payload() {
  local host_name="$1"
  local state_name="$2"
  local user_name="$3"
  local mode_name="$4"

  if command -v jq >/dev/null 2>&1; then
    jq -nc \
      --arg host "$host_name" \
      --arg state "$state_name" \
      --arg user "$user_name" \
      --arg mode "$mode_name" \
      'if $mode != "" then {host: $host, state: $state, user: $user, mode: $mode} else {host: $host, state: $state, user: $user} end'
  else
    local h s u m
    h=$(json_escape_fallback "$host_name")
    s=$(json_escape_fallback "$state_name")
    u=$(json_escape_fallback "$user_name")
    if [[ -n "$mode_name" ]]; then
      m=$(json_escape_fallback "$mode_name")
      printf '{"host":"%s","state":"%s","user":"%s","mode":"%s"}' "$h" "$s" "$u" "$m"
    else
      printf '{"host":"%s","state":"%s","user":"%s"}' "$h" "$s" "$u"
    fi
  fi
}

case "$COMMAND" in
  toggle)
    run_cmd hass-cli --timeout "$CLI_TIMEOUT" state toggle "${ARGS[@]}"
    ;;
  on|turn-on|turn_on)
    run_cmd hass-cli --timeout "$CLI_TIMEOUT" state turn_on "${ARGS[@]}"
    ;;
  off|turn-off|turn_off)
    run_cmd hass-cli --timeout "$CLI_TIMEOUT" state turn_off "${ARGS[@]}"
    ;;
  scene)
    run_cmd hass-cli --timeout "$CLI_TIMEOUT" state turn_on "$SCENE_ENTITY"
    ;;
  event)
    if [[ "$DATA_SET" == "true" ]]; then
      run_cmd hass-cli --timeout "$CLI_TIMEOUT" event fire "$EVENT_NAME" --json "$EVENT_DATA"
    else
      run_cmd hass-cli --timeout "$CLI_TIMEOUT" event fire "$EVENT_NAME"
    fi
    ;;
  presence)
    event_name="${OPT_EVENT:-${HA_HOOK_EVENT:-workstation_presence}}"
    validate_event_name "$event_name"

    host_name="${HA_HOOK_HOST:-$(hostname -s 2>/dev/null || uname -n 2>/dev/null || echo unknown)}"
    user_name="${USER:-$(id -un 2>/dev/null || echo unknown)}"
    payload=$(build_presence_payload "$host_name" "$PRESENCE_STATE" "$user_name" "$PRESENCE_MODE")

    run_cmd hass-cli --timeout "$CLI_TIMEOUT" event fire "$event_name" --json "$payload"

    if [[ -z "$SCENE_ENTITY" ]]; then
      env_scene=""
      case "$PRESENCE_STATE" in
        lock) env_scene="${HA_HOOK_LOCK_SCENE:-}" ;;
        unlock) env_scene="${HA_HOOK_UNLOCK_SCENE:-}" ;;
        sleep) env_scene="${HA_HOOK_SLEEP_SCENE:-}" ;;
        wake) env_scene="${HA_HOOK_WAKE_SCENE:-}" ;;
      esac
      if [[ -n "$env_scene" ]]; then
        SCENE_ENTITY=$(normalize_scene_id "$env_scene")
      fi
    fi

    if [[ -n "$SCENE_ENTITY" ]]; then
      run_cmd hass-cli --timeout "$CLI_TIMEOUT" state turn_on "$SCENE_ENTITY"
    fi
    ;;
esac
