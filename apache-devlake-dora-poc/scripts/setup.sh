#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

for tool in podman podman-compose kind kubectl jq nc curl; do
  command -v "$tool" >/dev/null || { echo "missing $tool, install it first" >&2; exit 1; }
done
ensure_machine
for image in $(awk '/image: docker.io/{print $2}' "$ROOT/podman-compose.yml" | sort -u) docker.io/jenkins/jenkins:lts-jdk21 docker.io/library/alpine:3.22; do
  podman image exists "$image" || podman pull -q "$image" >/dev/null
  echo "image ready: $image"
done
