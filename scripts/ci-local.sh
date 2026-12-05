#!/usr/bin/env bash
# Local replica of .github/workflows/tests.yaml: helm lint --strict plus the four
# kind install/upgrade/test/uninstall scenarios. Run inside the test container
# (./scripts/test-container.sh) or on any machine with helm, kubectl and kind.
#
# Each scenario uses its own namespace and is torn down afterwards, so scenarios
# are independent. Set SKIP_KIND=1 to run only the lint step.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHART="$REPO_ROOT/charts/zabbix"
NAMESPACE="${NAMESPACE:-zabbix}"
RELEASE="${RELEASE:-zabbix}"
COLUMN_OPTIONS='custom-columns=NAME:.metadata.name,READY:.status.containerStatuses[*].ready,STATUS:.status.phase,RESTARTS:.status.containerStatuses[*].restartCount,IP:.status.podIP,IMAGE:.spec.containers[*].image'

log() { printf '\n==== %s ====\n' "$*"; }

show_pods() { kubectl --namespace "$NAMESPACE" get pods -o "$COLUMN_OPTIONS" || true; }

install_and_upgrade_cycle() {
  # $1: extra --set/--values arguments (as a single string, may be empty)
  local extra="$1"
  # shellcheck disable=SC2086
  helm install --wait --namespace "$NAMESPACE" "$RELEASE" "$CHART" $extra
  show_pods
  helm test --namespace "$NAMESPACE" "$RELEASE"
  # shellcheck disable=SC2086
  helm upgrade --wait --namespace "$NAMESPACE" "$RELEASE" --set zabbixImageTag=ubuntu-8.0-latest $extra "$CHART"
  show_pods
  helm test --namespace "$NAMESPACE" "$RELEASE"
  # shellcheck disable=SC2086
  helm upgrade --wait --namespace "$NAMESPACE" "$RELEASE" --set zabbixImageTag=alpine-8.0-latest $extra "$CHART"
  show_pods
  helm test --namespace "$NAMESPACE" "$RELEASE"
  # shellcheck disable=SC2086
  helm upgrade --wait --namespace "$NAMESPACE" "$RELEASE" $extra "$CHART"
  show_pods
  helm test --namespace "$NAMESPACE" "$RELEASE"
  helm uninstall --wait "$RELEASE" --namespace "$NAMESPACE"
}

create_external_postgres() {
  kubectl --namespace "$NAMESPACE" run postgres --image=postgres:18 \
    --env="POSTGRES_PASSWORD=zabbix123" --env="POSTGRES_DB=zabbix" --env="POSTGRES_USER=zabbix" --port=5432
  kubectl --namespace "$NAMESPACE" wait --for=condition=ready pod -l run=postgres --timeout=120s
  kubectl --namespace "$NAMESPACE" expose pod postgres
}

cleanup_namespace() {
  kubectl delete namespace "$NAMESPACE" --ignore-not-found --wait=true || true
}

log "helm lint --strict"
helm lint --strict "$CHART"

if [ "${SKIP_KIND:-0}" != "1" ]; then
  command -v kind >/dev/null 2>&1 || { echo "kind not found; run inside the test container or install the mise.toml tools"; exit 1; }
  kind get clusters 2>/dev/null | grep -qx ci-local || kind create cluster --name ci-local --wait 180s
  kind export kubeconfig --name ci-local
fi

# Scenario 1: internal database, no HA (default values)
log "scenario 1: internal DB, no HA"
kubectl create namespace "$NAMESPACE"
install_and_upgrade_cycle ""
cleanup_namespace

# Scenario 2: external DB, HA with an existing secret
log "scenario 2: external DB, HA, existing secret"
kubectl create namespace "$NAMESPACE"
create_external_postgres
kubectl --namespace "$NAMESPACE" create secret generic db-access \
  --from-literal host=postgres --from-literal port=5432 \
  --from-literal user=zabbix --from-literal password=zabbix123 --from-literal dbname=zabbix
install_and_upgrade_cycle "--set postgresAccess.existingSecretName=db-access --set postgresql.enabled=false --set zabbixServer.zabbixServerHA.enabled=true --set zabbixServer.replicaCount=2"
cleanup_namespace

# Scenario 3: external DB, HA without an existing secret
log "scenario 3: external DB, HA, no existing secret"
kubectl create namespace "$NAMESPACE"
create_external_postgres
install_and_upgrade_cycle "--set postgresql.enabled=false --set zabbixServer.zabbixServerHA.enabled=true --set zabbixServer.replicaCount=1 --set postgresAccess.host=postgres --set postgresAccess.password=zabbix123"
cleanup_namespace

# Scenario 4: transition from a standalone Zabbix Server to HA via helm upgrade
log "scenario 4: standalone -> HA transition"
kubectl create namespace "$NAMESPACE"
create_external_postgres
kubectl --namespace "$NAMESPACE" create secret generic db-access \
  --from-literal host=postgres --from-literal port=5432 \
  --from-literal user=zabbix --from-literal password=zabbix123 --from-literal dbname=zabbix
helm install --wait --namespace "$NAMESPACE" "$RELEASE" "$CHART" \
  --set postgresAccess.existingSecretName=db-access --set postgresql.enabled=false
# Wait for the standalone Zabbix Server to appear in the ha_node table
timeout 120 bash -c 'until [ "$(kubectl --namespace "'"$NAMESPACE"'" exec postgres -- psql -U zabbix -d zabbix -tAc "SELECT COUNT(*) FROM ha_node WHERE name='"''"' AND status=3")" = 1 ]; do sleep 3; done'
helm upgrade --wait --namespace "$NAMESPACE" "$RELEASE" \
  --set postgresAccess.existingSecretName=db-access --set postgresql.enabled=false \
  --set zabbixServer.zabbixServerHA.enabled=true --set zabbixServer.replicaCount=2 "$CHART"
# Wait for one active and one standby pod
timeout 180 bash -c 'until [ "$(kubectl --namespace "'"$NAMESPACE"'" get pods -l zabbix.com/server-ha-role=active -o name | wc -l)" = 1 ] && [ "$(kubectl --namespace "'"$NAMESPACE"'" get pods -l zabbix.com/server-ha-role=standby -o name | wc -l)" = 1 ]; do sleep 3; done'
show_pods
kubectl --namespace "$NAMESPACE" exec postgres -- psql -U zabbix -d zabbix -c "SELECT name, address, status FROM ha_node"
helm test --namespace "$NAMESPACE" "$RELEASE"
helm uninstall --wait "$RELEASE" --namespace "$NAMESPACE"
cleanup_namespace

log "ALL SCENARIOS PASSED"