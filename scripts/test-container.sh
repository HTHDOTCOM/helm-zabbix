#!/usr/bin/env bash
# Build and manage the Helm chart test container (Dockerfile.test) with the host
# Docker daemon mounted, so kind can run its node containers as siblings.
#
# Usage:
#   ./scripts/test-container.sh                 # start (or reuse) the persistent
#                                               # container and attach a shell
#   ./scripts/test-container.sh make lint       # run one command in the container
#   ./scripts/test-container.sh --stop          # stop and remove the container
#   ./scripts/test-container.sh --logs          # show container logs
#
# The container stays alive between runs (sleep infinity), so a kind cluster
# created inside it and the TCP forwarder to its API server persist across
# `docker exec` sessions. Environment:
#   TEST_CONTAINER_NAME      container name (default: helm-zabbix-test)
#   TEST_CONTAINER_USER      run as uid:gid instead of root (Linux hosts with a
#                            root:docker socket; pair with GROUP_ADD below)
#   TEST_CONTAINER_GROUP_ADD extra group id to add (e.g. the docker gid)
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE_NAME="${IMAGE_NAME:-helm-zabbix-test}"
CONTAINER_NAME="${TEST_CONTAINER_NAME:-helm-zabbix-test}"

# Locate the host Docker socket: $DOCKER_HOST first, then the common paths.
# Docker Desktop on macOS uses ~/.docker/run/docker.sock, not /var/run/docker.sock.
find_docker_socket() {
  if [ -n "${DOCKER_HOST:-}" ] && [ "${DOCKER_HOST#unix://}" != "$DOCKER_HOST" ]; then
    local s="${DOCKER_HOST#unix://}"
    [ -S "$s" ] && { echo "$s"; return; }
  fi
  for s in /var/run/docker.sock "$HOME/.docker/run/docker.sock" "$HOME/.colima/default/docker.sock"; do
    [ -S "$s" ] && { echo "$s"; return; }
  done
  echo "ERROR: no Docker socket found (is Docker running?)" >&2
  return 1
}
SOCKET="$(find_docker_socket)"

case "${1:-}" in
  --stop)
    docker rm -f "$CONTAINER_NAME" 2>/dev/null || true
    echo "Container '$CONTAINER_NAME' removed."
    exit 0
    ;;
  --logs)
    docker logs -f "$CONTAINER_NAME"
    exit 0
    ;;
esac

docker build -f "$REPO_ROOT/Dockerfile.test" -t "$IMAGE_NAME" "$REPO_ROOT"

# Docker socket access: on Docker Desktop for macOS the socket is re-owned as
# root:root inside the VM, so a non-root container user cannot use it. Run as
# root by default; override with TEST_CONTAINER_USER / TEST_CONTAINER_GROUP_ADD.
USER_ARGS=()
if [ -n "${TEST_CONTAINER_USER:-}" ]; then
  USER_ARGS=(--user "$TEST_CONTAINER_USER")
  [ -n "${TEST_CONTAINER_GROUP_ADD:-}" ] && USER_ARGS+=(--group-add "$TEST_CONTAINER_GROUP_ADD")
fi

# Start the persistent container if it does not exist or is not running.
if ! docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null | grep -q true; then
  docker rm -f "$CONTAINER_NAME" 2>/dev/null || true
  docker run -d \
    --name "$CONTAINER_NAME" \
    -v "$REPO_ROOT:/workspace" \
    -v "$SOCKET:/var/run/docker.sock" \
    -e DOCKER_HOST=unix:///var/run/docker.sock \
    ${USER_ARGS[@]+"${USER_ARGS[@]}"} \
    --add-host host.docker.internal:host-gateway \
    "$IMAGE_NAME" sleep infinity >/dev/null
  echo "Started container '$CONTAINER_NAME'."
fi

# Helper run inside the container before each command: export the kind kubeconfig
# and start a TCP forwarder for the API server. kind publishes the API on
# 127.0.0.1:<port> of the docker host; from inside a container that address is
# unreachable, and the API certificate is only valid for "localhost", so rewrite
# the kubeconfig to https://localhost:<port> and forward the port to
# host.docker.internal with socat.
setup_kube() {
  local kind_cluster="${KIND_CLUSTER_NAME:-helm-zabbix}"
  kind export kubeconfig --name "$kind_cluster" >/dev/null 2>&1 || true
  local cfg="$HOME/.kube/config"
  [ -f "$cfg" ] || return 0
  grep -q "https://127.0.0.1:" "$cfg" || return 0
  local port
  port="$(grep -oE 'https://127.0.0.1:[0-9]+' "$cfg" | head -1 | grep -oE '[0-9]+$')"
  [ -n "$port" ] || return 0
  # Only (re)start the forwarder if it is not already listening.
  # setsid + </dev/null keeps socat alive after the exec session ends;
  # "fork" (not "fork,fork") is required — fork,fork breaks the TLS handshake.
  if ! curl -sk --max-time 2 "https://localhost:$port/readyz" 2>/dev/null | grep -q ok; then
    pkill -f "socat TCP-LISTEN:$port" 2>/dev/null || true
    sleep 1
    sed -i "s|https://127.0.0.1:$port|https://localhost:$port|g" "$cfg"
    setsid socat TCP-LISTEN:"$port",reuseaddr,fork TCP:host.docker.internal:"$port" \
      </dev/null >/dev/null 2>&1 &
    disown || true
    sleep 1
  fi
}

# Run a command (or an interactive shell) inside the persistent container.
# Only allocate a TTY when stdin is a terminal (so the script also works in CI/pipes).
TTY_FLAG=()
if [ -t 0 ]; then TTY_FLAG=(-it); fi

if [ "$#" -gt 0 ]; then
  exec docker exec ${TTY_FLAG[@]+"${TTY_FLAG[@]}"} "$CONTAINER_NAME" bash -c "
    $(declare -f setup_kube)
    setup_kube
    exec \"\$@\"
  " -- "$@"
else
  exec docker exec ${TTY_FLAG[@]+"${TTY_FLAG[@]}"} "$CONTAINER_NAME" bash
fi