# ARCHITECTURE_GEMINI.md — Zabbix Helm Chart Architecture & Database Guide

> Authored by Gemini after a complete, file-by-file audit of all 68 files in `helm-zabbix` (root configs, CI/CD pipelines, scripts, documentation, examples, `values.yaml`, and every Helm template).

---

## 1. Project Overview & Platform Specifications

This repository contains a **pure Kubernetes Helm Chart** (`charts/zabbix`) — there is no application source code here. All behavior is implemented via Go templates in `charts/zabbix/templates/` driven by `charts/zabbix/values.yaml`. It deploys a complete, modular **Zabbix 8.0** enterprise monitoring stack on Kubernetes.

| Dimension | Specification | Source |
|---|---|---|
| **Helm Chart** | `zabbix` version `8.0.1` (Apache-2.0) | `charts/zabbix/Chart.yaml`, `LICENSE` |
| **Zabbix Version** | `8.0.0` (LTS; default tag `ubuntu-8.0.0`, also tested with `alpine-8.0-*`) | `charts/zabbix/Chart.yaml`, `charts/zabbix/values.yaml` |
| **Kubernetes Version** | `>= 1.34.0-0` | `charts/zabbix/Chart.yaml` |
| **Helm Version** | Helm `4.0+` (`mise.toml` pins `4.3.1`) | `charts/zabbix/README.md.gotmpl`, `mise.toml` |
| **Supported Databases** | **PostgreSQL 15–18** (default `18`) & optional **TimescaleDB 2.20–2.29** (e.g., `2.29.2-pg18`). **MySQL/MariaDB are NOT supported.** | `charts/zabbix/README.md.gotmpl`, `charts/zabbix/values.yaml` |
| **Distribution** | Helm repo (`https://zabbix-community.github.io/helm-zabbix`) & OCI (`oci://ghcr.io/zabbix-community/charts/zabbix`) | `.github/workflows/helm-chart-releaser.yml` |
| **GitOps Support** | Native Helm and Argo CD (`PreSync` hooks supported via `HELM_HOOK_TYPE=auto`) | `charts/zabbix/templates/job-create-upgrade-db.yaml`, `charts/zabbix/docs/example/argocd/` |

---

## 2. End-to-End Kubernetes Architecture Diagram

The diagram below illustrates **all Kubernetes Pods, Containers/Sidecars, Services, Ingress, Hooks, RBAC, and Database connections** deployed by the chart (`<fullname>` resolves via `zabbix.fullname` in `_helpers.tpl`, typically `<release>-zabbix` or `<release>` if the release name already contains `zabbix`).

