#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

for service in $SERVICES; do
  port=$(port_of "$service")
  container=$(container_of "$service")
  if is_up "$port"; then state=UP; else state=DOWN; fi
  id=$(podman inspect -f '{{.State.Pid}}' "$container" 2>/dev/null || echo "-")
  printf "%-10s %-6s %-5s pid=%s %s\n" "$service" "$port" "$state" "$id" "$(service_url "$service")"
done
printf "%-10s %-6s %s\n" "SEEDER" "-" "$(seeder_state)"
