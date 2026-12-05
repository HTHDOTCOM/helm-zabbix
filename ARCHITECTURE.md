# ARCHITECTURE.md — zabbix Helm chart

Audience: an engineer who has never seen this chart. Every non-obvious claim cites the file it comes from. Zabbix concepts are described only as far as this repo's own docs do; anything beyond that is tagged *general Zabbix knowledge, not from repo*.

## 1. Purpose and versions

| Fact | Value | Source |
|---|---|---|
| Chart name | `zabbix` | charts/zabbix/Chart.yaml |
| Chart version | `8.0.1` | charts/zabbix/Chart.yaml |
| appVersion (Zabbix) | `8.0.0` | charts/zabbix/Chart.yaml |
| Default image tag | `zabbixImageTag: ubuntu-8.0.0` | charts/zabbix/values.yaml |
| Kubernetes requirement | `kubeVersion: ">=1.34.0-0"` (docs say "Kubernetes cluster 1.34+") | charts/zabbix/Chart.yaml, charts/zabbix/README.md.gotmpl |
| Helm requirement | Helm 4.0+ (tested only with Helm 4; `mise.toml` pins helm 4.3.1) | charts/zabbix/README.md.gotmpl, mise.toml |
| Database | PostgreSQL only (15–18, optionally TimescaleDB 2.20–2.29; default PostgreSQL 18). No MySQL/MariaDB, ever planned | charts/zabbix/README.md.gotmpl, charts/zabbix/values.yaml |
| License | Apache-2.0 | LICENSE, charts/zabbix/artifacthub-pkg.yml |

The chart deploys Zabbix Server, Zabbix Agent, Zabbix Web frontend, Zabbix Web Service, optionally Zabbix Proxy, Zabbix Java Gateway, a WebDriver (Selenium) for browser monitoring, and optionally a bundled PostgreSQL StatefulSet (charts/zabbix/templates/).

## 2. Component map

One row per template file under `charts/zabbix/templates/`. `<fullname>` is the release-qualified name from the `zabbix.fullname` helper (charts/zabbix/templates/_helpers.tpl).

