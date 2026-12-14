#!/usr/bin/env bash
set -euo pipefail

# Validate Home Assistant config and reload YAML-reloadable domains via hass-cli.

if [[ -d "$HOME/.local/bin" && ":$PATH:" != *":$HOME/.local/bin:"* ]]; then
  export PATH="$HOME/.local/bin:$PATH"
fi

CHECK_ONLY="false"
SKIP_CHECK="false"
DRY_RUN="false"
CLI_TIMEOUT="${HASS_CLI_TIMEOUT:-30}"
DOMAINS=()

usage() {
  cat <<'EOF'
Usage: reload-ha.sh [options] [domain...]

Domains (default: all):
  all         homeassistant.reload_all
  automation  automation.reload
  script      script.reload
  scene       scene.reload
  template    template.reload
  frontend    frontend.reload_themes

Options:
  --check-only   Validate Home Assistant config and exit without reloading
  --skip-check   Skip config validation before reloading
  --dry-run      Validate config (unless --skip-check) and print planned reloads
  -h, --help     Show this help message
EOF
}

map_domain_service() {
  case "$1" in
    all) echo "homeassistant.reload_all" ;;
    automation) echo "automation.reload" ;;
    script) echo "script.reload" ;;
    scene) echo "scene.reload" ;;
    template) echo "template.reload" ;;
    frontend) echo "frontend.reload_themes" ;;
    *) return 1 ;;
  esac
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check-only)
      CHECK_ONLY="true"
      shift
      ;;
    --skip-check)
      SKIP_CHECK="true"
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
        DOMAINS+=("$1")
        shift
      done
      ;;
    -*)
      echo "ERROR: Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
    *)
      DOMAINS+=("$1")
      shift
      ;;
  esac
done

if [[ ${#DOMAINS[@]} -eq 0 ]]; then
  DOMAINS=("all")
fi

for domain in "${DOMAINS[@]}"; do
  if ! map_domain_service "$domain" >/dev/null; then
    echo "ERROR: Unknown domain: $domain (expected: all, automation, script, scene, template, frontend)" >&2
    usage >&2
    exit 1
  fi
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

if [[ "$SKIP_CHECK" != "true" ]]; then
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
fi

if [[ "$CHECK_ONLY" == "true" ]]; then
  exit 0
fi

failed=0
for domain in "${DOMAINS[@]}"; do
  svc=$(map_domain_service "$domain")
  if [[ "$DRY_RUN" == "true" ]]; then
    echo "[dry-run] hass-cli --timeout $CLI_TIMEOUT service call $svc"
  elif hass-cli --timeout "$CLI_TIMEOUT" service call "$svc" >/dev/null; then
    echo "Reloaded $domain ($svc)."
  else
    echo "ERROR: Failed to reload $domain ($svc)." >&2
    failed=$((failed + 1))
  fi
done

if [[ "$failed" -gt 0 ]]; then
  exit 1
fi
