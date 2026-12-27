#!/bin/bash
set -euo pipefail

# Launch the Alfresco Control Plane either bare (default) or dockerized.
#
#   ./start.sh            ask which mode to use, then start the server
#   ./start.sh --bare     run the server directly on the host (bare)
#   ./start.sh --docker   run the server in a container (dockerized)
#
# With no mode flag the script offers an interactive choice when it has a
# terminal; non-interactive runs (piped stdin) fall back to the bare default.
#
# Both modes talk to the same Docker daemon and manage the same stack; the
# difference is only where the control-plane server itself runs.
#
# In dockerized mode the project is bind-mounted into the container at the
# SAME absolute path it has on the host (PROJECT_DIR). That is what lets the
# in-container `docker compose` CLI resolve the managed stack's relative bind
# paths (./data/..., ./installs/...) to paths the daemon recognises.

MODE=""
for arg in "$@"; do
  case "$arg" in
    --docker|-d)
      MODE="docker"
      ;;
    --bare|-b)
      MODE="bare"
      ;;
    -h|--help)
      cat <<EOF
Usage: ./start.sh [--bare|--docker]

  (no flag)  ask which mode to use (interactive terminals only;
             non-interactive runs default to bare)
  --bare    run the control-plane server directly on the host
  --docker  run the control-plane server in a container

Both modes manage the same Docker packages and stack. In dockerized mode the
project is bind-mounted at the same absolute path inside the container.
EOF
      exit 0
      ;;
    *)
      echo "ERROR: unknown option '$arg' (try --help)" >&2
      exit 1
      ;;
  esac
done

if [ ! -f mgr/server.py ]; then
  echo "ERROR: Run this from the project root (where mgr/server.py lives)" >&2
  exit 1
fi

# No explicit mode flag: offer an interactive choice when there's a terminal.
if [ -z "$MODE" ] && [ -t 0 ]; then
  echo ""
  echo "How do you want to run the Alfresco Control Plane?"
  echo "  1) bare   — server runs directly on the host (python3 mgr/server.py)"
  echo "  2) docker — server runs in a container (docker-compose.control-plane.yaml)"
  echo ""
  while true; do
    read -r -p "Choose a mode [1/2] (default: 1): " choice || choice=""
    choice=$(printf '%s' "$choice" | tr '[:upper:]' '[:lower:]')
    case "$choice" in
      ""|1|b|bare) MODE="bare"; break ;;
      2|d|docker) MODE="docker"; break ;;
      *) echo "Invalid choice: '$choice' — enter 1 (bare) or 2 (docker)." >&2 ;;
    esac
  done
fi

# Non-interactive fallback: keep the previous default (bare).
MODE="${MODE:-bare}"

# Absolute path of the project root, used to mirror the project into the
# container at the same path the Docker daemon sees on the host.
PROJECT_DIR="$(pwd)"
export PROJECT_DIR

if [ "$MODE" = "docker" ]; then
  COMPOSE_FILE="docker-compose.control-plane.yaml"

  if ! docker info >/dev/null 2>&1; then
    echo "ERROR: Docker is not running. Start Docker Desktop and try again." >&2
    exit 1
  fi

  echo "Starting Alfresco Control Plane (dockerized)..."
  docker compose -f "$COMPOSE_FILE" up -d --build
else
  echo "Starting Alfresco Control Plane (bare)..."

  # Install Python dependencies (see mgr/requirements.txt) before launching.
  REQ_FILE="mgr/requirements.txt"
  if [ -f "$REQ_FILE" ]; then
    if command -v pip3 >/dev/null 2>&1; then
      PIP_CMD=pip3
    elif command -v pip >/dev/null 2>&1; then
      PIP_CMD=pip
    else
      PIP_CMD=""
    fi
    if [ -n "$PIP_CMD" ]; then
      echo "Installing Python dependencies ($PIP_CMD install -r $REQ_FILE)..."
      "$PIP_CMD" install -r "$REQ_FILE"
    else
      echo "WARNING: pip/pip3 not found — skipping dependency install." >&2
    fi
  fi

  python3 mgr/server.py &
  SERVER_PID=$!
fi

# Wait for the server to become ready (both modes serve on :9700).
echo -n "Waiting for server"
for i in $(seq 1 30); do
  if curl -sf http://localhost:9700 >/dev/null 2>&1; then
    echo " ready."
    echo "Control Plane: http://localhost:9700"
    open http://localhost:9700
    break
  fi
  echo -n "."
  sleep 1
done

if [ "$MODE" = "bare" ]; then
  # Bare mode: the server is a child of this script; block on it so Ctrl+C
  # and the lifecycle stay tied to the terminal.
  wait "$SERVER_PID"
else
  # Dockerized mode: the container is managed by the Docker daemon, so it keeps
  # running after this script exits. Show a hint on how to interact with it.
  cat <<EOF

Control Plane is running in a container (project: ${PROJECT_DIR}).
  Logs:      docker compose -f docker-compose.control-plane.yaml logs -f
  Stop:      docker compose -f docker-compose.control-plane.yaml down
  Restart:   docker compose -f docker-compose.control-plane.yaml restart

EOF
fi