| Template | Kind | What it runs | Container port(s) | Talks to | Enabled by |
|---|---|---|---|---|---|
| deployment-zabbix-server.yaml | Deployment | Zabbix Server (+ optional `ha-labels-sidecar` and `zabbix-agent` sidecars) | 10051 `zabbix-server`, 10052 `zabbix-jmx`, 10050 (agent sidecar) | PostgreSQL, Web Service, Java Gateway, WebDriver | `zabbixServer.enabled` (default true) |
| statefulset-zabbix-proxy.yaml | StatefulSet | Zabbix Proxy (SQLite3) (+ optional agent sidecar) | 10051 `zabbix-proxy`, 10050 (agent sidecar) | Zabbix Server (active mode) or monitored devices (passive mode) | `zabbixProxy.enabled` (default false) |
| daemonset-zabbix-agent.yaml | DaemonSet | Zabbix Agent 2, one per node | 10050 `zabbix-agent` | Zabbix Server / Proxy (passive checks) | `zabbixAgent.enabled && zabbixAgent.runAsDaemonSet` |
| deployment-zabbix-web.yaml | Deployment | Zabbix Web frontend (nginx) | `zabbixWeb.port` (8080) `zabbix-web` | PostgreSQL, Zabbix Server (via DB config) | `zabbixWeb.enabled` (default true) |
| deployment-zabbix-webservice.yaml | Deployment | Zabbix Web Service (process for communication with external web services) | 10053 `webservice` | Called by Zabbix Server (`ZBX_WEBSERVICEURL`) | `zabbixWebService.enabled` (default true) |
| deployment-zabbix-java-gateway.yaml | Deployment | Zabbix Java Gateway | 10052 `zabbix-java-gw` | Called by Zabbix Server / Proxy | `zabbixJavaGateway.enabled` (default false) |
| deployment-webdriver.yaml | Deployment | Selenium standalone Chrome (WebDriver) | `webdriver.port1` (4444), `webdriver.port2` (7900) | Called by Zabbix Server (`ZBX_WEBDRIVERURL`) | `zabbixBrowserMonitoring.enabled && ...webdriver.enabled` |
| statefulset-postgresql.yaml | StatefulSet | PostgreSQL (or TimescaleDB) | 5432 `db` | Zabbix Server, Zabbix Web | `postgresql.enabled` (default true) |
| service.yaml | Service ×10 | 8 component Services + 2 headless Services (see §5) | — | — | per component |
| secret-db-access.yaml | Secret | `<fullname>-db-access` DB credentials | — | Read by all DB clients | created when `postgresAccess.existingSecretName` is empty |
| job-create-upgrade-db.yaml | Job (hook) | DB schema create/upgrade + HA reconciliation | — | PostgreSQL, Kubernetes API | `zabbixServer.enabled && zabbixServer.zabbixServerHA.enabled` |
| serviceaccount-create-upgrade-db.yaml | ServiceAccount (hook) | SA of the DB job | — | — | same as job |
| role-create-upgrade-db.yaml | Role (hook) | Job permissions: deployments get/list, deployments/scale get/update/patch, pods get/list | — | — | same as job |
| rolebinding-create-upgrade-db.yaml | RoleBinding (hook) | Binds the Role to the job SA | — | — | same as job |
| role-ha-helper.yaml | Role | HA labels sidecar: pods patch/get/list | — | — | `zabbixServer.enabled && zabbixServer.zabbixServerHA.enabled` |
| rolebinding-ha-helper.yaml | RoleBinding | Binds ha-helper Role to the Zabbix Server pods' ServiceAccount | — | — | same |
| cronjob-hanodes-autoclean.yaml | CronJob | `psql` DELETE of stale `ha_node` rows (status 1/2 older than `deleteOlderThanSeconds`, default 3600) | — | PostgreSQL | `zabbixServer.enabled && zabbixServer.haNodesAutoClean.enabled` (default true) |
| clusterrole.yaml / clusterrole-binding.yaml | ClusterRole/Binding | Read-only get/list on nodes, pods, services, namespaces, endpoints, events, jobs, cronjobs, endpointslices, statefulsets, deployments, daemonsets + `/metrics` etc. | — | — | `rbac.create` (default true) |
| serviceaccount.yaml | ServiceAccount | `<fullname>` SA used by all workloads | — | — | `serviceAccount.create` (default true) or HA enabled |
| ingress.yaml | Ingress | Exposes `<fullname>-zabbix-web` | — | — | `ingress.enabled` (default false) |
| extra-manifests.yaml | (any) | Renders arbitrary user manifests from `extraManifests` via `zabbix.tools.render` (`tpl` when the value contains `{{`) | — | — | non-empty `extraManifests` |
| NOTES.txt | — | Post-install access instructions (ingress URL / NodePort / LoadBalancer / port-forward 8888; login Admin/zabbix) | — | — | always |
| tests/test-server-connection.yaml | Job (hook `test`) | `nc -vz <fullname>-zabbix-server <port>`; image from `helmTestJobs.serverConnection` (busybox:latest) | — | — | `zabbixServer.enabled` |
| tests/test-web-connection.yaml | Job (hook `test`) | `wget http://<fullname>-zabbix-web:<port>`; image from `helmTestJobs.webConnection` (busybox:latest) | — | — | `zabbixWeb.enabled` |

## 3. Runtime data flow

