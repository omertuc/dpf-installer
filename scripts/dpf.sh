#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

log "Phase: dpf"
require_cmds oc helm envsubst
require_cluster
require_vars \
  DPF_HELM_REPO DPF_VERSION \
  HOST_CLUSTER_API NODES_MTU TARGETCLUSTER_API_SERVER_PORT FLANNEL_POD_CIDR
require_simulated_dpus

if is_zero_trust; then
  require_zero_trust
  power_on_zero_trust_hosts
fi

log "Installing dpf-operator ${DPF_VERSION}"
if [[ "$DPF_HELM_REPO" == oci://* ]]; then
  dpf_chart="${DPF_HELM_REPO%/}/dpf-operator"
else
  helm repo add --force-update dpf-repository "$DPF_HELM_REPO"
  helm repo update dpf-repository
  dpf_chart=dpf-repository/dpf-operator
fi
helm_upgrade dpf-operator "$dpf_chart" \
  --namespace dpf-operator-system \
  --version "$DPF_VERSION" \
  --set kamajiEtcdDefrag.enabled=false \
  --set isOpenshift=true \
  --set enableNodeFeatureRules=false \
  --wait \
  --timeout "$HELM_TIMEOUT"

wait_rollout dpf-operator-system dpf-operator-controller-manager "$WAIT_MEDIUM"

log "Creating dpf-pull-secret for DPF operator image pulls from private registries"
oc create secret generic dpf-pull-secret \
  -n dpf-operator-system \
  --from-file=.dockerconfigjson="${OPENSHIFT_PULL_SECRET}" \
  --type=kubernetes.io/dockerconfigjson \
  --dry-run=client -o yaml | oc apply -f -

if is_zero_trust; then
  log "Zero Trust mode: granting the privileged SCC to the DPF default service account"
  oc adm policy add-scc-to-user privileged -z default -n dpf-operator-system

  apply_manifest "$(manifest dpf/zero-trust/bmc-shared-password.yaml)"

  apply_dpu_bootstrap_auth

  export SKIP_DPU_NODE_DISCOVERY=false
  [[ "$ZT_DPU_DISCOVERY_MODE" == "static" ]] && SKIP_DPU_NODE_DISCOVERY=true
elif [[ "${DPF_SIM_DPU_AGENT_BOOTSTRAP_AUTH:-false}" == true ]]; then
  if ! is_simulated_dpus || [[ "${DPF_VERSION#v}" != 26.8.0 ]]; then
    die 'DPF_SIM_DPU_AGENT_BOOTSTRAP_AUTH requires simulated DPUs and stock DPF 26.8.0'
  fi
  # The stock agent authenticates to the management API with a per-DPU
  # bootstrap token, even in host-trusted mode.
  apply_dpu_bootstrap_auth
fi

# DPF v26.4 has no deploymentMode field; newer CRDs require it at creation.
# Inspect the installed schema so rendering also works with development charts.
mode_field=$(oc get crd dpfoperatorconfigs.operator.dpu.nvidia.com \
  -o jsonpath='{.spec.versions[?(@.name=="v1alpha1")].schema.openAPIV3Schema.properties.spec.properties.deploymentMode.type}')
export DPF_DEPLOYMENT_MODE_CONFIG=""
if [[ "$mode_field" == string ]]; then
  export DPF_DEPLOYMENT_MODE_CONFIG="deploymentMode: ${DPF_DEPLOYMENT_MODE}"
fi
if [[ -n "${DPF_DPU_AGENT_BOOTSTRAP_CREDENTIAL:-}" ]]; then
  bootstrap_field=$(oc get crd dpfoperatorconfigs.operator.dpu.nvidia.com \
    -o jsonpath='{.spec.versions[?(@.name=="v1alpha1")].schema.openAPIV3Schema.properties.spec.properties.provisioningController.properties.dpuAgentBootstrapCredential.type}')
  [[ "$bootstrap_field" == string ]] || die 'Selected DPF chart does not support dpuAgentBootstrapCredential'
  require_cmds yq
  yq '.spec.provisioningController.dpuAgentBootstrapCredential = strenv(DPF_DPU_AGENT_BOOTSTRAP_CREDENTIAL)' \
    "$(manifest "$(dpfoperatorconfig_manifest)")" | oc apply -f -
else
  apply_manifest "$(manifest "$(dpfoperatorconfig_manifest)")"
fi
wait_rollout dpf-operator-system dpf-provisioning-controller-manager "$WAIT_MEDIUM"
wait_rollout dpf-operator-system dpuservice-controller-manager "$WAIT_MEDIUM"
oc get pods -n dpf-operator-system

if is_zero_trust; then
  configure_zero_trust_bfb_registry
  configure_zero_trust_dpu_inventory
elif is_simulated_dpus && uses_virtual_media && [[ "${HOSTED_PLACE_ON_LVMS_WORKERS:-false}" == true ]]; then
  # A new simulated worker needs the BFB before OVN and cluster DNS are up.
  configure_simulated_bfb_registry
fi

log "DPF operator configured"
