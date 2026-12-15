#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

log "Phase: workers"
require_cmds oc envsubst
require_cluster

if is_zero_trust; then
  die "DPF_DEPLOYMENT_MODE=zero-trust provisions DPUs directly over Redfish during 'make dpf'; 'make workers' (BareMetalHost) is a host-trusted-only operation."
fi
require_worker_provisioning

if [[ "$WORKER_COUNT" == "0" ]]; then
  log "WORKER_COUNT=0, skipping worker provisioning"
  exit 0
fi
require_workers
# Before the workers join, so they don't reboot for it.
apply_simulated_dpu_hosts

if ! uses_virtual_media; then
  apply_manifest "$(manifest workers/provisioning.yaml)"
fi

log "Waiting for secret worker-dpu-user-data-managed"
user_data_secret=worker-dpu-user-data-managed
secret_deadline=$((SECONDS + WAIT_MEDIUM))
while true; do
  if oc get secret worker-dpu-user-data-managed -n openshift-machine-api >/dev/null 2>&1; then
    break
  fi
  if ((SECONDS >= secret_deadline)); then
    if uses_virtual_media && oc get secret worker-user-data-managed -n openshift-machine-api >/dev/null 2>&1; then
      log "WARNING: secret worker-dpu-user-data-managed did not appear; using worker-user-data-managed, pointed at the worker-dpu pool"
      user_data_secret=worker-user-data-managed
      break
    fi
    die "Timed out waiting for secret worker-dpu-user-data-managed in openshift-machine-api. The HCP provisioner creates it."
  fi
  sleep 10
done

if uses_virtual_media; then
  # No Metal3: the cluster builds and serves the install ISO, and a Job per
  # worker drives its BMC, which the installer machine may not reach.
  prepare_worker_iso "$user_data_secret"
fi

worker_index=1
while ((worker_index <= WORKER_COUNT)); do
  use_worker "$worker_index"
  if uses_virtual_media; then
    start_virtual_media_worker
  else
    log "Provisioning BareMetalHost ${WORKER_NAME}"
    if ! ping -c 1 -W 3 "$BMC_IP" >/dev/null 2>&1; then
      log "BMC ${BMC_IP} did not answer ping; continuing with Redfish virtual media"
    fi
    apply_manifest "$(manifest workers/bmc-secret.yaml)"
    apply_manifest "$(manifest workers/baremetalhost.yaml)"
  fi
  worker_index=$((worker_index + 1))
done

dpu_watch_pid=""
stop_dpu_watch() {
  if [[ -n "$dpu_watch_pid" ]]; then
    kill "$dpu_watch_pid" 2>/dev/null || true
    wait "$dpu_watch_pid" 2>/dev/null || true
    dpu_watch_pid=""
  fi
}
trap stop_dpu_watch EXIT

log "Watching DPUs in dpf-operator-system until the worker node is Ready"
oc get dpu -n dpf-operator-system -w &
dpu_watch_pid=$!

baseline="$(oc get nodes -o jsonpath='{range .items[*]}{.metadata.name}{" "}{end}' 2>/dev/null || true)"
claimed=""
script_dir="$(dirname "${BASH_SOURCE[0]}")"

# Apply the hosted-cluster privileged SCC binding before waiting for
# anything: the DOCA DPU-service DaemonSets are rejected by OpenShift SCC
# admission without it, so the DPU node can never become Ready. This must
# not depend on worker node detection, which fails on customDeploy BMHs
# with introspection disabled (the BMH hostname stays empty). Idempotent.
"${script_dir}/hosted-scc.sh"

