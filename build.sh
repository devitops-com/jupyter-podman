#!/usr/bin/env bash
# Build the jupyter-ai-runner podman image.
set -euo pipefail
cd "$(dirname "$0")"

IMAGE="${IMAGE:-jupyter-ai-runner:latest}"

echo "[build] podman build -t ${IMAGE} -f Containerfile ."
podman build -t "${IMAGE}" -f Containerfile .
echo "[build] done: ${IMAGE}"