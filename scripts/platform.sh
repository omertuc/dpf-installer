#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

log "Phase: platform"
require_cmds oc helm envsubst
require_cluster
require_vars \
  OPENSHIFT_PULL_SECRET \
  DPU_WORKER_CONFIG_CHART DPU_WORKER_CONFIG_VERSION \
  MAINTENANCE_OPERATOR_CHART MAINTENANCE_OPERATOR_VERSION \
  GITOPS_OPERATOR_CHANNEL GITOPS_OPERATOR_CSV

if is_simulated_dpus && uses_virtual_media && [[ "${HOSTED_PLACE_ON_LVMS_WORKERS:-false}" == true ]]; then
  # A single-replica hosted control plane can block later worker drains.
  # Settle the registry policy before creating any hosted workloads.
  require_simulated_dpus
  apply_simulated_hostdriver_mirror
fi

log "Installing dpu-worker-config ${DPU_WORKER_CONFIG_VERSION}"
helm_upgrade dpu-worker-config \
  "$DPU_WORKER_CONFIG_CHART" \
  --version "$DPU_WORKER_CONFIG_VERSION" \
  --registry-config "$OPENSHIFT_PULL_SECRET" \
  --namespace dpf-hcp-provisioner-system \
  --create-namespace \
  --disable-openapi-validation \
  --wait \
  --timeout "$HELM_TIMEOUT"

oc get mcp worker-dpu || log "worker-dpu MachineConfigPool is not listed yet"
oc get machineconfig dpu-worker-configuration || log "dpu-worker-configuration MachineConfig is not listed yet"

oc apply -f - <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: dpf-operator-system
EOF

apply_manifest "$(manifest platform/cert-manager-operator.yaml)"
wait_pods_match cert-manager cert-manager "$WAIT_MEDIUM"

if uses_metallb; then
  apply_manifest "$(manifest platform/metallb-operator.yaml)"
  wait_pods_match openshift-operators metallb-operator "$WAIT_MEDIUM"
else
  log "HOSTED_CLUSTER_VIP is empty: skipping the MetalLB operator (the hosted API uses a NodePort)"
fi

apply_manifest "$(manifest platform/gitops-operator.yaml)"
gitops_ns=openshift-gitops-operator
if [[ "$GITOPS_OPERATOR_APPROVAL" == Manual ]]; then
  installed_csv=$(oc get subscription "$gitops_ns" -n "$gitops_ns" -o jsonpath='{.status.installedCSV}')
  if [[ "$installed_csv" != "$GITOPS_OPERATOR_CSV" ]]; then
    plan=$(oc wait subscription "$gitops_ns" -n "$gitops_ns" \
      --for='jsonpath={.status.installPlanRef.name}' --timeout="${WAIT_MEDIUM}s" \
      -o jsonpath='{.status.installPlanRef.name}')
    [[ -n "$plan" ]] || die 'GitOps subscription has no install plan'
    # JSONPath `{.}` does not emit the current element of a string array.
    plan_csvs=$(oc get installplan "$plan" -n "$gitops_ns" \
      -o go-template='{{range .spec.clusterServiceVersionNames}}{{println .}}{{end}}')
    # Approve the configured starting CSV, not subsequent upgrades.
    grep -Fxq "$GITOPS_OPERATOR_CSV" <<< "$plan_csvs" \
      || die "GitOps install plan $plan does not contain $GITOPS_OPERATOR_CSV (found: ${plan_csvs:-none})"
    while IFS= read -r csv; do
      [[ "$csv" != openshift-gitops-operator.* || "$csv" == "$GITOPS_OPERATOR_CSV" ]] \
        || die "GitOps install plan $plan also contains unpinned $csv"
    done <<< "$plan_csvs"
    oc patch installplan "$plan" -n "$gitops_ns" --type=merge -p '{"spec":{"approved":true}}'
  fi
fi
wait_pods_match "$gitops_ns" "$gitops_ns" "$WAIT_MEDIUM"

log "Installing maintenance-operator ${MAINTENANCE_OPERATOR_VERSION}"
helm_upgrade maintenance-operator "$MAINTENANCE_OPERATOR_CHART" \
  --namespace dpf-operator-system \
  --create-namespace \
  --disable-openapi-validation \
  --version "$MAINTENANCE_OPERATOR_VERSION" \
  --values "$(manifest platform/maintenance-operator-values.yaml)" \
  --wait \
  --timeout "$HELM_TIMEOUT"

oc get pods -n dpf-operator-system
log "Platform operators installed"