```mermaid
flowchart TB
    User(["Admin / Browser / API Client"])
    ExtTargets(["External Monitored Hosts & Agents"])

    subgraph K8s["Kubernetes Cluster (Namespace: e.g. monitoring)"]
        Ing["Ingress<br/>&lt;fullname&gt;<br/>(optional, TLS)"]

        subgraph WebTier["Frontend Tier"]
            SvcWeb["Service: &lt;fullname&gt;-zabbix-web<br/>ClusterIP/NodePort/LB :80 → :8080"]
            PodWeb["Deployment Pod(s): zabbix-web<br/>Container: zabbix-web (nginx+PHP)<br/>:8080 (or :8443 TLS) | /ping probes"]
        end

        subgraph ServerTier["Core Processing Tier (Deployment: &lt;fullname&gt;-zabbix-server)"]
            SvcSrv["Service: &lt;fullname&gt;-zabbix-server<br/>:10051 (server) & :10052 (jmx)<br/>HA Selector: zabbix.com/server-ha-role=active"]

            subgraph PodSrvA["Zabbix Server Pod 1 (Active)"]
                SrvA["zabbix-server-pgsql<br/>:10051 / :10052"]
                SideA["ha-labels-sidecar<br/>(HA only, shared PID ns)"]
                AgSideA["zabbix-agent2 sidecar<br/>:10050 (default)"]
            end

            subgraph PodSrvB["Zabbix Server Pod 2 (Standby, HA only)"]
                SrvB["zabbix-server-pgsql<br/>:10051 / :10052"]
                SideB["ha-labels-sidecar<br/>(HA only, shared PID ns)"]
                AgSideB["zabbix-agent2 sidecar<br/>:10050 (optional)"]
            end
        end

        subgraph AuxServices["Optional & Supporting Monitoring Services"]
            SvcWS["Service: &lt;fullname&gt;-zabbix-webservice<br/>:10053 → :10053"]
            PodWS["Deployment Pod(s): zabbix-webservice<br/>Scheduled PDF Reports :10053"]

            SvcJGW["Service: &lt;fullname&gt;-java-gateway<br/>:10052 → :10052"]
            PodJGW["Deployment Pod(s): zabbix-java-gateway<br/>JMX Pollers :10052 (optional)"]

            SvcWD["Service: &lt;fullname&gt;-chrome<br/>:4444 → :4444, :7900 → :7900"]
            PodWD["Deployment Pod(s): selenium/standalone-chrome<br/>Browser Monitoring WebDriver (optional)"]
        end

        subgraph CollectionTier["Distributed Collection & Node Monitoring"]
            SvcPrx["Service: &lt;fullname&gt;-zabbix-proxy (:10051)<br/>+ Headless Svc: -zabbix-proxy-headless"]
            PodPrx["StatefulSet Pod(s): zabbix-proxy<br/>zabbix-proxy-sqlite3 (:10051, local SQLite3)<br/>+ optional zabbix-agent2 sidecar (:10050)"]

            SvcAg["Service: &lt;fullname&gt;-zabbix-agent<br/>:10050 (DaemonSet mode only)"]
            PodAg["DaemonSet Pods: zabbix-agent2<br/>1 per Node | hostNetwork: true<br/>Mounts: /hostfs/proc, /sys, /root"]
        end

        subgraph DataTier["Database & Lifecycle Automation"]
            SecretDB["Secret: &lt;fullname&gt;-db-access<br/>(or external existingSecretName)"]
            JobDB["Pre-Install/Pre-Upgrade Hook Job<br/>&lt;fullname&gt;-create-upgrade-db (HA only)<br/>SA/Role/RoleBinding (weight -10 → Job -5)"]
            CronHA["CronJob: &lt;fullname&gt;-nodesclean<br/>(0 1 * * * | psql cleanup of ha_node)"]

            SvcPG["Service: &lt;fullname&gt;-postgresql (:5432)<br/>+ Headless Svc: -postgresql-headless"]
            PodPG[("StatefulSet Pod: postgresql-0<br/>PostgreSQL 18 / TimescaleDB<br/>(Default: NO persistence, NO HA)")]
        end

        ExtDB[("External / Operator PostgreSQL 15–18<br/>or TimescaleDB 2.20–2.29<br/>e.g. CloudNativePG / PGO / RDS<br/>(Required for Production & HA)")]

        K8sAPI["Kubernetes API Server<br/>(ClusterRole read-only + Role ha-helper + Role create-upgrade-db)"]
    end

    %% User & Frontend flows
    User --> Ing --> SvcWeb --> PodWeb
    User -. "kubectl port-forward 8888:80" .-> SvcWeb

    %% Server & Web DB flows
    PodWeb -- "SQL (port 5432)" --> SvcPG
    PodWeb -. "External DB mode" .-> ExtDB
    SrvA -- "SQL + ha_node heartbeat" --> SvcPG
    SrvA -. "External DB mode (HA)" .-> ExtDB
    SrvB -. "Standby heartbeat" .-> ExtDB

    %% Server to auxiliary services
    SrvA -- "ZBX_WEBSERVICEURL :10053/report" --> SvcWS --> PodWS
    SrvA -- "ZBX_JAVAGATEWAY :10052" --> SvcJGW --> PodJGW
    SrvA -- "ZBX_WEBDRIVERURL :4444" --> SvcWD --> PodWD

    %% Collection flows
    ExtTargets -- "Active checks / traps :10051" --> SvcSrv
    SvcSrv -- "Routes ONLY to active pod in HA" --> SrvA
    PodPrx -- "Active Proxy (mode 0) :10051" --> SvcSrv
    SrvA -. "Passive Proxy (mode 1) :10051" .-> SvcPrx --> PodPrx
    PodPrx -. "Optional JMX" .-> SvcJGW
    SrvA -- "Passive checks :10050" --> SvcAg --> PodAg
    SrvA -- "Localhost passive check :10050" --> AgSideA

    %% Automation & K8s API
    SideA -. "PATCH pod label: active" .-> K8sAPI
    SideB -. "PATCH pod label: standby" .-> K8sAPI
    SrvA -. "K8s discovery (ClusterRole)" .-> K8sAPI
    JobDB -- "Schema init/upgrade" --> ExtDB
    JobDB -. "Scale Deployment to 0 if needed" .-> K8sAPI
    CronHA -- "DELETE stale ha_node rows" --> SvcPG
    CronHA -. "External DB mode" .-> ExtDB
    SecretDB -. "secretKeyRef env vars" .-> PodWeb
    SecretDB -. "secretKeyRef env vars" .-> PodSrvA
    SecretDB -. "secretKeyRef env vars" .-> PodPG
    SecretDB -. "secretKeyRef env vars" .-> CronHA
```

---

## 3. Complete Inventory of Pods, Workloads & Services

### 3.1 Kubernetes Workloads (Pods)

Every workload uses a shared ServiceAccount (`<fullname>`, created by `serviceaccount.yaml`) unless overridden, except the HA database Job which uses its own dedicated hook ServiceAccount (`<fullname>-create-upgrade-db`).

