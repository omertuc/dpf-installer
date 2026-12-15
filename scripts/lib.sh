#!/usr/bin/env bash
# Shared helpers for the DPF installer. Source this file; do not execute it.

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  echo "ERROR: scripts/lib.sh is a library" >&2
  exit 1
fi

if [[ -n "${DPF_LIB_LOADED:-}" ]]; then
  return 0
fi
DPF_LIB_LOADED=1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MANIFESTS_DIR="${ROOT}/manifests"
GENERATED_DIR="${ROOT}/generated/manifests"

ENV_VARS=(
  HOST_CLUSTER_API
  BASE_DOMAIN
  NODES_MTU
  OVN_MTU
  TARGETCLUSTER_API_SERVER_PORT
  FLANNEL_POD_CIDR
  NUM_VFS
  BFB_URL
  BFB_ATF
  BFB_BSP
  BFB_DOCA
  BFB_UEFI
  OVN_MTU
  OVN_POD_NETWORK
  OVN_SERVICE_NETWORK
  VTEP_CIDR
  DPU_HOST_CIDR
  HOSTED_CLUSTER_NAME
  CLUSTERS_NAMESPACE
  ETCD_STORAGE_CLASS
  OCP_RELEASE_IMAGE
  HOSTED_CONTROL_PLANE_AVAILABILITY
  PULL_SECRET_NAME
  SSH_KEY_SECRET_NAME
  HOSTED_CLUSTER_VIP HOSTED_PLACE_ON_LVMS_WORKERS
  WORKER_NAME
  BMC_USER
  BMC_PASSWORD
  BOOT_MAC
  ROOT_DEVICE
  BMC_IP
  GITOPS_OPERATOR_CHANNEL
  GITOPS_OPERATOR_CSV
  GITOPS_OPERATOR_APPROVAL
  ZT_DPU_DISCOVERY_NAME
  ZT_DPU_BMC_IP_RANGE_START
  ZT_DPU_BMC_IP_RANGE_END
  ZT_DPU_BMC_ROOT_PASSWORD
  ZT_BFB_REGISTRY_PORT
  ZT_HBN_POOL1_CIDR
  ZT_HBN_POOL2_CIDR
  ZT_HBN_LOOPBACK_CIDR
  ZT_CONTROL_PLANE_MTU
  HBN_HELM_REPO_URL
  HBN_HELM_CHART_VERSION
  HBN_IMAGE_REPO
  HBN_IMAGE_TAG
  SKIP_DPU_NODE_DISCOVERY
  DPU_SERIAL
  DPU_SERIAL_NUMBER
  DPU_BMC_IP
  DPU_VALUES
  KATA_RUNTIME_CLASS
  KATA_WORKER_ROLE
  KATA_RHCOS_LAYER_IMAGE
  KATA_TEST_REPLICAS
  SRIOV_PF0_REGULAR_START
  SRIOV_PF0_END
  SRIOV_PF1_END
  KATA_SRIOV_POOL
  HOSTED_CLUSTER_VIP_SPEC HOSTED_NODE_SELECTOR_SPEC
  SRIOV_VF_RDMA
  SIMULATED_DPU_HOSTDRIVER_IMAGE_REPO SIMULATED_DPU_HOSTDRIVER_SOURCE_REPO
  SIMULATED_DPU_OVS_CNI_CONFIG SIMULATED_DPU_CNI_INSTALLER_CONFIG DPF_DEPLOYMENT_MODE_CONFIG DPF_DPU_AGENT_BOOTSTRAP_CONFIG
  SIMULATED_DPU_OVN_DPU_MANIFESTS
  SIMULATED_DPU_HOST_SCRIPT_B64
  SIMULATED_DPU_UDEV_RULES_B64
  SIMULATED_DPU_DPUSIMAAS_ENV_B64
  DPUSIMAAS_FABRIC_URL
  WORKER_LIVE_ISO_URL
  WORKER_ISO_ROOT_DEVICES
  WORKER_ISO_CONFIG_HASH
  WORKER_ISO_URL
  WORKER_INSTALL_TIMEOUT
)

log() {
  printf '==> %s\n' "$*"
}

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

