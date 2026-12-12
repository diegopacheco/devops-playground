#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
set -a
source "$ROOT/scripts/ports.env"
set +a

SERVICES="CONFIG_UI DEVLAKE GRAFANA JENKINS GIT"
INFRA_SERVICES="mysql devlake grafana config-ui git-server jenkins"
DORA_DASHBOARD_UID=qNo8_0M4z

compose() { podman-compose --env-file "$ROOT/scripts/ports.env" -f "$ROOT/podman-compose.yml" "$@"; }

port_of() { eval echo "\${$1_PORT}"; }

container_of() {
  case "$1" in
    CONFIG_UI) echo dora-config-ui ;;
    DEVLAKE) echo dora-devlake ;;
    GRAFANA) echo dora-grafana ;;
    JENKINS) echo dora-jenkins ;;
    GIT) echo dora-git-server ;;
  esac
}

service_url() {
  local port
  port=$(port_of "$1")
  case "$1" in
    CONFIG_UI) echo "http://localhost:$port" ;;
    DEVLAKE) echo "http://localhost:$port/projects" ;;
    GRAFANA) echo "http://localhost:$port/d/$DORA_DASHBOARD_UID" ;;
    JENKINS) echo "http://localhost:$port" ;;
    GIT) echo "git://localhost:$port/fake-shop.git" ;;
  esac
}

is_up() { nc -z localhost "$1" >/dev/null 2>&1; }

wait_port() {
  local name=$1 port=$2 i
  for i in $(seq 1 60); do
    if is_up "$port"; then return 0; fi
    sleep 1
  done
  echo "$name did not open port $port in 60 seconds" >&2
  return 1
}

wait_http() {
  local name=$1 url=$2 i
  for i in $(seq 1 60); do
    if curl -sf -o /dev/null "$url"; then return 0; fi
    sleep 1
  done
  echo "$name did not answer $url in 60 seconds" >&2
  return 1
}

ensure_machine() {
  if ! podman info >/dev/null 2>&1; then
    podman machine start >/dev/null || { echo "podman machine did not start" >&2; return 1; }
  fi
}

seeder_state() { podman inspect -f '{{.State.Status}} {{.State.ExitCode}}' dora-seeder 2>/dev/null || echo "missing -"; }

mysql_query() { podman exec dora-mysql mysql -umerico -pmerico lake -N -B -e "$1" 2>/dev/null; }