| Workload & Template | Kind | Default Enabled | Containers Inside Pod | Container Ports | Scaling & Update Behavior |
|---|---|---|---|---|---|
| **Zabbix Server**<br/>`deployment-zabbix-server.yaml` | `Deployment` | `true` | 1. `zabbix-server` (`zabbix/zabbix-server-pgsql`)<br/>2. `ha-labels-sidecar` (when HA enabled)<br/>3. `zabbix-agent` (when `runAsSidecar: true`) | `10051` (`zabbix-server`)<br/>`10052` (`zabbix-jmx`)<br/>`10050` (agent sidecar)<br/>Optional `hostPort` / `hostIP` | **Non-HA**: forced `replicas: 1`, strategy `Recreate`.<br/>**HA**: `replicaCount` replicas, strategy `RollingUpdate`, `shareProcessNamespace: true`, soft `podAntiAffinity`. |
| **Zabbix Web**<br/>`deployment-zabbix-web.yaml` | `Deployment` | `true` | `zabbix-web` (`zabbix/zabbix-web-nginx-pgsql`) | `8080` (`zabbix-web`; set `8443` for TLS) | Horizontally scalable (`replicaCount`), soft `podAntiAffinity`. HTTP `/ping` liveness & readiness probes. Optional TLS (`/etc/ssl/nginx`) & SAML (`/etc/zabbix/web/certs`) secret mounts. |
| **Zabbix Web Service**<br/>`deployment-zabbix-webservice.yaml` | `Deployment` | `true` | `zabbix-webservice` (`zabbix/zabbix-web-service`) | `10053` (`webservice`) | Horizontally scalable (`replicaCount` also sets `ZBX_STARTREPORTWRITERS` on Zabbix Server). Sets `ZBX_ALLOWEDIP: "::/0"`. |
| **Zabbix Proxy**<br/>`statefulset-zabbix-proxy.yaml` | `StatefulSet` | `false` | 1. `zabbix-proxy` (`zabbix/zabbix-proxy-sqlite3`)<br/>2. `zabbix-agent` (optional sidecar) | `10051` (`zabbix-proxy`)<br/>`10050` (agent sidecar) | Uses embedded SQLite3 (no Postgres connection). Supports proxy groups (`replicaCount > 1` with empty `ZBX_HOSTNAME` → falls back to pod name). Has dedicated `zabbixProxy.affinity`, `minReadySeconds`, `updateStrategy`, `extraVolumeClaimTemplate`. |
| **Zabbix Agent (DaemonSet)**<br/>`daemonset-zabbix-agent.yaml` | `DaemonSet` | `false` (`enabled: true`, `runAsDaemonSet: false`) | `zabbix-agent` (`zabbix/zabbix-agent2`) | `10050` (`zabbix-agent`) | 1 pod per node. `hostNetwork: true` (`dnsPolicy: ClusterFirstWithHostNet`), optional `hostPID`/`hostIPC`. Mounts host `/proc` → `/hostfs/proc`, `/sys` → `/hostfs/sys`, and `/` → `/hostfs/root` (read-only). `ZBX_HOSTNAME` defaults to `spec.nodeName` (or `ZBX_HOSTNAMEITEM`). |
| **Zabbix Java Gateway**<br/>`deployment-zabbix-java-gateway.yaml` | `Deployment` | `false` | `<ZBX_JAVAGATEWAY>` (`zabbix/zabbix-java-gateway`) | `10052` (`zabbix-java-gw`) | Scalable Deployment with soft `podAntiAffinity` and TCP startup/liveness probes on `10052`. Polls JMX endpoints for Server and/or Proxy. |
| **WebDriver (Browser Monitoring)**<br/>`deployment-webdriver.yaml` | `Deployment` | `false` | `<webdriver.name>` (`chrome`, `selenium/standalone-chrome`) | `4444` (`webdriver1`, Grid/WD)<br/>`7900` (`webdriver2`, VNC) | Runs headless Chrome for Zabbix 7.0+/8.0 synthetic browser checks. Can be bypassed via `customWebDriverURL`. |
| **Bundled PostgreSQL**<br/>`statefulset-postgresql.yaml` | `StatefulSet` | `true` | `postgresql` (`postgres:18` or `timescale/timescaledb`) | `5432` (`db`) | Hardcoded `replicas: 1`. Passes `extraRuntimeParameters` as `-c key=value` args. **Ephemeral by default** (`persistence.enabled: false`). **Blocked when HA is enabled.** |
| **DB Init/Upgrade Hook**<br/>`job-create-upgrade-db.yaml` | `Job` (Helm hook) | When Server + HA enabled | `create-upgrade-db` (`ghcr.io/zabbix-community/zabbix-server-create-upgrade-db:<major>-<suffix>`) | None | Pre-install/pre-upgrade hook (`weight: -5`, `backoffLimit: 0`, `ttlSecondsAfterFinished: 120`). Runs before regular chart resources. |
| **HA Nodes Auto-Clean**<br/>`cronjob-hanodes-autoclean.yaml` | `CronJob` | `true` (when Server enabled) | `hanodes-autoclean` (`postgres:18`) | None | Runs daily at `01:00` (`0 1 * * *`). Executes `psql` to delete `ha_node` rows with `status in (1,2)` older than `3600s`. |
| **Helm Tests**<br/>`tests/test-*-connection.yaml` | `Job` (hook `test`) | On `helm test` | `busybox:latest` | None | `test-server-connection` runs `nc -vz <fullname>-zabbix-server 10051`; `test-web-connection` runs `wget http://<fullname>-zabbix-web:80`. |

