#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

GRAFANA="http://localhost:$GRAFANA_PORT"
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

check_match() {
  local name=$1 pattern=$2 actual=$3
  if printf '%s' "$actual" | grep -Eq "$pattern"; then
    echo "PASS $name: $actual"
  else
    echo "FAIL $name: got '$actual', wanted $pattern" >&2
    FAILED=1
  fi
}

panel_sql() {
  local uid=$1 type=$2 title=$3
  curl -sf "$GRAFANA/api/dashboards/uid/$uid" | jq -r --arg ty "$type" --arg t "$title" \
    '[.dashboard.panels[] | select(.type == $ty and .title == $t) | .targets[0].rawSql][0]' \
    | sed "s/\${project}/'fake-shop'/g; s/\$project/'fake-shop'/g; s/\$dora_report/2023/g; s/\${dora_report}/2023/g"
}

grafana_query() {
  curl -sf -X POST -H 'Content-Type: application/json' "$GRAFANA/api/ds/query" -d "$(jq -n --arg sql "$1" \
    '{from: "now-6M", to: "now", queries: [{refId: "A", datasource: {type: "mysql", uid: "devlake-mysql-api"}, rawSql: $sql, format: "table"}]}')"
}

stat_value() { grafana_query "$(panel_sql qNo8_0M4z stat "$1")" | jq -r '.results.A.frames[0].data.values[0][0] // "no rows"'; }

for i in $(seq 1 60); do
  case "$(seeder_state)" in exited*) break ;; esac
  sleep 1
done
check "seeder finished without errors" "exited 0" "$(seeder_state)"

check "46 successful Jenkins production deployments" 46 \
  "$(mysql_query "select count(*) from cicd_deployment_commits where cicd_scope_id like 'jenkins:JenkinsJob:%:fake-shop-deploy-prod' and environment='PRODUCTION' and result='SUCCESS'")"
check "6 failed Jenkins production deployments" 6 \
  "$(mysql_query "select count(*) from cicd_deployment_commits where cicd_scope_id like 'jenkins:JenkinsJob:%:fake-shop-deploy-prod' and environment='PRODUCTION' and result='FAILURE'")"
check "52 ArgoCD production syncs of fake-shop-web-prod" 52 \
  "$(mysql_query "select count(distinct commit_sha) from cicd_deployment_commits where cicd_scope_id like 'argocd:%' and environment='PRODUCTION' and result='SUCCESS'")"
check "the CI build job is never counted as a deployment" 0 \
  "$(mysql_query "select count(*) from cicd_tasks where name like 'fake-shop-build%' and type='DEPLOYMENT'")"
check "Jenkins and ArgoCD deploy the same git shas" 0 \
  "$(mysql_query "select count(*) from cicd_deployment_commits j where j.cicd_scope_id like 'jenkins:%' and j.result='SUCCESS' and not exists (select 1 from cicd_deployment_commits a where a.cicd_scope_id like 'argocd:%' and a.commit_sha=j.commit_sha)")"
check "every one of the last 6 months has production deployments, so the monthly median is not 0" 6 \
  "$(mysql_query "select count(distinct date_format(finished_date,'%Y-%m')) from cicd_deployment_commits where environment='PRODUCTION' and result='SUCCESS' and finished_date >= date_sub(now(), interval 160 day)")"
check "no deployment, PR or incident sits in the future" 0 \
  "$(mysql_query "select (select count(*) from cicd_deployment_commits where finished_date > now()) + (select count(*) from pull_requests where merged_date > now()) + (select count(*) from incidents where resolution_date > now())")"
check "all 52 merged PRs have coding, pickup, review and deploy time, since ArgoCD shipped even the Jenkins failures" 52 \
  "$(mysql_query "select count(*) from project_pr_metrics where project_name='fake-shop' and pr_coding_time is not null and pr_pickup_time is not null and pr_review_time is not null and pr_deploy_time is not null")"
check "9 incidents are tied to the deployment that caused them" 9 \
  "$(mysql_query "select count(*) from project_incident_deployment_relationships where project_name='fake-shop'")"
check "every production deployment maps to a team through its commit author" 0 \
  "$(mysql_query "select count(*) from cicd_deployment_commits cdc left join commits c on c.sha=cdc.commit_sha left join user_accounts ua on ua.account_id=c.author_id left join team_users tu on tu.user_id=ua.user_id where cdc.environment='PRODUCTION' and tu.team_id is null")"
check "devlake ui opens on the fake-shop project instead of the onboarding page" 1 \
  "$(curl -sf "http://localhost:$DEVLAKE_PORT/store/onboard" | grep -c '"done":true')"

check_match "DORA panel Deployment Frequency is not low" '\((high|elite)\)' "$(stat_value 'Deployment Frequency')"
check_match "DORA panel Median Lead Time for Changes has a level" '^[0-9.]+\((elite|high|medium|low)\)$' "$(stat_value 'Median Lead Time for Changes In Hours')"
check_match "DORA panel Change Failure Rate has a level" '^[0-9.]+%\((elite|high|medium|low)\)$' "$(stat_value 'Change Failure Rate')"
check_match "DORA panel Failed Deployment Recovery Time has a level" '^[0-9.]+\((elite|high|medium|low)\)$' "$(stat_value '${title_value} In Hours')"

exit $FAILED
