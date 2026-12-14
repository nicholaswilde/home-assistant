#!/usr/bin/env bash
set -euo pipefail

# Live debugging and Jinja2 template testing helpers via hass-cli.

if [[ -d "$HOME/.local/bin" && ":$PATH:" != *":$HOME/.local/bin:"* ]]; then
  export PATH="$HOME/.local/bin:$PATH"
fi

CLI_TIMEOUT="${HASS_CLI_TIMEOUT:-30}"
OUTPUT_FORMAT=""
DRY_RUN="false"
TEMPLATE_FILE=""
ALL_EVENTS="false"
COMMAND=""
ARGS=()

usage() {
  cat <<'EOF'
Usage: debug-ha.sh [options] <command> [args...]

Commands:
  events [event_type|all]       Stream live Home Assistant events (default: state_changed)
  template [expr|-f FILE|-]     Render a Jinja2 template against live Home Assistant state
  trigger <automation>          Trigger a Home Assistant automation (adds automation. prefix if omitted)
  integrations [filter]         List Home Assistant integrations (optional domain/title regex)

Options:
  -o, --output <fmt>            Output format: json, yaml, table, auto, ndjson
  -f, --file <path>             Template file path (for 'template' command)
      --all                     Subscribe to all events (for 'events' command)
      --dry-run                 Print planned hass-cli command without executing
  -h, --help                    Show this help message

Notes:
  When calling via Task (task ha:template), pass Jinja via stdin or -f <file>
  because go-task interprets '{{ ... }}' in CLI arguments:
    echo "{{ states('sensor.lights_on') }}" | task ha:template
    task ha:template -- -f /tmp/test.j2
EOF
}

validate_output_format() {
  case "$1" in
    json|yaml|table|auto|ndjson) return 0 ;;
    *)
      echo "ERROR: Invalid output format: $1 (expected: json, yaml, table, auto, ndjson)" >&2
      return 1
      ;;
  esac
}

print_dry_run() {
  printf '[dry-run]'
  for arg in "$@"; do
    printf ' %q' "$arg"
  done
  printf '\n'
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -o|--output)
      [[ $# -ge 2 ]] || { echo "ERROR: $1 requires a value" >&2; usage >&2; exit 1; }
      validate_output_format "$2"
      OUTPUT_FORMAT="$2"
      shift 2
      ;;
    -f|--file)
      [[ $# -ge 2 ]] || { echo "ERROR: $1 requires a file path" >&2; usage >&2; exit 1; }
      TEMPLATE_FILE="$2"
      shift 2
      ;;
    --all)
      ALL_EVENTS="true"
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
      if [[ "$1" == "-" && -n "$COMMAND" ]]; then
        ARGS+=("$1")
        shift
      else
        echo "ERROR: Unknown option: $1" >&2
        usage >&2
        exit 1
      fi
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
  events|template|trigger|integrations) ;;
  *)
    echo "ERROR: Unknown command: $COMMAND" >&2
    usage >&2
    exit 1
    ;;
esac

if [[ -n "$TEMPLATE_FILE" && "$COMMAND" != "template" ]]; then
  echo "ERROR: -f/--file is only valid with the 'template' command" >&2
  exit 1
fi

if [[ "$ALL_EVENTS" == "true" && "$COMMAND" != "events" ]]; then
  echo "ERROR: --all is only valid with the 'events' command" >&2
  exit 1
fi

HASS_ARGS=(--timeout "$CLI_TIMEOUT")
if [[ -n "$OUTPUT_FORMAT" ]]; then
  HASS_ARGS+=(-o "$OUTPUT_FORMAT")
fi

require_live_env() {
  if ! command -v hass-cli >/dev/null 2>&1; then
    echo "ERROR: Required command not found: hass-cli" >&2
    exit 1
  fi
  if [[ -z "${HASS_SERVER:-}" || -z "${HASS_TOKEN:-}" ]]; then
    echo "ERROR: HASS_SERVER and HASS_TOKEN must be set and non-empty" >&2
    exit 1
  fi
}

run_cmd() {
  if [[ "$DRY_RUN" == "true" ]]; then
    print_dry_run "$@"
    return 0
  fi
  require_live_env
  "$@"
}