### 3.2 Kubernetes Services (`templates/service.yaml`) & Ingress (`templates/ingress.yaml`)

`templates/service.yaml` defines up to **10 Services** (8 standard + 2 headless Services for StatefulSet pod DNS):

| Service Name | Type (Default) | Port → TargetPort | Selector & Special Routing Behavior |
|---|---|---|---|
| `<fullname>-zabbix-server` | `ClusterIP` (NodePort `31051`) | `10051 → 10051` (`zabbix-server`)<br/>`10052 → 10052` (`zabbix-jmx`) | Selects `app.kubernetes.io/component: server`. **When HA is enabled, adds `<labelName>: "active"`** (`zabbix.com/server-ha-role: "active"`), ensuring all active agents/proxies hit ONLY the active Zabbix Server pod. |
| `<fullname>-zabbix-web` | `ClusterIP` (NodePort `31080`) | `80 → 8080` (`zabbixWeb.port`) | Selects `component: web`. Target backend of `ingress.yaml` and `kubectl port-forward`. |
| `<fullname>-zabbix-webservice` | `ClusterIP` | `10053 → 10053` (`webservice`) | Selects `component: webservice`. Called by Zabbix Server for scheduled PDF report generation. |
| `<fullname>-zabbix-agent` | `ClusterIP` (NodePort `31050`) | `10050 → 10050` (`zabbix-agent`) | Created **only** when `zabbixAgent.enabled && zabbixAgent.runAsDaemonSet`. |
| `<fullname>-zabbix-proxy` | `ClusterIP` (NodePort `31053`) | `10051 → 10051` (`zabbix-proxy`) | Selects `component: proxy`. Used for passive proxy checks or single-replica active/passive access. |
| `<fullname>-zabbix-proxy-headless` | `ClusterIP` (`clusterIP: None`) | `10051 → 10051` | `publishNotReadyAddresses: true`. StatefulSet `serviceName`; provides stable per-pod DNS (`<fullname>-zabbix-proxy-<N>.<fullname>-zabbix-proxy-headless.<ns>.svc.cluster.local`) for Zabbix Proxy Groups. |
| `<fullname>-postgresql` | `ClusterIP` | `5432 → 5432` (`db`) | Selects `component: postgresql`. Used by Server, Web, and CronJob when `postgresql.enabled=true`. |
| `<fullname>-postgresql-headless` | `ClusterIP` (`clusterIP: None`) | `5432 → 5432` (`db`) | `publishNotReadyAddresses: true`. StatefulSet `serviceName` for `statefulset-postgresql.yaml`. |
| `<fullname>-java-gateway` | `ClusterIP` (NodePort `31052`) | `10052 → 10052` (`zabbix-java-gw`) | Selects `component: java-gateway`. Name is fixed to `-java-gateway` regardless of `zabbixJavaGateway.ZBX_JAVAGATEWAY`. |
| `<fullname>-<webdriver.name>` (default `-chrome`) | `ClusterIP` (NodePorts `31444`, `31900`) | `4444 → 4444` (`webdriver1`)<br/>`7900 → 7900` (`webdriver2`) | Selects `component: webdriver`. Called by Zabbix Server via `ZBX_WEBDRIVERURL`. |

**Ingress (`templates/ingress.yaml`)**: Disabled by default (`ingress.enabled: false`). When enabled, creates a `networking.k8s.io/v1` `Ingress` named `<fullname>` routing configured hosts/paths (with optional `ingressClassName` and `tls`) to `<fullname>-zabbix-web` on `zabbixWeb.service.port` (`80`).

---

## 4. How the Entire Project Works

### 4.1 Core Monitoring & Service Wiring
1. **Zabbix Server (`zabbix-server-pgsql`)** is the brain: it connects to PostgreSQL to load host/item/trigger configs, stores collected history/trends, evaluates triggers, and dispatches alerts. It injects its own `status.podIP` as `ZBX_NODEADDRESS` (required for cluster registration and frontend communication).
   - If **Web Service** is enabled, Server sets `ZBX_WEBSERVICEURL=http://<fullname>-zabbix-webservice:10053/report` and `ZBX_STARTREPORTWRITERS=<replicaCount>`.
   - If **Java Gateway** is enabled, Server sets `ZBX_JAVAGATEWAY=<fullname>-java-gateway`, `ZBX_JAVAGATEWAYPORT=10052`, and `ZBX_STARTJAVAPOLLERS=5`.
   - If **Browser Monitoring** is enabled, Server sets `ZBX_STARTBROWSERPOLLERS` and `ZBX_WEBDRIVERURL` (pointing to `<fullname>-chrome:4444` or `customWebDriverURL`).
   - Using the read-only **ClusterRole** (`clusterrole.yaml`), Zabbix Server can query the Kubernetes API (`nodes`, `pods`, `services`, `endpointslices`, `deployments`, `statefulsets`, `daemonsets`, `jobs`, `cronjobs`, `/metrics`, etc.) for Kubernetes-native monitoring templates.