```mermaid
flowchart LR
    subgraph nodes["Kubernetes nodes"]
        subgraph agentds["Zabbix Agent DaemonSet (hostNetwork, optional)"]
            ag["zabbix-agent :10050"]
        end
        subgraph serverpod["Zabbix Server pod(s)"]
            zs["zabbix-server :10051 / :10052 jmx"]
            side["ha-labels-sidecar (HA only)"]
            ags["zabbix-agent sidecar :10050 (optional)"]
        end
        subgraph proxypod["Zabbix Proxy StatefulSet (optional)"]
            px["zabbix-proxy :10051 (SQLite3)"]
        end
        web["Zabbix Web :8080 (Service :80)"]
        wsvc["Zabbix Web Service :10053"]
        jgw["Java Gateway :10052 (optional)"]
        wd["WebDriver :4444/:7900 (optional)"]
        pg[("PostgreSQL :5432<br/>bundled or external")]
    end

    ag -- "passive checks (ZBX_PASSIVE_ALLOW)" --> zs
    ags -- "passive checks" --> zs
    px -- "active mode: connects to server (ZBX_PROXYMODE=0)" --> zs
    zs -- "passive mode: server connects to proxy (ZBX_PROXYMODE=1)" -.-> px
    zs --> pg
    web --> pg
    web -- "reads config; server address via DB" --> zs
    zs -- "ZBX_WEBSERVICEURL" --> wsvc
    zs -- "ZBX_JAVAGATEWAY" --> jgw
    zs -- "ZBX_WEBDRIVERURL" --> wd
    side -. "labels pod zabbix.com/server-ha-role=active/standby" .-> api["K8s API"]
```

- **Agents**: default mode is sidecar inside the Zabbix Server and Proxy pods (`zabbixAgent.runAsSidecar: true`); the DaemonSet mode (`runAsDaemonSet: true`) uses `hostNetwork: true` and mounts host `/proc`, `/sys` and `/` at `/hostfs/*` (charts/zabbix/templates/daemonset-zabbix-agent.yaml). Default agent settings: `ZBX_PASSIVE_ALLOW: true`, `ZBX_ACTIVE_ALLOW: false`, `ZBX_SERVER_HOST: 0.0.0.0/0` (charts/zabbix/values.yaml).
- **Server ↔ Proxy**: proxy mode `0` (active, default) — the proxy connects to the Zabbix Server; `ZBX_SERVER_HOST` may list HA nodes separated by `;` and the helper `zabbix.proxy.serverHost` appends `zabbixProxy.ZBX_SERVER_PORT` to each node lacking a port. Mode `1` (passive) — `ZBX_SERVER_HOST` is a comma-separated list of allowed addresses/CIDRs used as-is, because the proxy refuses to start with a port in it (charts/zabbix/templates/_helpers.tpl, charts/zabbix/README.md.gotmpl).
- **Server HA** (charts/zabbix/README.md.gotmpl "Native Zabbix Server High Availability"): native Zabbix hot-standby via heartbeat rows in the `ha_node` DB table. Pods set `shareProcessNamespace: true` and `ZBX_AUTOHANODENAME=hostname`; the HA labels sidecar counts zabbix_server processes and labels its pod `zabbix.com/server-ha-role=active|standby`; the Zabbix Server Service selects only `active` pods (charts/zabbix/templates/service.yaml). The `haNodesAutoClean` CronJob deletes stale rows (`status in (1,2)` older than `deleteOlderThanSeconds`, default 3600 s, schedule `0 1 * * *`) (charts/zabbix/templates/cronjob-hanodes-autoclean.yaml, charts/zabbix/values.yaml).

### Install / upgrade hook order (HA enabled)

```mermaid
sequenceDiagram
    participant H as Helm / Argo CD
    participant K as Kubernetes API
    participant J as Job create-upgrade-db
    participant D as PostgreSQL (external)
    H->>K: hooks weight -10: ServiceAccount, Role, RoleBinding create-upgrade-db
    H->>K: hook weight -5: Job create-upgrade-db
    K->>J: starts job pod
    J->>D: create schema if missing / upgrade schema
    J->>K: scale Zabbix Server Deployment to 0 when needed (major upgrade, standalone→HA)
    J->>D: reconcile ha_node table
    J-->>H: job completed (hooks deleted: before-hook-creation,hook-succeeded)
    H->>K: apply regular resources (Deployment with replicaCount, Services, ...)
```

The job's ServiceAccount/Role/RoleBinding are hooks with weight `-10` so they exist before the job (weight `-5`) runs — regular resources don't exist yet when pre-install/pre-upgrade hooks run (charts/zabbix/templates/serviceaccount-create-upgrade-db.yaml). The job decides install vs upgrade by checking whether the Zabbix Server Deployment exists (`HELM_HOOK_TYPE=auto`), never via `.Release.IsUpgrade`, which is always false under Argo CD / `helm template` (charts/zabbix/templates/job-create-upgrade-db.yaml).