strip_quotes() {
  local value="$1"
  if [[ "$value" == \"*\" ]]; then
    value="${value:1:${#value}-2}"
  elif [[ "$value" == \'*\' ]]; then
    value="${value:1:${#value}-2}"
  fi
  printf '%s' "$value"
}

trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

# Drop ambient values so a shell KUBECONFIG or CLUSTER_NAME cannot retarget the install.
MANAGED_VARS=(
  "${ENV_VARS[@]}"
  KUBECONFIG OPENSHIFT_PULL_SECRET SSH_KEY
  CLUSTER_NAME HOSTED_OPENSHIFT_VERSION WORKER_COUNT
  DPU_WORKER_CONFIG_CHART DPU_WORKER_CONFIG_VERSION
  MAINTENANCE_OPERATOR_CHART MAINTENANCE_OPERATOR_VERSION
  DPF_HELM_REPO DPF_VERSION
  OVN_TEMPLATE_CHART_URL OVN_CHART_VERSION
  KATA_ENABLED KATA_NAD_NAME KATA_INJECTOR_RESOURCE_NAME
  KATA_NUM_VFS KATA_SRIOV_POOL_NAME KATA_SKIP_RHCOS_LAYER
  DPF_HCP_PROVISIONER_CHART DPF_HCP_PROVISIONER_VERSION \
  DPF_HCP_PROVISIONER_IMAGE_REPO DPF_HCP_PROVISIONER_IMAGE_TAG DPF_HCP_PROVISIONER_IMAGE_PULL_SECRET
  GRAFANA_OPERATOR_CHART GRAFANA_OPERATOR_VERSION
  HELM_TIMEOUT WAIT_SHORT WAIT_MEDIUM WAIT_CONDITIONS WAIT_HOSTED
  WORKER_JOIN_TIMEOUT DPU_READY_TIMEOUT APPLY_RETRIES
  DPF_DEPLOYMENT_MODE ZT_DPU_DISCOVERY_MODE
  WORKER_PROVISIONING
  SIMULATED_DPUS_ONLY DPUSIMAAS_URL DPUSIMAAS_CLUSTER
  SIMULATED_DPU_OVN_CHART_URL SIMULATED_DPU_OVN_CHART_VERSION SIMULATED_DPU_OVS_CNI_IMAGE
)

load_env() {
  local env_file="${ROOT}/.env"
  local line key value v
  [[ -f "$env_file" ]] || die "Missing ${env_file}. Copy .env.example to .env and edit it."

  for v in "${MANAGED_VARS[@]}"; do
    unset "$v"
  done
  for v in $(compgen -e); do
    if [[ "$v" =~ ^WORKER_[0-9]+_ ]]; then
      unset "$v"
    fi
    if [[ "$v" =~ ^DPU[1-9][0-9]*_(SERIAL|BMC_IP)$ ]]; then
      unset "$v"
    fi
  done

  while IFS= read -r line || [[ -n "$line" ]]; do
    line="$(trim "${line%$'\r'}")"
    [[ "$line" =~ ^# ]] && continue
    [[ -z "$line" ]] && continue
    [[ "$line" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || die "Invalid .env line: ${line}"
    key="${line%%=*}"
    value="$(trim "$(strip_quotes "$(trim "${line#*=}")")")"
    export "$key=$value"
  done <"$env_file"
}

apply_derived() {
  export GITOPS_OPERATOR_APPROVAL="${GITOPS_OPERATOR_APPROVAL:-Automatic}"
  [[ "$GITOPS_OPERATOR_APPROVAL" == Automatic || "$GITOPS_OPERATOR_APPROVAL" == Manual ]] \
    || die 'GITOPS_OPERATOR_APPROVAL must be Automatic or Manual'
  if [[ -n "${CLUSTER_NAME:-}" && -n "${BASE_DOMAIN:-}" ]]; then
    : "${HOST_CLUSTER_API:=api.${CLUSTER_NAME}.${BASE_DOMAIN}}"
  fi
  if [[ -n "${HOSTED_OPENSHIFT_VERSION:-}" ]]; then
    : "${OCP_RELEASE_IMAGE:=quay.io/openshift-release-dev/ocp-release:${HOSTED_OPENSHIFT_VERSION}-multi}"
  fi
  : "${KATA_ENABLED:=false}"
  : "${WORKER_PROVISIONING:=baremetalhost}"
  : "${WORKER_INSTALL_TIMEOUT:=${WORKER_JOIN_TIMEOUT:-7200}}"
  : "${SIMULATED_DPUS_ONLY:=false}"
  : "${DPUSIMAAS_CLUSTER:=${CLUSTER_NAME:-}}"
  : "${SIMULATED_DPU_HOSTDRIVER_IMAGE_REPO:=quay.io/otuchfel/hostdriver-sim}"
  : "${SIMULATED_DPU_HOSTDRIVER_SOURCE_REPO:=nvcr.io/nvidia/doca/hostdriver}"
  : "${SIMULATED_DPU_OVN_CHART_URL:=oci://quay.io/otuchfel/charts}"
  : "${SIMULATED_DPU_OVN_CHART_VERSION:=v26.4.1-ocp-release-v4.22-simdpu}"
  : "${SIMULATED_DPU_OVS_CNI_IMAGE:=quay.io/otuchfel/sim-dpu:ovs-cni-simsf-veth2-arm64}"
  export HOST_CLUSTER_API OCP_RELEASE_IMAGE KATA_ENABLED WORKER_PROVISIONING WORKER_INSTALL_TIMEOUT \
    SIMULATED_DPUS_ONLY DPUSIMAAS_CLUSTER SIMULATED_DPU_HOSTDRIVER_IMAGE_REPO SIMULATED_DPU_HOSTDRIVER_SOURCE_REPO \
    SIMULATED_DPU_OVN_CHART_URL SIMULATED_DPU_OVN_CHART_VERSION SIMULATED_DPU_OVS_CNI_IMAGE

  case "$KATA_ENABLED" in
    true | false) ;;
    *) die "KATA_ENABLED must be 'true' or 'false' (got '${KATA_ENABLED}')" ;;
  esac
  case "$WORKER_PROVISIONING" in
    baremetalhost | virtual-media) ;;
    *) die "WORKER_PROVISIONING must be 'baremetalhost' or 'virtual-media' (got '${WORKER_PROVISIONING}')" ;;
  esac
  case "$SIMULATED_DPUS_ONLY" in
    true | false) ;;
    *) die "SIMULATED_DPUS_ONLY must be 'true' or 'false' (got '${SIMULATED_DPUS_ONLY}')" ;;
  esac

  # The DPFHCPProvisioner gets spec.virtualIP only when a VIP is set; without
  # one, a SingleReplica hosted API is exposed through a NodePort instead of
  # MetalLB (see require_hosted_cluster_vip).
  HOSTED_CLUSTER_VIP_SPEC=""
  if [[ -n "${HOSTED_CLUSTER_VIP:-}" ]]; then
    HOSTED_CLUSTER_VIP_SPEC="virtualIP: ${HOSTED_CLUSTER_VIP}"
  fi
  HOSTED_NODE_SELECTOR_SPEC=""
  if [[ "${HOSTED_PLACE_ON_LVMS_WORKERS:-false}" == true ]]; then
    HOSTED_NODE_SELECTOR_SPEC='nodeSelector: {dpf-sim/storage: "true"}'
  fi
  export HOSTED_CLUSTER_VIP_SPEC HOSTED_NODE_SELECTOR_SPEC
  compute_simulated_dpu_values

  require_vars \
    TARGETCLUSTER_API_SERVER_PORT CLUSTERS_NAMESPACE \
    PULL_SECRET_NAME SSH_KEY_SECRET_NAME WORKER_COUNT \
    DPU_WORKER_CONFIG_CHART DPU_WORKER_CONFIG_VERSION \
    MAINTENANCE_OPERATOR_CHART MAINTENANCE_OPERATOR_VERSION \
    DPF_HELM_REPO DPF_VERSION DPF_DEPLOYMENT_MODE \
    OVN_TEMPLATE_CHART_URL OVN_CHART_VERSION OVN_POD_NETWORK OVN_SERVICE_NETWORK \
    DPF_HCP_PROVISIONER_CHART DPF_HCP_PROVISIONER_VERSION \
    GRAFANA_OPERATOR_CHART GRAFANA_OPERATOR_VERSION \
    GITOPS_OPERATOR_CHANNEL GITOPS_OPERATOR_CSV \
    BFB_ATF BFB_BSP BFB_DOCA BFB_UEFI \
    HELM_TIMEOUT WAIT_SHORT WAIT_MEDIUM WAIT_CONDITIONS WAIT_HOSTED \
    WORKER_JOIN_TIMEOUT DPU_READY_TIMEOUT APPLY_RETRIES

  case "$DPF_DEPLOYMENT_MODE" in
    host-trusted | zero-trust) ;;
    *) die "DPF_DEPLOYMENT_MODE must be 'host-trusted' or 'zero-trust' (got '${DPF_DEPLOYMENT_MODE}')" ;;
  esac
  require_hosted_openshift_version_format

  resolve_path_var KUBECONFIG
  resolve_path_var OPENSHIFT_PULL_SECRET
  resolve_path_var SSH_KEY
}

resolve_path_var() {
  local name="$1"
  local value="${!name:-}"
  [[ -n "$value" ]] || return 0
  if [[ "$value" != /* ]]; then
    value="${ROOT}/${value}"
  fi
  export "$name=$value"
}

build_envsubst_format() {
  local v fmt=""
  for v in "${ENV_VARS[@]}"; do
    fmt+=" \${${v}}"
  done
  ENVSUBST_FORMAT="${fmt# }"
}

require_cmds() {
  local c
  for c in "$@"; do
    command -v "$c" >/dev/null 2>&1 || die "Required command not found: ${c}"
  done
}

require_vars() {
  local v missing=()
  for v in "$@"; do
    if [[ -z "${!v:-}" ]]; then
      missing+=("$v")
    fi
  done
  if ((${#missing[@]} > 0)); then
    die "Missing or empty in .env: ${missing[*]}"
  fi
}

require_file() {
  local path="$1"
  local label="$2"
  [[ -f "$path" ]] || die "${label} not found: ${path}"
}

require_cluster() {
  require_vars KUBECONFIG
  require_file "$KUBECONFIG" "KUBECONFIG"
  export KUBECONFIG
}

require_seconds() {
  local name="$1"
  [[ "${!name}" =~ ^[0-9]+$ ]] || die "${name} must be a number of seconds (got '${!name}')"
}

require_common() {
  require_vars \
    KUBECONFIG OPENSHIFT_PULL_SECRET SSH_KEY \
    CLUSTER_NAME BASE_DOMAIN HOST_CLUSTER_API \
    HOSTED_OPENSHIFT_VERSION OCP_RELEASE_IMAGE \
    VTEP_CIDR NUM_VFS NODES_MTU OVN_MTU \
    DPU_HOST_CIDR FLANNEL_POD_CIDR BFB_URL \
    HOSTED_CLUSTER_NAME CLUSTERS_NAMESPACE ETCD_STORAGE_CLASS \
    PULL_SECRET_NAME SSH_KEY_SECRET_NAME \
    DPU_WORKER_CONFIG_VERSION MAINTENANCE_OPERATOR_VERSION \
    DPF_HELM_REPO DPF_VERSION OVN_CHART_VERSION DPF_HCP_PROVISIONER_VERSION \
    GITOPS_OPERATOR_CHANNEL GITOPS_OPERATOR_CSV \
    TARGETCLUSTER_API_SERVER_PORT
  require_seconds WAIT_SHORT
  require_seconds WAIT_MEDIUM
  require_seconds WAIT_CONDITIONS
  require_seconds WAIT_HOSTED
  require_seconds WORKER_JOIN_TIMEOUT
  require_seconds DPU_READY_TIMEOUT
  require_cluster
  require_file "$OPENSHIFT_PULL_SECRET" "OPENSHIFT_PULL_SECRET"
  require_file "$SSH_KEY" "SSH_KEY"
  grep -q '"auths"' "$OPENSHIFT_PULL_SECRET" \
    || die "OPENSHIFT_PULL_SECRET does not look like a docker config JSON: ${OPENSHIFT_PULL_SECRET}"
  grep -Eq '^(ssh-|ecdsa-)' "$SSH_KEY" \
    || die "SSH_KEY does not look like a public key: ${SSH_KEY}"
  [[ "$WORKER_COUNT" =~ ^[0-9]+$ ]] || die "WORKER_COUNT must be a number"
  require_nodes_mtu
  require_hosted_cluster_vip
  require_worker_provisioning
  require_simulated_dpus
}

# HOSTED_CLUSTER_VIP may be left empty only for a SingleReplica hosted control
# plane: the HCP provisioner then exposes the hosted API through a NodePort
# instead of a MetalLB LoadBalancer, and the installer skips MetalLB.
require_hosted_cluster_vip() {
  [[ -n "${HOSTED_CLUSTER_VIP:-}" ]] && return 0
  [[ "${HOSTED_CONTROL_PLANE_AVAILABILITY:-}" == "SingleReplica" ]] \
    || die "HOSTED_CLUSTER_VIP is required unless HOSTED_CONTROL_PLANE_AVAILABILITY=SingleReplica (got '${HOSTED_CONTROL_PLANE_AVAILABILITY:-}')"
}

# MetalLB only backs the hosted API VIP.
uses_metallb() {
  [[ -n "${HOSTED_CLUSTER_VIP:-}" ]]
}

# Tested OpenShift version-skew combinations. HyperShift supports running a
# hosted cluster on a different OCP version than the management cluster, but
# this installer's bundle (DPF version, BFB/DOCA, the OVN injector chart) has
# only been validated against the pairs below. Key is the management
# cluster's major.minor; value is a space-separated list of hosted
# major.minor versions tested against that management version. Add a row
# only after NVIDIA/QE validate the combination against this bundle. See the
# "Hosted and management OpenShift versions" section in README.md.
declare -A VERSION_SKEW_MATRIX=(
  ["4.22"]="4.22"
)

# Reduces a full x.y.z OpenShift version to its major.minor.
minor_version() {
  local v="$1" maj min patch
  IFS='.' read -r maj min patch <<<"$v"
  printf '%s.%s' "$maj" "$min"
}

require_hosted_openshift_version_format() {
  [[ "${HOSTED_OPENSHIFT_VERSION:-}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || die "HOSTED_OPENSHIFT_VERSION must be a full OpenShift version x.y.z (got '${HOSTED_OPENSHIFT_VERSION:-}')"
}

# Confirms the configured hosted cluster version is a tested pairing with the
# management cluster's running version. Requires oc to already be
# authenticated against the management cluster (preflight runs this after
# `oc whoami`).
require_version_skew() {
  local mgmt_version mgmt_minor hosted_minor allowed
  require_hosted_openshift_version_format
  mgmt_version="$(oc get clusterversion version -o jsonpath='{.status.desired.version}' 2>/dev/null)" \
    || die "Could not read the management cluster's OpenShift version (oc get clusterversion version)"
  [[ -n "$mgmt_version" ]] || die "Management cluster OpenShift version is empty"
  mgmt_minor="$(minor_version "$mgmt_version")"
  hosted_minor="$(minor_version "$HOSTED_OPENSHIFT_VERSION")"
  allowed="${VERSION_SKEW_MATRIX[$mgmt_minor]:-}"
  [[ -n "$allowed" ]] \
    || die "Management cluster is running OpenShift ${mgmt_version} (${mgmt_minor}), which has no tested hosted-cluster versions in VERSION_SKEW_MATRIX (scripts/lib.sh). See README.md 'Hosted and management OpenShift versions'."
  [[ " ${allowed} " == *" ${hosted_minor} "* ]] \
    || die "HOSTED_OPENSHIFT_VERSION=${HOSTED_OPENSHIFT_VERSION} (${hosted_minor}) is not a tested pairing with management cluster OpenShift ${mgmt_version} (${mgmt_minor}). Tested hosted versions for management ${mgmt_minor}: ${allowed}. See README.md 'Hosted and management OpenShift versions'."
  log "Version skew ok: management OpenShift ${mgmt_version}, hosted OpenShift ${HOSTED_OPENSHIFT_VERSION}"
}

# NODES_MTU selects which DPUFlavor to apply.
require_nodes_mtu() {
  case "${NODES_MTU:-}" in
    9000|1500) ;;
    *) die "NODES_MTU must be 9000 or 1500 (got '${NODES_MTU:-}')" ;;
  esac
}

dpuflavor_manifest() {
  if is_zero_trust; then
    printf '%s\n' "dpu-services/zero-trust/dpuflavor.yaml"
    return 0
  fi
  require_nodes_mtu
  printf '%s\n' "dpu-services/dpuflavor-${NODES_MTU}.yaml"
}

dpfoperatorconfig_manifest() {
  if is_zero_trust; then
    printf '%s\n' "dpf/zero-trust/dpfoperatorconfig.yaml"
  else
    printf '%s\n' "dpf/dpfoperatorconfig.yaml"
  fi
}

require_workers() {
  local i field name
  # Zero Trust never provisions a BareMetalHost; WORKER_* variables are unused.
  if is_zero_trust; then
    return 0
  fi
  if [[ "$WORKER_COUNT" == "0" ]]; then
    return 0
  fi
  if uses_virtual_media; then
    # Virtual media boots the host's own ISO; it has no use for the boot MAC.
    require_vars WORKER_NAME BMC_IP BMC_USER BMC_PASSWORD ROOT_DEVICE
  else
    require_vars WORKER_NAME BMC_IP BMC_USER BMC_PASSWORD BOOT_MAC ROOT_DEVICE
  fi
  for ((i = 2; i <= WORKER_COUNT; i++)); do
    for field in NAME BMC_IP BMC_USER BMC_PASSWORD BOOT_MAC ROOT_DEVICE; do
      [[ "$field" == "BOOT_MAC" ]] && uses_virtual_media && continue
      name="WORKER_${i}_${field}"
      [[ -n "${!name:-}" ]] || die "Missing ${name} in .env (WORKER_COUNT=${WORKER_COUNT})"
    done
  done
}

require_install_vars() {
  require_common
  require_workers
}

####################################################################
# Virtual-media worker provisioning helpers
#
# WORKER_PROVISIONING=virtual-media installs host-trusted DPU workers
# without Metal3 and without the installer machine reaching the BMCs: the
# cluster builds the worker install ISO (coreos-installer iso customize on
# the cluster's RHCOS live ISO, with the worker-dpu pointer Ignition) and
# serves it on a NodePort, and a Job per worker drives the worker's BMC over
# Redfish (manifests/workers/virtual-media/). See README.md "Worker
# provisioning without Metal3".
####################################################################

VIRTUAL_MEDIA_NAMESPACE=dpf-worker-provisioning

uses_virtual_media() {
  [[ "${WORKER_PROVISIONING:-baremetalhost}" == "virtual-media" ]]
}

require_worker_provisioning() {
  uses_virtual_media || return 0
  if is_zero_trust; then
    die "WORKER_PROVISIONING=virtual-media supports DPF_DEPLOYMENT_MODE=host-trusted only"
  fi
}

# Prints the root devices of all configured workers, once each.
worker_root_devices() {
  local i name devices=" "
  for ((i = 1; i <= WORKER_COUNT; i++)); do
    if ((i == 1)); then
      name=FIRST_ROOT_DEVICE
      [[ -n "${FIRST_WORKER_SAVED:-}" ]] || name=ROOT_DEVICE
    else
      name="WORKER_${i}_ROOT_DEVICE"
    fi
    [[ "$devices" == *" ${!name} "* ]] || devices+="${!name} "
  done
  trim "$devices"
}

# Prints the configured worker names, space separated.
worker_names() {
  local i name names="${FIRST_WORKER_NAME-${WORKER_NAME}}"
  for ((i = 2; i <= WORKER_COUNT; i++)); do
    name="WORKER_${i}_NAME"
    names+=" ${!name}"
  done
  printf '%s' "$names"
}

# The ISO a worker boots: one per root device, named like iso-server.yaml
# names them (/dev/vda -> worker-dev-vda.iso).
worker_iso_name() {
  printf 'worker%s.iso' "${1//\//-}"
}

# Builds and serves the worker install ISO in the cluster, then sets
# WORKER_ISO_BASE_URL to where the BMCs fetch it: the NodePort on the
# InternalIP of a Ready node that is not a DPU worker. $1 is the
# openshift-machine-api secret holding the pointer Ignition.
prepare_worker_iso() {
  local user_data_secret="$1"
  local dir user_data live_url node_port node_ip
  require_cmds python3
  dir="$(manifest workers/virtual-media)"

  user_data="$(oc get secret "$user_data_secret" -n openshift-machine-api -o jsonpath='{.data.userData}')"
  [[ -n "$user_data" ]] || die "Secret ${user_data_secret} in openshift-machine-api has no userData"
  if [[ "$user_data_secret" != "worker-dpu-user-data-managed" ]]; then
    # The worker pool's pointer Ignition, pointed at the worker-dpu pool.
    user_data="$(printf '%s' "$user_data" | base64 -d | sed 's#/config/worker"#/config/worker-dpu"#' | base64 | tr -d '\n')"
  fi

  live_url="$(oc get configmap coreos-bootimages -n openshift-machine-config-operator -o jsonpath='{.data.stream}' \
    | python3 -c 'import json, sys; print(json.load(sys.stdin)["architectures"]["x86_64"]["artifacts"]["metal"]["formats"]["iso"]["disk"]["location"])')" \
    || die "Could not read the x86_64 RHCOS live ISO URL from configmap coreos-bootimages in openshift-machine-config-operator"
  log "RHCOS live ISO: ${live_url}"

  export WORKER_LIVE_ISO_URL="$live_url"
  WORKER_ISO_ROOT_DEVICES="$(worker_root_devices)"
  export WORKER_ISO_ROOT_DEVICES
  WORKER_ISO_CONFIG_HASH="$(
    {
      printf '%s\n%s\n%s\n' "$user_data" "$live_url" "$WORKER_ISO_ROOT_DEVICES"
      cat "${dir}/post-install.sh"
    } | cksum | cut -d' ' -f1
  )"
  export WORKER_ISO_CONFIG_HASH

  apply_manifest "$(manifest workers/virtual-media/namespace.yaml)"
  log "Creating the worker Ignition secret and the virtual-media scripts in ${VIRTUAL_MEDIA_NAMESPACE}"
  printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: worker-ignition\n  namespace: %s\ntype: Opaque\ndata:\n  worker.ign: %s\n' \
    "$VIRTUAL_MEDIA_NAMESPACE" "$user_data" | oc apply -f -
  oc create configmap worker-virtual-media-scripts -n "$VIRTUAL_MEDIA_NAMESPACE" \
    --from-file=post-install.sh="${dir}/post-install.sh" \
    --from-file=redfish-virtual-media.py="${dir}/redfish-virtual-media.py" \
    --dry-run=client -o yaml | oc apply -f -
  log "Building the worker install ISO for root device(s): ${WORKER_ISO_ROOT_DEVICES}"
  apply_manifest "$(manifest workers/virtual-media/iso-server.yaml)"
  wait_rollout "$VIRTUAL_MEDIA_NAMESPACE" worker-iso "$WAIT_HOSTED"

  node_port="$(oc get service worker-iso -n "$VIRTUAL_MEDIA_NAMESPACE" -o jsonpath='{.spec.ports[0].nodePort}')"
  [[ "$node_port" =~ ^[0-9]+$ ]] || die "Service worker-iso in ${VIRTUAL_MEDIA_NAMESPACE} has no NodePort"
  node_ip="$(oc get nodes -l '!node-role.kubernetes.io/worker-dpu' \
    -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.conditions[?(@.type=="Ready")].status}{" "}{.status.addresses[?(@.type=="InternalIP")].address}{"\n"}{end}' \
    | awk -v skip=" $(worker_names) " '
        $2 != "True" || index(skip, " " $1 " ") { next }
        { for (i = 3; i <= NF; i++) if ($i ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) { print $i; exit } }')"
  [[ -n "$node_ip" ]] || die "No Ready non-DPU node with an IPv4 InternalIP to serve the worker ISO from"
  export WORKER_ISO_BASE_URL="http://${node_ip}:${node_port}"
  log "Worker install ISO served at ${WORKER_ISO_BASE_URL}/"
}

# Starts the vmedia-<worker> Job that installs the current worker (use_worker)
# through its BMC. Skipped when the worker's node already exists or its Job is
# still running or has succeeded: a new Job would reinstall the host. A failed
# Job is replaced.
start_virtual_media_worker() {
  local job="vmedia-${WORKER_NAME}" state
  if find_worker_node "$WORKER_NAME" >/dev/null 2>&1; then
    log "Node ${WORKER_NAME} already exists; not installing it again"
    return 0
  fi
  state="$(virtual_media_job_state)"
  case "$state" in
    running | succeeded)
      log "Job ${job} is already ${state}; leaving it"
      return 0
      ;;
    failed)
      log "Job ${job} failed before; replacing it"
      oc delete job "$job" -n "$VIRTUAL_MEDIA_NAMESPACE" --wait=true
      ;;
  esac
  WORKER_ISO_URL="${WORKER_ISO_BASE_URL}/$(worker_iso_name "$ROOT_DEVICE")"
  export WORKER_ISO_URL
  log "Installing ${WORKER_NAME} from ${WORKER_ISO_URL} through BMC ${BMC_IP} (Job ${job})"
  # base64 data, so any character in the credentials is safe; never printed.
  printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: %s-bmc\n  namespace: %s\ntype: Opaque\ndata:\n  username: %s\n  password: %s\n' \
    "$WORKER_NAME" "$VIRTUAL_MEDIA_NAMESPACE" \
    "$(printf '%s' "$BMC_USER" | base64 | tr -d '\n')" \
    "$(printf '%s' "$BMC_PASSWORD" | base64 | tr -d '\n')" | oc apply -f -
  apply_manifest "$(manifest workers/virtual-media/redfish-job.yaml)"
}

# Prints the current worker's vmedia-<worker> Job state: succeeded, failed,
# running, or missing.
virtual_media_job_state() {
  local counts
  counts="$(oc get job "vmedia-${WORKER_NAME}" -n "$VIRTUAL_MEDIA_NAMESPACE" \
    -o jsonpath='{.status.succeeded}/{.status.failed}' 2>/dev/null)" || {
    echo missing
    return 0
  }
  case "$counts" in
    [1-9]*/*) echo succeeded ;;
    */[1-9]*) echo failed ;;
    *) echo running ;;
  esac
}

####################################################################
# Simulated DPU helpers
#
# SIMULATED_DPUS_ONLY=true: every DPU host is a simulated host-trusted
# DPU host leased from dpusimaas (DPUSIMAAS_URL). The hosts get a simulated
# BlueField-3 (MachineConfig), DPF's DMS pods the simulated hostdriver, OVN-
# Kubernetes on the DPUs --simulate-dpu (OVN chart with
# dpuManifests.simulateDPU), and the DPUs' simulated SFs a patched ovs-cni.
# Nodes where the leaf router is on-link route VTEP_CIDR through it. See
# README.md "Simulated DPUs".
####################################################################

is_simulated_dpus() {
  [[ "${SIMULATED_DPUS_ONLY:-false}" == "true" ]]
}

require_simulated_dpus() {
  is_simulated_dpus || return 0
  require_vars DPUSIMAAS_URL DPUSIMAAS_CLUSTER SIMULATED_DPU_HOSTDRIVER_IMAGE_REPO \
    SIMULATED_DPU_OVN_CHART_URL SIMULATED_DPU_OVN_CHART_VERSION SIMULATED_DPU_OVS_CNI_IMAGE
  if is_zero_trust; then
    die "SIMULATED_DPUS_ONLY=true supports DPF_DEPLOYMENT_MODE=host-trusted only"
  fi
  # The DPUs' traffic leaves through the simulator's leaf router onto a 1500 MTU LAN.
  [[ "${NODES_MTU:-}" == "1500" ]] || die "SIMULATED_DPUS_ONLY=true requires NODES_MTU=1500 (got '${NODES_MTU:-}')"
}

# Exports the template values that differ for simulated DPUs. With
# SIMULATED_DPUS_ONLY=false they render the manifests exactly as before.
compute_simulated_dpu_values() {
  local dir="${MANIFESTS_DIR}/simulated-dpus"
  SRIOV_VF_RDMA=true
  SIMULATED_DPU_OVS_CNI_CONFIG=""
  SIMULATED_DPU_CNI_INSTALLER_CONFIG='disable: true'
  SIMULATED_DPU_OVN_DPU_MANIFESTS=""
  if is_simulated_dpus; then
    # Simulated BlueField VFs (igb) have no RDMA.
    SRIOV_VF_RDMA=false
    # Simulated SF device IDs need the simulator's OVS CNI binary. DPF 26.8
    # installs it via cniInstaller rather than the legacy ovsCNI component.
    if [[ -n "${SIMULATED_DPU_CNI_INSTALLER_IMAGE:-}" ]]; then
      SIMULATED_DPU_CNI_INSTALLER_CONFIG="disable: false
    installer:
      image: ${SIMULATED_DPU_CNI_INSTALLER_IMAGE}"
    else
      SIMULATED_DPU_OVS_CNI_CONFIG="ovsCNI:
    cni:
      image: ${SIMULATED_DPU_OVS_CNI_IMAGE}"
    fi
    # The simulated DPUs' OVN chart: --simulate-dpu, and the host PF MAC from the node name.
    SIMULATED_DPU_OVN_DPU_MANIFESTS="simulateDPU: true"
  fi
  : "${DPUSIMAAS_URL:=}"
  DPUSIMAAS_FABRIC_URL="${DPUSIMAAS_URL%/}/v1/fabric?cluster=${DPUSIMAAS_CLUSTER:-}"
  SIMULATED_DPU_HOST_SCRIPT_B64="$(base64 <"${dir}/dpusim-bf3-host.sh" | tr -d '\n')"
  SIMULATED_DPU_UDEV_RULES_B64="$(base64 <"${dir}/99-dpusim.rules" | tr -d '\n')"
  SIMULATED_DPU_DPUSIMAAS_ENV_B64="$(printf 'DPUSIMAAS_URL=%s\n' "${DPUSIMAAS_URL%/}" | base64 | tr -d '\n')"
  export SRIOV_VF_RDMA SIMULATED_DPU_OVS_CNI_CONFIG SIMULATED_DPU_CNI_INSTALLER_CONFIG SIMULATED_DPU_OVN_DPU_MANIFESTS \
    DPUSIMAAS_FABRIC_URL SIMULATED_DPU_HOST_SCRIPT_B64 SIMULATED_DPU_UDEV_RULES_B64 \
    SIMULATED_DPU_DPUSIMAAS_ENV_B64
}

# Applies the simulated DPU hosts' MachineConfig (worker-dpu pool), the
# hostdriver mirror, and the fabric-routes DaemonSet, then waits until the
# worker-dpu pool serves the MachineConfig, so hosts that join afterwards boot
# with it instead of rebooting for it. No-op unless SIMULATED_DPUS_ONLY=true.
apply_simulated_dpu_hosts() {
  local mc=99-worker-dpu-simulated-dpu start sources
  is_simulated_dpus || return 0
  require_simulated_dpus
  oc get mcp worker-dpu >/dev/null 2>&1 \
    || die "MachineConfigPool worker-dpu not found. Run 'make platform' first (dpu-worker-config creates it)."
  log "SIMULATED_DPUS_ONLY=true: applying the simulated BlueField host MachineConfig, hostdriver mirror, and fabric routes"
  apply_manifest "$(manifest simulated-dpus/machineconfig.yaml)"
  apply_simulated_hostdriver_mirror
  apply_manifest "$(manifest simulated-dpus/fabric-routes.yaml)"
  log "Waiting up to ${WAIT_MEDIUM}s for MachineConfigPool worker-dpu to render ${mc}"
  start=$SECONDS
  while true; do
    sources="$(oc get mcp worker-dpu -o jsonpath='{.spec.configuration.source[*].name}' 2>/dev/null || true)"
    [[ " ${sources} " == *" ${mc} "* ]] && break
    if ((SECONDS - start >= WAIT_MEDIUM)); then
      die "MachineConfigPool worker-dpu did not render ${mc} within ${WAIT_MEDIUM}s"
    fi
    sleep 10
  done
  log "Simulated DPU host configuration applied"
}

apply_simulated_hostdriver_mirror() {
  apply_manifest "$(manifest simulated-dpus/hostdriver-mirror.yaml)"
  if uses_virtual_media && [[ "${HOSTED_PLACE_ON_LVMS_WORKERS:-false}" == true ]]; then
    # A drain can interrupt the ISO server or the non-retryable Redfish job.
    wait_for_simulated_hostdriver_mirror
  fi
}

wait_for_simulated_hostdriver_mirror() {
  local deadline=$((SECONDS + WAIT_HOSTED)) pool state rendered source config
  require_cmds jq base64
  for pool in master worker; do
    log "Waiting for management pool ${pool} to finish the simulated hostdriver mirror rollout"
    while ((SECONDS < deadline)); do
      state=$(oc get mcp "$pool" -o json)
      rendered=$(jq -r '.spec.configuration.name // empty' <<< "$state")
      if [[ -n "$rendered" ]] && jq -e --arg rendered "$rendered" '
        .status.configuration.name == $rendered and
        any(.status.conditions[]?; .type == "Updated" and .status == "True") and
        .status.machineCount > 0 and .status.readyMachineCount == .status.machineCount
      ' <<< "$state" >/dev/null; then
        source=$(oc get machineconfig "$rendered" -o jsonpath='{.spec.config.storage.files[?(@.path=="/etc/containers/registries.conf")].contents.source}')
        if [[ "$source" == data:*';base64,'* ]] &&
           config=$(base64 -d <<< "${source#*,}") &&
           grep -Fq -- "$SIMULATED_DPU_HOSTDRIVER_IMAGE_REPO" <<< "$config"; then
          log "Management pool ${pool} is ready on ${rendered} with the simulated hostdriver mirror"
          continue 2
        fi
      fi
      sleep 10
    done
    oc get mcp "$pool" || true
    die "Management pool ${pool} did not finish the hostdriver mirror rollout within ${WAIT_HOSTED}s"
  done
}

set_simulated_bfb_registry_url() {
  local url=$1 deadline=$((SECONDS + WAIT_MEDIUM))
  oc patch dpfoperatorconfig dpfoperatorconfig -n dpf-operator-system --type=merge \
    -p "$(jq -nc --arg url "$url" '{spec:{provisioningController:{registry:{loadBalancerAddress:$url}}}}')"
  until oc get deployment dpf-provisioning-controller-manager -n dpf-operator-system -o json \
    | jq -e --arg arg "--bfb-registry-load-balancer-address=${url}" \
      'any(.spec.template.spec.containers[].args[]?; . == $arg)' >/dev/null; do
    ((SECONDS < deadline)) || die 'Provisioning controller did not adopt the BFB registry URL'
    sleep 5
  done
  wait_rollout dpf-operator-system dpf-provisioning-controller-manager "$WAIT_MEDIUM"
}

configure_simulated_bfb_registry() {
  local ns=dpf-operator-system svc node port
  require_cmds jq
  wait_for_named service bfb-registry "$WAIT_MEDIUM"
  svc=$(oc get service bfb-registry -n "$ns" -o json)
  if jq -e 'any(.spec.ports[]; .name == "https")' <<< "$svc" >/dev/null; then
    if [[ "${DPF_SIM_BFB_STABLE_DNS:-false}" == true ]]; then
      configure_simulated_bfb_registry_dns
    else
      configure_simulated_bfb_registry_https
    fi
    return
  fi

  # Older DPF uses HTTP; the separate service preserves its NodePort across restarts.
  jq -e '
    {apiVersion:"v1",kind:"Service",metadata:{name:"bfb-registry-sim-host",namespace:.metadata.namespace},
     spec:{type:"NodePort",selector:.spec.selector,ports:[{name:"http",port:8082,targetPort:8082}]}}
    | select(.spec.selector|length>0)' <<< "$svc" | oc apply -f -
  node=$(oc get nodes -l dpf-sim/storage=true -o json | jq -er '
    [.items[] | select(any(.status.conditions[]; .type=="Ready" and .status=="True")) |
     .status.addresses[] | select(.type=="InternalIP" and (.address|test("^[0-9.]+$"))) | .address][0]')
  port=$(oc get service bfb-registry-sim-host -n "$ns" -o jsonpath='{.spec.ports[0].nodePort}')
  [[ "$port" =~ ^[0-9]+$ ]] || die 'BFB registry NodePort is not allocated'
  set_simulated_bfb_registry_url "http://${node}:${port}"
}

configure_simulated_bfb_registry_dns() (
  local ns=dpf-operator-system name=bfb-registry service=bfb-registry-sim-https
  local ca node port url deadline status candidate nodes
  local -A last_result=()
  local conf=/etc/dpusimaas/dnsmasq.conf record=/etc/dpusimaas/bfb-registry.host-record.conf
  require_cmds curl dnsmasq systemctl
  [[ -w "$conf" ]] || die 'Stable BFB DNS requires running the installer on the private-LAN simulator hypervisor'
  # The vendor cert always includes bfb-registry. A ready management worker's
  # Cluster-policy NodePort forwards to the active registry, wherever it runs.
  node=$(oc get nodes -l dpf-sim/storage=true -o json | jq -er '
    [.items[] | select(any(.status.conditions[]; .type == "Ready" and .status == "True")) |
     .status.addresses[] | select(.type == "InternalIP" and (.address|test("^[0-9.]+$"))) | .address][0]')
  # Stock DPF 26.8 owns its Service with the provisioning leader Pod and
  # does not persist the port across recreation. Use an independent Service
  # with the same backend selector and HTTPS target, as for legacy HTTP.
  oc get service "$name" -n "$ns" -o json | jq -e --arg service "$service" '
    select(.spec.selector | length > 0)
    | {apiVersion:"v1",kind:"Service",metadata:{name:$service,namespace:.metadata.namespace},
       spec:{type:"NodePort",externalTrafficPolicy:"Cluster",selector:.spec.selector,
             ports:[.spec.ports[] | select(.name=="https") | {name,port,targetPort,protocol}]}}
    | select(.spec.ports | length == 1)' | oc apply -f -
  port=$(oc get service "$service" -n "$ns" -o jsonpath='{.spec.ports[?(@.name=="https")].nodePort}')
  [[ "$port" =~ ^[0-9]+$ ]] || die 'Simulated BFB registry has no HTTPS NodePort'
  local config="host-record=${name},${node},60" include="conf-file=${record}"
  if ! grep -Fxq "$config" "$record" 2>/dev/null || ! grep -Fxq "$include" "$conf"; then
    printf '%s\n' "$config" > "$record"
    if ! grep -Fxq "$include" "$conf"; then
      printf '\n%s\n' "$include" >> "$conf"
    fi
    dnsmasq --test --conf-file="$conf"
    systemctl restart dpusimaas-dnsmasq.service
  fi
  systemctl is-active --quiet dpusimaas-dnsmasq.service
  url="https://${name}:${port}"
  set_simulated_bfb_registry_url "$url"
  ca=$(mktemp)
  trap 'rm -f -- "$ca"' EXIT
  # The controller Deployment can be Ready before its replacement registry
  # pod is Ready and before OVN has programmed the NodePort backend.
  log "Waiting up to ${WAIT_MEDIUM}s for the HTTPS BFB registry NodePort"
  deadline=$((SECONDS + WAIT_MEDIUM))
  while ((SECONDS < deadline)); do
    if oc --request-timeout=8s get configmap dpf-ca-trust-bundle -n "$ns" -o jsonpath='{.data.ca\.crt}' > "$ca" && [[ -s "$ca" ]] &&
       nodes=$(oc --request-timeout=8s get nodes -l dpf-sim/storage=true -o json | jq -r '
         .items[] | select(any(.status.conditions[]; .type=="Ready" and .status=="True")) |
         .status.addresses[] | select(.type=="InternalIP" and (.address|test("^[0-9.]+$"))) | .address'); then
      # A Ready node can still have a bad NodePort path. Keep the signed DNS
      # identity, but try another Ready storage worker before failing.
      for candidate in $nodes; do
        ((SECONDS < deadline)) || break
        if status=$(curl --silent --show-error --noproxy '*' --connect-timeout 3 --max-time 6 --cacert "$ca" \
          --resolve "${name}:${port}:${candidate}" -o /dev/null -w '%{http_code}' "$url/" 2>&1) &&
          [[ "$status" =~ ^(2[0-9][0-9]|403|404)$ ]]; then
          if [[ $candidate != "$node" ]]; then
            printf 'host-record=%s,%s,60\n' "$name" "$candidate" > "$record"
            dnsmasq --test --conf-file="$conf"
            systemctl restart dpusimaas-dnsmasq.service
            systemctl is-active --quiet dpusimaas-dnsmasq.service
          fi
          log "Verified BFB registry TLS at ${url} via management worker ${candidate}"
          return 0
        fi
        if [[ ${last_result[$candidate]:-} != "$status" ]]; then
          log "BFB registry probe at ${candidate}:${port}: ${status}"
          last_result[$candidate]=$status
        fi
      done
    fi
    sleep 5
  done
  oc --request-timeout=8s -n "$ns" get pod "$name" -o wide || true
  oc --request-timeout=8s -n "$ns" get service "$name" "$service" -o wide || true
  oc --request-timeout=8s -n "$ns" get endpointslice -l "kubernetes.io/service-name=${service}" -o json \
    | jq -c '.items[] | {name:.metadata.name,ports:.ports,endpoints:[.endpoints[]? | {addresses,nodeName,conditions}]}' || true
  die 'Could not verify the DPF HTTPS BFB registry DNS name with its published CA'
)

configure_simulated_bfb_registry_https() (
  local ns=dpf-operator-system ca node port url status deadline
  require_cmds curl
  ca=$(mktemp)
  trap 'rm -f -- "$ca"' EXIT
  # DPF signs for the registry pod's host IP, not arbitrary NodePort IPs.
  # Restarting the controller can move the registry, so verify the URL after
  # the rollout and retry with the newly advertised host IP if it moved.
  for _ in 1 2 3; do
    oc wait pod/bfb-registry -n "$ns" --for=condition=Ready --timeout="${WAIT_MEDIUM}s"
    node=$(oc get pod bfb-registry -n "$ns" -o jsonpath='{.status.hostIP}')
    port=$(oc get service bfb-registry -n "$ns" -o jsonpath='{.spec.ports[?(@.name=="https")].nodePort}')
    [[ "$node" =~ ^[0-9.]+$ && "$port" =~ ^[0-9]+$ ]] || die 'BFB registry has no HTTPS NodePort or IPv4 host address'
    url="https://${node}:${port}"
    set_simulated_bfb_registry_url "$url"
    deadline=$((SECONDS + WAIT_SHORT))
    while ((SECONDS < deadline)); do
      if [[ $(oc get pod bfb-registry -n "$ns" -o jsonpath='{.status.hostIP}' 2>/dev/null || true) != "$node" ]]; then
        break
      fi
      if oc get configmap dpf-ca-trust-bundle -n "$ns" -o jsonpath='{.data.ca\.crt}' > "$ca" && [[ -s "$ca" ]] &&
         status=$(curl -s --max-time 6 --cacert "$ca" -o /dev/null -w '%{http_code}' "$url/") &&
         [[ "$status" =~ ^(2[0-9][0-9]|403|404)$ ]]; then
        log "Verified BFB registry TLS at ${url}"
        return 0
      fi
      sleep 5
    done
  done
  die 'Could not verify the DPF HTTPS BFB registry NodePort with its published CA'
)

# Points the HCP provisioner's at the simulated DPUs'
# OVN chart (dpuManifests.simulateDPU) through its dpuservicetemplate-overrides
# ConfigMap, keyed by the DPF major.minor. No-op unless SIMULATED_DPUS_ONLY=true.
apply_simulated_dpu_template_overrides() {
  local major_minor overrides
  is_simulated_dpus || return 0
  major_minor="${DPF_VERSION#v}"
  major_minor="$(cut -d. -f1-2 <<<"$major_minor")"
  overrides="{\"${major_minor}\":{\"ovn\":{\"chartRepoURL\":\"${SIMULATED_DPU_OVN_CHART_URL}\",\"chartVersion\":\"${SIMULATED_DPU_OVN_CHART_VERSION}\"}}}"
  log "SIMULATED_DPUS_ONLY=true: OVN DPUServiceTemplate chart ${SIMULATED_DPU_OVN_CHART_URL} ${SIMULATED_DPU_OVN_CHART_VERSION} (DPF ${major_minor})"
  oc create configmap dpuservicetemplate-overrides \
    -n dpf-hcp-provisioner-system \
    --from-literal=overrides.json="$overrides" \
    --dry-run=client -o yaml | oc apply -f -
}

####################################################################
# Kata helpers
#
# Kata support spans three phases: injector (runtime-class mapping on the
# OVN resource injector webhook), dpu-services (a dedicated SR-IOV VF pool),
# and kata (OSC operator, KataConfig, MachineConfigs, RuntimeClass). All are
# host-trusted only. See README.md "Kata support".
####################################################################

require_kata_vars() {
  require_vars KATA_RUNTIME_CLASS KATA_NAD_NAME KATA_INJECTOR_RESOURCE_NAME \
    KATA_NUM_VFS KATA_SRIOV_POOL_NAME KATA_RHCOS_LAYER_IMAGE KATA_TEST_REPLICAS
  : "${KATA_SKIP_RHCOS_LAYER:=false}"
  export KATA_SKIP_RHCOS_LAYER
  case "$KATA_SKIP_RHCOS_LAYER" in
    true | false) ;;
    *) die "KATA_SKIP_RHCOS_LAYER must be 'true' or 'false' (got '${KATA_SKIP_RHCOS_LAYER}')" ;;
  esac
  [[ "$KATA_NUM_VFS" =~ ^[1-9][0-9]*$ ]] || die "KATA_NUM_VFS must be a positive integer (got '${KATA_NUM_VFS}')"
  [[ "$KATA_TEST_REPLICAS" =~ ^[0-9]+$ ]] || die "KATA_TEST_REPLICAS must be a non-negative integer (got '${KATA_TEST_REPLICAS}')"
}

# DPU hosts are in MCP worker-dpu even when the management cluster is SNO.
kata_worker_role() {
  if oc get mcp worker-dpu >/dev/null 2>&1; then
    printf 'worker-dpu\n'
  else
    printf 'worker\n'
  fi
}

# Fails when the discovered DPU hardware is outside the envelope the NVIDIA
# DPF Operator documentation supports: exactly one dual-port BlueField-3 DPU
# (B3240, B3220, or B3210) per worker node. Multi-DPU hosts are documented
# as not supported, and single-port SKUs (e.g. B3140L) are not in the
# supported model list. No-op when nothing is discovered yet: fresh installs
# have no DPUDevices at preflight or render time, so the workers phase runs
# this continuously, where discovery first appears.
validate_dpu_hardware() {
  local out line name node ports
  local -A per_node=()
  command -v oc >/dev/null 2>&1 || return 0
  out="$(oc get dpudevices -n dpf-operator-system \
    -o jsonpath='{range .items[*]}{.metadata.name}={.metadata.labels.provisioning\.dpu\.nvidia\.com/dpunode-name}={.metadata.labels.provisioning\.dpu\.nvidia\.com/dpudevice-num-of-pfs}{"\n"}{end}' 2>/dev/null)" || return 0
  [[ -n "$out" ]] || return 0
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    name="${line%%=*}"
    line="${line#*=}"
    node="${line%%=*}"
    ports="${line##*=}"
    per_node["$node"]=$(( ${per_node["$node"]:-0} + 1 ))
    if [[ "$ports" != "2" ]]; then
      die "DPU ${name} on node ${node} reports ${ports:-an unknown} port count (dpudevice-num-of-pfs). Only dual-port BlueField-3 DPUs are supported (B3240, B3220, or B3210); single-port SKUs such as B3140L are outside the supported model list. Replace the DPU with a supported model."
    fi
  done <<<"$out"
  for node in "${!per_node[@]}"; do
    if (( per_node["$node"] > 1 )); then
      die "Node ${node} has ${per_node["$node"]} discovered DPUs. The DPF documentation requires exactly one DPU per worker node (multi-DPU hosts are not supported). Remove the extra DPUs from this host."
    fi
  done
  return 0
}

# Pre-install DPU hardware check through a worker's BMC (Redfish). The DPF
# documentation supports exactly one dual-port BlueField-3 DPU (B3240, B3220,
# or B3210) per worker node, so this fails before anything is installed when
# the BMC's PCIe inventory lists more than one BlueField-3 (it counts
# physically present DPUs, including faulty ones) or the network adapter
# inventory reports a port count other than two. Best effort: skipped with
# a warning when curl is unavailable, the BMC is unreachable, or it does not
# expose these Redfish inventories; the workers phase enforces the same
# rules against DPF discovery as the backstop. Read failures of any kind
# (BMC unreachable, rejected credentials, missing or partially unreadable
# inventories) never abort the install: they log a warning and skip. Only
# positive evidence of unsupported hardware fails preflight.
check_dpu_hardware_bmc() {
  local bmc_ip="$1" bmc_user="$2" bmc_password="$3"
  command -v curl >/dev/null 2>&1 || { log "WARNING: curl not found; skipping the BMC DPU hardware check"; return 0; }
  local rf=(-s -k -f -u "${bmc_user}:${bmc_password}" --connect-timeout 5 --max-time 15)
  local out chassis_list candidate detail ch="" pcie_col dev id bus buses="" count=0
  local adapters adapter ports serial dev_failed=0 adapter_failed=0
  out="$(curl "${rf[@]}" "https://${bmc_ip}/redfish/v1/Chassis" 2>/dev/null)" || true
  if [[ -z "$out" ]]; then
    log "WARNING: BMC ${bmc_ip} did not answer Redfish (unreachable, or the credentials were rejected); skipping the BMC DPU hardware check"
    return 0
  fi
  chassis_list="$(grep -o '"/redfish/v1/Chassis/[^"?]*"' <<<"$out" | tr -d '"')"
  while IFS= read -r candidate; do
    [[ -n "$candidate" ]] || continue
    if pcie_col="$(curl "${rf[@]}" "https://${bmc_ip}${candidate}/PCIeDevices" 2>/dev/null)" \
      && grep -q '/PCIeDevices/' <<<"$pcie_col"; then
      ch="$candidate"
      break
    fi
  done <<<"$chassis_list"
  if [[ -z "$ch" ]]; then
    log "WARNING: BMC ${bmc_ip} does not expose a Redfish PCIe inventory; skipping the BMC DPU hardware check"
    return 0
  fi
  # One BlueField-3 per PCIe function group (bus prefix of the device id).
  while IFS= read -r dev; do
    [[ -n "$dev" ]] || continue
    if ! detail="$(curl "${rf[@]}" "https://${bmc_ip}${dev}" 2>/dev/null)"; then
      dev_failed=1
      continue
    fi
    grep -qi 'bluefield' <<<"$detail" || continue
    id="${dev##*/}"
    bus="${id%-*}"
    if [[ " $buses " != *" $bus "* ]]; then
      buses+=" $bus"
      count=$((count + 1))
    fi
  done < <(grep -o '"/redfish/v1/Chassis/[^"]*/PCIeDevices/[^"]*"' <<<"$pcie_col" | tr -d '"')
  if (( dev_failed )); then
    log "WARNING: the PCIe inventory of BMC ${bmc_ip} could not be read completely; the DPU count may be understated and the workers phase re-verifies it"
    (( count > 0 )) || return 0
  fi
  if (( count == 0 )); then
    die "The PCIe inventory of BMC ${bmc_ip} lists no BlueField DPU. This install expects exactly one dual-port BlueField-3 per worker node."
  fi
  if (( count > 1 )); then
    die "The PCIe inventory of BMC ${bmc_ip} lists ${count} BlueField DPUs. The DPF documentation requires exactly one DPU per worker node (multi-DPU hosts are not supported). Remove the extra DPUs."
  fi
  adapters="$(curl "${rf[@]}" "https://${bmc_ip}${ch}/NetworkAdapters" 2>/dev/null)" || true
  if [[ -z "$adapters" ]] || ! grep -q '/NetworkAdapters/' <<<"$adapters"; then
    log "WARNING: BMC ${bmc_ip} does not expose a Redfish network adapter inventory; the workers phase verifies the port count"
    return 0
  fi
  while IFS= read -r adapter; do
    [[ -n "$adapter" ]] || continue
    if ! detail="$(curl "${rf[@]}" "https://${bmc_ip}${adapter}" 2>/dev/null)"; then
      adapter_failed=1
      continue
    fi
    grep -qi 'bluefield' <<<"$detail" || continue
    # The adapter document (one JSON line) carries the port count and the
    # DPU serial number; no second fetch is needed.
    ports="$(grep -o '"NetworkPorts@odata.count": *[0-9]*' <<<"$detail" | grep -o '[0-9]*$')"
    serial="$(grep -o '"SerialNumber": *"[^"]*"' <<<"$detail" | head -1 | cut -d'"' -f4 | tr -d ' ')"
    if [[ -z "$ports" ]]; then
      log "WARNING: BMC ${bmc_ip} does not report a port count for its BlueField-3; the workers phase verifies it"
      return 0
    fi
    if [[ "$ports" != "2" ]]; then
      die "The BlueField-3 in the inventory of BMC ${bmc_ip} reports ${ports} network port(s). Only dual-port BlueField-3 DPUs (B3240, B3220, or B3210) are supported; single-port SKUs such as B3140L are outside the supported model list."
    fi
    log "BMC ${bmc_ip}: one dual-port BlueField-3 DPU confirmed${serial:+ (serial ${serial})}"
    return 0
  done < <(grep -o '"/redfish/v1/Chassis/[^"]*/NetworkAdapters/[^"]*"' <<<"$adapters" | tr -d '"')
  if (( adapter_failed )); then
    log "WARNING: the network adapter inventory of BMC ${bmc_ip} could not be read completely; the workers phase verifies the port count"
    return 0
  fi
  die "The BlueField-3 in BMC ${bmc_ip} is present in the PCIe inventory but does not report as a functional network adapter; it is likely faulty. Check or replace the DPU."
}

# Returns 0 when at least one DPU exists in dpf-operator-system and every one
# of them is Ready.
dpus_all_ready() {
  local phases p
  phases="$(oc get dpu -n dpf-operator-system -o jsonpath='{.items[*].status.phase}' 2>/dev/null || true)"
  [[ -n "$phases" ]] || return 1
  for p in $phases; do
    [[ "$p" == "Ready" ]] || return 1
  done
  return 0
}

# Splits the regular PF0 VF range to carve out a dedicated Kata pool when
# KATA_ENABLED=true. Exports SRIOV_PF0_REGULAR_START, SRIOV_PF0_END,
# SRIOV_PF1_END, and KATA_SRIOV_POOL (a YAML devicePluginResources list item,
# or empty) for nodesriovdevicepluginconfig.yaml.
compute_sriov_vf_ranges() {
  local vf_range_end=$((NUM_VFS - 1))
  local pf0_regular_start=2
  KATA_SRIOV_POOL=""
  if [[ "${KATA_ENABLED:-false}" == "true" ]]; then
    require_vars KATA_NUM_VFS KATA_SRIOV_POOL_NAME
    [[ "$KATA_NUM_VFS" =~ ^[1-9][0-9]*$ ]] || die "KATA_NUM_VFS must be a positive integer (got '${KATA_NUM_VFS}')"
    ((pf0_regular_start + KATA_NUM_VFS < NUM_VFS)) || die "KATA_NUM_VFS (${KATA_NUM_VFS}) must be less than NUM_VFS - ${pf0_regular_start} ($((NUM_VFS - pf0_regular_start)))"
    local kata_vf_start=$pf0_regular_start
    local kata_vf_end=$((pf0_regular_start + KATA_NUM_VFS - 1))
    pf0_regular_start=$((kata_vf_end + 1))
    log "KATA_ENABLED=true: kata SR-IOV pool ${KATA_SRIOV_POOL_NAME} takes PF0 VFs ${kata_vf_start}-${kata_vf_end}; regular pool PF0 VFs ${pf0_regular_start}-${vf_range_end}"
    KATA_SRIOV_POOL="- name: ${KATA_SRIOV_POOL_NAME}
      type: vf
      ranges:
        - pfIndex: 0
          start: ${kata_vf_start}
          end: ${kata_vf_end}"
  fi
  export SRIOV_PF0_REGULAR_START="$pf0_regular_start"
  export SRIOV_PF0_END="$vf_range_end"
  export SRIOV_PF1_END="$vf_range_end"
  export KATA_SRIOV_POOL
}

is_template() {
  case "$(basename "$1")" in
    gitops-operator.yaml | nfd-instance.yaml | dpfoperatorconfig.yaml | dpuflavor-9000.yaml | dpuflavor-1500.yaml | bfb.yaml | ovn-k.yaml | dpuservice-nad.yaml | dpuservice-ipam.yaml | dpucluster.yaml | dpfhcpprovisioner.yaml | bmc-secret.yaml | baremetalhost.yaml | bmc-shared-password.yaml | bfb-registry-nodeport.yaml | dpudiscovery.yaml | dpudevice.yaml | dpunode.yaml | dpuflavor.yaml | dpuservicetemplate.yaml | hbn-configuration.yaml | nodesriovdevicepluginconfig.yaml | 03-iommu.yaml | 03-rhcos-layer.yaml | 04-kata-coldplug.yaml | 05-runtimeclass.yaml | 06-test-deployment.yaml | machineconfig.yaml | hostdriver-mirror.yaml | fabric-routes.yaml | iso-server.yaml | redfish-job.yaml)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

render() {
  envsubst "$ENVSUBST_FORMAT" <"$1"
}

stage_manifest() {
  local src="$1"
  local rel="${src#"${MANIFESTS_DIR}/"}"
  local dest="${GENERATED_DIR}/${rel}"
  mkdir -p "$(dirname "$dest")"
  if is_template "$src"; then
    render "$src" >"$dest"
  else
    cp "$src" "$dest"
  fi
  if [[ "$(basename "$dest")" == "bmc-secret.yaml" ]]; then
    chmod 600 "$dest"
  fi
  printf '%s\n' "$dest"
}

render_all() {
  local f
  rm -rf "$GENERATED_DIR"
  mkdir -p "$GENERATED_DIR"
  chmod 700 "${ROOT}/generated"
  while IFS= read -r -d '' f; do
    stage_manifest "$f" >/dev/null
  done < <(find "$MANIFESTS_DIR" -type f -name '*.yaml' -print0)
}

apply_manifest() {
  local src="$1"
  local tries="${2:-$APPLY_RETRIES}"
  local dest i err
  dest="$(stage_manifest "$src")"
  log "Applying ${src#"${ROOT}/"}"
  for ((i = 1; i <= tries; i++)); do
    if err="$(oc apply -f "$dest" 2>&1)"; then
      printf '%s\n' "$err"
      return 0
    fi
    printf '%s\n' "$err" >&2
    if ((i == tries)); then
      die "oc apply failed for ${src#"${ROOT}/"}"
    fi
    if ! grep -Eq 'no matches for kind|webhook|connection refused|the server could not find the requested resource|failed calling webhook|etcdserver|i/o timeout|TLS handshake timeout|the server is currently unable' <<<"$err"; then
      die "oc apply failed for ${src#"${ROOT}/"}"
    fi
    log "Retrying ${src#"${ROOT}/"} (${i}/${tries})"
    sleep 10
  done
}

manifest() {
  printf '%s\n' "${MANIFESTS_DIR}/$1"
}

wait_pods_match() {
  local ns="$1"
  local pattern="$2"
  local timeout_s="$3"
  local start=$SECONDS lines notready
  log "Waiting up to ${timeout_s}s for pods matching '${pattern}' in ${ns}"
  while true; do
    lines="$(oc get pods -n "$ns" --no-headers 2>/dev/null | grep "$pattern" || true)"
    if [[ -n "$lines" ]]; then
      notready="$(awk '{
        split($2, a, "/")
        if (a[1] != a[2] || ($3 != "Running" && $3 != "Completed" && $3 != "Succeeded")) print
      }' <<<"$lines")"
      if [[ -z "$notready" ]]; then
        log "Pods matching '${pattern}' in ${ns} are ready"
        return 0
      fi
    fi
    if ((SECONDS - start >= timeout_s)); then
      oc get pods -n "$ns" || true
      die "Timed out waiting for pods matching '${pattern}' in ${ns}"
    fi
    sleep 10
  done
}

wait_rollout() {
  local ns="$1"
  local deploy="$2"
  local timeout_s="$3"
  local start=$SECONDS remaining
  log "Waiting up to ${timeout_s}s for deployment/${deploy} in ${ns}"
  while true; do
    if oc get "deployment/${deploy}" -n "$ns" >/dev/null 2>&1; then
      remaining=$((timeout_s - (SECONDS - start)))
      if ((remaining <= 0)); then
        die "Timed out waiting for deployment/${deploy} in ${ns}"
      fi
      oc rollout status "deployment/${deploy}" -n "$ns" --timeout="${remaining}s"
      return 0
    fi
    if ((SECONDS - start >= timeout_s)); then
      die "Timed out waiting for deployment/${deploy} to appear in ${ns}"
    fi
    sleep 5
  done
}

# MultiClusterEngine is cluster-scoped and there is only ever one, whatever
# its name (multiclusterengine/mce from the console, multiclusterengine-sample
# from other installs), so it is found by kind.
check_hypershift() {
  local mce enabled
  mce="$(oc get multiclusterengine -o name 2>/dev/null | head -1 || true)"
  if [[ -z "$mce" ]]; then
    die "No MultiClusterEngine found. This install expects Hypershift on the management cluster."
  fi
  mce="multiclusterengine/${mce##*/}"
  enabled=$(oc get "$mce" -o jsonpath='{.spec.overrides.components[?(@.name=="hypershift")].enabled}')
  if [[ "$enabled" == "false" ]]; then
    die "Hypershift is disabled on ${mce}. Enable spec.overrides.components[name=hypershift] before continuing."
  fi
  if [[ -z "$enabled" ]]; then
    log "${mce} has no hypershift override; assuming the platform default is enabled."
  else
    log "Hypershift component enabled on ${mce}: ${enabled}"
  fi
}

approve_pending_csrs() {
  local pending
  pending="$(oc get csr -o go-template='{{range .items}}{{if not .status}}{{.metadata.name}}{{"\n"}}{{end}}{{end}}')"
  if [[ -z "${pending//[[:space:]]/}" ]]; then
    return 0
  fi
  log "Approving pending certificate signing requests"
  printf '%s\n' "$pending" | xargs -r oc adm certificate approve
}

use_worker() {
  local i="$1"
  local name
  # Worker 1 uses the unnumbered variables, which this function overwrites
  # for the other workers; keep the .env values for later calls.
  if [[ -z "${FIRST_WORKER_SAVED:-}" ]]; then
    FIRST_WORKER_SAVED=1
    FIRST_WORKER_NAME="${WORKER_NAME:-}"
    FIRST_BMC_IP="${BMC_IP:-}"
    FIRST_BMC_USER="${BMC_USER:-}"
    FIRST_BMC_PASSWORD="${BMC_PASSWORD:-}"
    FIRST_BOOT_MAC="${BOOT_MAC:-}"
    FIRST_ROOT_DEVICE="${ROOT_DEVICE:-}"
    FIRST_WORKER_SYSTEM_UUID="${WORKER_SYSTEM_UUID:-}"
  fi
  if ((i == 1)); then
    WORKER_NAME="$FIRST_WORKER_NAME"
    BMC_IP="$FIRST_BMC_IP"
    BMC_USER="$FIRST_BMC_USER"
    BMC_PASSWORD="$FIRST_BMC_PASSWORD"
    BOOT_MAC="$FIRST_BOOT_MAC"
    ROOT_DEVICE="$FIRST_ROOT_DEVICE"
    WORKER_SYSTEM_UUID="$FIRST_WORKER_SYSTEM_UUID"
    if uses_virtual_media; then
      require_vars WORKER_NAME BMC_IP BMC_USER BMC_PASSWORD ROOT_DEVICE
      export BOOT_MAC="${BOOT_MAC:-}"
    else
      require_vars WORKER_NAME BMC_IP BMC_USER BMC_PASSWORD BOOT_MAC ROOT_DEVICE
    fi
    export WORKER_NAME BMC_IP BMC_USER BMC_PASSWORD BOOT_MAC ROOT_DEVICE
    return 0
  fi
  name="WORKER_${i}_NAME"
  export WORKER_NAME="${!name}"
  name="WORKER_${i}_BMC_IP"
  export BMC_IP="${!name}"
  name="WORKER_${i}_BMC_USER"
  export BMC_USER="${!name}"
  name="WORKER_${i}_BMC_PASSWORD"
  export BMC_PASSWORD="${!name}"
  name="WORKER_${i}_BOOT_MAC"
  export BOOT_MAC="${!name:-}"
  name="WORKER_${i}_ROOT_DEVICE"
  export ROOT_DEVICE="${!name}"
  name="WORKER_${i}_SYSTEM_UUID"
  WORKER_SYSTEM_UUID="${!name:-}"
}

# AWS simulator only: keep the worker's existing OVS bridge and management
# address. Deriving the gateway from the emulated PF fails because br-ex
# owns the address. Scope the override to the UUID-verified worker.
reconcile_simulated_dpu_host_ovn() {
  local node="$1" ns=openshift-ovn-kubernetes cm=ovnkube-script-lib
  local config updated info address cidr annotated
  [[ "$node" =~ ^[a-z0-9.-]+$ ]] || die "Invalid simulated worker node name"
  config=$(oc get configmap "$cm" -n "$ns" -o json)
  updated=$(jq -ce --arg node "$node" '
    ("# DPF AWS simulator gateway: " + $node + "\n") as $marker |
    "gateway_interface=\"derive-from-mgmt-port\"" as $anchor |
    if any(.data[]; contains($marker)) then empty
    elif ([.data[] | split($anchor) | length - 1] | add) != 1 then error("unexpected OVN gateway script")
    else .data |= map_values(sub($anchor; $marker +
      "    if [ \"${K8S_NODE}\" = \"" + $node + "\" ]; then\n      gateway_interface=\"br-ex\"\n    else\n      " + $anchor + "\n    fi")) end
  ' <<< "$config") || { [[ $? == 4 ]] || die "Cannot patch simulator OVN gateway"; }
  if [[ -n "$updated" ]]; then
    oc replace -f - <<< "$updated"
    # The network operator may reconcile the script again. Don't restart a
    # healthy OVN pod every time the bootstrap override has to be restored.
    oc get pods -n "$ns" -l app=ovnkube-node-dpu-host --field-selector "spec.nodeName=$node" -o json |
      jq -r '.items[] | select(.metadata.deletionTimestamp == null and any(.status.containerStatuses[]?; .name == "ovnkube-controller" and .state.waiting.reason == "CrashLoopBackOff")) | .metadata.name' |
      while read -r ovn_pod; do
        oc delete pod "$ovn_pod" -n "$ns" --wait=false
      done
  fi
  info=$(oc get node "$node" -o json)
  address=$(jq -r '[.status.addresses[] | select(.type == "InternalIP" and (.address | contains(":") | not)) | .address] | first // empty' <<< "$info")
  [[ -n "$address" ]] || return 0
  cidr=$(python3 -c 'import ipaddress,sys; net=ipaddress.IPv4Network(sys.argv[1]); ip=ipaddress.IPv4Address(sys.argv[2]); assert ip in net; print(f"{ip}/{net.prefixlen}")' "$SIMULATED_DPU_HOST_LAN_CIDR" "$address") || die "Simulated worker address ${address} is not on its private LAN"
  annotated=$(jq -c --arg cidr "$cidr" '
    .metadata.annotations as $existing |
    {metadata:{annotations:(["k8s.ovn.org/node-primary-ifaddr", "k8s.ovn.org/primary-dpu-host-addr"] |
      map(select($existing[.] == null) | {key:.,value:({ipv4:$cidr}|tojson)}) | from_entries)}}
  ' <<< "$info")
  if jq -e '.metadata.annotations | length > 0' <<< "$annotated" >/dev/null; then
    oc patch node "$node" --type=merge -p "$annotated"
  fi
}

node_is_ready() {
  local node="$1"
  local ready
  oc get node "$node" >/dev/null 2>&1 || return 1
  ready="$(oc get node "$node" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}')"
  [[ "$ready" == "True" ]]
}

# Prints the worker node name when the Node object exists. Ready is not required.
# The name is the BMH name, the Redfish hostname, or that hostname's short form.
find_worker_node() {
  local bmh_name="$1"
  local hw="" short="" candidate="" node=""
  if is_simulated_dpus && [[ -n "${WORKER_SYSTEM_UUID:-}" ]]; then
    oc get nodes -o json | jq -er --arg uuid "${WORKER_SYSTEM_UUID,,}" '
      [.items[] | select((.status.nodeInfo.systemUUID // "" | ascii_downcase) == $uuid) | .metadata.name]
      | select(length == 1) | .[0]'
    return
  fi
  hw="$(oc get bmh "$bmh_name" -n openshift-machine-api -o jsonpath='{.status.hardware.hostname}' 2>/dev/null || true)"
  short="${hw%%.*}"
  for candidate in "$bmh_name" "$hw" "$short"; do
    [[ -n "$candidate" ]] || continue
    if oc get node "$candidate" >/dev/null 2>&1; then
      printf '%s\n' "$candidate"
      return 0
    fi
    node="$(oc get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null | awk -v n="$candidate" '$0 == n || index($0, n ".") == 1 { print; exit }' || true)"
    if [[ -n "$node" ]]; then
      printf '%s\n' "$node"
      return 0
    fi
  done
  return 1
}

# Sets WORKER_READY_NODE when the BareMetalHost's node is Ready.
worker_node_ready() {
  local bmh_name="$1"
  local node=""
  WORKER_READY_NODE=""
  node="$(find_worker_node "$bmh_name" || true)"
  [[ -n "$node" ]] || return 1
  if node_is_ready "$node"; then
    WORKER_READY_NODE="$node"
    return 0
  fi
  return 1
}

# First Ready node whose name is not in the space-separated baseline.
new_ready_node() {
  local baseline=" $1 "
  local name="" ready=""
  while IFS= read -r name; do
    [[ -n "$name" ]] || continue
    [[ "$baseline" == *" $name "* ]] && continue
    ready="$(oc get node "$name" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}')"
    if [[ "$ready" == "True" ]]; then
      printf '%s\n' "$name"
      return 0
    fi
  done < <(oc get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null || true)
  return 1
}

apply_secret() {
  local ns="$1"
  shift
  oc create secret "$@" -n "$ns" --dry-run=client -o yaml | oc apply -f -
}

# Helm 4 server-side apply conflicts with another field manager, for example
# worker-dpu spec.paused. --force-conflicts keeps the chart's value on re-run.
helm_upgrade() {
  local args=(upgrade --install)
  if helm upgrade --help 2>/dev/null | grep -q -- '--force-conflicts'; then
    args+=(--force-conflicts)
  fi
  helm "${args[@]}" "$@"
}

####################################################################
# Zero Trust helpers
#
# Zero Trust mode never trusts the host OS: DPF provisions each DPU
# directly over its own BMC/Redfish instead of through a BareMetalHost.
# See the "Zero Trust mode" section in README.md.
####################################################################

is_zero_trust() {
  [[ "$DPF_DEPLOYMENT_MODE" == "zero-trust" ]]
}

# Prints DPU1_SERIAL, DPU2_SERIAL, DPU3_SERIAL, ... in numeric order.
# Additional numbered variables can be added to .env without changing scripts.
list_dpu_serial_variables() {
  compgen -A variable | grep -E '^DPU[1-9][0-9]*_SERIAL$' | sort -V || true
}

# Exports DPU_SERIAL, DPU_SERIAL_NUMBER, and DPU_BMC_IP for the DPU named by
# the given DPU<n>_SERIAL variable, for use by manifest() + apply_manifest().
use_dpu() {
  local serial_var="$1"
  local bmc_ip_var="${serial_var%_SERIAL}_BMC_IP"
  export DPU_SERIAL="${!serial_var}"
  export DPU_SERIAL_NUMBER="${DPU_SERIAL^^}"
  export DPU_BMC_IP="${!bmc_ip_var:-}"
}

ipv4_to_int() {
  local ip="$1" a b c d
  IFS=. read -r a b c d <<<"$ip" 2>/dev/null || return 1
  [[ "$a" =~ ^[0-9]{1,3}$ && "$b" =~ ^[0-9]{1,3}$ && "$c" =~ ^[0-9]{1,3}$ && "$d" =~ ^[0-9]{1,3}$ ]] || return 1
  ((a <= 255 && b <= 255 && c <= 255 && d <= 255)) || return 1
  printf '%d\n' "$(((a << 24) + (b << 16) + (c << 8) + d))"
}

valid_ipv4() {
  ipv4_to_int "$1" >/dev/null 2>&1
}

# Validates every DPF_DEPLOYMENT_MODE=zero-trust input in .env. Called from
# preflight (fail fast) and again from dpf.sh (phases are independently
# re-runnable, so each phase validates what it needs).
require_zero_trust() {
  require_vars ZT_DPU_BMC_ROOT_PASSWORD ZT_DPU_DISCOVERY_MODE ZT_CONTROL_PLANE_MTU ZT_BFB_REGISTRY_PORT \
    HBN_HELM_REPO_URL HBN_HELM_CHART_VERSION HBN_IMAGE_REPO HBN_IMAGE_TAG \
    ZT_HBN_POOL1_CIDR ZT_HBN_POOL2_CIDR ZT_HBN_LOOPBACK_CIDR
  : "${ZT_AUTO_POWER_CYCLE:=false}"
  : "${WAIT_EXTERNAL_REBOOT:=1800}"
  export ZT_AUTO_POWER_CYCLE WAIT_EXTERNAL_REBOOT
  case "$ZT_AUTO_POWER_CYCLE" in
    true | false) ;;
    *) die "ZT_AUTO_POWER_CYCLE must be 'true' or 'false' (got '${ZT_AUTO_POWER_CYCLE}')" ;;
  esac
  require_seconds WAIT_EXTERNAL_REBOOT
  [[ "$NODES_MTU" == "9000" ]] || die "DPF_DEPLOYMENT_MODE=zero-trust requires NODES_MTU=9000"
  # NVIDIA's Zero Trust documentation caps controlPlaneMTU at 1500, separate
  # from the 9000 high-speed/data-plane MTU set from NODES_MTU above.
  [[ "$ZT_CONTROL_PLANE_MTU" =~ ^[0-9]+$ ]] || die "ZT_CONTROL_PLANE_MTU must be a number (got '${ZT_CONTROL_PLANE_MTU}')"
  ((ZT_CONTROL_PLANE_MTU > 0 && ZT_CONTROL_PLANE_MTU <= 1500)) || die "ZT_CONTROL_PLANE_MTU must be between 1 and 1500 (got '${ZT_CONTROL_PLANE_MTU}')"
  # This is the NodePort on a Service this installer owns. It must stay in the
  # cluster NodePort range. The operator's own bfb-registry Service gets a new
  # port whenever it is recreated, so Redfish cannot use that port.
  [[ "$ZT_BFB_REGISTRY_PORT" =~ ^[0-9]+$ ]] || die "ZT_BFB_REGISTRY_PORT must be a number (got '${ZT_BFB_REGISTRY_PORT}')"
  ((ZT_BFB_REGISTRY_PORT >= 30000 && ZT_BFB_REGISTRY_PORT <= 32767)) || die "ZT_BFB_REGISTRY_PORT must be in the NodePort range 30000-32767 (got '${ZT_BFB_REGISTRY_PORT}')"

  case "$ZT_DPU_DISCOVERY_MODE" in
    scanning | static) ;;
    *) die "ZT_DPU_DISCOVERY_MODE must be 'scanning' or 'static' (got '${ZT_DPU_DISCOVERY_MODE}')" ;;
  esac

  [[ -n "${DPU1_SERIAL:-}" ]] || die "DPF_DEPLOYMENT_MODE=zero-trust requires at least DPU1_SERIAL"
  # The DPU is powered by the server chassis. Those BMCs are the WORKER_*
  # credentials; Zero Trust uses them only to turn the chassis on.
  [[ "${WORKER_COUNT}" =~ ^[0-9]+$ ]] || die "WORKER_COUNT must be a number (got '${WORKER_COUNT}')"
  ((WORKER_COUNT >= 1)) || die "DPF_DEPLOYMENT_MODE=zero-trust requires WORKER_COUNT >= 1. The server BMC powers the chassis the DPU is plugged into. No BareMetalHost is created."
  local host_index
  for ((host_index = 1; host_index <= WORKER_COUNT; host_index++)); do
    load_host_bmc "$host_index"
    [[ -n "$HOST_BMC_IP" ]] || die "Zero Trust requires the server BMC address for chassis ${host_index} (${HOST_BMC_NAME})"
    [[ -n "$HOST_BMC_USER" && -n "$HOST_BMC_PASSWORD" ]] || die "Zero Trust requires the server BMC user and password for chassis ${host_index} (${HOST_BMC_NAME})"
    valid_ipv4 "$HOST_BMC_IP" || die "Server BMC address for ${HOST_BMC_NAME} is not a valid IPv4 address: ${HOST_BMC_IP}"
  done

  local serial_var serial seen_serials=" "
  while IFS= read -r serial_var; do
    serial="${!serial_var}"
    [[ -n "$serial" ]] || continue
    [[ "$serial" =~ [[:upper:]] ]] && die "${serial_var} must be lowercase (got '${serial}')"
    [[ "$seen_serials" == *" ${serial} "* ]] && die "${serial_var} duplicates another DPU serial: ${serial}"
    seen_serials+="${serial} "
  done < <(list_dpu_serial_variables)

  if [[ "$ZT_DPU_DISCOVERY_MODE" == "static" ]]; then
    local bmc_ip_var bmc_ip seen_ips=" "
    while IFS= read -r serial_var; do
      serial="${!serial_var}"
      [[ -n "$serial" ]] || continue
      bmc_ip_var="${serial_var%_SERIAL}_BMC_IP"
      bmc_ip="${!bmc_ip_var:-}"
      [[ -n "$bmc_ip" ]] || die "Static Zero Trust inventory requires ${bmc_ip_var} for ${serial_var}"
      valid_ipv4 "$bmc_ip" || die "${bmc_ip_var} is not a valid IPv4 address: ${bmc_ip}"
      [[ "$seen_ips" == *" ${bmc_ip} "* ]] && die "${bmc_ip_var} duplicates another DPU BMC IP: ${bmc_ip}"
      seen_ips+="${bmc_ip} "
    done < <(list_dpu_serial_variables)
  else
    require_vars ZT_DPU_DISCOVERY_NAME ZT_DPU_BMC_IP_RANGE_START ZT_DPU_BMC_IP_RANGE_END
    local start_i end_i
    start_i=$(ipv4_to_int "$ZT_DPU_BMC_IP_RANGE_START") || die "ZT_DPU_BMC_IP_RANGE_START is not a valid IPv4 address: ${ZT_DPU_BMC_IP_RANGE_START}"
    end_i=$(ipv4_to_int "$ZT_DPU_BMC_IP_RANGE_END") || die "ZT_DPU_BMC_IP_RANGE_END is not a valid IPv4 address: ${ZT_DPU_BMC_IP_RANGE_END}"
    ((start_i <= end_i)) || die "ZT_DPU_BMC_IP_RANGE_START must not be greater than ZT_DPU_BMC_IP_RANGE_END"
  fi
}

# Loads HOST_BMC_NAME, HOST_BMC_IP, HOST_BMC_USER, and HOST_BMC_PASSWORD for
# chassis n. Chassis 1 uses the unnumbered BMC_* variables.
load_host_bmc() {
  local i="$1" name
  if ((i == 1)); then
    HOST_BMC_NAME="${WORKER_NAME:-worker-01}"
    HOST_BMC_IP="${BMC_IP:-}"
    HOST_BMC_USER="${BMC_USER:-}"
    HOST_BMC_PASSWORD="${BMC_PASSWORD:-}"
  else
    name="WORKER_${i}_NAME"
    HOST_BMC_NAME="${!name:-worker-${i}}"
    name="WORKER_${i}_BMC_IP"
    HOST_BMC_IP="${!name:-}"
    name="WORKER_${i}_BMC_USER"
    HOST_BMC_USER="${!name:-}"
    name="WORKER_${i}_BMC_PASSWORD"
    HOST_BMC_PASSWORD="${!name:-}"
  fi
  export HOST_BMC_NAME HOST_BMC_IP HOST_BMC_USER HOST_BMC_PASSWORD
}

# Performs one Redfish request against the server BMC in HOST_BMC_*.
# Prints the response body, then a line with the HTTP status code.
host_bmc_redfish() {
  local method="$1" url="$2" data="${3:-}"
  local cfg out
  command -v curl >/dev/null 2>&1 || die "curl is required to power the server chassis through its BMC"
  command -v python3 >/dev/null 2>&1 || die "python3 is required to read the server BMC Redfish response"
  cfg="$(mktemp)"
  chmod 600 "$cfg"
  export HOST_BMC_CURL_CONFIG="$cfg"
  python3 - <<'PY'
import os
path = os.environ["HOST_BMC_CURL_CONFIG"]
def esc(value):
    return value.replace("\\", "\\\\").replace('"', '\\"')
with open(path, "w") as fh:
    fh.write('user = "%s:%s"\n' % (esc(os.environ["HOST_BMC_USER"]), esc(os.environ["HOST_BMC_PASSWORD"])))
PY
  if [[ -n "$data" ]]; then
    out="$(curl -sk --config "$cfg" --connect-timeout 8 --max-time 20 \
      -X "$method" -H 'Content-Type: application/json' --data "$data" \
      -w $'\n%{http_code}' "$url" || true)"
  else
    out="$(curl -sk --config "$cfg" --connect-timeout 8 --max-time 20 \
      -X "$method" -w $'\n%{http_code}' "$url" || true)"
  fi
  rm -f "$cfg"
  printf '%s\n' "$out"
}

host_bmc_redfish_code() {
  printf '%s\n' "${1##*$'\n'}"
}

host_bmc_redfish_body() {
  local response="$1"
  printf '%s\n' "${response%$'\n'*}"
}

# Powers on every configured server chassis, then waits until each static
# DPU BMC answers. Already-on chassis are left alone. No BareMetalHost is created.
power_on_zero_trust_hosts() {
  local host_index start response code body system_path reset_path state serial_var serial bmc_ip
  log "Ensuring ${WORKER_COUNT} server chassis powered on for Zero Trust"
  for ((host_index = 1; host_index <= WORKER_COUNT; host_index++)); do
    load_host_bmc "$host_index"
    response="$(host_bmc_redfish GET "https://${HOST_BMC_IP}/redfish/v1/Systems")"
    code="$(host_bmc_redfish_code "$response")"
    body="$(host_bmc_redfish_body "$response")"
    [[ "$code" =~ ^2 ]] || die "Server BMC ${HOST_BMC_IP} (${HOST_BMC_NAME}) Redfish /Systems returned HTTP ${code}"
    system_path="$(printf '%s\n' "$body" | python3 -c 'import json,sys; d=json.load(sys.stdin); m=d.get("Members") or []; print(m[0].get("@odata.id","") if m else "")')"
    [[ -n "$system_path" ]] || die "Server BMC ${HOST_BMC_IP} (${HOST_BMC_NAME}) Redfish /Systems has no computer system"
    response="$(host_bmc_redfish GET "https://${HOST_BMC_IP}${system_path}")"
    code="$(host_bmc_redfish_code "$response")"
    body="$(host_bmc_redfish_body "$response")"
    [[ "$code" =~ ^2 ]] || die "Server BMC ${HOST_BMC_IP} (${HOST_BMC_NAME}) Redfish ${system_path} returned HTTP ${code}"
    state="$(printf '%s\n' "$body" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("PowerState",""))')"
    if [[ "$state" == "On" ]]; then
      log "Server chassis ${HOST_BMC_NAME} (${HOST_BMC_IP}) is already powered on"
      continue
    fi
    reset_path="$(printf '%s\n' "$body" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(((d.get("Actions") or {}).get("#ComputerSystem.Reset") or {}).get("target",""))')"
    [[ -n "$reset_path" ]] || die "Server BMC ${HOST_BMC_IP} (${HOST_BMC_NAME}) has no Redfish power-on action"
    log "Powering on server chassis ${HOST_BMC_NAME} (${HOST_BMC_IP}), current state ${state:-unknown}"
    response="$(host_bmc_redfish POST "https://${HOST_BMC_IP}${reset_path}" '{"ResetType":"On"}')"
    code="$(host_bmc_redfish_code "$response")"
    [[ "$code" =~ ^2 ]] || die "Power-on request to server BMC ${HOST_BMC_IP} (${HOST_BMC_NAME}) returned HTTP ${code}"
    start=$SECONDS
    while [[ "$state" != "On" ]]; do
      if ((SECONDS - start >= WAIT_SHORT)); then
        die "Timed out after ${WAIT_SHORT}s waiting for server chassis ${HOST_BMC_NAME} (${HOST_BMC_IP}) to power on (last state ${state:-unknown})"
      fi
      sleep 5
      response="$(host_bmc_redfish GET "https://${HOST_BMC_IP}${system_path}")"
      body="$(host_bmc_redfish_body "$response")"
      state="$(printf '%s\n' "$body" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("PowerState",""))' 2>/dev/null || true)"
    done
    log "Server chassis ${HOST_BMC_NAME} (${HOST_BMC_IP}) is powered on"
  done

  wait_zero_trust_dpu_bmcs_reachable "powering on the server chassis"
}

# Waits for each statically configured DPU BMC to answer. Used after a
# chassis power-on or power-cycle. No-op in scanning mode, where BMC IPs
# aren't known individually, and silently skipped if curl is unavailable.
wait_zero_trust_dpu_bmcs_reachable() {
  local after="${1:-the chassis power event}"
  local serial_var serial bmc_ip start

  [[ "$ZT_DPU_DISCOVERY_MODE" == "static" ]] || return 0
  command -v curl >/dev/null 2>&1 || return 0
  log "Waiting up to ${WAIT_MEDIUM}s for each DPU BMC to answer after ${after}"
  while IFS= read -r serial_var; do
    serial="${!serial_var}"
    [[ -n "$serial" ]] || continue
    bmc_ip="${serial_var%_SERIAL}_BMC_IP"
    bmc_ip="${!bmc_ip}"
    start=$SECONDS
    while ! curl -k -u "root:${ZT_DPU_BMC_ROOT_PASSWORD}" -s -o /dev/null -f \
      --connect-timeout 5 --max-time 10 \
      "https://${bmc_ip}/redfish/v1/Systems/Bluefield"; do
      if ((SECONDS - start >= WAIT_MEDIUM)); then
        die "DPU ${serial} Redfish endpoint ${bmc_ip} did not answer within ${WAIT_MEDIUM}s of ${after}"
      fi
      sleep 10
    done
    log "DPU ${serial} Redfish endpoint ${bmc_ip} is reachable"
  done < <(list_dpu_serial_variables)
}

# Power-cycles every configured server chassis, regardless of current state.
# Used to satisfy a DPUNode's external-reboot requirement; see
# wait_zero_trust_external_reboots. Unlike power_on_zero_trust_hosts, this
# does not skip chassis that are already on: a cycle is the point.
power_cycle_zero_trust_hosts() {
  local host_index response code body system_path reset_path
  log "Power-cycling ${WORKER_COUNT} server chassis to apply pending DPU firmware config"
  for ((host_index = 1; host_index <= WORKER_COUNT; host_index++)); do
    load_host_bmc "$host_index"
    response="$(host_bmc_redfish GET "https://${HOST_BMC_IP}/redfish/v1/Systems")"
    code="$(host_bmc_redfish_code "$response")"
    body="$(host_bmc_redfish_body "$response")"
    [[ "$code" =~ ^2 ]] || die "Server BMC ${HOST_BMC_IP} (${HOST_BMC_NAME}) Redfish /Systems returned HTTP ${code}"
    system_path="$(printf '%s\n' "$body" | python3 -c 'import json,sys; d=json.load(sys.stdin); m=d.get("Members") or []; print(m[0].get("@odata.id","") if m else "")')"
    [[ -n "$system_path" ]] || die "Server BMC ${HOST_BMC_IP} (${HOST_BMC_NAME}) Redfish /Systems has no computer system"
    response="$(host_bmc_redfish GET "https://${HOST_BMC_IP}${system_path}")"
    code="$(host_bmc_redfish_code "$response")"
    body="$(host_bmc_redfish_body "$response")"
    [[ "$code" =~ ^2 ]] || die "Server BMC ${HOST_BMC_IP} (${HOST_BMC_NAME}) Redfish ${system_path} returned HTTP ${code}"
    reset_path="$(printf '%s\n' "$body" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(((d.get("Actions") or {}).get("#ComputerSystem.Reset") or {}).get("target",""))')"
    [[ -n "$reset_path" ]] || die "Server BMC ${HOST_BMC_IP} (${HOST_BMC_NAME}) has no Redfish reset action"
    log "Power-cycling server chassis ${HOST_BMC_NAME} (${HOST_BMC_IP})"
    response="$(host_bmc_redfish POST "https://${HOST_BMC_IP}${reset_path}" '{"ResetType":"PowerCycle"}')"
    code="$(host_bmc_redfish_code "$response")"
    [[ "$code" =~ ^2 ]] || die "PowerCycle request to server BMC ${HOST_BMC_IP} (${HOST_BMC_NAME}) returned HTTP ${code}"
  done
  wait_zero_trust_dpu_bmcs_reachable "the chassis power cycle"
}

# Names of DPUNodes currently annotated
# provisioning.dpu.nvidia.com/dpunode-external-reboot-required=true.
list_zero_trust_external_reboot_pending() {
  oc get dpunodes.provisioning.dpu.nvidia.com -n dpf-operator-system -o json 2>/dev/null |
    python3 -c '
import json, sys
data = json.load(sys.stdin)
for item in data.get("items", []):
    annotations = item.get("metadata", {}).get("annotations") or {}
    if annotations.get("provisioning.dpu.nvidia.com/dpunode-external-reboot-required") == "true":
        print(item["metadata"]["name"])
' 2>/dev/null || true
}

# Automates the manual step from the README: power-cycle the chassis, then
# clear the dpunode-external-reboot-required annotation. Every DPUNode shares
# the same chassis fleet (WORKER_COUNT/BMC_*), so one pending DPUNode powers
# every chassis rather than trying to map a DPU to the one host it sits in.
#
# Without --force, this only acts when ZT_AUTO_POWER_CYCLE=true; otherwise it
# falls back to printing the manual instructions, unchanged from before this
# automation existed.
wait_zero_trust_external_reboots() {
  local force=false
  [[ "${1:-}" == "--force" ]] && force=true

  if [[ "$force" != true && "${ZT_AUTO_POWER_CYCLE:-false}" != "true" ]]; then
    print_zero_trust_next_steps
    return 0
  fi

  command -v oc >/dev/null 2>&1 || die "oc is required to automate the Zero Trust external reboot step"
  log "Watching for DPUs that need an external power cycle (up to ${WAIT_EXTERNAL_REBOOT}s)"

  local start=$SECONDS pending dpu_node handled_any=false
  while true; do
    pending="$(list_zero_trust_external_reboot_pending)"

    if [[ -z "$pending" ]]; then
      if ((SECONDS - start >= WAIT_EXTERNAL_REBOOT)); then
        log "No DPUNode has requested an external reboot within ${WAIT_EXTERNAL_REBOOT}s; nothing more to do"
        return 0
      fi
      if [[ "$handled_any" == true ]]; then
        log "No DPUNodes are waiting on an external reboot anymore"
        return 0
      fi
      sleep 15
      continue
    fi

    log "DPUNode(s) requesting an external reboot: $(tr '\n' ' ' <<<"$pending")"
    power_cycle_zero_trust_hosts

    while IFS= read -r dpu_node; do
      [[ -n "$dpu_node" ]] || continue
      log "Clearing dpunode-external-reboot-required on ${dpu_node}"
      oc -n dpf-operator-system annotate dpunode "$dpu_node" \
        provisioning.dpu.nvidia.com/dpunode-external-reboot-required- --overwrite
    done <<<"$pending"
    handled_any=true
    start=$SECONDS
  done
}

# Waits until `oc get <kind> <name> -n dpf-operator-system` succeeds.
wait_for_named() {
  local kind="$1" name="$2" timeout_s="$3"
  local start=$SECONDS
  log "Waiting up to ${timeout_s}s for ${kind}/${name} in dpf-operator-system"
  while ! oc get "$kind" "$name" -n dpf-operator-system >/dev/null 2>&1; do
    if ((SECONDS - start >= timeout_s)); then
      die "Timed out waiting for ${kind}/${name} in dpf-operator-system"
    fi
    sleep 10
  done
}

# Publishes the BFB on ZT_BFB_REGISTRY_PORT and tells Redfish to use it.
# The Service is ours, with a fixed NodePort, and selects the operator's
# bfb-registry pods. The operator's own Service is left alone: recreating it
# assigns a new NodePort and would strand an in-progress download.
configure_zero_trust_bfb_registry() {
  local api_ip bfb_registry_address got endpoint
  wait_for_named service bfb-registry "$WAIT_MEDIUM"
  apply_manifest "$(manifest dpf/zero-trust/bfb-registry-nodeport.yaml)"
  endpoint="$(oc get endpoints bfb-registry-bmc -n dpf-operator-system -o jsonpath='{.subsets[0].addresses[0].ip}' 2>/dev/null || true)"
  [[ -n "$endpoint" ]] || die "Service bfb-registry-bmc has no endpoints. The bfb-registry pod is not ready."
  api_ip="$(getent ahostsv4 "$HOST_CLUSTER_API" 2>/dev/null | awk 'NR == 1 { print $1 }')"
  [[ "$api_ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || die "Could not resolve ${HOST_CLUSTER_API} to an IPv4 address for the BFB registry"
  bfb_registry_address="${api_ip}:${ZT_BFB_REGISTRY_PORT}"
  log "Pointing Redfish at the BFB registry ${bfb_registry_address}"
  oc patch dpfoperatorconfig dpfoperatorconfig -n dpf-operator-system --type=merge \
    -p "{\"spec\":{\"provisioningController\":{\"installInterface\":{\"installViaRedfish\":{\"bfbRegistryAddress\":\"${bfb_registry_address}\",\"bfbRegistry\":{\"port\":${ZT_BFB_REGISTRY_PORT}}}}}}}"
  got="$(oc get dpfoperatorconfig dpfoperatorconfig -n dpf-operator-system -o jsonpath='{.spec.provisioningController.installInterface.installViaRedfish.bfbRegistryAddress}')"
  [[ "$got" == "$bfb_registry_address" ]] || die "BFB registry address is '${got}', expected '${bfb_registry_address}'"
}

# Applies the DPU inventory (DPUDiscovery for scanning, or DPUDevice+DPUNode
# per serial for static), then waits for DPF to register each configured DPU
# and normalizes the DPUNode label DPUDeployment selects on.
configure_zero_trust_dpu_inventory() {
  local serial_var serial

  if [[ "$ZT_DPU_DISCOVERY_MODE" == "scanning" ]]; then
    log "Applying DPUDiscovery ${ZT_DPU_DISCOVERY_NAME} (scanning ${ZT_DPU_BMC_IP_RANGE_START}-${ZT_DPU_BMC_IP_RANGE_END})"
    apply_manifest "$(manifest dpf/zero-trust/dpudiscovery.yaml)"
  else
    log "Applying static Zero Trust DPUDevice/DPUNode inventory"
    while IFS= read -r serial_var; do
      serial="${!serial_var}"
      [[ -n "$serial" ]] || continue
      use_dpu "$serial_var"
      apply_manifest "$(manifest dpf/zero-trust/dpudevice.yaml)"
      apply_manifest "$(manifest dpf/zero-trust/dpunode.yaml)"
    done < <(list_dpu_serial_variables)
  fi

  while IFS= read -r serial_var; do
    serial="${!serial_var}"
    [[ -n "$serial" ]] || continue
    wait_for_named dpudevices.provisioning.dpu.nvidia.com "$serial" "$WAIT_MEDIUM"
    wait_for_named dpunodes.provisioning.dpu.nvidia.com "dpu-node-${serial}" "$WAIT_MEDIUM"
    log "Normalizing the DPUNode label for dpu-node-${serial}"
    oc label dpunode.provisioning.dpu.nvidia.com "dpu-node-${serial}" -n dpf-operator-system \
      feature.node.kubernetes.io/dpu-enabled= --overwrite
  done < <(list_dpu_serial_variables)

  oc get dpudevices.provisioning.dpu.nvidia.com -n dpf-operator-system
  oc get dpunodes.provisioning.dpu.nvidia.com -n dpf-operator-system
}

kube_apiserver_clusteroperator_healthy() {
  local avail prog degr
  avail=$(oc get clusteroperator kube-apiserver -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' 2>/dev/null || true)
  prog=$(oc get clusteroperator kube-apiserver -o jsonpath='{.status.conditions[?(@.type=="Progressing")].status}' 2>/dev/null || true)
  degr=$(oc get clusteroperator kube-apiserver -o jsonpath='{.status.conditions[?(@.type=="Degraded")].status}' 2>/dev/null || true)
  [[ "$avail" == "True" && "$prog" == "False" && "$degr" == "False" ]]
}

# Enable DPF bootstrap credentials on the management API, then wait for the
# updated static pods. The patch is cluster-wide and is left in place.
apply_dpu_bootstrap_auth() {
  local patch_file enabled previous_revision
  patch_file="$(manifest dpf/zero-trust/kube-apiserver-bootstrap-auth.patch.yaml)"
  enabled=$(oc get kubeapiserver cluster \
    -o 'jsonpath={.spec.unsupportedConfigOverrides.apiServerArguments.enable-bootstrap-token-auth[0]}' \
    2>/dev/null || true)

  if [[ "$enabled" == "true" ]]; then
    log "kube-apiserver bootstrap-token authentication is already enabled"
    return 0
  fi

  previous_revision=$(oc get kubeapiserver cluster -o jsonpath='{.status.latestAvailableRevision}')
  [[ $previous_revision =~ ^[0-9]+$ ]] || die 'Cannot determine the current kube-apiserver revision'
  log "Enabling management kube-apiserver bootstrap-token authentication for DPU agents"
  oc patch kubeapiserver cluster --type=merge --patch-file "$patch_file"

  log "Waiting up to ${WAIT_HOSTED}s for a new kube-apiserver revision on all control-plane nodes"
  local start=$SECONDS
  until oc --request-timeout=10s get kubeapiserver cluster -o json | jq -e --argjson previous "$previous_revision" '
      .status as $s | ($s.latestAvailableRevision > $previous) and
      (($s.nodeStatuses // []) | length > 0 and all(.[]; .currentRevision == $s.latestAvailableRevision))' >/dev/null &&
    kube_apiserver_clusteroperator_healthy; do
    if ((SECONDS - start >= WAIT_HOSTED)); then
      oc get clusteroperator kube-apiserver || true
      die "kube-apiserver rollout did not complete after enabling bootstrap-token authentication"
    fi
    sleep 15
  done
  log "kube-apiserver ClusterOperator is healthy"
}

# Builds the perDPUValuesYAML block (hostnamePattern + vlan/AS per DPU) that
# the Zero Trust HBN DPUServiceConfiguration template substitutes via
# ${DPU_VALUES}. DPU<n> gets VLANs (10+n)/(20+n) and AS 65001+(n*100), e.g.
# DPU1 -> VLANs 11/21, AS 65101; DPU2 -> VLANs 12/22, AS 65201.
build_zero_trust_dpu_values() {
  local serial_var serial index vlan1 vlan2 autonomous_system out=""
  while IFS= read -r serial_var; do
    serial="${!serial_var}"
    [[ -n "$serial" ]] || continue
    index="${serial_var#DPU}"
    index="${index%_SERIAL}"
    vlan1=$((10 + index))
    vlan2=$((20 + index))
    autonomous_system=$((65001 + (index * 100)))
    out+="            - hostnamePattern: \"dpu-node-${serial}*\"
              values:
                vlan1: ${vlan1}
                vlan2: ${vlan2}
                bgp_autonomous_system: ${autonomous_system}
"
  done < <(list_dpu_serial_variables)
  printf '%s' "$out"
}

# Best-effort, non-fatal: warns (does not fail preflight) if a configured DPU
# BMC Redfish endpoint doesn't answer. Skipped for scanning mode, where BMC
# IPs aren't known individually, and silently skipped if curl is unavailable.
check_zero_trust_bmc_reachability() {
  [[ "$ZT_DPU_DISCOVERY_MODE" == "static" ]] || return 0
  command -v curl >/dev/null 2>&1 || return 0

  local serial_var serial bmc_ip_var bmc_ip
  while IFS= read -r serial_var; do
    serial="${!serial_var}"
    [[ -n "$serial" ]] || continue
    bmc_ip_var="${serial_var%_SERIAL}_BMC_IP"
    bmc_ip="${!bmc_ip_var:-}"
    [[ -n "$bmc_ip" ]] || continue
    if curl -k -u "root:${ZT_DPU_BMC_ROOT_PASSWORD}" -s -o /dev/null -f \
      --connect-timeout 5 --max-time 10 \
      "https://${bmc_ip}/redfish/v1/Systems/Bluefield"; then
      log "DPU ${serial} Redfish endpoint ${bmc_ip} is reachable"
    else
      log "WARNING: DPU ${serial} Redfish endpoint ${bmc_ip} did not answer. 'make dpf' powers on the server chassis before provisioning. Confirm rshim is enabled and the shared root password is correct."
    fi
  done < <(list_dpu_serial_variables)
}

print_zero_trust_next_steps() {
  local dpu_node
  local dpu_nodes=()
  while IFS= read -r dpu_node; do
    [[ -n "$dpu_node" ]] || continue
    dpu_nodes+=("$dpu_node")
  done < <(oc get dpunodes.provisioning.dpu.nvidia.com -n dpf-operator-system \
    -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null || true)

  printf '\n'
  printf '%s\n' "================================================================================"
  printf '%s\n' "DPU provisioning is running in the background - manual action may be required"
  printf '%s\n' "================================================================================"
  printf '%s\n' "Monitor progress:"
  printf '%s\n' "  oc get dpu -A -w"
  printf '\n'
  printf '%s\n' "For each DPU that reaches the Rebooting phase:"
  printf '%s\n' "  1. Manually power-cycle the corresponding bare-metal host."
  printf '%s\n' "  2. After the DPU is back up, clear the external-reboot annotation:"
  if ((${#dpu_nodes[@]} > 0)); then
    for dpu_node in "${dpu_nodes[@]}"; do
      printf '     oc -n dpf-operator-system annotate dpunode %s \\\n' "$dpu_node"
      printf '       provisioning.dpu.nvidia.com/dpunode-external-reboot-required-\n'
    done
  else
    printf '     oc -n dpf-operator-system annotate dpunode <dpunode-name> \\\n'
    printf '       provisioning.dpu.nvidia.com/dpunode-external-reboot-required-\n'
  fi
  printf '%s\n' "================================================================================"
}

load_env
apply_derived
build_envsubst_format