2. **Zabbix Web (`zabbix-web-nginx-pgsql`)** connects directly to PostgreSQL. It does **not** hardcode the Zabbix Server hostname; instead, Zabbix Web reads the active server's address directly from the `ha_node` table in PostgreSQL.
3. **Zabbix Agents (`zabbix-agent2`)** operate in one of two mutually exclusive modes:
   - **Sidecar mode (default)**: Runs inside the Zabbix Server pod (`ZBX_HOSTNAME="Zabbix server"`) and Zabbix Proxy pod (`ZBX_HOSTNAME=<pod-name>`) for self-monitoring.
   - **DaemonSet mode (`runAsDaemonSet: true`, `runAsSidecar: false`)**: Runs on every Kubernetes node with `hostNetwork: true` and read-only host mounts (`/hostfs/proc`, `/hostfs/sys`, `/hostfs/root`) for node OS monitoring.
4. **Zabbix Proxy (`zabbix-proxy-sqlite3`)** buffers monitoring data locally in SQLite3 and forwards it to Zabbix Server:
   - **Active mode (`ZBX_PROXYMODE: 0`, default)**: Proxy initiates connections to Zabbix Server. The `_helpers.tpl` macro `zabbix.proxy.serverHost` splits `;`-separated HA addresses and automatically appends `:ZBX_SERVER_PORT` (`:10051`) to any host/IPv6 bracket address lacking a port.
   - **Passive mode (`ZBX_PROXYMODE: 1`)**: Zabbix Server connects to Proxy. `zabbix.proxy.serverHost` passes `ZBX_SERVER_HOST` unmodified (comma-separated IPs/CIDRs), because Zabbix Proxy refuses to start if ports are present in passive mode.

### 4.2 Native Zabbix Server High Availability (HA)

Zabbix Server uses an **active/hot-standby** model coordinated via heartbeats in PostgreSQL's `ha_node` table (only **one** server is active at any time). Because Zabbix's native HA was not originally built for Kubernetes, this chart solves three critical problems:

1. **Active Traffic Routing without Log Pollution (`ha-labels-sidecar`)**:
   - Probing port `10051` directly causes Zabbix Server to spam its logs with invalid-payload warnings.
   - Instead, Server pods enable `shareProcessNamespace: true` and run `ha-labels-sidecar` (`ghcr.io/zabbix-community/zabbix-server-ha-label-manager`).
   - Because an **active** Zabbix Server spawns all poller/trapper/history-syncer processes whereas a **standby** node runs only a handful of processes, the sidecar counts `zabbix_server` processes and patches its own pod's label `zabbix.com/server-ha-role` to `active` or `standby` (authorized by `role-ha-helper.yaml`).
   - The `<fullname>-zabbix-server` Service adds `zabbix.com/server-ha-role: active` to its selector. During failover (default Zabbix failover delay ~60s, or faster on graceful shutdown), the promoted standby pod is relabeled `active` and instantly becomes the Service endpoint.

2. **Schema Initialization, Major Upgrades & Standalone→HA Migration (`job-create-upgrade-db.yaml`)**:
   - Zabbix Server **refuses** to initialize or upgrade the database schema while HA mode is active.
   - Therefore, when `zabbixServer.zabbixServerHA.enabled: true`, the chart runs a Helm `pre-install,pre-upgrade` hook Job (`weight: -5`) with its own hook RBAC (`ServiceAccount`, `Role`, `RoleBinding` at `weight: -10`, so they exist before regular resources are created).
   - **Argo CD Compatibility**: Instead of `.Release.IsUpgrade` (which is always `false` in `helm template` / Argo CD), the Job runs with `HELM_HOOK_TYPE=auto` and queries the Kubernetes API to detect if `<fullname>-zabbix-server` Deployment already exists.

```mermaid
sequenceDiagram
    autonumber
    participant Tool as Helm / Argo CD
    participant API as Kubernetes API
    participant Job as Hook Job: create-upgrade-db
    participant DB as External PostgreSQL

    Tool->>API: Create Hook RBAC (weight -10):<br/>SA, Role, RoleBinding create-upgrade-db
    Tool->>API: Create Hook Job (weight -5):<br/>create-upgrade-db
    API->>Job: Start pod (HELM_HOOK_TYPE=auto)
    Job->>DB: Create Zabbix schema if DB is empty
    Job->>API: Check if zabbix-server Deployment exists (install vs upgrade)
    alt Major Schema Upgrade OR Standalone → HA Transition
        Job->>API: Scale zabbix-server Deployment to 0 & wait for pods to stop
        Job->>DB: Run zabbix_server schema upgrade / delete standalone ha_node rows
    else Same Major Version & Already HA
        Job->>DB: Schema up-to-date (no downtime)
    end
    Job-->>Tool: Exit 0 (Hook resources deleted via hook-succeeded)
    Tool->>API: Apply regular resources (Deployment with replicaCount, Services, etc.)
```

