#!/bin/bash
# Worker install ISO (WORKER_PROVISIONING=virtual-media), run by coreos-installer after RHCOS is
# installed to disk. Power off instead of rebooting: the BMC may keep booting the virtual media,
# which would install again. The vmedia-<worker> Job sees the host off, ejects the media, and boots
# it from disk.
set -eu
sync
echo "RHCOS installed; powering off for the BMC to boot the disk" >&2
systemctl poweroff --force