## 4. Database access model

All DB connection settings live in `postgresAccess` (charts/zabbix/values.yaml):

- **Generated secret (default)**: when `postgresAccess.existingSecretName` is empty, the chart creates Secret `<fullname>-db-access` with keys named by `secretHostKey` (`host`), `secretPortKey` (`port`), `secretUserKey` (`user`), `secretPasswordKey` (`password`), `secretDBKey` (`dbname`) and optionally `secretSchemaKey`. It carries `helm.sh/resource-policy: keep`, so it survives `helm uninstall`. Without `postgresAccess.password`, the password is generated once (`randAlphaNum 16`) and preserved across upgrades via a `lookup` of the existing secret (charts/zabbix/templates/secret-db-access.yaml).
- **Existing secret**: set `postgresAccess.existingSecretName` to a secret managed outside the chart (e.g. generated by CNPG or PGO); the chart then references its keys via `secretKeyRef` and never creates its own secret (charts/zabbix/templates/_helpers.tpl).
- **Env var generation**: the single helper `zabbix.postgresAccess.variables` produces the env vars for every DB client, branching on a context argument: `db_client` (autoclean CronJob) gets `PGHOST`/`PGPORT`/`PGUSER`/`PGPASSWORD`/`PGDATABASE`; `db_init_upgrade` (the hook Job) gets literal values when no existing secret is used (pre-install hooks can't rely on the chart's own secret); everything else gets `DB_SERVER_HOST`/`DB_SERVER_PORT`/`POSTGRES_USER`/`POSTGRES_PASSWORD`/`POSTGRES_DB` via `secretKeyRef` (charts/zabbix/templates/_helpers.tpl).
- **Internal vs external PostgreSQL**: `postgresql.enabled: true` (default) deploys the bundled StatefulSet and forces host `<fullname>-postgresql`, port `postgresql.service.port` (5432). `postgresql.enabled: false` means an external database configured through `postgresAccess.host/port/user/password/database/schema`. **HA and the bundled database are mutually exclusive** — a `fail` in the job template blocks `zabbixServer.zabbixServerHA.enabled=true` together with `postgresql.enabled=true`, because the DB must exist before the pre-install/pre-upgrade hook runs (charts/zabbix/templates/job-create-upgrade-db.yaml).
- **TimescaleDB**: supported by swapping `postgresql.image.repository` to `timescale/timescaledb` (e.g. tag `2.29.2-pg18`) and enabling `ENABLE_TIMESCALEDB` via `zabbixServer.extraEnv` (charts/zabbix/values.yaml comments).
- **Persistence caveat**: the bundled PostgreSQL has `postgresql.persistence.enabled: false` by default — data is lost when the pod is removed. The chart docs explicitly warn about this (charts/zabbix/README.md.gotmpl "PostgreSQL").

## 5. Services and networking

From charts/zabbix/templates/service.yaml (all names `<fullname>-…`):

| Service | Port → targetPort | Notes |
|---|---|---|
| `-zabbix-server` | `zabbixServer.service.port` (10051) → 10051; 10052 → 10052 | With HA, selector adds `<haLabelsSidecar.labelName>: "active"` so only the active node receives traffic |
| `-zabbix-agent` | 10050 → 10050 | Only when agent runs as DaemonSet |
| `-zabbix-web` | `zabbixWeb.service.port` (80) → `zabbixWeb.port` (8080) | Frontend; Ingress backend |
| `-zabbix-webservice` | 10053 → 10053 | |
| `-zabbix-proxy` | 10051 → 10051 | |
| `-zabbix-proxy-headless` | 10051 → 10051 | `clusterIP: None`, `publishNotReadyAddresses: true`; StatefulSet `serviceName` — gives pods stable DNS names |
| `-postgresql` | 5432 → 5432 | |
| `-postgresql-headless` | 5432 → 5432 | StatefulSet `serviceName` |
| `-java-gateway` | 10052 → 10052 | Name is fixed `-java-gateway`, independent of `zabbixJavaGateway.ZBX_JAVAGATEWAY` (which names the Deployment/containers) |
| `-<webdriver.name>` (chrome) | 4444 → 4444, 7900 → 7900 | |

