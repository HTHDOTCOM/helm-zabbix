# AGENTS.md — guidance for AI coding agents working in this repo

## Project summary (5 lines)

Single Helm chart `charts/zabbix` deploying Zabbix 8.0 on Kubernetes (kubeVersion >=1.34.0-0, Helm 4), backed by PostgreSQL/TimescaleDB only. No application code — all logic is Go templates in `charts/zabbix/templates/` plus `values.yaml`. The hardest part is native Zabbix Server HA: a pre-install/pre-upgrade hook Job plus an HA labels sidecar, mutually exclusive with the bundled PostgreSQL. `charts/zabbix/README.md` is generated — never hand-edit it. Releases are maintainer-only, triggered by git tags. See also [CLAUDE.md](CLAUDE.md) (detailed architecture notes) and [.agents/skills/release-chart/SKILL.md](.agents/skills/release-chart/SKILL.md) (release procedure); keep this file consistent with both.

## Repo tree (annotated)

```text
.
├── ARCHITECTURE.md            # component/data-flow reference (this task's output)
├── CLAUDE.md                  # detailed guidance for AI assistants (architecture, pitfalls, release rules)
├── CONTRIBUTING.md            # contribution workflow + maintainer-only release steps
├── HISTORY.md                 # repo history (fork of cetic/helm-zabbix)
├── README.md                  # root README: links, repo tree, release process + Mermaid flowchart
├── mise.toml                  # pins helm 4.3.1, helm-docs 1.14.2, kind 0.33.0, kubectl 1.37.2, argocd 3.6.1; ARGOCD_CHART_VERSION=10.14.0
├── .agents/skills/release-chart/SKILL.md   # step-by-step release skill (keep in sync with CONTRIBUTING.md + CLAUDE.md)
├── .github/
│   ├── CODEOWNERS             # @aeciopires @sa-ChristianAnton
│   ├── PULL_REQUEST_TEMPLATE.md
│   ├── ISSUE_TEMPLATE/        # bug_report.md, feature_request.md
│   ├── dependabot.yml         # github-actions, weekly
│   └── workflows/
│       ├── tests.yaml         # codespell + helm lint --strict + 4 kind test scenarios
│       └── helm-chart-releaser.yml  # tag push -> GitHub Release + OCI registry
└── charts/zabbix/
    ├── Chart.yaml             # name/version/appVersion/kubeVersion — do NOT bump without a maintainer
    ├── Makefile               # all dev/test commands (dockerized helm/helm-docs, mise for kind/kubectl)
    ├── values.yaml            # all defaults; comments become the README values table (helm-docs)
    ├── README.md              # GENERATED — never edit
    ├── README.md.gotmpl       # prose source of README.md — edit this instead
    ├── artifacthub-pkg.yml    # Artifact Hub metadata (version/appVersion/createdAt/ZABBIX_CHART_VERSION hardcoded)
    ├── artifacthub-repo.yml   # Artifact Hub repository ID
    ├── docs/                  # requirements.md + example/ (kind, argocd, ha tutorials and values files)
    └── templates/             # one file per kind/component + _helpers.tpl + NOTES.txt + tests/
```

## Commands

Run chart commands from `charts/zabbix/`. The Makefile wraps `helm`/`helm-docs` in Docker (images from `mise.toml`); kind/kubectl/helm/argocd targets run through `mise exec`. If helm is installed locally, `helm lint .` etc. work directly (charts/zabbix/Makefile, charts/zabbix/docs/requirements.md).

