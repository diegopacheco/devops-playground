# apache-devlake-dora-poc

A POC of [Apache DevLake](https://devlake.apache.org/) v1.0.3 that fills every DORA dashboard with 6 months of data from a fake app. Everything runs in podman: DevLake, MySQL, Grafana, a git server, a real Jenkins, and Argo CD v3.6.6 inside a kind cluster. A seeder container plays the dev team. It ships 52 releases through Jenkins and Argo CD, breaks 6 Jenkins deploys, opens 9 incidents, adds 2 teams with 4 developers, reviews every PR, and wires all 3 sources into one DevLake project.

## How it Works

1. `git-server` serves the `fake-shop` repo (`fake-app/`): a Java class for Jenkins and a `k8s/` folder for Argo CD.
2. `start-all.sh` starts the compose stack, creates the kind cluster `dora-argocd`, installs Argo CD, joins the kind node to the compose network and registers the Argo CD app `fake-shop-web-prod`.
3. For each of 52 releases the seeder pushes a commit, asks Argo CD to sync that sha, runs the Jenkins build job, then the Jenkins deploy job. Every 9th Jenkins deploy fails its health check.
4. The seeder moves each release onto its own day over the last 170 days, about 2 days per week. It rewrites the Jenkins build timestamps through the script console and patches the Argo CD sync history.
5. The seeder posts 52 merged PRs and 9 incidents through the DevLake webhook. It writes into the DevLake domain tables what the webhook can't carry: PR commits, PR reviews, commit authors, users and teams.
6. The seeder creates the `fake-shop` project with Jenkins, Argo CD and webhook connections, then runs the pipeline. The DORA plugin links PRs and incidents to deployments.
7. Grafana reads the result from MySQL. All 10 DORA, Jenkins and Argo CD dashboards show data over their default "last 6 months" range.

## Architecture

![architecture](architecture.svg)

## Features

* Deployment frequency over 6 months: deploys on about 2 days per week, so no month is empty and the median is real (2 deployment days per week, high).
* 2 deployment sources: Jenkins deploys the API, Argo CD deploys the web app to Kubernetes, both from the same git shas.
* Lead time breakdown: every PR has a first commit, a first review, a merge and a deploy. So coding, pickup, review and deploy time all show up.
* Change failure rate: 9 incidents, each tied to the deployment just before it.
* Recovery time: every incident is resolved in the past. Recovery times range from 35 minutes to 21 hours.
* DORA by team: commits, PRs and incidents map to 4 users in 2 teams (Checkout Squad and Catalog Squad).
* Zero clicks: connections, scope configs, project, blueprint, pipeline and onboarding are all set over the API.
* Runs once: the seeder exits at once when the `fake-shop` project already exists.

## Stack

* Apache DevLake v1.0.3 (`devlake`, `config-ui`, `devlake-dashboard`): the system under test.
* MySQL 8.4: the DevLake database.
* Grafana inside `devlake-dashboard`: ships the DORA dashboards.
* Jenkins LTS on JDK 21 with the git plugin: CI and API deploys.
* Argo CD v3.6.6 on kind: GitOps deploys of the web app.
* nginx 1.29 alpine: the fake web app Argo CD deploys.
* Alpine 3.22 with `git-daemon`: git server over `git://`.
* Alpine 3.22 with bash, curl, jq, git, kubectl and the MariaDB client: the seeder.
* podman, podman-compose and kind: run everything.

## Contracts and APIs

DevLake API calls made by `seeder/seed.sh` against `http://devlake:8080`:

| Method | Path | Why |
|---|---|---|
| POST | `/plugins/jenkins/connections` | Jenkins connection |
| POST | `/plugins/jenkins/connections/:id/scope-configs` | `deploy` builds are deployments, `prod` is production |
| PUT | `/plugins/jenkins/connections/:id/scopes` | The 2 Jenkins jobs |
| POST | `/plugins/argocd/connections` | Argo CD connection with a `devlake` API token |
| POST | `/plugins/argocd/connections/:id/scope-configs` | `fake-shop-web-prod` syncs are production deployments |
| PUT | `/plugins/argocd/connections/:id/scopes` | The Argo CD application |
| POST | `/plugins/webhook/connections` | Webhook connection for PRs and incidents |
| POST | `/plugins/webhook/connections/:id/pull_requests` | 52 merged PRs |
| POST | `/plugins/webhook/connections/:id/issues` | 9 issues with `type: INCIDENT` |
| POST | `/projects` | `fake-shop` project with the `dora` metric |
| PATCH | `/blueprints/:id` | 3 connections and `timeAfter` 1 year back |
| POST | `/blueprints/:id/trigger` | Runs the pipeline |
| PUT | `/store/onboard` | Skips the onboarding page |

Argo CD calls: `POST /api/v1/session`, `POST /api/v1/applications/fake-shop-web-prod/sync` with the release sha, `GET /api/v1/applications/fake-shop-web-prod` until the sync ends, `POST /api/v1/account/devlake/token`.

Jenkins calls: `POST /job/:job/build`, `POST /job/:job/buildWithParameters?SIMULATE_FAILURE=`, `POST /scriptText` to backdate builds.

Direct SQL into the DevLake `lake` database: `teams`, `users`, `team_users`, `accounts`, `user_accounts`, `commits`, `pull_request_commits`, `pull_request_comments`.

## Design Decisions

* Why deployment frequency showed 0 before: the panel takes the median of deploy days per month over the 6-month range. All deploys landed in 1 month, so 5 of 6 months were 0 and the median was 0. Now every month has deploys.
* Why recovery time showed no data before: the panel only counts incidents resolved inside the time range, and the old incidents were resolved in the future. Now every date is in the past.
* Jenkins and Argo CD can't create builds or syncs in the past. The seeder runs them for real, then rewrites their timestamps. DevLake reads the rewritten times through the normal Jenkins and Argo CD APIs.
* Lead time needs a production deployment whose `commit_sha` equals the PR `merge_commit_sha`. Jenkins reads the sha from its git checkout, Argo CD from the sync revision.
* The webhook API can't carry PR commits, reviews or team members. DevLake normally gets those from GitHub or GitLab, so the seeder writes them into the same domain tables those plugins fill.
* The kind node joins the compose network, so DevLake reaches Argo CD at `dora-argocd-control-plane:30080`. A selector-less Service points Argo CD at the git server's IP.
* Argo CD and Grafana allow anonymous read-only access, so screenshots and browsing need no password.

## Result

Default Grafana range, last 6 months, DORA report 2023:

| DORA metric | Value | Level |
|---|---|---|
| Deployment frequency | 2 deployment days per week | high |
| Median lead time for changes | 32.5 hours | high |
| Change failure rate | 9.2% | high |
| Failed deployment recovery time | 3.5 hours | high |

Lead time breakdown: coding 14.5 hours, pickup 5.5 hours, review 10.3 hours, deploy 2 hours. The average PR cycle time is 1.35 days.

## How to Run

Needs podman, podman-compose, kind, kubectl and jq, plus a running podman machine.

```bash
./scripts/setup.sh
./scripts/build-all.sh
./scripts/start-all.sh
podman logs -f dora-seeder
./scripts/test-all.sh
./scripts/ui.sh
```

A first start takes about 90 seconds, and the seeder takes about 4 minutes more. Logins: Jenkins `admin/admin`. Grafana and Argo CD open read-only without a login. The Argo CD admin password is in `.run/argocd-admin-password`.

`./scripts/test-all.sh` output:

```
PASS seeder finished without errors
PASS 46 successful Jenkins production deployments
PASS 6 failed Jenkins production deployments
PASS 52 ArgoCD production syncs of fake-shop-web-prod
PASS the CI build job is never counted as a deployment
PASS Jenkins and ArgoCD deploy the same git shas
PASS every one of the last 6 months has production deployments, so the monthly median is not 0
PASS no deployment, PR or incident sits in the future
PASS all 52 merged PRs have coding, pickup, review and deploy time, since ArgoCD shipped even the Jenkins failures
PASS 9 incidents are tied to the deployment that caused them
PASS every production deployment maps to a team through its commit author
PASS devlake ui opens on the fake-shop project instead of the onboarding page
PASS DORA panel Deployment Frequency is not low: 2 deployment days per week(high)
PASS DORA panel Median Lead Time for Changes has a level: 32.5(high)
PASS DORA panel Change Failure Rate has a level: 9.2%(high)
PASS DORA panel Failed Deployment Recovery Time has a level: 3.5(high)
```

The 4 `DORA panel` checks run the real panel SQL through the Grafana API with the default 6-month range, so they see what the dashboard shows.

To seed again from zero:

```bash
./scripts/stop-all.sh
podman volume ls -q | grep '^devlake-dora-poc_' | xargs podman volume rm
KIND_EXPERIMENTAL_PROVIDER=podman kind delete cluster --name dora-argocd
./scripts/start-all.sh
```

## Printscreens

### DORA

![dora dashboard](printscreens/dora-dashboard.png)

All 4 DORA metrics at "high", with monthly bars for deploys, lead time, change failure rate and recovery time.

### DORA by team

![dora by team](printscreens/dora-by-team.png)

The same 4 metrics, split by team through commit authors, PR authors and incident assignees.

### DORA details: deployment frequency

![deployment frequency](printscreens/dora-details-deployment-frequency.png)

Every Jenkins and Argo CD deployment, deploys per day, week, month and 6 months, plus the medians behind the rating.

### DORA details: lead time for changes

![lead time](printscreens/dora-details-lead-time.png)

PR cycle time split into coding, pickup, review and deploy time, with one row per PR.

### DORA details: change failure rate

![change failure rate](printscreens/dora-details-change-failure-rate.png)

The 9 deployments that caused incidents, out of 98 successful deployments, and the timeline of deploys and incidents.

### DORA details: failed deployment recovery time

![recovery time](printscreens/dora-details-recovery-time.png)

Each incident with the deployment that caused it, when it was resolved, and its recovery time.

### DORA details: time to restore service

![time to restore](printscreens/dora-details-time-to-restore.png)

The 2021 DORA metric: median time from incident opened to incident resolved.

### DORA validation

![dora validation](printscreens/dora-validation.png)

DevLake's step-by-step check of every DORA number against the raw tables. Its change failure rate figure uses another formula and reads 0-5%.

### Jenkins dashboard

![jenkins dashboard](printscreens/grafana-jenkins.png)

100 Jenkins builds over 6 months: 94 passed, 6 failed.

### Argo CD dashboard

![argocd dashboard](printscreens/grafana-argocd.png)

Deployments per month, success rate, durations and the images Argo CD deployed.

### DevLake projects

![devlake projects](printscreens/devlake-projects.png)

The `fake-shop` project and its connections.

### DevLake project pipeline

![devlake project](printscreens/devlake-project-fake-shop.png)

The pipeline that collects Argo CD and both Jenkins jobs, then runs the DORA task.

### Argo CD application

![argocd app](printscreens/argocd-app.png)

`fake-shop-web-prod` synced to release 52, with the old ReplicaSets that earlier releases left behind.

### Jenkins deploy job

![jenkins deploy job](printscreens/jenkins-deploy-job.png)

`fake-shop-deploy-prod` builds spread over months after backdating. Build 49 is one of the 6 failures.

### Jenkins failed deploy

![jenkins failed deploy](printscreens/jenkins-failed-deploy.png)

Build 4 console: clone, compile, test, roll out, then a failed production health check.

## Scripts

All scripts live in `scripts/` and run from any directory of the repository.

| Script | What it does |
|---|---|
| `./scripts/setup.sh` | Checks the tools, starts the podman machine and pulls the images |
| `./scripts/build-all.sh` | Builds the git-server, jenkins and seeder images |
| `./scripts/start-all.sh` | Starts the compose stack, kind and Argo CD, starts the seeder and prints every link |
| `./scripts/status.sh` | Shows every service port as UP or DOWN, plus the seeder state |
| `./scripts/test-all.sh` | Runs every test suite |
| `./scripts/integration-test.sh` | Checks the data behind each DORA metric and the real DORA panel values |
| `./scripts/ui.sh` | Opens DevLake, the DORA dashboard, Jenkins and Argo CD in the browser |
| `./scripts/stop-all.sh` | Stops the kind node and the compose stack, keeps the data |
| `./scripts/sql-console.sh` | Opens a MySQL console on the DevLake `lake` database |

Ports are declared in `scripts/ports.env`.

| Service | Link |
|---|---|
| DevLake config UI | http://localhost:4000 |
| DevLake API | http://localhost:8080/projects |
| DORA dashboard | http://localhost:3002/d/qNo8_0M4z |
| Jenkins | http://localhost:8090 |
| Argo CD | http://localhost:8085 |
| Fake app git repo | git://localhost:9418/fake-shop.git |