Exposing Zabbix: Ingress (`ingress.enabled`, backend `<fullname>-zabbix-web`), NodePort/LoadBalancer on the web Service, or `kubectl port-forward service/zabbix-zabbix-web 8888:80` (charts/zabbix/templates/NOTES.txt, charts/zabbix/README.md.gotmpl). `zabbixServer.hostPort`/`hostIP` optionally bind 10051/10052 directly on nodes (charts/zabbix/templates/deployment-zabbix-server.yaml).

## 6. Configuration model

- **Per-component pattern** (charts/zabbix/values.yaml): every component key (`zabbixServer`, `zabbixProxy`, `zabbixAgent`, `zabbixWeb`, `zabbixWebService`, `zabbixJavaGateway`, `zabbixBrowserMonitoring`, `postgresql`) has `enabled`, `image` (`repository`/`tag`/`pullPolicy`/`pullSecrets`), `resources`, `service`, `extraEnv`, `extraVolumes`/`extraVolumeMounts`, `extraContainers`/`extraInitContainers`, `extraPodSpecs`, `extraDeployment*`/`extraStatefulSet*`/`extraDaemonSet*` annotations/labels, `extraPodAnnotations`/`extraPodLabels`, `securityContext`, probes, `nodeSelector`. Component `image.tag: null` falls back to `zabbixImageTag`.
- **Global**: `global.imagePullSecrets` and `global.commonLabels` (merged into every resource by the `zabbix.labels` helper). `tolerations`, `affinity`, `securityContext` are global; `zabbixProxy.affinity` replaces the global one for the proxy only (charts/zabbix/values.yaml, charts/zabbix/templates/statefulset-zabbix-proxy.yaml). Note: the top-level `securityContext` key is defined in values.yaml but not referenced by any template (verified by grep).
- **Labels/naming**: all resources get `app.kubernetes.io/name`, `instance`, `helm.sh/chart`, `version`, `managed-by` plus `app.kubernetes.io/component: <server|proxy|agent|web|webservice|java-gateway|webdriver|postgresql|create-upgrade-db>` (charts/zabbix/templates/_helpers.tpl and per-template files).
- **extraManifests**: arbitrary manifests rendered through `zabbix.tools.render` — plain YAML or Go-template strings needing `tpl` (charts/zabbix/templates/extra-manifests.yaml).
- **Undocumented overrides**: `nameOverride` and `fullnameOverride` are read by the helpers but are not defined in values.yaml (standard Helm convention).

## 7. Lifecycle

- **Install**: pre-install hooks (HA only, §3) → regular resources → NOTES.txt. `helm test` runs the two test Jobs, whose images and settings come from `helmTestJobs` (`webConnection`, `serverConnection`, `nodeSelector`; default busybox:latest) (charts/zabbix/values.yaml).
- **Upgrade**: pre-upgrade hooks run first; the DB job scales the Server Deployment down for major schema upgrades or standalone→HA transitions, and Helm/Argo CD restore replicas afterwards (charts/zabbix/README.md.gotmpl).
- **Uninstall**: `helm uninstall` removes regular resources; the `-db-access` Secret is kept (`helm.sh/resource-policy: keep`); PVCs are not deleted by default (charts/zabbix/templates/secret-db-access.yaml, charts/zabbix/README.md.gotmpl breaking changes 7.0.0).
- **Breaking changes by major chart version** (charts/zabbix/README.md.gotmpl "Breaking changes of this helm chart"):
  - **8.0.0**: StatefulSet `serviceName` changed to the new headless Services — `serviceName` is immutable, so `kubectl delete statefulset --cascade=orphan <release>-postgresql <release>-zabbix-proxy` is required before upgrading; PostgreSQL default tag 16→18; `ZBX_SERVER_PORT` only appended in active proxy mode; `zabbixProxy.ZBX_DEBUGLEVEL` default 4→3 (alpine-8.0.0 proxy crashes at 4); Java Gateway Service name fixed to `<release>-java-gateway`.
  - **7.0.0**: `postgresAccess` reworked (`existingSecretName`, `secret*Key`); all labels unified to Helm standards — selector labels are immutable, so reinstall was required; `extra*` renames; agent DaemonSet defaults to `hostNetwork: true`.
  - **6.1.0**: removed IngressRoute/Route/karpenter support; added `extraManifests`; configurable secret keys; non-`public` schema support.
  - **6.0.0**: new native HA implementation. **5.0.0/4.0.0**: PostgreSQL 16/15 + Zabbix 7/6, camelCase value renames. **3.0.0/2.0.0/1.0.0**: central DB credentials, optional components.

