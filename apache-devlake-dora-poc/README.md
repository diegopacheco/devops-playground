# apache-devlake-dora-poc

A POC of [Apache DevLake](https://devlake.apache.org/) v1.0.3 that shows the 4 DORA metrics for a fake app. Everything runs in podman containers: DevLake, MySQL, Grafana, a git server holding a small Java app, a real Jenkins that builds and deploys it, and a seeder that plays a dev team. The seeder ships 12 releases, breaks 2 deploys, opens 3 production incidents, wires DevLake to Jenkins and opens the DORA dashboard with real numbers.

## How it Works

1. `git-server` starts a `git daemon` with the `fake-shop` repo built from `fake-app/`.
2. `jenkins` boots with the git plugin, an `admin` user and 2 freestyle jobs: `fake-shop-build` and `fake-shop-deploy-prod`. Both clone the repo, compile `FakeShop.java` and run its selftest.
3. `seeder` pushes 12 commits named like merged PRs. After each push it runs the build job, then the deploy job. Releases 4 and 9 are deployed with `SIMULATE_FAILURE=true`, so the health check fails.
4. `seeder` creates a DevLake Jenkins connection with the scope config `deploymentPattern=deploy` and `productionPattern=prod`. Only `fake-shop-deploy-prod` builds count as production deployments.
5. `seeder` creates a DevLake webhook connection and posts 12 merged PRs (merge sha = the sha Jenkins deployed) and 3 incidents opened 1 second after releases 3, 7 and 10.
6. `seeder` creates the `fake-shop` project with the DORA metric on, adds both connections to its blueprint and runs the pipeline.
7. DevLake collects the Jenkins builds, the DORA plugin links PRs and incidents to deployments, and Grafana reads the result from MySQL.

## Architecture

![architecture](architecture.svg)

## Features

* Real Jenkins builds: DevLake collects deployments over the Jenkins REST API, the same way it does in production.
* Real git shas: every deployment carries the commit Jenkins checked out, so lead time links each PR to the deploy that shipped it.
* Failed deploys: 2 of 12 deploys fail, so the deployment list holds both results.
* Fake incidents: 3 incidents through the DevLake webhook give a change failure rate and a recovery time.
* Zero clicks: the seeder configures connections, scope config, project, blueprint and pipeline over the DevLake API.
* Idempotent seeding: the seeder exits at once when the `fake-shop` project already exists.

## Stack

* Apache DevLake v1.0.3 (`devlake`, `config-ui`, `devlake-dashboard`): the system under test.
* MySQL 8.4: the DevLake database.
* Grafana (inside `devlake-dashboard`): ships the DORA dashboards.
* Jenkins LTS on JDK 21 with the git plugin: the CI/CD source DevLake reads.
* Alpine 3.22 with `git-daemon`: smallest git server that speaks `git://`.
* Alpine 3.22 with bash, curl, jq, git: the seeder.
* Java 21: the fake app, compiled by Jenkins with no build tool.
* podman and podman-compose: run everything.

## Contracts and APIs

DevLake API calls made by `seeder/seed.sh` against `http://devlake:8080`:

| Method | Path | Why |
|---|---|---|
| POST | `/plugins/jenkins/connections` | Jenkins connection to `http://jenkins:8080/` |
| POST | `/plugins/jenkins/connections/:id/scope-configs` | Marks `deploy` builds as deployments and `prod` as production |
| PUT | `/plugins/jenkins/connections/:id/scopes` | Adds the 2 Jenkins jobs |
| POST | `/plugins/webhook/connections` | Webhook connection for PRs and incidents |
| POST | `/plugins/webhook/connections/:id/pull_requests` | 12 merged PRs |
| POST | `/plugins/webhook/connections/:id/issues` | 3 issues with `type: INCIDENT` |
| POST | `/projects` | `fake-shop` project with the `dora` metric |
| PATCH | `/blueprints/:id` | Adds both connections to the project blueprint |
| POST | `/blueprints/:id/trigger` | Runs the pipeline |
| PUT | `/store/onboard` | Skips the onboarding page in the UI |

Jenkins calls: `GET /crumbIssuer/api/json`, `POST /job/:job/build`, `POST /job/:job/buildWithParameters?SIMULATE_FAILURE=`, then the queue item and build JSON until the build ends.

## Design Decisions

* Lead time needs a production deployment whose `commit_sha` equals the PR `merge_commit_sha`. That is why the app lives in a real git repo and Jenkins uses the git SCM: DevLake reads the sha from the Jenkins `BuildData` action.
* PRs and incidents come from the webhook plugin, because DevLake has no Gitea or git daemon plugin and the POC must stay offline.
* Incidents are opened 1 second after their release finishes. DevLake links an incident to the last successful production deployment before it, so the timing decides which deploy gets the blame.
* Jenkins builds cannot be backdated, so all 12 deploys land on the same day. The dashboard shows deployment frequency as 1 deployment day per month (medium).

## Result

| DORA metric | Value | Level |
|---|---|---|
| Deployment frequency | 1 deployment day per month | medium |
| Median lead time for changes | 12.0 hours | elite |
| Change failure rate | 30% (3 of 10 successful deploys) | low |
| Failed deployment recovery time | 0.7 hours | elite |

## How to Run

Needs podman, podman-compose and a running podman machine.

```bash
./scripts/setup.sh
./scripts/build-all.sh
./scripts/start-all.sh
podman logs -f dora-seeder
./scripts/test-all.sh
./scripts/ui.sh
```

The seeder takes about 1 minute. Logins: Jenkins `admin/admin`, Grafana opens as anonymous viewer.

`./scripts/test-all.sh` output:

```
PASS seeder finished without errors
PASS 10 successful production deployments feed deployment frequency
PASS 2 failed production deployments are recorded
PASS the CI build job is never counted as a deployment
PASS every deployment carries the git sha Jenkins built
PASS 10 merged PRs are matched to the deployment that shipped them for lead time
PASS incidents are tied to the deployments that caused them (3, 7, 10) for change failure rate
PASS 3 incidents are resolved so recovery time can be measured
PASS devlake ui opens on the fake-shop project instead of the onboarding page
PASS grafana serves the DORA dashboard
```

To seed again from zero, stop everything and remove the volumes:

```bash
./scripts/stop-all.sh
podman volume ls -q | grep '^devlake-dora-poc_' | xargs podman volume rm
./scripts/start-all.sh
```

## Printscreens

### DORA dashboard

![dora dashboard](printscreens/dora-dashboard.png)

The DevLake DORA dashboard for `fake-shop`. 10 successful deploys, a median lead time of 12 hours from PR opened to deployed, 30% change failure rate from 3 incidents and 0.7 hours median recovery time.

### DevLake projects

![devlake projects](printscreens/devlake-projects.png)

The `fake-shop` project the seeder created, with the `fake-jenkins` and `fake-shop-webhook` connections and a succeeded run.

### DevLake project pipeline

![devlake project](printscreens/devlake-project-fake-shop.png)

The blueprint pipeline: one task per Jenkins job, then the DORA task that computes the metrics.

### DevLake connections

![devlake connections](printscreens/devlake-connections.png)

The connections page with the Jenkins connection in place.

### Jenkins deploy job

![jenkins deploy job](printscreens/jenkins-deploy-job.png)

`fake-shop-deploy-prod` with 12 builds. Builds 4 and 9 failed on purpose.

### Jenkins failed deploy

![jenkins failed deploy](printscreens/jenkins-failed-deploy.png)

Build 4 console: Jenkins clones the repo, compiles and tests the app, starts the rollout and fails the production health check.

## Scripts

All scripts live in `scripts/` and run from any directory of the repository.

| Script | What it does |
|---|---|
| `./scripts/setup.sh` | Checks the tools, starts the podman machine and pulls the images |
| `./scripts/build-all.sh` | Builds the git-server, jenkins and seeder images |
| `./scripts/start-all.sh` | Starts every service, starts the seeder and prints the full link of each service |
| `./scripts/status.sh` | Shows every service port as UP or DOWN, plus the seeder state |
| `./scripts/test-all.sh` | Runs every test suite |
| `./scripts/integration-test.sh` | Checks the DevLake data behind each DORA metric |
| `./scripts/ui.sh` | Opens DevLake, the DORA dashboard and Jenkins in the browser |
| `./scripts/stop-all.sh` | Stops every service and keeps the data volumes |
| `./scripts/sql-console.sh` | Opens a MySQL console on the DevLake `lake` database |

Ports are declared in `scripts/ports.env`.

| Service | Link |
|---|---|
| DevLake config UI | http://localhost:4000 |
| DevLake API | http://localhost:8080/projects |
| DORA dashboard | http://localhost:3002/d/qNo8_0M4z |
| Jenkins | http://localhost:8090 |
| Fake app git repo | git://localhost:9418/fake-shop.git |