| Command | What it does | Effect | Needs Docker |
|---|---|---|---|
| `make help` | Lists all targets with descriptions | READ-ONLY | no |
| `make check-os` | Fails unless Ubuntu 22.04/24.04/26.04 (amd64) or macOS | READ-ONLY | no |
| `make check-deps` | Lists missing deps (git, curl, docker, mise + mise.toml tools) | READ-ONLY | no |
| `make install-deps` | Installs mise and mise.toml tools (docker separately) | MAKES CHANGES | no |
| `make lint` | `helm lint .` in a container | READ-ONLY (chart) | yes |
| `make package` | `helm package . -d packages` | MAKES CHANGES (packages/) | yes |
| `make gen-docs` | Regenerates `charts/zabbix/README.md` from `README.md.gotmpl` + values.yaml comments | MAKES CHANGES (README.md) | yes |
| `helm template .` / `helm lint .` (local helm) | Render/lint without Docker | READ-ONLY | no |
| `make kind-create` | Creates kind cluster `helm-zabbix` (3 nodes, ports 80/443 mapped) and selects it | MAKES CHANGES (cluster) | no (kind) |
| `make deploy [VALUES_FILE=...]` | `helm upgrade --install zabbix` in current cluster, ns `monitoring` | MAKES CHANGES (cluster) | no |
| `make undeploy` | `helm uninstall zabbix` (keeps PVCs) | MAKES CHANGES (cluster) | no |
| `helm test zabbix -n monitoring` | Runs the two test hook Jobs | MAKES CHANGES (cluster) | no |
| `make external-db-create` / `make external-db-delete` | External PostgreSQL for HA tests (`zabbix-external-db`) | MAKES CHANGES (cluster) | no |
| `make kind-load IMAGES="..."` | Loads local images into the kind cluster | MAKES CHANGES (cluster) | no |
| `make argocd-install` | Installs Argo CD (chart version from mise.toml) | MAKES CHANGES (cluster) | no |
| `make argocd-deploy [ARGOCD_VALUES_FILES="..."]` | Deploys a snapshot of the local chart via Argo CD (tests only) | MAKES CHANGES (cluster, /tmp snapshot) | no |
| `make argocd-undeploy` | Removes the Argo CD Application | MAKES CHANGES (cluster) | no |
| `make stack-up` | kind-create + argocd-install + deploy with `docs/example/kind/values.yaml` | MAKES CHANGES (cluster) | no |
| `make stack-up-ha` | kind-create + external-db-create + deploy with `docs/example/kind/values-ha.yaml` | MAKES CHANGES (cluster) | no |
| `make stack-down` | Deletes the kind cluster and all its data | MAKES CHANGES (cluster) | no |

CI validation (`.github/workflows/tests.yaml`): `helm lint --strict ./charts/zabbix`, image-publish checks for the HA job/sidecar defaults, `ZBX_SERVER_HOST` rendering checks, numeric `tagSuffix` rendering check, and four kind install/upgrade/test/uninstall scenarios.

## Change rules

- **Never hand-edit `charts/zabbix/README.md`** — it is generated. Edit `charts/zabbix/README.md.gotmpl` (prose) and/or `values.yaml` comments (values table), then run `make gen-docs` (charts/zabbix/Makefile, CONTRIBUTING.md).
- **Never bump `version`/`appVersion`** in `charts/zabbix/Chart.yaml` or `charts/zabbix/artifacthub-pkg.yml` on your own initiative — that is the maintainers' release process (CONTRIBUTING.md, CLAUDE.md). If explicitly asked to release, follow [.agents/skills/release-chart/SKILL.md](.agents/skills/release-chart/SKILL.md).
- **Version semantics**: first digit follows the Zabbix major version and is always breaking; middle digit ("dot-release", e.g. 8.0.1 → 8.1.0) may require users to change their values.yaml; last digit ("dot-dot", e.g. 8.0.1 → 8.0.2) is a safe no-API-change upgrade (README.md, CONTRIBUTING.md).
- **Keep `values.yaml` defaults installable** — CI installs with mostly-default values; templates reference them directly (CONTRIBUTING.md).
- **Update the root `README.md` "Repository structure" tree** (and CLAUDE.md architecture notes if affected) when adding/removing/renaming top-level files or templates (CLAUDE.md).
- **Keep the three release docs consistent**: `CONTRIBUTING.md` ("For code mainteners only"), root `README.md` ("Release process"), and `.agents/skills/release-chart/SKILL.md` (CLAUDE.md, SKILL.md).
- **Breaking changes** between major chart versions are documented in the "Breaking changes of this helm chart" section of `README.md.gotmpl` — add an entry there for major bumps (README.md.gotmpl, SKILL.md).
- **Do not squash** PR history; add new commits in response to review (`.github/PULL_REQUEST_TEMPLATE.md`).

## Conventions

- **Component values pattern**: mirror the sibling component's shape — `enabled`, `image.{repository,tag,pullPolicy,pullSecrets}`, `resources`, `service.*`, `extraEnv`, `extraVolumes`/`extraVolumeMounts`, `extraContainers`/`extraInitContainers`, `extraPodSpecs`, `extraDeployment*`/`extraStatefulSet*`/`extraDaemonSet*` annotations/labels, `extraPodAnnotations`/`extraPodLabels`, `securityContext`, probes, `nodeSelector`. Component `image.tag: null` falls back to `zabbixImageTag` (charts/zabbix/values.yaml).
- **Naming/labels**: use the helpers in `charts/zabbix/templates/_helpers.tpl` (`zabbix.fullname`, `zabbix.labels`, `zabbix.selectorLabels`, `zabbix.serviceAccountName`). Never invent new label schemes; `global.commonLabels` flows through `zabbix.labels`.
- **DB env vars only through the helper**: any container needing DB access must use `include "zabbix.postgresAccess.variables" (list $ . "<context>")` with context `zabbix`, `database`, `db_client` or `db_init_upgrade` — changes to DB env logic belong in that one helper, not per-template (charts/zabbix/templates/_helpers.tpl, CLAUDE.md).
- **One template file per kind/component**, named `<kind>-<component>.yaml` (charts/zabbix/templates/).
- **Zabbix 8.0 images have a compiled entrypoint** that silently ignores unknown env vars; check the zabbix-docker source before adding env vars to a template (CLAUDE.md).

