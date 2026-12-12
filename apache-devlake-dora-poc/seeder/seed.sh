#!/usr/bin/env bash
set -euo pipefail

JENKINS=http://jenkins:8080
JENKINS_AUTH=admin:admin
DEVLAKE=http://devlake:8080
GIT_URL=git://git-server/fake-shop.git
PROJECT=fake-shop
RELEASES=12
FAILED_RELEASES=" 4 9 "
INCIDENT_RELEASES=" 3 7 10 "
INCIDENT_MINUTES=(0 0 0 42 0 0 0 135 0 0 18 0 0)
PR_HOURS=(0 6 30 3 50 12 72 9 20 4 26 44 7)
FEATURES=("" "add cart page" "add checkout" "add coupons" "add wishlist" "fix tax rounding" "add order history" "add search" "add reviews" "add gift cards" "add dark mode" "add invoices" "add shipping tracker")
COOKIES=/tmp/jenkins.cookies
WORK=/tmp/fake-shop
RELEASE_LOG=/tmp/releases.txt

log() { echo "[seeder] $*"; }
fail() { echo "[seeder] ERROR: $*" >&2; exit 1; }
iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }

wait_for() {
  local name=$1 url=$2 i
  for i in $(seq 1 60); do
    if curl -sf -o /dev/null -u "$JENKINS_AUTH" "$url"; then log "$name is ready"; return 0; fi
    sleep 1
  done
  fail "$name did not answer at $url"
}

devlake() {
  local method=$1 path=$2 body=${3:-}
  if [ -n "$body" ]; then
    curl -sS --fail-with-body -X "$method" -H 'Content-Type: application/json' -d "$body" "$DEVLAKE$path"
  else
    curl -sS --fail-with-body -X "$method" "$DEVLAKE$path"
  fi
}

run_job() {
  local job=$1 query=$2 crumb location number i build
  crumb=$(curl -sf -c "$COOKIES" -u "$JENKINS_AUTH" "$JENKINS/crumbIssuer/api/json" | jq -r '.crumbRequestField + ":" + .crumb')
  location=$(curl -sf -D - -o /dev/null -b "$COOKIES" -u "$JENKINS_AUTH" -H "$crumb" -X POST "$JENKINS/job/$job/$query" | tr -d '\r' | awk 'tolower($1)=="location:"{print $2}')
  [ -n "$location" ] || fail "jenkins did not queue $job"
  number=""
  for i in $(seq 1 60); do
    number=$(curl -sf -u "$JENKINS_AUTH" "${location}api/json" | jq -r '.executable.number // empty')
    [ -n "$number" ] && break
    sleep 1
  done
  [ -n "$number" ] || fail "$job never left the queue"
  for i in $(seq 1 60); do
    build=$(curl -sf -u "$JENKINS_AUTH" "$JENKINS/job/$job/$number/api/json")
    if [ "$(jq -r .building <<<"$build")" = "false" ]; then echo "$build"; return 0; fi
    sleep 1
  done
  fail "$job #$number did not finish"
}

release() {
  local i=$1 version sha merged simulate build deploy result built_sha finished
  version="1.$i.0"
  echo "$version" > VERSION
  echo "- $version: ${FEATURES[$i]}" >> CHANGELOG.md
  git commit -q -am "Merge pull request #$((100 + i)) from fake-shop/feature-$i: ${FEATURES[$i]}"
  git push -q origin main
  sha=$(git rev-parse HEAD)
  merged=$(date -u +%s)
  build=$(run_job fake-shop-build "build?delay=0sec")
  simulate=false
  case "$FAILED_RELEASES" in *" $i "*) simulate=true ;; esac
  deploy=$(run_job fake-shop-deploy-prod "buildWithParameters?delay=0sec&SIMULATE_FAILURE=$simulate")
  result=$(jq -r .result <<<"$deploy")
  built_sha=$(jq -r '[.actions[]? | select(.lastBuiltRevision != null) | .lastBuiltRevision.SHA1][0]' <<<"$deploy")
  [ "$built_sha" = "$sha" ] || fail "deploy built $built_sha but pushed $sha"
  finished=$(( ($(jq -r .timestamp <<<"$deploy") + $(jq -r .duration <<<"$deploy")) / 1000 ))
  echo "$i|$sha|$result|$finished|$merged" >> "$RELEASE_LOG"
  log "release $version build=$(jq -r .result <<<"$build") deploy=$result sha=${sha:0:8}"
}

post_pull_request() {
  local i=$1 sha=$2 merged=$3 created
  created=$(( merged - PR_HOURS[i] * 3600 ))
  devlake POST "/plugins/webhook/connections/$WEBHOOK_ID/pull_requests" "$(jq -n \
    --arg id "fake-shop-pr-$((100 + i))" --argjson key $((100 + i)) --arg title "${FEATURES[$i]}" \
    --arg created "$(iso "$created")" --arg merged "$(iso "$merged")" --arg sha "$sha" --arg head "feature-$i" \
    '{id: $id, pullRequestKey: $key, displayTitle: $title, status: "MERGED", originalStatus: "merged",
      createdDate: $created, mergedDate: $merged, mergeCommitSha: $sha, headRef: $head, baseRef: "main",
      authorName: "fake-dev", url: ("http://git-server/fake-shop/pull/" + ($key | tostring))}')" > /dev/null
}

