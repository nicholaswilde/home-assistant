#!/usr/bin/env bash
set -euo pipefail

# Safely pull latest base branch on the remote Raspberry Pi Home Assistant host,
# preserving tracked local overrides (e.g. compose.yaml network_mode, ha/configuration.yaml),
# validate Docker Compose config, and run `task update`.

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

REMOTE_HOST="${HA_REMOTE_HOST:-nicholas@192.168.1.88}"
REMOTE_DIR="${HA_REMOTE_DIR:-/home/nicholas/git/nicholaswilde/home-assistant}"
BASE_BRANCH="${HA_BASE_BRANCH:-main}"
SKIP_UPDATE="false"
RELOAD_HA="false"
RELOAD_DOMAINS=()
HEALTH_CHECK="false"
HEALTH_ERRORS="false"
NOTIFY_TARGET="${HA_NOTIFY_TARGET:-}"
NO_NOTIFY="false"
DEPLOY_STAGE="remote update"

usage() {
  cat <<'EOF'
Usage: update-remote.sh [options]

Options:
  --host <user@host>   Remote SSH target (default: nicholas@192.168.1.88 or $HA_REMOTE_HOST)
  --dir <remote_dir>   Remote repo path (default: /home/nicholas/git/nicholaswilde/home-assistant or $HA_REMOTE_DIR)
  --branch <branch>    Branch to pull on remote (default: main or $HA_BASE_BRANCH)
  --skip-update               Pull, re-apply local overrides, and validate config without running task update
  --reload                    Pull, preserve local overrides, skip container update, and reload HA YAML via reload-ha.sh
  --reload-domain <domain>    Reload specific HA domain after pull (implies --reload; repeatable: all, automation, script, scene, template, frontend)
  --health-check              Run post-deploy health audit via health-check.sh after remote update/reload
  --health-errors             Include recent /api/error_log errors in post-deploy health audit (implies --health-check)
  --notify <service>          Send success/failure notification via notify-ha.sh (overrides $HA_NOTIFY_TARGET)
  --no-notify                 Disable deploy notifications even if $HA_NOTIFY_TARGET is set
  -h, --help                  Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --host)
      [[ $# -ge 2 ]] || { echo "ERROR: --host requires a value" >&2; exit 1; }
      REMOTE_HOST="$2"
      shift 2
      ;;
    --dir)
      [[ $# -ge 2 ]] || { echo "ERROR: --dir requires a value" >&2; exit 1; }
      REMOTE_DIR="$2"
      shift 2
      ;;
    --branch)
      [[ $# -ge 2 ]] || { echo "ERROR: --branch requires a value" >&2; exit 1; }
      BASE_BRANCH="$2"
      shift 2
      ;;
    --skip-update)
      SKIP_UPDATE="true"
      shift
      ;;
    --reload)
      RELOAD_HA="true"
      SKIP_UPDATE="true"
      shift
      ;;
    --reload-domain)
      [[ $# -ge 2 ]] || { echo "ERROR: --reload-domain requires a value" >&2; exit 1; }
      case "$2" in
        all|automation|script|scene|template|frontend) ;;
        *)
          echo "ERROR: Unknown reload domain: $2 (expected: all, automation, script, scene, template, frontend)" >&2
          exit 1
          ;;
      esac
      RELOAD_HA="true"
      SKIP_UPDATE="true"
      RELOAD_DOMAINS+=("$2")
      shift 2
      ;;
    --health-check)
      HEALTH_CHECK="true"
      shift
      ;;
    --health-errors)
      HEALTH_CHECK="true"
      HEALTH_ERRORS="true"
      shift
      ;;
    --notify)
      [[ $# -ge 2 ]] || { echo "ERROR: --notify requires a value" >&2; exit 1; }
      NOTIFY_TARGET="$2"
      NO_NOTIFY="false"
      shift 2
      ;;
    --no-notify)
      NO_NOTIFY="true"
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

send_deploy_notification() {
  local rc=$?
  trap - EXIT
  if [[ "$NO_NOTIFY" == "true" || -z "$NOTIFY_TARGET" ]]; then
    exit "$rc"
  fi
  local title msg context="${HA_DEPLOY_CONTEXT:-}"
  if [[ "$rc" -eq 0 ]]; then
    title="HA Deploy Succeeded"
    if [[ "$RELOAD_HA" == "true" ]]; then
      msg="Pulled ${BASE_BRANCH} on ${REMOTE_HOST} and reloaded HA"
    elif [[ "$SKIP_UPDATE" == "true" ]]; then
      msg="Pulled ${BASE_BRANCH} on ${REMOTE_HOST} (skip-update)"
    else
      msg="Updated ${REMOTE_HOST} (${BASE_BRANCH})"
    fi
    if [[ "$HEALTH_CHECK" == "true" ]]; then
      msg="${msg}; health check passed"
    fi
  else
    title="HA Deploy Failed"
    msg="Failed on ${REMOTE_HOST} (${BASE_BRANCH}) during ${DEPLOY_STAGE} (exit ${rc})"
  fi
  if [[ -n "$context" ]]; then
    msg="${context}: ${msg}"
  fi
  "$SCRIPT_DIR/notify-ha.sh" --target "$NOTIFY_TARGET" --title "$title" --message "$msg" || true
  exit "$rc"
}
trap send_deploy_notification EXIT

if [[ "$SKIP_UPDATE" == "true" ]]; then
  DEPLOY_STAGE="remote pull"
else
  DEPLOY_STAGE="remote update"
fi

echo "Updating remote instance on $REMOTE_HOST ($REMOTE_DIR, branch: $BASE_BRANCH)..."

ssh -o BatchMode=yes -o ConnectTimeout=10 "$REMOTE_HOST" bash -s -- "$REMOTE_DIR" "$BASE_BRANCH" "$SKIP_UPDATE" <<'EOF'
set -euo pipefail

REMOTE_DIR="$1"
BASE_BRANCH="$2"
SKIP_UPDATE="$3"

cd "$REMOTE_DIR"

CURRENT_BRANCH=$(git branch --show-current)
if [[ "$CURRENT_BRANCH" != "$BASE_BRANCH" ]]; then
  echo "ERROR: Remote repo is on branch '$CURRENT_BRANCH', expected '$BASE_BRANCH'." >&2
  exit 1
fi

STASHED="false"
if ! git diff --quiet || ! git diff --staged --quiet; then
  git stash push -m "pre-update-remote-$(date +%Y%m%d-%H%M%S)"
  STASHED="true"
fi

restore_stash() {
  if [[ "$STASHED" == "true" ]]; then
    git stash pop >/dev/null 2>&1 || echo "WARNING: Failed to auto-restore stash; check 'git stash list' in $REMOTE_DIR." >&2
  fi
}
trap restore_stash ERR

git fetch origin "$BASE_BRANCH"
git pull --ff-only origin "$BASE_BRANCH"
trap - ERR

if [[ "$STASHED" == "true" ]]; then
  if ! git stash pop; then
    echo "ERROR: Conflict popping local overrides on $(hostname). Stash preserved; inspect 'git stash list' in $REMOTE_DIR." >&2
    exit 4
  fi
fi

docker compose config --quiet

if [[ "$SKIP_UPDATE" != "true" ]]; then
  task update
fi

docker ps --format "table {{.Names}}\t{{.Image}}\t{{.Status}}"
EOF

if [[ "$RELOAD_HA" == "true" ]]; then
  DEPLOY_STAGE="ha reload"
  if [[ ${#RELOAD_DOMAINS[@]} -gt 0 ]]; then
    "$SCRIPT_DIR/reload-ha.sh" "${RELOAD_DOMAINS[@]}"
  else
    "$SCRIPT_DIR/reload-ha.sh"
  fi
fi

if [[ "$HEALTH_CHECK" == "true" ]]; then
  DEPLOY_STAGE="health check"
  HEALTH_ARGS=()
  if [[ "$SKIP_UPDATE" != "true" ]]; then
    HEALTH_ARGS+=(--wait "${HA_HEALTH_WAIT:-120}")
  fi
  if [[ "$HEALTH_ERRORS" == "true" ]]; then
    HEALTH_ARGS+=(--errors)
  fi
  if [[ ${#HEALTH_ARGS[@]} -gt 0 ]]; then
    "$SCRIPT_DIR/health-check.sh" "${HEALTH_ARGS[@]}"
  else
    "$SCRIPT_DIR/health-check.sh"
  fi
fi
