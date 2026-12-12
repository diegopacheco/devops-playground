#!/usr/bin/env bash
set -euo pipefail

JENKINS=http://jenkins:8080
JENKINS_AUTH=admin:admin
DEVLAKE=http://devlake:8080
ARGOCD=http://dora-argocd-control-plane:30080
ARGOCD_APP=fake-shop-web-prod
GIT_URL=git://git-server/fake-shop.git
PROJECT=fake-shop
RELEASES=52
SPAN_DAYS=170
USERS=(alice bob carol dave)
RECOVERY_MINUTES=(35 180 50 420 75 1260 40 300 95)
FEATURES=("add cart page" "add checkout" "add coupons" "add wishlist" "fix tax rounding" "add order history" "add search" "add reviews" "add gift cards" "add dark mode" "add invoices" "add shipping tracker" "speed up catalog")
export KUBECONFIG=/run-data/kubeconfig
COOKIES=/tmp/jenkins.cookies
WORK=/tmp/fake-shop
RELEASE_LOG=/tmp/releases.txt
NOW=$(date -u +%s)
START=$(( NOW - SPAN_DAYS * 86400 ))
STEP=$(( (SPAN_DAYS - 4) * 86400 / (RELEASES - 1) ))

trap 'exit 143' TERM INT

log() { echo "[seeder] $*"; }
fail() { echo "[seeder] ERROR: $*" >&2; exit 1; }
iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
fake_sha() { printf '%s' "$1" | sha1sum | cut -c1-40; }
sql() { mariadb --skip-ssl -h mysql -u merico -pmerico lake; }
is_failed() { [ $(( $1 % 9 )) -eq 4 ]; }
is_incident() { [ $(( $1 % 6 )) -eq 3 ]; }
author_of() { echo "${USERS[$(( $1 % 4 ))]}"; }
reviewer_of() { echo "${USERS[$(( ($1 + 1) % 4 ))]}"; }
feature_of() { echo "${FEATURES[$(( $1 % ${#FEATURES[@]} ))]}"; }
planned_start() { echo $(( START + ($1 - 1) * STEP + (($1 * 7) % 9) * 3600 )); }

wait_for() {
  local name=$1 url=$2 i
  for i in $(seq 1 60); do
    if curl -sf -o /dev/null -u "$JENKINS_AUTH" "$url"; then log "$name is ready"; return 0; fi
    sleep 1
  done
  fail "$name did not answer at $url"
}

wait_git() {
  local i
  for i in $(seq 1 60); do
    if git ls-remote -q "$GIT_URL" >/dev/null 2>&1; then log "git server is ready"; return 0; fi
    sleep 1
  done
  fail "git server did not answer at $GIT_URL"
}

devlake() {
  local method=$1 path=$2 body=${3:-}
  if [ -n "$body" ]; then
    curl -sS --fail-with-body -X "$method" -H 'Content-Type: application/json' -d "$body" "$DEVLAKE$path"
  else
    curl -sS --fail-with-body -X "$method" "$DEVLAKE$path"
  fi
}

argocd() {
  local method=$1 path=$2 body=${3:-}
  if [ -n "$body" ]; then
    curl -sS --fail-with-body -X "$method" -H "Authorization: Bearer $ARGOCD_SESSION" -H 'Content-Type: application/json' -d "$body" "$ARGOCD$path"
  else
    curl -sS --fail-with-body -X "$method" -H "Authorization: Bearer $ARGOCD_SESSION" "$ARGOCD$path"
  fi
}

jenkins_crumb() {
  curl -sf -c "$COOKIES" -u "$JENKINS_AUTH" "$JENKINS/crumbIssuer/api/json" | jq -r '.crumbRequestField + ":" + .crumb'
}

run_job() {
  local job=$1 query=$2 crumb location number i build
  crumb=$(jenkins_crumb)
  location=$(curl -sf -D - -o /dev/null -b "$COOKIES" -u "$JENKINS_AUTH" -H "$crumb" -X POST "$JENKINS/job/$job/$query" | tr -d '\r' | awk 'tolower($1)=="location:"{print $2}')
  [ -n "$location" ] || fail "jenkins did not queue $job"
  number=""
  for i in $(seq 1 120); do
    number=$(curl -sf -u "$JENKINS_AUTH" "${location}api/json" | jq -r '.executable.number // empty')
    [ -n "$number" ] && break
    sleep 0.5
  done
  [ -n "$number" ] || fail "$job never left the queue"
  for i in $(seq 1 120); do
    build=$(curl -sf -u "$JENKINS_AUTH" "$JENKINS/job/$job/$number/api/json")
    if [ "$(jq -r .building <<<"$build")" = "false" ]; then echo "$build"; return 0; fi
    sleep 0.5
  done
  fail "$job #$number did not finish"
}