post_incident() {
  local i=$1 finished=$2 created resolved
  created=$(( finished + 1 ))
  resolved=$(( created + INCIDENT_MINUTES[i] * 60 ))
  devlake POST "/plugins/webhook/connections/$WEBHOOK_ID/issues" "$(jq -n \
    --arg key "INC-$i" --arg title "fake-shop 1.$i.0 broke ${FEATURES[$i]}" \
    --arg created "$(iso "$created")" --arg resolved "$(iso "$resolved")" \
    '{issueKey: $key, title: $title, type: "INCIDENT", status: "DONE", originalStatus: "Resolved",
      severity: "HIGH", component: "fake-shop", createdDate: $created, updatedDate: $resolved, resolutionDate: $resolved}')" > /dev/null
  log "incident INC-$i opened $(iso "$created") resolved after ${INCIDENT_MINUTES[$i]} minutes"
}

configure_devlake() {
  local jenkins_id scope_config_id blueprint_id
  jenkins_id=$(devlake POST /plugins/jenkins/connections '{"name":"fake-jenkins","endpoint":"http://jenkins:8080/","username":"admin","password":"admin","rateLimitPerHour":0}' | jq -r .id)
  scope_config_id=$(devlake POST "/plugins/jenkins/connections/$jenkins_id/scope-configs" '{"name":"fake-shop-dora","entities":["CICD"],"deploymentPattern":"deploy","productionPattern":"prod"}' | jq -r .id)
  devlake PUT "/plugins/jenkins/connections/$jenkins_id/scopes" "$(jq -n --argjson c "$jenkins_id" --argjson s "$scope_config_id" \
    '{data: [{connectionId: $c, fullName: "fake-shop-build", name: "fake-shop-build", scopeConfigId: $s},
             {connectionId: $c, fullName: "fake-shop-deploy-prod", name: "fake-shop-deploy-prod", scopeConfigId: $s}]}')" > /dev/null
  WEBHOOK_ID=$(devlake POST /plugins/webhook/connections '{"name":"fake-shop-webhook"}' | jq -r .id)
  log "jenkins connection $jenkins_id, scope config $scope_config_id, webhook connection $WEBHOOK_ID"
  while IFS='|' read -r i sha result finished merged; do
    post_pull_request "$i" "$sha" "$merged"
    case "$INCIDENT_RELEASES" in *" $i "*) post_incident "$i" "$finished" ;; esac
  done < "$RELEASE_LOG"
  devlake POST /projects "$(jq -n --arg p "$PROJECT" '{name: $p, description: "fake shop for the DORA POC", enable: true,
    metrics: [{pluginName: "dora", pluginOption: {}, enable: true}]}')" > /dev/null
  blueprint_id=$(devlake GET "/projects/$PROJECT" | jq -r .blueprint.id)
  devlake PATCH "/blueprints/$blueprint_id" "$(jq -n --argjson j "$jenkins_id" --argjson w "$WEBHOOK_ID" \
    '{connections: [{pluginName: "jenkins", connectionId: $j, scopes: [{scopeId: "fake-shop-build"}, {scopeId: "fake-shop-deploy-prod"}]},
                    {pluginName: "webhook", connectionId: $w, scopes: []}]}')" > /dev/null
  BLUEPRINT_ID=$blueprint_id
  devlake PUT /store/onboard "$(jq -n --arg p "$PROJECT" '{step: 4, records: [], done: true, projectName: $p}')" > /dev/null
}

run_pipeline() {
  local pipeline_id status i
  pipeline_id=$(devlake POST "/blueprints/$BLUEPRINT_ID/trigger" '{"skipCollectors":false,"fullSync":true}' | jq -r .id)
  log "devlake pipeline $pipeline_id started"
  for i in $(seq 1 180); do
    status=$(devlake GET "/pipelines/$pipeline_id" | jq -r .status)
    case "$status" in
      TASK_COMPLETED) log "devlake pipeline $pipeline_id completed"; return 0 ;;
      TASK_FAILED|TASK_CANCELLED) fail "devlake pipeline $pipeline_id ended with $status" ;;
    esac
    sleep 1
  done
  fail "devlake pipeline $pipeline_id still $status"
}

wait_git() {
  local i
  for i in $(seq 1 60); do
    if git ls-remote -q "$GIT_URL" >/dev/null 2>&1; then log "git server is ready"; return 0; fi
    sleep 1
  done
  fail "git server did not answer at $GIT_URL"
}

wait_git
wait_for jenkins "$JENKINS/job/fake-shop-deploy-prod/api/json"
wait_for devlake "$DEVLAKE/projects"
if [ "$(curl -s -o /dev/null -w '%{http_code}' "$DEVLAKE/projects/$PROJECT")" = "200" ]; then
  log "project $PROJECT already exists, nothing to seed"
  exit 0
fi
rm -rf "$WORK" "$RELEASE_LOG"
git clone -q "$GIT_URL" "$WORK"
cd "$WORK"
git config user.name fake-dev
git config user.email dev@fake-shop.local
for i in $(seq 1 "$RELEASES"); do release "$i"; done
configure_devlake
run_pipeline
log "done: $RELEASES releases, project $PROJECT ready for the DORA dashboard"
