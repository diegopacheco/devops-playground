#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

ensure_machine
compose up -d $INFRA_SERVICES >/dev/null
start_cluster
install_argocd
connect_cluster
for service in $SERVICES; do
  wait_port "$service" "$(port_of "$service")"
done
wait_http jenkins "http://localhost:$JENKINS_PORT/login"
wait_http devlake "http://localhost:$DEVLAKE_PORT/projects"
compose up -d seeder >/dev/null
echo "DevLake config UI : $(service_url CONFIG_UI)"
echo "DevLake API       : $(service_url DEVLAKE)"
echo "DORA dashboard    : $(service_url GRAFANA)"
echo "Jenkins           : $(service_url JENKINS)  (admin/admin)"
echo "Fake app git repo : $(service_url GIT)"
echo "ArgoCD            : $(service_url ARGOCD)  (admin / password in .run/argocd-admin-password)"
echo "Seeder state      : $(seeder_state), follow it with: podman logs -f dora-seeder"