case "$COMMAND" in
  events)
    event_type="state_changed"
    if [[ "$ALL_EVENTS" == "true" ]]; then
      if [[ ${#ARGS[@]} -gt 0 ]]; then
        echo "ERROR: 'events --all' does not take an event_type argument" >&2
        exit 1
      fi
      event_type=""
    elif [[ ${#ARGS[@]} -eq 1 ]]; then
      if [[ "${ARGS[0]}" == "all" ]]; then
        event_type=""
      else
        event_type="${ARGS[0]}"
      fi
    elif [[ ${#ARGS[@]} -gt 1 ]]; then
      echo "ERROR: 'events' accepts at most one argument" >&2
      exit 1
    fi

    if [[ -n "$event_type" ]]; then
      run_cmd hass-cli "${HASS_ARGS[@]}" event watch "$event_type"
    else
      run_cmd hass-cli "${HASS_ARGS[@]}" event watch
    fi
    ;;

  template)
    if [[ -n "$TEMPLATE_FILE" ]]; then
      if [[ ${#ARGS[@]} -gt 0 ]]; then
        echo "ERROR: Cannot combine -f/--file with positional arguments" >&2
        exit 1
      fi
      if [[ ! -f "$TEMPLATE_FILE" || ! -r "$TEMPLATE_FILE" ]]; then
        echo "ERROR: Template file not found or unreadable: $TEMPLATE_FILE" >&2
        exit 1
      fi
      run_cmd hass-cli "${HASS_ARGS[@]}" template "$TEMPLATE_FILE"
    elif [[ ${#ARGS[@]} -eq 0 ]]; then
      if [[ ! -t 0 ]]; then
        run_cmd hass-cli "${HASS_ARGS[@]}" template -
      else
        echo "ERROR: 'template' requires an expression, -f <file>, or stdin" >&2
        usage >&2
        exit 1
      fi
    elif [[ ${#ARGS[@]} -eq 1 ]]; then
      tpl_arg="${ARGS[0]}"
      if [[ "$tpl_arg" == "-" ]]; then
        run_cmd hass-cli "${HASS_ARGS[@]}" template -
      elif [[ -f "$tpl_arg" ]]; then
        if [[ ! -r "$tpl_arg" ]]; then
          echo "ERROR: Template file is unreadable: $tpl_arg" >&2
          exit 1
        fi
        run_cmd hass-cli "${HASS_ARGS[@]}" template "$tpl_arg"
      else
        if [[ "$DRY_RUN" == "true" ]]; then
          printf '[dry-run] printf '\''%%s\\n'\'' %q |' "$tpl_arg"
          for arg in hass-cli "${HASS_ARGS[@]}" template -; do
            printf ' %q' "$arg"
          done
          printf '\n'
        else
          require_live_env
          printf '%s\n' "$tpl_arg" | hass-cli "${HASS_ARGS[@]}" template -
        fi
      fi
    else
      echo "ERROR: 'template' accepts one argument (quote expressions containing spaces)" >&2
      exit 1
    fi
    ;;

  trigger)
    if [[ ${#ARGS[@]} -ne 1 ]]; then
      echo "ERROR: 'trigger' requires exactly one automation name or entity_id" >&2
      usage >&2
      exit 1
    fi
    target="${ARGS[0]}"
    if [[ "$target" == automation.* ]]; then
      entity_id="$target"
    else
      entity_id="automation.${target}"
    fi
    if [[ -z "$target" || "$entity_id" == "automation." ]]; then
      echo "ERROR: Invalid automation entity_id: '$target'" >&2
      exit 1
    fi
    run_cmd hass-cli "${HASS_ARGS[@]}" service call automation.trigger --arguments "entity_id=${entity_id}"
    ;;

  integrations)
    if [[ ${#ARGS[@]} -gt 1 ]]; then
      echo "ERROR: 'integrations' accepts at most one filter argument" >&2
      exit 1
    fi
    if [[ ${#ARGS[@]} -eq 1 ]]; then
      run_cmd hass-cli "${HASS_ARGS[@]}" integration list "${ARGS[0]}"
    else
      run_cmd hass-cli "${HASS_ARGS[@]}" integration list
    fi
    ;;
esac