worker_index=1
while ((worker_index <= WORKER_COUNT)); do
  use_worker "$worker_index"
  log "Waiting up to ${WORKER_JOIN_TIMEOUT}s for ${WORKER_NAME} to join"
  join_deadline=$((SECONDS + WORKER_JOIN_TIMEOUT))
  deadline_extended=0
  node_ready_logged=0
  dpu_wait_logged=0
  last_state=""
  last_hostname=""
  template_deadline=0
  templates_found=false
  while true; do
    approve_pending_csrs
    # Fail fast when the discovered hardware is outside the supported
    # envelope: more than one DPU per node, or a non-dual-port DPU.
    validate_dpu_hardware
    if uses_virtual_media; then
      state="$(virtual_media_job_state)"
      if [[ "$state" != "$last_state" ]]; then
        log "Job vmedia-${WORKER_NAME}: ${state}"
        last_state="$state"
      fi
      if [[ "$state" == "failed" ]] && ! find_worker_node "$WORKER_NAME" >/dev/null 2>&1; then
        oc logs "job/vmedia-${WORKER_NAME}" -n "$VIRTUAL_MEDIA_NAMESPACE" --tail=30 || true
        die "Installing ${WORKER_NAME} through its BMC failed (Job vmedia-${WORKER_NAME} in ${VIRTUAL_MEDIA_NAMESPACE}). Re-run 'make workers' to retry."
      fi
      if [[ "$deadline_extended" == "0" ]] && [[ "$state" == "succeeded" ]]; then
        deadline_extended=1
        join_deadline=$((SECONDS + DPU_READY_TIMEOUT))
        log "${WORKER_NAME} is installed and booting from disk. Waiting up to ${DPU_READY_TIMEOUT}s for node ${WORKER_NAME} and its DPUs to become Ready."
      fi
    else
      state="$(oc get bmh "$WORKER_NAME" -n openshift-machine-api -o jsonpath='{.status.provisioning.state}' 2>/dev/null || true)"
      hostname="$(oc get bmh "$WORKER_NAME" -n openshift-machine-api -o jsonpath='{.status.hardware.hostname}' 2>/dev/null || true)"
      if [[ "$state" != "$last_state" || "$hostname" != "$last_hostname" ]]; then
        log "BareMetalHost ${WORKER_NAME}: state=${state:-unknown} hostname=${hostname:-unknown}"
        last_state="$state"
        last_hostname="$hostname"
      fi
      if [[ "$deadline_extended" == "0" ]] && [[ "$state" == "provisioned" ]]; then
        deadline_extended=1
        join_deadline=$((SECONDS + DPU_READY_TIMEOUT))
        log "BareMetalHost ${WORKER_NAME} is provisioned. Waiting up to ${DPU_READY_TIMEOUT}s for the worker node and its DPUs to become Ready."
      fi
    fi
    # A DHCP-named simulator must join the worker-dpu MCP before it can
    # become Ready. Only label a Node whose UUID matches the leased VM.
    if is_simulated_dpus && [[ -n "${WORKER_SYSTEM_UUID:-}" ]] && sim_node=$(find_worker_node "$WORKER_NAME"); then
      if [[ -n "${SIMULATED_DPU_HOST_LAN_CIDR:-}" ]]; then
        reconcile_simulated_dpu_host_ovn "$sim_node"
      fi
      if [[ "${sim_node_labeled:-}" != "$WORKER_NAME" ]]; then
        oc label node "$sim_node" node-role.kubernetes.io/worker-dpu= k8s.ovn.org/dpu-host= --overwrite
        sim_node_labeled="$WORKER_NAME"
      fi
      # The OVN operator creates its DPU-host DaemonSet only after the worker
      # is labeled. Template creation needs that DaemonSet, not a Ready node.
      if uses_virtual_media && [[ "${HOSTED_PLACE_ON_LVMS_WORKERS:-false}" == true && "$templates_found" == false ]]; then
        if ((template_deadline == 0)); then
          template_deadline=$((SECONDS + WAIT_MEDIUM))
          log "Waiting up to ${WAIT_MEDIUM}s for DPU service templates after labeling ${sim_node}"
        fi
        if oc get -n dpf-operator-system dpuservicetemplate/ovn dpuservicetemplate/hbn \
          dpuservicetemplate/doca-telemetry-service -o name >/dev/null 2>&1; then
          templates_found=true
          log 'DPU service templates exist'
        elif ((SECONDS >= template_deadline)); then
          oc logs -n dpf-hcp-provisioner-system deployment/dpf-hcp-provisioner-operator --tail=300 \
            | grep -F 'Failed to ensure DPUServiceTemplates' | tail -5 || true
          die "DPUServiceTemplates are missing ${WAIT_MEDIUM}s after labeling ${sim_node}"
        fi
      fi
      if [[ "$templates_found" == true ]] && terminated_dpus=$(oc get dpu -n dpf-operator-system -o json | jq -r --arg node "$sim_node" '
        .items[] | select(.spec.dpuNodeName == $node and .status.phase == "Error")
        | select(any(.status.conditions[]?; .reason == "InstallationTerminated")) | .metadata.name
      ') && [[ -n "$terminated_dpus" ]]; then
        die "DPF exhausted its OS install retries for ${terminated_dpus} (InstallationTerminated)"
      fi
    fi
    if worker_node_ready "$WORKER_NAME"; then
      if [[ "$node_ready_logged" == "0" ]]; then
        node_ready_logged=1
        log "Node ${WORKER_READY_NODE} is Ready"
        oc label node "${WORKER_READY_NODE}" k8s.ovn.org/dpu-host= --overwrite 2>/dev/null || true
      fi
      claimed+=" ${WORKER_READY_NODE}"
      # Do not finish on node readiness alone: the DPU can still be
      # provisioning, and exiting would leave it unwatched.
      if dpus_all_ready; then
        break
      elif [[ "$dpu_wait_logged" == "0" ]]; then
        dpu_wait_logged=1
        log "Node is Ready; waiting for its DPUs to become Ready as well"
      fi
    fi
    # Without a BareMetalHost there is nothing to tie an unknown node to a
    # worker, so virtual media only accepts the node named WORKER_NAME.
    if ! uses_virtual_media && new_node="$(new_ready_node "${baseline} ${claimed}")"; then
      if [[ "$node_ready_logged" == "0" ]]; then
        node_ready_logged=1
        log "Node ${new_node} is Ready"
        oc label node "${new_node}" k8s.ovn.org/dpu-host= --overwrite 2>/dev/null || true
      fi
      claimed+=" ${new_node}"
      if dpus_all_ready; then
        break
      elif [[ "$dpu_wait_logged" == "0" ]]; then
        dpu_wait_logged=1
        log "Node is Ready; waiting for its DPUs to become Ready as well"
      fi
    fi
    if ((SECONDS >= join_deadline)); then
      if uses_virtual_media; then
        oc get job "vmedia-${WORKER_NAME}" -n "$VIRTUAL_MEDIA_NAMESPACE" || true
      else
        oc get bmh "$WORKER_NAME" -n openshift-machine-api || true
      fi
      oc get nodes || true
      oc get csr -o go-template='{{range .items}}{{if not .status}}{{.metadata.name}} {{.spec.signerName}} {{.spec.username}}{{"\n"}}{{end}}{{end}}' || true
      if [[ "$deadline_extended" == "1" ]]; then
        die "Timed out after ${DPU_READY_TIMEOUT}s waiting for ${WORKER_NAME} and its DPUs to become Ready. Re-run 'make workers'."
      fi
      die "Timed out waiting for ${WORKER_NAME} to be provisioned and join. Re-run 'make workers' to keep approving CSRs."
    fi
    sleep 20
  done
  worker_index=$((worker_index + 1))
done
log "Workers joined"