## 8. Security

- **ServiceAccounts**: `<fullname>` for all workloads (created when `serviceAccount.create` or HA is on; `automountServiceAccountToken` configurable) and `<fullname>-create-upgrade-db` for the hook Job (charts/zabbix/templates/serviceaccount.yaml, serviceaccount-create-upgrade-db.yaml).
- **ClusterRole** (read-only, `rbac.create`): lets Zabbix Server discover nodes/pods/etc. for Kubernetes-native monitoring; extendable via `rbac.additionalRulesForClusterRole` (charts/zabbix/templates/clusterrole.yaml).
- **Namespaced Roles**: `-ha-helper` (pods patch/get/list) for the HA labels sidecar to label its own pod; `-create-upgrade-db` (deployments get/list, deployments/scale get/update/patch, pods get/list) for the DB job to scale the Server Deployment (charts/zabbix/templates/role-ha-helper.yaml, role-create-upgrade-db.yaml).
- **hostNetwork**: only the agent DaemonSet, default `zabbixAgent.hostNetwork: true`, with `dnsPolicy: ClusterFirstWithHostNet`; host `/proc`, `/sys` and (with `hostRootFsMount: true`) `/` mounted read-only at `/hostfs/*` (charts/zabbix/templates/daemonset-zabbix-agent.yaml).
- **securityContext**: every component exposes a `securityContext` values key defaulting to `{}` (image defaults apply); the top-level `securityContext` key is unused by templates.
- **Secrets**: DB password auto-generated and kept via `lookup`; the `-db-access` Secret is never deleted on uninstall (charts/zabbix/templates/secret-db-access.yaml).

## 9. CI and release

- **`.github/workflows/tests.yaml`** (on PR to `main` + manual): `codespell`; `lint` (`helm lint --strict`, verifies the default HA job/sidecar images `ghcr.io/zabbix-community/...` are published via `docker manifest inspect`, checks `ZBX_SERVER_HOST` rendering for passive/active/IPv6 proxy configs, and that a numeric `tagSuffix` renders as digits); four kind-based scenarios: internal DB without HA, external DB + HA with existing secret, external DB + HA without existing secret, and standalone→HA transition via `helm upgrade` (charts/zabbix/.github path: .github/workflows/tests.yaml). Each scenario upgrades across `ubuntu-8.0-latest` and `alpine-8.0-latest` image tags and runs `helm test`.
- **`.github/workflows/helm-chart-releaser.yml`** (on tag push): `helm/chart-releaser-action` publishes GitHub Release `zabbix-x.y.z` + the Helm repository `https://zabbix-community.github.io/helm-zabbix`, then pushes the same version to `oci://ghcr.io/zabbix-community/charts/zabbix` (never overwriting a published version) (.github/workflows/helm-chart-releaser.yml).
- **Cutting a release** (maintainers only): bump `version`/`appVersion` in Chart.yaml and artifacthub-pkg.yml (plus `createdAt` and the hardcoded `ZABBIX_CHART_VERSION` line), update `zabbixImageTag` if the Zabbix version changes, run `make gen-docs`, PR, merge, then `git tag -a x.y.z && git push upstream --tags` (CONTRIBUTING.md, .agents/skills/release-chart/SKILL.md). Version semantics: first digit follows the Zabbix major version (always breaking); middle digit ("dot-release") may require values.yaml changes; last digit ("dot-dot") is safe (README.md, CONTRIBUTING.md).