#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

FAILED=0
check() {
  local name=$1 expected=$2 actual=$3
  if [ "$expected" = "$actual" ]; then
    echo "PASS $name"
  else
    echo "FAIL $name: expected $expected got $actual" >&2
    FAILED=1
  fi
}

for i in $(seq 1 60); do
  case "$(seeder_state)" in exited*) break ;; esac
  sleep 1
done
check "seeder finished without errors" "exited 0" "$(seeder_state)"

check "10 successful production deployments feed deployment frequency" 10 \
  "$(mysql_query "select count(*) from cicd_deployment_commits where environment='PRODUCTION' and result='SUCCESS' and cicd_scope_id like 'jenkins:JenkinsJob:%:fake-shop-deploy-prod'")"
check "2 failed production deployments are recorded" 2 \
  "$(mysql_query "select count(*) from cicd_deployment_commits where environment='PRODUCTION' and result='FAILURE' and cicd_scope_id like 'jenkins:JenkinsJob:%:fake-shop-deploy-prod'")"
check "the CI build job is never counted as a deployment" 0 \
  "$(mysql_query "select count(*) from cicd_tasks where name like 'fake-shop-build%' and type='DEPLOYMENT'")"
check "every deployment carries the git sha Jenkins built" 0 \
  "$(mysql_query "select count(*) from cicd_deployment_commits where cicd_scope_id like 'jenkins:JenkinsJob:%:fake-shop-deploy-prod' and (commit_sha is null or commit_sha='')")"
check "10 merged PRs are matched to the deployment that shipped them for lead time" 10 \
  "$(mysql_query "select count(*) from project_pr_metrics where project_name='fake-shop' and deployment_commit_id is not null and deployment_commit_id<>''")"
check "incidents are tied to the deployments that caused them (3, 7, 10) for change failure rate" "#10,#3,#7" \
  "$(mysql_query "select group_concat(substring_index(deployment_id, '-prod', -1) order by deployment_id) from project_incident_deployment_relationships where project_name='fake-shop'")"
check "3 incidents are resolved so recovery time can be measured" 3 \
  "$(mysql_query "select count(*) from incidents where resolution_date is not null")"
check "devlake ui opens on the fake-shop project instead of the onboarding page" 1 \
  "$(curl -sf "http://localhost:$DEVLAKE_PORT/store/onboard" | grep -c '"done":true')"
check "grafana serves the DORA dashboard" "$DORA_DASHBOARD_UID" \
  "$(curl -sf "http://localhost:$GRAFANA_PORT/api/dashboards/uid/$DORA_DASHBOARD_UID" | sed -n 's/.*"uid":"\([^"]*\)".*/\1/p' | head -1)"

exit $FAILED
