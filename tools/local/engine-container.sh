#!/usr/bin/env bash
# Copyright (c) 2026 Cloudflare, Inc.
# Licensed under the Apache 2.0 license found in the LICENSE file or at:
# https://opensource.org/licenses/Apache-2.0

# Run the prebuilt Kitesurf engine in a container, with Docker or with the WSL container CLI.
#
#   bash tools/local/engine-container.sh start|stop|status|image
#
# KITESURF_RUNTIME picks the backend: docker (default) or wslc. The container is bound to
# 127.0.0.1 only, because the engine has no authentication and workerd is not a hardened sandbox.
set -uo pipefail

RUNTIME=${KITESURF_RUNTIME:-docker}

case "$RUNTIME" in
  docker)
    CLI=docker
    DEFAULT_PORT=8799
    DEFAULT_NAME=kitesurf
    RESTART_ARGS=(--restart unless-stopped)
    HOST_ARGS=(--add-host=host.docker.internal:host-gateway)
    ;;
  wslc)
    # wslc ships with WSL 3.x and is reachable from inside the distro through interop. It accepts
    # only the no and always restart policies, and it has no --add-host.
    CLI=wslc.exe
    DEFAULT_PORT=8798
    DEFAULT_NAME=kitesurf-wslc
    RESTART_ARGS=(--restart always)
    HOST_ARGS=()
    ;;
  *)
    echo "KITESURF_RUNTIME must be docker or wslc, not $RUNTIME" >&2
    exit 2
    ;;
esac

command -v "$CLI" >/dev/null 2>&1 || {
  echo "the $RUNTIME container runtime is not installed: $CLI" >&2
  exit 2
}

PORT=${KITESURF_CONTAINER_PORT:-${KITESURF_DOCKER_PORT:-$DEFAULT_PORT}}
NAME=${KITESURF_CONTAINER_NAME:-${KITESURF_DOCKER_NAME:-$DEFAULT_NAME}}
# The locally built image carries the patch for the bundled DevTools frontend (see
# README.local-setup.md). Prefer it when it exists, so this task does not quietly serve the
# unpatched upstream bundle; fall back to upstream on a machine that never built it.
PATCHED_IMAGE=${KITESURF_PATCHED_IMAGE:-kitesurf-engine:devtools-ruleids}
UPSTREAM_IMAGE=${KITESURF_UPSTREAM_IMAGE:-ghcr.io/cloudflare/kitesurf:latest}
ACTION=${1:-status}

resolve_image() {
  if [ -n "${KITESURF_IMAGE:-}" ]; then
    echo "$KITESURF_IMAGE"
  elif "$CLI" inspect "$PATCHED_IMAGE" >/dev/null 2>&1; then
    echo "$PATCHED_IMAGE"
  elif [ "$RUNTIME" = wslc ] && command -v docker >/dev/null 2>&1 && docker inspect "$PATCHED_IMAGE" >/dev/null 2>&1; then
    echo "$PATCHED_IMAGE"
  else
    echo "$UPSTREAM_IMAGE"
  fi
}

container_running() {
  if [ "$RUNTIME" = docker ]; then
    docker ps --format "{{.Names}}" | grep -qx "$NAME"
  else
    "$CLI" list --format json 2>/dev/null | grep -F "\"Names\":\"$NAME\"" >/dev/null 2>&1
  fi
}

container_exists() {
  if [ "$RUNTIME" = docker ]; then
    docker ps -a --format "{{.Names}}" | grep -qx "$NAME"
  else
    "$CLI" list -a --format json 2>/dev/null | grep -F "\"Names\":\"$NAME\"" >/dev/null 2>&1
  fi
}

remove_container() {
  if [ "$RUNTIME" = docker ]; then
    docker rm -f "$NAME" >/dev/null 2>&1 || true
  else
    "$CLI" remove -f "$NAME" >/dev/null 2>&1 || true
  fi
}

# wslc keeps its own image store, so a tag that exists for Docker has to be imported once. Reuse
# the local Docker copy when there is one: it is the patched tag and needs no registry access.
ensure_image() {
  "$CLI" inspect "$IMAGE" >/dev/null 2>&1 && return 0
  if [ "$RUNTIME" = wslc ] && command -v docker >/dev/null 2>&1 && docker inspect "$IMAGE" >/dev/null 2>&1; then
    local stage tar win
    stage=${KITESURF_STAGE_DIR:-}
    if [ -z "$stage" ] && [ -d "/mnt/c/Users/${USER}/AppData/Local/Temp" ]; then
      stage="/mnt/c/Users/${USER}/AppData/Local/Temp"
    fi
    [ -n "$stage" ] || stage=${TMPDIR:-/tmp}
    tar="$stage/kitesurf-image-$$.tar"
    echo "importing $IMAGE into wslc from the local Docker copy"
    if docker save "$IMAGE" -o "$tar" >/dev/null 2>&1; then
      win=$(wslpath -w "$tar" 2>/dev/null || true)
      if [ -n "$win" ]; then "$CLI" load -i "$win" >/dev/null 2>&1 || true; fi
    fi
    rm -f "$tar"
  fi
  "$CLI" inspect "$IMAGE" >/dev/null 2>&1 || "$CLI" pull "$IMAGE" >/dev/null 2>&1 || true
}

IMAGE=$(resolve_image)

case "$ACTION" in
  start)
    if container_running; then
      echo "already running: $NAME ($RUNTIME)"
    else
      remove_container
      ensure_image
      "$CLI" run -d --name "$NAME" "${RESTART_ARGS[@]}" "${HOST_ARGS[@]}" \
        -p 127.0.0.1:$PORT:8787 \
        -e KITESURF_NATIVE_EVAL=1 \
        "$IMAGE" >/dev/null
      echo "started $NAME from $IMAGE ($RUNTIME)"
    fi
    for _ in $(seq 1 60); do
      if curl -fsS -m 2 "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; then
        echo "engine healthy on http://127.0.0.1:$PORT"
        echo "  runtime      : $RUNTIME"
        echo "  image        : $IMAGE"
        echo "  landing page : http://127.0.0.1:$PORT/"
        echo "  CDP endpoint : ws://127.0.0.1:$PORT/devtools/browser"
        exit 0
      fi
      sleep 1
    done
    echo "engine did not become healthy" >&2
    "$CLI" logs --tail 20 "$NAME" >&2
    exit 1
    ;;
  stop)
    if container_exists; then
      remove_container
      echo "stopped $NAME ($RUNTIME)"
    else
      echo "no container named $NAME for $RUNTIME"
    fi
    ;;
  status)
    curl -fsS -m 5 "http://127.0.0.1:$PORT/health" && echo
    curl -fsS -m 5 "http://127.0.0.1:$PORT/json/version" && echo
    ;;
  image)
    echo "$IMAGE"
    ;;
  *)
    echo "usage: $0 start|stop|status|image" >&2
    exit 2
    ;;
esac