3. **Stale HA Node Cleanup (`cronjob-hanodes-autoclean.yaml`)**:
   - Because Kubernetes pod hostnames change on restarts/upgrades, old stopped/unavailable entries accumulate in `ha_node`.
   - A daily CronJob (`0 1 * * *`) executes `psql` to delete rows where `status in (1, 2)` and `lastaccess` is older than `deleteOlderThanSeconds` (`3600`s), respecting custom schemas via `PGOPTIONS="-c search_path=${DB_SERVER_SCHEMA:-public}"`.

### 4.3 Centralized Database Access & Secret Management

All database environment variables are generated from **one single helper**: `zabbix.postgresAccess.variables` in `charts/zabbix/templates/_helpers.tpl`, parameterized by context:
- **`zabbix`** (Server, Web) & **`database`** (Bundled PostgreSQL): injects `DB_SERVER_HOST`, `DB_SERVER_PORT`, `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB`, and optionally `DB_SERVER_SCHEMA`.
- **`db_client`** (`cronjob-hanodes-autoclean.yaml`): injects libpq variables `PGHOST`, `PGPORT`, `PGUSER`, `PGPASSWORD`, `PGDATABASE`, and optionally `DB_SERVER_SCHEMA`.
- **`db_init_upgrade`** (`job-create-upgrade-db.yaml`): if `existingSecretName` is set, uses `secretKeyRef`; if NOT set, injects **literal values** from `postgresAccess.*` because the chart's own `<fullname>-db-access` Secret is a regular resource and does not yet exist during a `pre-install` hook.

When `postgresAccess.existingSecretName` is empty, `secret-db-access.yaml` creates `<fullname>-db-access` with:
- `"helm.sh/resource-policy": keep` (survives `helm uninstall`).
- Automatic password persistence via `lookup`: if `postgresAccess.password` is cleared/empty, a 16-char random password is generated on first install and preserved across upgrades.

### 4.4 Subtle Chart Details & Gotchas Found During Full Audit
1. **Documentation typo on secret key name**: `charts/zabbix/README.md.gotmpl` (lines 476, 482) mentions `postgresAccess.externalSecretName`, but the **actual key** in `values.yaml` and `_helpers.tpl` is **`postgresAccess.existingSecretName`**. Always use `existingSecretName`.
2. **Unused top-level `securityContext`**: `values.yaml` declares a top-level `securityContext: {}`, but no template references it; configure `securityContext` inside each individual component block instead.
3. **DaemonSet root mount path**: `values.yaml` comment says `/host/root`, while `daemonset-zabbix-agent.yaml` actually mounts host `/` at `/hostfs/root`.
4. **HA sidecar `imagePullSecrets`**: `deployment-zabbix-server.yaml` merges `zabbixServer.image.pullSecrets`, `zabbixAgent.image.pullSecrets`, and `global.imagePullSecrets`, but does not include `zabbixServer.zabbixServerHA.haLabelsSidecar.image.pullSecrets`. Use `global.imagePullSecrets` for private registries.
5. **Immutable StatefulSet `serviceName`**: Chart `8.0.0` introduced headless services (`-postgresql-headless`, `-zabbix-proxy-headless`). Upgrading from `< 8.0.0` requires `kubectl delete statefulset --cascade=orphan` before `helm upgrade`.
6. **Zabbix 8.0 compiled entrypoint**: Silently ignores unknown env vars; `zabbixProxy.ZBX_DEBUGLEVEL` defaults to `3` because `alpine-8.0.0` proxy crashes at level `4`.

### 4.5 Local Tooling, Testing & CI/CD
- **Toolchain (`mise.toml`)**: Pins `helm 4.3.1`, `helm-docs 1.14.2`, `kind 0.33.0`, `kubectl 1.37.2`, `argocd 3.6.1` (`ARGOCD_CHART_VERSION=10.14.0`).
- **Developer Workflows (`charts/zabbix/Makefile`, `Dockerfile.test`, `scripts/`)**:
  - `make lint`, `make package`, `make gen-docs` (dockerized Helm / helm-docs).
  - `make stack-up` / `make stack-up-ha` / `make stack-down` spin up a 3-node `kind` cluster (`kind-3nodes.yaml`), optional external Postgres (`external-postgresql.yaml`), Argo CD (`argocd-deploy` copies an ephemeral git snapshot into `argocd-repo-server:/tmp/helm-zabbix.git`), and deploy Zabbix.
  - `./scripts/test-container.sh` + `./scripts/ci-local.sh` replicate the full GitHub Actions CI suite locally inside a container sharing the host Docker socket.
