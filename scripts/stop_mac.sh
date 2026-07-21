#!/usr/bin/env bash
set -euo pipefail

CONTAINER_NAME="finally_agents"

if podman ps -q -f name="$CONTAINER_NAME" | grep -q .; then
    echo "Stopping FinAlly..."
    podman stop "$CONTAINER_NAME" >/dev/null
    podman rm "$CONTAINER_NAME" >/dev/null
    echo "FinAlly stopped."
elif podman ps -aq -f name="$CONTAINER_NAME" | grep -q .; then
    echo "Removing stopped container..."
    podman rm "$CONTAINER_NAME" >/dev/null
    echo "Done."
else
    echo "FinAlly is not running."
fi
