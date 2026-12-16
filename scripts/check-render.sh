#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

script_dir="$(dirname "${BASH_SOURCE[0]}")"
shopt -s nullglob
for script in "$script_dir"/*.sh; do
  bash -n "$script"
done
bash -n "$script_dir/lib.sh"

require_cmds envsubst
require_install_vars
# Zero Trust manifests always render below (render_all walks the whole
# manifest tree) and this script reads these values directly, regardless of
# the current DPF_DEPLOYMENT_MODE.
require_vars ZT_BFB_REGISTRY_PORT ZT_CONTROL_PLANE_MTU \
  HBN_HELM_CHART_VERSION HBN_IMAGE_TAG \
  ZT_HBN_POOL1_CIDR ZT_HBN_POOL2_CIDR ZT_HBN_LOOPBACK_CIDR
# Kata manifests always render below regardless of KATA_ENABLED.
require_kata_vars
compute_sriov_vf_ranges
render_all

for flavor_name in dpuflavor-9000.yaml dpuflavor-1500.yaml; do
  flavor="${GENERATED_DIR}/dpu-services/${flavor_name}"
  grep -F -q "NUM_OF_VFS=${NUM_VFS}" "$flavor" || die "DPUFlavor NUM_VFS was not rendered in ${flavor_name}"
  grep -F -q 'other_config:$1' "$flavor" || die "DPUFlavor shell script lost \$1 in ${flavor_name}"
  grep -F -q '"$@"' "$flavor" || die "DPUFlavor shell script lost \$@ in ${flavor_name}"
  if grep -F -q 'NUM_OF_VFS=${NUM_VFS}' "$flavor"; then
    die "DPUFlavor still contains an unsubstituted NUM_VFS in ${flavor_name}"
  fi
done

jumbo="${GENERATED_DIR}/dpu-services/dpuflavor-9000.yaml"
standard="${GENERATED_DIR}/dpu-services/dpuflavor-1500.yaml"
grep -F -q 'NUM_VF_MSIX=30' "$jumbo" || die "9000 DPUFlavor is missing NUM_VF_MSIX"
grep -F -q 'set Interface br-dpu mtu_request=9000' "$jumbo" || die "9000 DPUFlavor is missing br-dpu MTU"
grep -F -q 'set Interface br-ovn mtu_request=9000' "$jumbo" || die "9000 DPUFlavor is missing br-ovn MTU"
if grep -F -q 'NUM_VF_MSIX' "$standard"; then
  die "1500 DPUFlavor sets NUM_VF_MSIX"
fi
if grep -F -q 'mtu_request=9000' "$standard"; then
  die "1500 DPUFlavor requests MTU 9000"
fi
selected="${GENERATED_DIR}/$(dpuflavor_manifest)"
[[ -f "$selected" ]] || die "Selected DPUFlavor was not rendered"

ovn="${GENERATED_DIR}/dpu-services/ovn-k.yaml"
grep -F -q "https://${HOST_CLUSTER_API}:${TARGETCLUSTER_API_SERVER_PORT}" "$ovn" || die "OVN API server was not rendered"
grep -F -q "vtepCIDR: ${VTEP_CIDR}" "$ovn" || die "OVN VTEP CIDR was not rendered"
grep -F -q "hostCIDR: ${DPU_HOST_CIDR}" "$ovn" || die "OVN host CIDR was not rendered"
grep -F -q "mtu: ${OVN_MTU}" "$ovn" || die "OVN MTU was not rendered"
grep -F -q "podNetwork: ${OVN_POD_NETWORK}" "$ovn" || die "OVN pod network was not rendered"

provisioner="${GENERATED_DIR}/hosted/dpfhcpprovisioner.yaml"
grep -F -q "name: ${HOSTED_CLUSTER_NAME}" "$provisioner" || die "Hosted cluster name was not rendered"
grep -F -q "ocpReleaseImage: ${OCP_RELEASE_IMAGE}" "$provisioner" || die "OCP release image was not rendered"
if [[ -n "${HOSTED_CLUSTER_VIP:-}" ]]; then
  grep -F -q "virtualIP: ${HOSTED_CLUSTER_VIP}" "$provisioner" || die "Hosted cluster VIP was not rendered"
elif grep -F -q "virtualIP:" "$provisioner"; then
  die "Hosted cluster VIP is empty but virtualIP was rendered"
fi

vmedia_job="${GENERATED_DIR}/workers/virtual-media/redfish-job.yaml"
grep -F -q "activeDeadlineSeconds: ${WORKER_INSTALL_TIMEOUT}" "$vmedia_job" || die "Virtual-media Job deadline was not rendered"
grep -F -q "name: ${WORKER_NAME}-bmc" "$vmedia_job" || die "Virtual-media Job BMC secret was not rendered"
grep -F -A1 "name: RF_PASSWORD" "$vmedia_job" | grep -q "valueFrom:" \
  || die "Virtual-media Job must read the BMC password from its Secret"
[[ "$(worker_iso_name /dev/vda)" == "worker-dev-vda.iso" ]] || die "Worker ISO name is wrong: $(worker_iso_name /dev/vda)"
grep -F -q '"/data/worker$(printf '"'"'%s'"'"' "$dev" | tr / -).iso"' "${GENERATED_DIR}/workers/virtual-media/iso-server.yaml" \
  || die "Worker ISO server names its ISOs differently than worker_iso_name"

bmc="${GENERATED_DIR}/workers/bmc-secret.yaml"
grep -F -q "username: ${BMC_USER}" "$bmc" || die "BMC username was not rendered"
grep -F -q "password: ${BMC_PASSWORD}" "$bmc" || die "BMC password was not rendered"
if grep -F -q 'password: ${BMC_PASSWORD}' "$bmc"; then
  die "BMC secret still contains an unsubstituted password"
fi

gitops="${GENERATED_DIR}/platform/gitops-operator.yaml"
grep -F -q "channel: ${GITOPS_OPERATOR_CHANNEL}" "$gitops" || die "GitOps channel was not rendered"
grep -F -q "startingCSV: ${GITOPS_OPERATOR_CSV}" "$gitops" || die "GitOps CSV was not rendered"

hbn_src="$(manifest dpu-services/hbn.yaml)"
hbn_out="${GENERATED_DIR}/dpu-services/hbn.yaml"
cmp -s "$hbn_src" "$hbn_out" || die "HBN manifest was modified during render"
grep -q '{{ ipaddresses.ip_lo.ip }}' "$hbn_out" || die "HBN Jinja template was stripped"

# Zero Trust manifests always render (render_all walks the whole tree), so
# these checks run regardless of the current DPF_DEPLOYMENT_MODE.
zt_dpfconfig="${GENERATED_DIR}/dpf/zero-trust/dpfoperatorconfig.yaml"
grep -F -q 'installViaRedfish:' "$zt_dpfconfig" || die "Zero Trust DPFOperatorConfig is missing installViaRedfish"
if grep -E -q 'bfbRegistryAddress:|bfbRegistry:' "$zt_dpfconfig"; then
  die "Zero Trust DPFOperatorConfig still sets the deprecated bfbRegistry address"
fi
zt_registry="${GENERATED_DIR}/dpf/zero-trust/bfb-registry-nodeport.yaml"
grep -F -q "nodePort: ${ZT_BFB_REGISTRY_PORT}" "$zt_registry" || die "Zero Trust BFB registry NodePort was not rendered"
grep -F -q "controlPlaneMTU: ${ZT_CONTROL_PLANE_MTU}" "$zt_dpfconfig" || die "Zero Trust DPFOperatorConfig controlPlaneMTU was not rendered"
grep -F -q "highSpeedMTU: ${NODES_MTU}" "$zt_dpfconfig" || die "Zero Trust DPFOperatorConfig highSpeedMTU was not rendered"
if [[ "$ZT_CONTROL_PLANE_MTU" -gt 1500 ]]; then
  die "ZT_CONTROL_PLANE_MTU exceeds NVIDIA's Zero Trust cap of 1500"
fi
if grep -E '\$\{[A-Z][A-Z0-9_]+\}' "$zt_dpfconfig" >/dev/null; then
  die "Zero Trust DPFOperatorConfig has an unsubstituted variable"
fi

if [[ -n "${ZT_DPU_BMC_ROOT_PASSWORD:-}" ]]; then
  zt_bmc_secret="${GENERATED_DIR}/dpf/zero-trust/bmc-shared-password.yaml"
  grep -F -q "password: ${ZT_DPU_BMC_ROOT_PASSWORD}" "$zt_bmc_secret" || die "Zero Trust BMC shared password was not rendered"
fi

zt_flavor="${GENERATED_DIR}/dpu-services/zero-trust/dpuflavor.yaml"
grep -F -q "NUM_OF_VFS=${NUM_VFS}" "$zt_flavor" || die "Zero Trust DPUFlavor NUM_VFS was not rendered"
grep -F -q 'dpuMode: zero-trust' "$zt_flavor" || die "Zero Trust DPUFlavor is missing dpuMode: zero-trust"

zt_template="${GENERATED_DIR}/dpu-services/zero-trust/dpuservicetemplate.yaml"
grep -F -q "version: \"${HBN_HELM_CHART_VERSION}\"" "$zt_template" || die "Zero Trust HBN chart version was not rendered"
grep -F -q "tag: \"${HBN_IMAGE_TAG}\"" "$zt_template" || die "Zero Trust HBN image tag was not rendered"

zt_hbn_out="${GENERATED_DIR}/dpu-services/zero-trust/hbn-configuration.yaml"
grep -q '{{ ipaddresses.ip_lo.ip }}' "$zt_hbn_out" || die "Zero Trust HBN Jinja template was stripped"
grep -q '{{ config.bgp_autonomous_system }}' "$zt_hbn_out" || die "Zero Trust HBN Jinja template was stripped"
if grep -F -q '${DPU_VALUES}' "$zt_hbn_out"; then
  die "Zero Trust HBN perDPUValuesYAML placeholder was not substituted (DPU_VALUES is set by dpu-services.sh, not render_all)"
fi

zt_ipam="${GENERATED_DIR}/dpu-services/zero-trust/dpuservice-ipam.yaml"
grep -F -q "network: \"${ZT_HBN_POOL1_CIDR}\"" "$zt_ipam" || die "Zero Trust pool1 CIDR was not rendered"
grep -F -q "network: \"${ZT_HBN_POOL2_CIDR}\"" "$zt_ipam" || die "Zero Trust pool2 CIDR was not rendered"
grep -F -q "network: \"${ZT_HBN_LOOPBACK_CIDR}\"" "$zt_ipam" || die "Zero Trust loopback CIDR was not rendered"

zt_iface="${GENERATED_DIR}/dpu-services/zero-trust/dpuserviceinterface.yaml"
grep -F -q 'uplink: "p0"' "$zt_iface" || die "Zero Trust DPUServiceInterface is missing p0"
grep -F -q 'interface: "pf0hpf"' "$zt_iface" || die "Zero Trust DPUServiceInterface is missing pf0hpf"

if [[ -n "${DPU1_SERIAL:-}" ]]; then
  # render_all() does not call use_dpu(), so this is a smoke test that the
  # per-DPU templates render at all; dpf.sh renders/applies them per DPU.
  [[ -f "${GENERATED_DIR}/dpf/zero-trust/dpudevice.yaml" ]] || die "Zero Trust DPUDevice template was not rendered"
  [[ -f "${GENERATED_DIR}/dpf/zero-trust/dpunode.yaml" ]] || die "Zero Trust DPUNode template was not rendered"
fi

sriov_config="${GENERATED_DIR}/dpu-services/nodesriovdevicepluginconfig.yaml"
grep -F -q "end: $((NUM_VFS - 1))" "$sriov_config" || die "NodeSRIOVDevicePluginConfig PF0/PF1 end was not rendered"

# Simulated DPU manifests always render; the overrides in the shared
# host-trusted manifests only appear with SIMULATED_DPUS_ONLY=true.
dpfconfig="${GENERATED_DIR}/dpf/dpfoperatorconfig.yaml"
if is_simulated_dpus; then
  if [[ -n "${SIMULATED_DPU_CNI_INSTALLER_IMAGE:-}" ]]; then
    cni_installer=$(grep -A3 '^  cniInstaller:$' "$dpfconfig")
    grep -Fxq '    disable: false' <<<"$cni_installer" || die 'Simulated DPU CNI installer was not enabled'
    grep -Fxq "      image: ${SIMULATED_DPU_CNI_INSTALLER_IMAGE}" <<<"$cni_installer" || die 'Simulated DPU CNI installer image was not rendered'
    if grep -q '^  ovsCNI:' "$dpfconfig"; then
      die 'Legacy ovsCNI rendered alongside the simulator CNI installer'
    fi
  else
    grep -F -q "image: ${SIMULATED_DPU_OVS_CNI_IMAGE}" "$dpfconfig" || die "Simulated DPU ovs-cni image was not rendered"
  fi
  grep -F -q "simulateDPU: true" "$ovn" || die "Simulated DPU OVN simulateDPU was not rendered"
  grep -F -q "isRdma: false" "$sriov_config" || die "Simulated DPU SR-IOV pool still requests RDMA"
else
  if grep -F -q "ovsCNI:" "$dpfconfig" || grep -F -q "simulateDPU" "$ovn"; then
    die "Simulated DPU overrides rendered with SIMULATED_DPUS_ONLY=false"
  fi
  grep -F -q "isRdma: true" "$sriov_config" || die "SR-IOV pool lost RDMA"
fi
sim_mc="${GENERATED_DIR}/simulated-dpus/machineconfig.yaml"
grep -F -q "base64,${SIMULATED_DPU_HOST_SCRIPT_B64}" "$sim_mc" || die "Simulated DPU host script was not rendered"
[[ -n "$SIMULATED_DPU_HOST_SCRIPT_B64" && -n "$SIMULATED_DPU_UDEV_RULES_B64" ]] || die "Simulated DPU host files are empty"
grep -F -q "machineconfiguration.openshift.io/role: worker-dpu" "$sim_mc" || die "Simulated DPU MachineConfig is not limited to worker-dpu"
grep -F -q -- "- ${SIMULATED_DPU_HOSTDRIVER_IMAGE_REPO}" "${GENERATED_DIR}/simulated-dpus/hostdriver-mirror.yaml" \
  || die "Simulated DPU hostdriver mirror was not rendered"
grep -F -q "value: \"${DPUSIMAAS_FABRIC_URL}\"" "${GENERATED_DIR}/simulated-dpus/fabric-routes.yaml" \
  || die "Simulated DPU fabric URL was not rendered"
if grep -E '\$\{[A-Z][A-Z0-9_]+\}' "$sriov_config" >/dev/null; then
  die "NodeSRIOVDevicePluginConfig has an unsubstituted variable"
fi

runtimeclass="${GENERATED_DIR}/kata/05-runtimeclass.yaml"
grep -F -q "name: ${KATA_RUNTIME_CLASS}" "$runtimeclass" || die "Kata RuntimeClass name was not rendered"

rhcos_layer="${GENERATED_DIR}/kata/03-rhcos-layer.yaml"
grep -F -q "osImageURL: ${KATA_RHCOS_LAYER_IMAGE}" "$rhcos_layer" || die "Kata RHCOS layer image was not rendered"

grafana_src="$(manifest observability/grafana-datasource.yaml)"
grafana_out="${GENERATED_DIR}/observability/grafana-datasource.yaml"
cmp -s "$grafana_src" "$grafana_out" || die "Grafana datasource was modified during render"
grep -q 'Bearer ${token}' "$grafana_out" || die "Grafana datasource token placeholder was removed"

dashboard_src="$(manifest observability/dts-grafana-dashboard.yaml)"
dashboard_out="${GENERATED_DIR}/observability/dts-grafana-dashboard.yaml"
cmp -s "$dashboard_src" "$dashboard_out" || die "Grafana dashboard was modified during render"

while IFS= read -r -d '' src; do
  rel="${src#"${MANIFESTS_DIR}/"}"
  if is_template "$src"; then
    if grep -E '\$\{[A-Z][A-Z0-9_]+\}' "${GENERATED_DIR}/${rel}" >/dev/null; then
      die "Unsubstituted variable in ${rel}"
    fi
  else
    cmp -s "$src" "${GENERATED_DIR}/${rel}" || die "Static manifest changed during render: ${rel}"
  fi
done < <(find "$MANIFESTS_DIR" -type f -name '*.yaml' -print0)

log "Render check passed"