- **GitHub Actions (`.github/workflows/`)**:
  - `tests.yaml`: Runs `codespell`, `helm lint --strict`, verifies HA images exist in GHCR (`docker manifest inspect`), validates proxy `ZBX_SERVER_HOST` and numeric `tagSuffix` rendering, and runs 4 full `kind` install/upgrade/test/uninstall scenarios (internal DB, external DB + HA + existing secret, external DB + HA + no existing secret, standalone → HA migration).
  - `helm-chart-releaser.yml`: On tag push (`*`), publishes GitHub Release + Helm repo via `chart-releaser-action` and pushes immutable OCI artifacts to `oci://ghcr.io/zabbix-community/charts/zabbix`.

---

## 5. Database Strategy: Which Database Should You Introduce & How?

### 5.1 Hard Compatibility Constraints
Before choosing a database, note the chart's strict requirements:
- **Engine**: **PostgreSQL 15, 16, 17, or 18** (optionally with **TimescaleDB 2.20–2.29**). MySQL and MariaDB are **not supported** by this chart's images (`zabbix/zabbix-server-pgsql`, `zabbix/zabbix-web-nginx-pgsql`) or templates.
- **HA Rule**: `postgresql.enabled=true` (the chart's bundled PostgreSQL) **cannot** be combined with `zabbixServer.zabbixServerHA.enabled=true` — the chart explicitly fails rendering (`job-create-upgrade-db.yaml`).
- **Persistence Rule**: The bundled PostgreSQL has `persistence.enabled: false` by default, meaning **all monitoring data is lost on pod restart/deletion** unless configured otherwise.

### 5.2 Which Database Should You Choose?

| Use Case | Recommended Database | Why |
|---|---|---|
| **Production in Kubernetes (Standard or High Availability)** — **Best Overall** | **PostgreSQL 18 managed by CloudNativePG (CNPG)** (or CrunchyData PGO) | Automated primary/standby failover, point-in-time recovery (PITR), backups to S3/GCS, TLS, connection pooling, and native Kubernetes Secret generation that plugs directly into `postgresAccess.existingSecretName`. Required for Zabbix Server HA. |
| **Production with High Metric Volume / Long History Retention** | **PostgreSQL 18 + TimescaleDB 2.29** (via CNPG with TimescaleDB image or managed Timescale/Postgres) | Zabbix writes massive time-series data (`history*`, `trends*`). TimescaleDB converts these into hypertables with automatic chunk dropping (replacing slow `DELETE` housekeeping) and ~80–90% native compression. |
| **Cloud Production (Minimal DB Ops)** | **Managed Cloud PostgreSQL 15–18** (AWS RDS/Aurora PostgreSQL, GCP Cloud SQL, Azure Flexible Server) | Offloads OS patching, multi-AZ HA, and automated backups to your cloud provider while connecting cleanly via `postgresAccess.existingSecretName`. |
| **Local Dev / PoC / Non-HA Lab** | **Bundled PostgreSQL 18** (`postgresql.enabled: true`) with **`persistence.enabled: true`** | Zero extra operators to install. Enable persistence and optionally switch image to `timescale/timescaledb:2.29.2-pg18`. **Do not use for HA or critical production.** |

---

### 5.3 How to Introduce Your Database (Step-by-Step)

#### Option A (Recommended for Kubernetes Production & HA): CloudNativePG (CNPG) + PostgreSQL 18

**Step 1 — Install the CloudNativePG Operator:**
```bash
helm repo add cnpg https://cloudnative-pg.github.io/charts
helm repo update
helm upgrade --install cnpg cnpg/cloudnative-pg \
  --namespace cnpg-system --create-namespace --wait
```

**Step 2 — Deploy a 3-Instance HA PostgreSQL 18 Cluster (`cnpg-zabbix-db.yaml`):**
```yaml
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: zabbix-db
  namespace: monitoring
spec:
  instances: 3
  imageName: ghcr.io/cloudnative-pg/postgresql:18
  bootstrap:
    initdb:
      database: zabbix
      owner: zabbix
  postgresql:
    parameters:
      max_connections: "250"
      shared_buffers: "1GB"
      effective_cache_size: "3GB"
      work_mem: "64MB"
  storage:
    size: 50Gi
    # storageClass: your-fast-ssd-sc
```
Apply and wait for it to become healthy:
```bash
kubectl create namespace monitoring --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f cnpg-zabbix-db.yaml
kubectl wait --for=condition=Ready cluster/zabbix-db -n monitoring --timeout=300s
```

**Step 3 — Verify the Secret keys CNPG generated:**
CNPG automatically creates a Secret named `zabbix-db-app` containing `host`, `port`, `username`, `password`, and `dbname`. Confirm the exact keys:
```bash
kubectl get secret zabbix-db-app -n monitoring -o jsonpath='{.data}' | jq 'keys'
```
> **Important:** CNPG uses the key **`username`** (whereas this chart defaults `postgresAccess.secretUserKey` to `user`). You must set `secretUserKey: username`!

**Step 4 — Configure `values-prod-ha.yaml` and Deploy Zabbix:**
```yaml
zabbixImageTag: ubuntu-8.0.0

postgresql:
  enabled: false

postgresAccess:
  existingSecretName: zabbix-db-app
  secretHostKey: host
  secretPortKey: port
  secretUserKey: username      # Matches CNPG's *-app secret key
  secretPasswordKey: password
  secretDBKey: dbname

zabbixServer:
  enabled: true
  replicaCount: 2              # 1 active + 1 hot-standby pod
  zabbixServerHA:
    enabled: true
  haNodesAutoClean:
    enabled: true

zabbixWeb:
  enabled: true
  replicaCount: 2
```
Install/upgrade with Helm (increase `--timeout` if upgrading a large existing schema):
```bash
helm upgrade --install zabbix ./charts/zabbix \
  --namespace monitoring \
  -f values-prod-ha.yaml \
  --wait --timeout 10m
```

---

#### Option B: External / Managed Cloud PostgreSQL (AWS RDS, GCP Cloud SQL, Azure, or Self-Hosted)

**Step 1 — Provision PostgreSQL 15–18** externally and create a database (`zabbix`) and user (`zabbix`) with full privileges on that database (or a dedicated schema).

**Step 2 — Create the Unified Kubernetes Secret in the Zabbix namespace:**
*(In production, manage this via External Secrets Operator, Vault, or Sealed Secrets.)*
```bash
kubectl create namespace monitoring --dry-run=client -o yaml | kubectl apply -f -
kubectl create secret generic zabbix-external-db \
  --namespace monitoring \
  --from-literal=host="your-db.region.rds.amazonaws.com" \
  --from-literal=port="5432" \
  --from-literal=user="zabbix" \
  --from-literal=password="CHANGE_ME_STRONG_PASSWORD" \
  --from-literal=dbname="zabbix"
  # Optional custom schema (non-public):
  # --from-literal=schema="zabbix_schema"
```

**Step 3 — Configure `values-external-db.yaml`:**
```yaml
postgresql:
  enabled: false

postgresAccess:
  existingSecretName: zabbix-external-db
  secretHostKey: host
  secretPortKey: port
  secretUserKey: user
  secretPasswordKey: password
  secretDBKey: dbname
  # secretSchemaKey: schema    # Uncomment if using a custom schema

zabbixServer:
  enabled: true
  replicaCount: 2
  zabbixServerHA:
    enabled: true
  # If your external Postgres requires TLS, pass ZBX_DBTLSCONNECT / cert mounts via extraEnv & extraVolumes:
  # extraEnv:
  #   - name: ZBX_DBTLSCONNECT
  #     value: "required"
```
Deploy:
```bash
helm upgrade --install zabbix ./charts/zabbix \
  --namespace monitoring \
  -f values-external-db.yaml \
  --wait --timeout 10m
```

---

#### Option C: Upgrading the Bundled PostgreSQL for Dev / Small Non-HA Setup (with Persistence + Optional TimescaleDB)

If you want to start quickly without an external database or operator (single-replica Zabbix Server only):

```yaml
postgresql:
  enabled: true
  image:
    # Option 1: Vanilla PostgreSQL 18
    repository: postgres
    tag: 18
    # Option 2: TimescaleDB 2.29 on PostgreSQL 18 (uncomment below & comment above)
    # repository: timescale/timescaledb
    # tag: 2.29.2-pg18
  persistence:
    enabled: true
    storageSize: 20Gi
    # storageClass: standard   # Set your cluster's StorageClass if needed
  extraRuntimeParameters:
    max_connections: 250
    shared_buffers: 512MB
    effective_cache_size: 1536MB

zabbixServer:
  enabled: true
  replicaCount: 1
  zabbixServerHA:
    enabled: false
  # Uncomment if using TimescaleDB:
  # extraEnv:
  #   - name: ENABLE_TIMESCALEDB
  #     value: "true"
  # haNodesAutoClean:
  #   image:
  #     repository: timescale/timescaledb
  #     tag: 2.29.2-pg18
```

---

### 5.4 Post-Deployment Verification Checklist

```bash
# 1. Verify all pods and HA roles (if HA enabled)
kubectl get pods -n monitoring -o wide
kubectl get pods -n monitoring -l app.kubernetes.io/component=server -L zabbix.com/server-ha-role

# 2. Verify Services & Endpoints (in HA, zabbix-server must have ONLY the active pod)
kubectl get svc -n monitoring
kubectl get endpointslices -n monitoring -l kubernetes.io/service-name=zabbix-zabbix-server

# 3. Run the chart's built-in connectivity tests
helm test zabbix -n monitoring

# 4. Check Zabbix Server HA cluster status (run on the active pod)
kubectl exec -n monitoring $(kubectl get pods -n monitoring -l zabbix.com/server-ha-role=active -o name) \
  -c zabbix-server -- zabbix_server -R ha_status

# 5. Access the Web UI locally (default: Admin / zabbix — change immediately!)
kubectl port-forward svc/zabbix-zabbix-web 8888:80 -n monitoring
```
