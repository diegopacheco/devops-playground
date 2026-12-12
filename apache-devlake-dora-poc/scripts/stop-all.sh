#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

if ! podman info >/dev/null 2>&1; then
  echo "podman machine is not running, nothing to stop"
  exit 0
fi
stop_cluster
compose down -t 5 >/dev/null 2>&1 || true
for service in $SERVICES; do
  if is_up "$(port_of "$service")"; then
    echo "$service still holds port $(port_of "$service")" >&2
    exit 1
  fi
done
echo "all services stopped, data volumes kept"
