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
helm repo add --force-update dpf-repository "$DPF_HELM_REPO"
helm repo update dpf-repository
helm_upgrade dpf-operator dpf-repository/dpf-operator \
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

  apply_zero_trust_bootstrap_auth

  export SKIP_DPU_NODE_DISCOVERY=false
  [[ "$ZT_DPU_DISCOVERY_MODE" == "static" ]] && SKIP_DPU_NODE_DISCOVERY=true
fi

# DPF v26.4 has no deploymentMode field; newer CRDs require it at creation.
# Inspect the installed schema so rendering also works with development charts.
mode_field=$(oc get crd dpfoperatorconfigs.operator.dpu.nvidia.com \
  -o jsonpath='{.spec.versions[?(@.name=="v1alpha1")].schema.openAPIV3Schema.properties.spec.properties.deploymentMode.type}')
export DPF_DEPLOYMENT_MODE_CONFIG=""
if [[ "$mode_field" == string ]]; then
  export DPF_DEPLOYMENT_MODE_CONFIG="deploymentMode: ${DPF_DEPLOYMENT_MODE}"
fi
apply_manifest "$(manifest "$(dpfoperatorconfig_manifest)")"
wait_rollout dpf-operator-system dpf-provisioning-controller-manager "$WAIT_MEDIUM"
wait_rollout dpf-operator-system dpuservice-controller-manager "$WAIT_MEDIUM"
oc get pods -n dpf-operator-system

if is_zero_trust; then
  configure_zero_trust_bfb_registry
  configure_zero_trust_dpu_inventory
elif is_simulated_dpus && uses_virtual_media && [[ "${HOSTED_PLACE_ON_LVMS_WORKERS:-false}" == true ]]; then
  # A new simulated worker needs the BFB before OVN and cluster DNS are up.
  # Use a service we own so controller restarts do not reallocate its NodePort.
  require_cmds jq
  wait_for_named service bfb-registry "$WAIT_MEDIUM"
  oc get service bfb-registry -n dpf-operator-system -o json | jq -e '
    {apiVersion:"v1",kind:"Service",metadata:{name:"bfb-registry-sim-host",namespace:.metadata.namespace},
     spec:{type:"NodePort",selector:.spec.selector,ports:[{name:"http",port:8082,targetPort:8082}]}}
    | select(.spec.selector|length>0)' | oc apply -f -
  registry_node=$(oc get nodes -l dpf-sim/storage=true -o json | jq -er '
    [.items[] | select(any(.status.conditions[]; .type=="Ready" and .status=="True")) |
     .status.addresses[] | select(.type=="InternalIP" and (.address|test("^[0-9.]+$"))) | .address][0]')
  registry_port=$(oc get service bfb-registry-sim-host -n dpf-operator-system -o jsonpath='{.spec.ports[0].nodePort}')
  [[ "$registry_port" =~ ^[0-9]+$ ]] || die 'BFB registry NodePort is not allocated'
  registry_url="http://${registry_node}:${registry_port}"
  oc patch dpfoperatorconfig dpfoperatorconfig -n dpf-operator-system --type=merge \
    -p "$(jq -nc --arg url "$registry_url" '{spec:{provisioningController:{registry:{loadBalancerAddress:$url}}}}')"
  # The override must reach new host agents before the workers phase starts.
  registry_deadline=$((SECONDS + WAIT_MEDIUM))
  until oc get deployment dpf-provisioning-controller-manager -n dpf-operator-system -o json \
    | jq -e --arg arg "--bfb-registry-load-balancer-address=${registry_url}" \
      'any(.spec.template.spec.containers[].args[]?; . == $arg)' >/dev/null; do
    ((SECONDS < registry_deadline)) || die 'Provisioning controller did not adopt the BFB registry URL'
    sleep 5
  done
  wait_rollout dpf-operator-system dpf-provisioning-controller-manager "$WAIT_MEDIUM"
fi

log "DPF operator configured"