argocd_login() {
  ARGOCD_SESSION=$(curl -sS --fail-with-body -H 'Content-Type: application/json' \
    -d "$(jq -n --arg p "$(cat /run-data/argocd-admin-password)" '{username: "admin", password: $p}')" "$ARGOCD/api/v1/session" | jq -r .token)
  [ -n "$ARGOCD_SESSION" ] || fail "argocd login failed"
  log "argocd session ready"
}

argocd_wait() {
  local sha=$1 i app phase
  for i in $(seq 1 120); do
    app=$(argocd GET "/api/v1/applications/$ARGOCD_APP")
    phase=$(jq -r --arg s "$sha" 'if .status.operationState.syncResult.revision == $s then .status.operationState.phase else "" end' <<<"$app")
    case "$phase" in
      Succeeded) return 0 ;;
      Failed|Error) fail "argocd sync of $sha ended with $phase" ;;
    esac
    sleep 0.5
  done
  fail "argocd sync of $sha did not finish"
}

release() {
  local i=$1 version author sha simulate build deploy result built_sha deploy_no build_no duration
  version="1.$i.0"
  author=$(author_of "$i")
  echo "$version" > VERSION
  echo "- $version: $(feature_of "$i")" >> CHANGELOG.md
  sed -i "s/fake-shop [0-9.]*\"/fake-shop $version\"/; s/fake-shop\/version: \"[0-9.]*\"/fake-shop\/version: \"$version\"/" k8s/fake-shop-web.yaml
  git -c user.name="$author" -c user.email="$author@fake-shop.local" commit -q -am "Merge pull request #$((100 + i)) from fake-shop/feature-$i: $(feature_of "$i")"
  git push -q origin main
  sha=$(git rev-parse HEAD)
  argocd POST "/api/v1/applications/$ARGOCD_APP/sync" "$(jq -n --arg s "$sha" '{revision: $s, prune: true}')" > /dev/null
  build=$(run_job fake-shop-build "build?delay=0sec")
  simulate=false
  if is_failed "$i"; then simulate=true; fi
  deploy=$(run_job fake-shop-deploy-prod "buildWithParameters?delay=0sec&SIMULATE_FAILURE=$simulate")
  argocd_wait "$sha"
  result=$(jq -r .result <<<"$deploy")
  built_sha=$(jq -r '[.actions[]? | select(.lastBuiltRevision != null) | .lastBuiltRevision.SHA1][0]' <<<"$deploy")
  [ "$built_sha" = "$sha" ] || fail "deploy built $built_sha but pushed $sha"
  build_no=$(jq -r .number <<<"$build")
  deploy_no=$(jq -r .number <<<"$deploy")
  duration=$(jq -r .duration <<<"$deploy")
  echo "$i|$sha|$result|$build_no|$deploy_no|$duration" >> "$RELEASE_LOG"
  log "release $version by $author build=$(jq -r .result <<<"$build") deploy=$result argocd=Succeeded sha=${sha:0:8}"
}

backdate_jenkins() {
  local crumb lines=""
  while IFS='|' read -r i sha result build_no deploy_no duration; do
    lines="$lines
fake-shop-build $build_no $(( ($(planned_start "$i") - 1200) * 1000 ))
fake-shop-deploy-prod $deploy_no $(( $(planned_start "$i") * 1000 ))"
  done < "$RELEASE_LOG"
  cat > /tmp/backdate.groovy <<EOF
import jenkins.model.Jenkins
import hudson.model.Run
def field = Run.class.getDeclaredField("timestamp")
field.setAccessible(true)
def count = 0
"""$lines""".readLines().findAll { it.trim() }.each { line ->
  def parts = line.trim().split(" ")
  def build = Jenkins.get().getItemByFullName(parts[0]).getBuildByNumber(parts[1] as int)
  field.setLong(build, parts[2] as long)
  build.save()
  count++
}
println("backdated " + count)
EOF
  crumb=$(jenkins_crumb)
  log "jenkins $(curl -sf -b "$COOKIES" -u "$JENKINS_AUTH" -H "$crumb" --data-urlencode "script@/tmp/backdate.groovy" "$JENKINS/scriptText") builds"
}

