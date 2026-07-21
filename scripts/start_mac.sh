#!/usr/bin/env bash
set -euo pipefail

CONTAINER_NAME="finally_agents"
IMAGE_NAME="finally_agents"
PORT=8000

cd "$(dirname "$0")/.."
PROJECT_ROOT="$(pwd)"

# Host directory bind-mounted to /app/db so db/finally.db is visible on the host
DB_PATH="$PROJECT_ROOT/db"
mkdir -p "$DB_PATH"

# Build if image doesn't exist or --build flag passed
if [[ "${1:-}" == "--build" ]] || ! podman image inspect "$IMAGE_NAME" &>/dev/null; then
    echo "Building Podman image..."
    podman build -t "$IMAGE_NAME" .
fi

# Stop existing container if running
if podman ps -q -f name="$CONTAINER_NAME" | grep -q .; then
    echo "Stopping existing container..."
    podman stop "$CONTAINER_NAME" >/dev/null
    podman rm "$CONTAINER_NAME" >/dev/null
fi

# Remove stopped container with same name
if podman ps -aq -f name="$CONTAINER_NAME" | grep -q .; then
    podman rm "$CONTAINER_NAME" >/dev/null
fi

# Check for .env file
ENV_FILE_ARG=""
if [[ -f .env ]]; then
    ENV_FILE_ARG="--env-file .env"
fi

echo "Starting FinAlly..."
podman run -d \
    --name "$CONTAINER_NAME" \
    -p "$PORT:8000" \
    -v "$DB_PATH:/app/db" \
    $ENV_FILE_ARG \
    "$IMAGE_NAME"

echo ""
echo "FinAlly is running at http://localhost:$PORT"
echo ""

# Open browser if on macOS
if command -v open &>/dev/null; then
    open "http://localhost:$PORT"
fi
