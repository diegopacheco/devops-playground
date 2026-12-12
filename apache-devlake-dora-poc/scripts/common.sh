#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
set -a
source "$ROOT/scripts/ports.env"
set +a

SERVICES="CONFIG_UI DEVLAKE GRAFANA JENKINS GIT ARGOCD"
INFRA_SERVICES="mysql devlake grafana config-ui git-server jenkins"
DORA_DASHBOARD_UID=qNo8_0M4z
COMPOSE_NETWORK=devlake-dora-poc_default
KIND_CLUSTER=dora-argocd
KIND_NODE=dora-argocd-control-plane
ARGOCD_VERSION=v3.6.6
RUN_DIR="$ROOT/.run"
export KIND_EXPERIMENTAL_PROVIDER=podman

compose() { podman-compose --env-file "$ROOT/scripts/ports.env" -f "$ROOT/podman-compose.yml" "$@"; }

port_of() { eval echo "\${$1_PORT}"; }

container_of() {
  case "$1" in
    CONFIG_UI) echo dora-config-ui ;;
    DEVLAKE) echo dora-devlake ;;
    GRAFANA) echo dora-grafana ;;
    JENKINS) echo dora-jenkins ;;
    GIT) echo dora-git-server ;;
    ARGOCD) echo "$KIND_NODE" ;;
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
    ARGOCD) echo "http://localhost:$port" ;;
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

kube() { kubectl --context "kind-$KIND_CLUSTER" "$@"; }

cluster_exists() { kind get clusters 2>/dev/null | grep -qx "$KIND_CLUSTER"; }

wait_kube() {
  local i
  for i in $(seq 1 60); do
    if kube get nodes >/dev/null 2>&1; then return 0; fi
    sleep 1
  done
  echo "kind cluster $KIND_CLUSTER api did not answer in 60 seconds" >&2
  return 1
}

start_cluster() {
  mkdir -p "$RUN_DIR"
  if cluster_exists; then
    podman start "$KIND_NODE" >/dev/null
  else
    printf 'kind: Cluster\napiVersion: kind.x-k8s.io/v1alpha4\nnodes:\n- role: control-plane\n  extraPortMappings:\n  - containerPort: 30080\n    hostPort: %s\n' "$ARGOCD_PORT" > "$RUN_DIR/kind.yaml"
    kind create cluster --name "$KIND_CLUSTER" --config "$RUN_DIR/kind.yaml" --wait 60s >/dev/null 2>&1 || { echo "kind create cluster $KIND_CLUSTER failed" >&2; return 1; }
  fi
  wait_kube
}

install_argocd() {
  if ! kube -n argocd get deploy argocd-server >/dev/null 2>&1; then
    kube create namespace argocd >/dev/null
    kube apply -n argocd --server-side --force-conflicts -f "https://raw.githubusercontent.com/argoproj/argo-cd/$ARGOCD_VERSION/manifests/install.yaml" >/dev/null
    kube apply -f "$ROOT/argocd/argocd-config.yaml" >/dev/null 2>&1
    kube -n argocd rollout restart deploy/argocd-server >/dev/null
  fi
  for workload in deploy/argocd-redis deploy/argocd-repo-server deploy/argocd-server statefulset/argocd-application-controller; do
    kube -n argocd rollout status "$workload" --timeout=60s >/dev/null || { echo "$workload is not ready" >&2; return 1; }
  done
}

connect_cluster() {
  if ! podman inspect -f '{{json .NetworkSettings.Networks}}' "$KIND_NODE" | grep -q "\"$COMPOSE_NETWORK\""; then
    podman network connect "$COMPOSE_NETWORK" "$KIND_NODE"
  fi
  local git_ip
  git_ip=$(podman inspect -f "{{(index .NetworkSettings.Networks \"$COMPOSE_NETWORK\").IPAddress}}" dora-git-server)
  printf 'apiVersion: v1\nkind: Service\nmetadata:\n  name: fake-shop-git\n  namespace: argocd\nspec:\n  ports:\n  - port: 9418\n---\napiVersion: v1\nkind: Endpoints\nmetadata:\n  name: fake-shop-git\n  namespace: argocd\nsubsets:\n- addresses:\n  - ip: %s\n  ports:\n  - port: 9418\n' "$git_ip" | kube apply -f - >/dev/null 2>&1
  kube apply -f "$ROOT/argocd/fake-shop-web-prod.yaml" >/dev/null
  kind get kubeconfig --internal --name "$KIND_CLUSTER" > "$RUN_DIR/kubeconfig" 2>/dev/null
  kube -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d > "$RUN_DIR/argocd-admin-password"
}

stop_cluster() {
  if ! cluster_exists; then return 0; fi
  podman network disconnect "$COMPOSE_NETWORK" "$KIND_NODE" >/dev/null 2>&1 || true
  podman stop -t 5 "$KIND_NODE" >/dev/null 2>&1 || true
}