backdate_argocd() {
  local times app history operation last
  times="{}"
  while IFS='|' read -r i sha result build_no deploy_no duration; do
    local deploy_end=$(( $(planned_start "$i") + duration / 1000 ))
    times=$(jq --arg s "$sha" --arg a "$(iso $(( deploy_end + 600 )))" --arg b "$(iso $(( deploy_end + 645 )))" '. + {($s): {start: $a, end: $b}}' <<<"$times")
    last=$sha
  done < "$RELEASE_LOG"
  app=$(kubectl -n argocd get application "$ARGOCD_APP" -o json)
  history=$(jq --argjson t "$times" '[.status.history[] | . as $h | if $t[$h.revision] then .deployStartedAt = $t[$h.revision].start | .deployedAt = $t[$h.revision].end else . end]' <<<"$app")
  operation=$(jq --argjson t "$times" --arg l "$last" '.status.operationState | .startedAt = $t[$l].start | .finishedAt = $t[$l].end' <<<"$app")
  kubectl -n argocd patch application "$ARGOCD_APP" --type merge -p "$(jq -n --argjson h "$history" --argjson o "$operation" '{status: {history: $h, operationState: $o}}')" > /dev/null
  log "argocd history backdated: $(jq length <<<"$history") syncs"
}

post_pull_request() {
  local i=$1 sha=$2 merged created author
  merged=$(( $(planned_start "$i") - (30 + (i * 37) % 180) * 60 ))
  created=$(( merged - ((1 + (i * 3) % 12) + (1 + (i * 7) % 20)) * 3600 ))
  author=$(author_of "$i")
  devlake POST "/plugins/webhook/connections/$WEBHOOK_ID/pull_requests" "$(jq -n \
    --arg id "fake-shop-pr-$((100 + i))" --argjson key $((100 + i)) --arg title "$(feature_of "$i")" \
    --arg created "$(iso "$created")" --arg merged "$(iso "$merged")" --arg sha "$sha" --arg head "feature-$i" \
    --arg author "$author" --arg reviewer "$(reviewer_of "$i")" \
    '{id: $id, pullRequestKey: $key, displayTitle: $title, status: "MERGED", originalStatus: "merged",
      createdDate: $created, mergedDate: $merged, mergeCommitSha: $sha, headRef: $head, baseRef: "main",
      authorName: $author, authorId: ("fake:account:" + $author), mergedByName: $reviewer, mergedById: ("fake:account:" + $reviewer),
      url: ("http://git-server/fake-shop/pull/" + ($key | tostring))}')" > /dev/null
}

post_incident() {
  local i=$1 duration=$2 n=$3 deploy_end created resolved
  deploy_end=$(( $(planned_start "$i") + duration / 1000 ))
  created=$(( deploy_end + 900 + (20 + (i * 13) % 120) * 60 ))
  resolved=$(( created + RECOVERY_MINUTES[n] * 60 ))
  devlake POST "/plugins/webhook/connections/$WEBHOOK_ID/issues" "$(jq -n \
    --arg key "INC-$i" --arg title "fake-shop 1.$i.0 broke $(feature_of "$i")" --arg who "$(author_of "$i")" \
    --arg created "$(iso "$created")" --arg resolved "$(iso "$resolved")" \
    '{issueKey: $key, title: $title, type: "INCIDENT", status: "DONE", originalStatus: "Resolved",
      severity: "HIGH", component: "fake-shop", createdDate: $created, updatedDate: $resolved, resolutionDate: $resolved,
      assigneeId: $who, assigneeName: $who, creatorId: "pagerbot", creatorName: "pagerbot"}')" > /dev/null
  log "incident INC-$i opened $(iso "$created") resolved $(iso "$resolved")"
}

