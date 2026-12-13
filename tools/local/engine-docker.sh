#!/usr/bin/env bash
# Copyright (c) 2026 Cloudflare, Inc.
# Licensed under the Apache 2.0 license found in the LICENSE file or at:
# https://opensource.org/licenses/Apache-2.0

# Run the prebuilt Kitesurf engine (ghcr.io/cloudflare/kitesurf) in Docker.
#
#   bash tools/local/engine-docker.sh start|stop|status
#
# The container is bound to 127.0.0.1 only: the engine has no authentication
# and workerd is not a hardened sandbox.
set -uo pipefail

PORT=${KITESURF_DOCKER_PORT:-8799}
NAME=${KITESURF_DOCKER_NAME:-kitesurf}
IMAGE=${KITESURF_IMAGE:-ghcr.io/cloudflare/kitesurf:latest}
ACTION=${1:-status}

case "$ACTION" in
  start)
    if docker ps --format "{{.Names}}" | grep -qx "$NAME"; then
      echo "already running: $NAME"
    else
      docker rm -f "$NAME" >/dev/null 2>&1 || true
      # Best effort: a locally built tag cannot be pulled, and docker run reports a missing
      # image itself.
      docker pull "$IMAGE" >/dev/null 2>&1 || true
      docker run -d --name "$NAME" --restart unless-stopped \
        --add-host=host.docker.internal:host-gateway \
        -p 127.0.0.1:$PORT:8787 \
        -e KITESURF_NATIVE_EVAL=1 \
        "$IMAGE" >/dev/null
      echo "started $NAME"
    fi
    for _ in $(seq 1 60); do
      if curl -fsS -m 2 "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; then
        echo "engine healthy on http://127.0.0.1:$PORT"
        echo "  landing page : http://127.0.0.1:$PORT/"
        echo "  CDP endpoint : ws://127.0.0.1:$PORT/devtools/browser"
        exit 0
      fi
      sleep 1
    done
    echo "engine did not become healthy" >&2
    docker logs --tail 20 "$NAME" >&2
    exit 1
    ;;
  stop)
    if docker ps -a --format "{{.Names}}" | grep -qx "$NAME"; then
      docker rm -f "$NAME" >/dev/null
      echo "stopped $NAME"
    else
      echo "no container named $NAME"
    fi
    ;;
  status)
    curl -fsS -m 5 "http://127.0.0.1:$PORT/health" && echo
    curl -fsS -m 5 "http://127.0.0.1:$PORT/json/version" && echo
    ;;
  *)
    echo "usage: $0 start|stop|status" >&2
    exit 2
    ;;
esac