## Pitfalls found in this repo

- **HA + bundled PostgreSQL is impossible**: `zabbixServer.zabbixServerHA.enabled=true` with `postgresql.enabled=true` hits a `fail` in `charts/zabbix/templates/job-create-upgrade-db.yaml` — the DB must exist before the pre-install/pre-upgrade hook runs.
- **Hook ordering is load-bearing**: the DB job's ServiceAccount/Role/RoleBinding are hooks with weight `-10` (job is `-5`), because regular resources don't exist when pre-install hooks run (issue #201). Never make the job depend on a regular resource (charts/zabbix/templates/*-create-upgrade-db.yaml).
- **Never use `.Release.IsUpgrade`/`.Release.IsInstall`** for HA logic — always false under Argo CD / `helm template` (issue #231). The job uses `HELM_HOOK_TYPE=auto` and checks Deployment existence (charts/zabbix/templates/job-create-upgrade-db.yaml).
- **StatefulSet `serviceName` is immutable**: changing it (as 8.0.0 did for `-postgresql-headless`/`-zabbix-proxy-headless`) breaks `helm upgrade` and requires `kubectl delete statefulset --cascade=orphan` first (charts/zabbix/README.md.gotmpl breaking changes 8.0.0).
- **Selector/label changes force reinstall**: `spec.selector` matchers are immutable on Deployments/StatefulSets — the 7.0.0 label unification required uninstall+reinstall (charts/zabbix/README.md.gotmpl).
- **Bundled PostgreSQL is non-persistent by default** (`postgresql.persistence.enabled: false`) — data is lost on pod removal; warn users (charts/zabbix/values.yaml, README.md.gotmpl).
- **`zabbixProxy.ZBX_DEBUGLEVEL` default is 3, not 4**: the alpine-8.0.0 proxy crashes (restart loop) at debug level 4 (charts/zabbix/values.yaml, README.md.gotmpl 8.0.0).
- **Passive proxies refuse a port in `ZBX_SERVER_HOST`**; the `zabbix.proxy.serverHost` helper appends `ZBX_SERVER_PORT` only in active mode — CI checks this rendering (charts/zabbix/templates/_helpers.tpl, .github/workflows/tests.yaml).
- **Numeric `tagSuffix`**: unquoted `--set ...tagSuffix=2026...` is int64/float64 and must still render as digits in the job image tag (charts/zabbix/templates/job-create-upgrade-db.yaml, tests.yaml).
- **The `-db-access` Secret uses `lookup` + `helm.sh/resource-policy: keep`**: don't break the password-preservation logic in `charts/zabbix/templates/secret-db-access.yaml`.
- **HA job/sidecar images must be published** for each Zabbix major version (`ghcr.io/zabbix-community/zabbix-server-create-upgrade-db`, `.../zabbix-server-ha-label-manager`); the `lint` CI job fails when a default tag is missing (charts/zabbix/values.yaml, .github/workflows/tests.yaml).

## Definition of done for a PR

From `.github/PULL_REQUEST_TEMPLATE.md` and `CONTRIBUTING.md`:

- [ ] PR body follows the template: "What this PR does / why we need it", "Which issue this PR fixes", "Special notes for your reviewer", checklist.
- [ ] DCO signed.
- [ ] New/changed variables documented in `values.yaml` with helm-docs comments (README.md is built from them).
- [ ] `cd charts/zabbix && make lint` (or `helm lint .`) passes; `helm template` renders for the changed toggles.
- [ ] `values.yaml` defaults still installable; no version bumps in Chart.yaml/artifacthub-pkg.yml.
- [ ] `README.md.gotmpl`/`values.yaml` comments updated and `make gen-docs` run if docs-affecting.
- [ ] Review feedback addressed with new commits (no squash).

## Pointers

- [CLAUDE.md](CLAUDE.md) — the authoritative, detailed architecture and release guidance for AI assistants. Do not duplicate it here; keep this file consistent with it.
- [.agents/skills/release-chart/SKILL.md](.agents/skills/release-chart/SKILL.md) — the actionable release procedure.
- [ARCHITECTURE.md](ARCHITECTURE.md) — component map, data-flow diagrams, ports, hooks, guards.