write_people_and_reviews() {
  local u team i sha result build_no deploy_no duration merged created first_commit first_review author reviewer pr_id
  {
    echo "REPLACE INTO teams (id, name, alias, sorting_index) VALUES ('fake:team:checkout', 'Checkout Squad', 'checkout', 1), ('fake:team:catalog', 'Catalog Squad', 'catalog', 2);"
    for u in "${USERS[@]}"; do
      case "$u" in alice|bob) team=checkout ;; *) team=catalog ;; esac
      echo "REPLACE INTO users (id, name, email) VALUES ('fake:user:$u', '$u', '$u@fake-shop.local');"
      echo "REPLACE INTO team_users (team_id, user_id) VALUES ('fake:team:$team', 'fake:user:$u');"
      echo "REPLACE INTO accounts (id, user_name, full_name, email, is_bot) VALUES ('fake:account:$u', '$u', '$u', '$u@fake-shop.local', 0), ('webhook:$WEBHOOK_ID:$u', '$u', '$u', '$u@fake-shop.local', 0);"
      echo "REPLACE INTO user_accounts (user_id, account_id) VALUES ('fake:user:$u', 'fake:account:$u'), ('fake:user:$u', 'webhook:$WEBHOOK_ID:$u');"
    done
    while IFS='|' read -r i sha result build_no deploy_no duration; do
      merged=$(( $(planned_start "$i") - (30 + (i * 37) % 180) * 60 ))
      created=$(( merged - ((1 + (i * 3) % 12) + (1 + (i * 7) % 20)) * 3600 ))
      first_review=$(( created + (1 + (i * 3) % 12) * 3600 ))
      first_commit=$(( created - (2 + (i * 5) % 30) * 3600 ))
      author=$(author_of "$i")
      reviewer=$(reviewer_of "$i")
      pr_id="webhook:$WEBHOOK_ID:$((100 + i))"
      echo "REPLACE INTO commits (sha, message, author_name, author_email, authored_date, author_id, committer_name, committer_email, committed_date, committer_id, additions, deletions) VALUES ('$sha', 'Merge pull request #$((100 + i))', '$author', '$author@fake-shop.local', FROM_UNIXTIME($merged), 'fake:account:$author', '$reviewer', '$reviewer@fake-shop.local', FROM_UNIXTIME($merged), 'fake:account:$reviewer', $((20 + i * 3)), $((i % 7)));"
      echo "REPLACE INTO pull_request_commits (commit_sha, pull_request_id, commit_author_name, commit_author_email, commit_authored_date) VALUES ('$(fake_sha "pr-$i-first")', '$pr_id', '$author', '$author@fake-shop.local', FROM_UNIXTIME($first_commit)), ('$sha', '$pr_id', '$author', '$author@fake-shop.local', FROM_UNIXTIME($merged));"
      echo "REPLACE INTO pull_request_comments (id, pull_request_id, body, account_id, created_date, type, status) VALUES ('fake:review:$i:1', '$pr_id', 'looks good, one nit', 'fake:account:$reviewer', FROM_UNIXTIME($first_review), 'REVIEW', 'COMMENTED'), ('fake:review:$i:2', '$pr_id', 'LGTM', 'fake:account:$reviewer', FROM_UNIXTIME($(( merged - 600 ))), 'REVIEW', 'APPROVED');"
    done < "$RELEASE_LOG"
  } > /tmp/people.sql
  sql < /tmp/people.sql
  log "wrote 2 teams, ${#USERS[@]} users, $RELEASES commits, PR commits and PR reviews"
}

configure_devlake() {
  local jenkins_id jenkins_sc argocd_id argocd_sc argocd_token blueprint_id n=0
  jenkins_id=$(devlake POST /plugins/jenkins/connections '{"name":"fake-jenkins","endpoint":"http://jenkins:8080/","username":"admin","password":"admin","rateLimitPerHour":0}' | jq -r .id)
  jenkins_sc=$(devlake POST "/plugins/jenkins/connections/$jenkins_id/scope-configs" '{"name":"fake-shop-dora","entities":["CICD"],"deploymentPattern":"deploy","productionPattern":"prod"}' | jq -r .id)
  devlake PUT "/plugins/jenkins/connections/$jenkins_id/scopes" "$(jq -n --argjson c "$jenkins_id" --argjson s "$jenkins_sc" \
    '{data: [{connectionId: $c, fullName: "fake-shop-build", name: "fake-shop-build", scopeConfigId: $s},
             {connectionId: $c, fullName: "fake-shop-deploy-prod", name: "fake-shop-deploy-prod", scopeConfigId: $s}]}')" > /dev/null
  argocd_token=$(argocd POST /api/v1/account/devlake/token '{"name":"devlake"}' | jq -r .token)
  argocd_id=$(devlake POST /plugins/argocd/connections "$(jq -n --arg t "$argocd_token" '{name: "fake-argocd", endpoint: "http://dora-argocd-control-plane:30080/api/v1/", token: $t, rateLimitPerHour: 0}')" | jq -r .id)
  argocd_sc=$(devlake POST "/plugins/argocd/connections/$argocd_id/scope-configs" '{"name":"fake-shop-web-dora","entities":["CICD"],"deploymentPattern":"fake-shop","productionPattern":"prod","envNamePattern":"prod"}' | jq -r .id)
  devlake PUT "/plugins/argocd/connections/$argocd_id/scopes" "$(jq -n --argjson c "$argocd_id" --argjson s "$argocd_sc" --arg a "$ARGOCD_APP" \
    '{data: [{connectionId: $c, name: $a, scopeConfigId: $s}]}')" > /dev/null
  WEBHOOK_ID=$(devlake POST /plugins/webhook/connections '{"name":"fake-shop-webhook"}' | jq -r .id)
  log "connections: jenkins $jenkins_id, argocd $argocd_id, webhook $WEBHOOK_ID"
  while IFS='|' read -r i sha result build_no deploy_no duration; do
    post_pull_request "$i" "$sha"
    if is_incident "$i"; then post_incident "$i" "$duration" "$n"; n=$((n + 1)); fi
  done < "$RELEASE_LOG"
  write_people_and_reviews
  devlake POST /projects "$(jq -n --arg p "$PROJECT" '{name: $p, description: "fake shop for the DORA POC", enable: true,
    metrics: [{pluginName: "dora", pluginOption: {}, enable: true}]}')" > /dev/null
  blueprint_id=$(devlake GET "/projects/$PROJECT" | jq -r .blueprint.id)
  devlake PATCH "/blueprints/$blueprint_id" "$(jq -n --argjson j "$jenkins_id" --argjson a "$argocd_id" --argjson w "$WEBHOOK_ID" \
    --arg after "$(iso $(( NOW - 365 * 86400 )))" --arg app "$ARGOCD_APP" \
    '{timeAfter: $after, connections: [
       {pluginName: "jenkins", connectionId: $j, scopes: [{scopeId: "fake-shop-build"}, {scopeId: "fake-shop-deploy-prod"}]},
       {pluginName: "argocd", connectionId: $a, scopes: [{scopeId: $app}]},
       {pluginName: "webhook", connectionId: $w, scopes: []}]}')" > /dev/null
  devlake PUT /store/onboard "$(jq -n --arg p "$PROJECT" '{step: 4, records: [], done: true, projectName: $p}')" > /dev/null
  BLUEPRINT_ID=$blueprint_id
}

run_pipeline() {
  local pipeline_id status i
  pipeline_id=$(devlake POST "/blueprints/$BLUEPRINT_ID/trigger" '{"skipCollectors":false,"fullSync":true}' | jq -r .id)
  log "devlake pipeline $pipeline_id started"
  for i in $(seq 1 240); do
    status=$(devlake GET "/pipelines/$pipeline_id" | jq -r .status)
    case "$status" in
      TASK_COMPLETED) log "devlake pipeline $pipeline_id completed"; return 0 ;;
      TASK_FAILED|TASK_CANCELLED) fail "devlake pipeline $pipeline_id ended with $status" ;;
    esac
    sleep 1
  done
  fail "devlake pipeline $pipeline_id still $status"
}

wait_git
wait_for jenkins "$JENKINS/job/fake-shop-deploy-prod/api/json"
wait_for devlake "$DEVLAKE/projects"
wait_for argocd "$ARGOCD/api/version"
if [ "$(curl -s -o /dev/null -w '%{http_code}' "$DEVLAKE/projects/$PROJECT")" = "200" ]; then
  log "project $PROJECT already exists, nothing to seed"
  exit 0
fi
argocd_login
rm -rf "$WORK" "$RELEASE_LOG"
git clone -q "$GIT_URL" "$WORK"
cd "$WORK"
for i in $(seq 1 "$RELEASES"); do release "$i"; done
backdate_jenkins
backdate_argocd
configure_devlake
run_pipeline
log "done: $RELEASES releases over $SPAN_DAYS days, project $PROJECT ready for the DORA dashboards"
