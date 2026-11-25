#!/usr/bin/env python3
"""Installs one host from a virtual-media ISO over Redfish (WORKER_PROVISIONING=virtual-media).

Runs in the management cluster (the vmedia-<worker> Job), which can reach the BMC when the machine
running the installer cannot. It:

1. finds the host's System and its CD/DVD virtual media,
2. inserts RF_ISO_URL, sets a one-time boot from it and powers the host on (off first if it's on),
3. waits for the host to power off: the ISO installs RHCOS to disk, then powers off instead of
   rebooting (its post-install script), so it never boots the installer again,
4. ejects the media, sets the boot to the disk and powers the host on, to join the cluster.

Plain Redfish (DMTF), so it works with sushy-tools and with real BMCs. BMC certificates are not
verified. The credentials come from the environment (a Secret) and are never printed.

Environment: RF_ADDRESS (BMC host[:port] or URL), RF_USERNAME, RF_PASSWORD, RF_ISO_URL,
RF_INSTALL_TIMEOUT (seconds to wait for the install to power the host off).
"""
import base64
import json
import os
import ssl
import sys
import time
import urllib.error
import urllib.request

ADDRESS = os.environ["RF_ADDRESS"]
BASE = ADDRESS.rstrip("/") if ADDRESS.startswith(("https://", "http://")) else "https://" + ADDRESS
ISO_URL = os.environ["RF_ISO_URL"]
INSTALL_TIMEOUT = int(os.environ.get("RF_INSTALL_TIMEOUT", "7200"))
AUTH = "Basic " + base64.b64encode(
    ("%s:%s" % (os.environ["RF_USERNAME"], os.environ["RF_PASSWORD"])).encode()
).decode()
TLS = ssl.create_default_context()
TLS.check_hostname = False
TLS.verify_mode = ssl.CERT_NONE


class RedfishError(Exception):
    pass


def log(message):
    print(message, flush=True)


def error_message(body):
    err = body.get("error") if isinstance(body, dict) else None
    if not isinstance(err, dict):
        return ""
    for info in err.get("@Message.ExtendedInfo") or []:
        if isinstance(info, dict) and info.get("Message"):
            return info["Message"]
    return err.get("message", "")


def call(method, path, body=None):
    """One request; returns (HTTP status, JSON body). Retries only connection failures."""
    url = path if path.startswith(("https://", "http://")) else BASE + path
    data = None if body is None else json.dumps(body).encode()
    for attempt in range(1, 7):
        request = urllib.request.Request(url, data=data, method=method)
        request.add_header("Authorization", AUTH)
        request.add_header("Accept", "application/json")
        if data is not None:
            request.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(request, context=TLS, timeout=60) as response:
                raw = response.read()
                status = response.status
        except urllib.error.HTTPError as e:
            raw = e.read()
            status = e.code
        except (urllib.error.URLError, OSError) as e:
            log("%s %s: %s (attempt %d)" % (method, path, getattr(e, "reason", e), attempt))
            time.sleep(10)
            continue
        try:
            payload = json.loads(raw) if raw.strip() else {}
        except ValueError:
            payload = {}
        return status, payload
    raise RedfishError("%s %s: the BMC did not answer" % (method, path))


def ok(status):
    return 200 <= status < 300


def get(path):
    status, body = call("GET", path)
    if status != 200:
        raise RedfishError("GET %s returned HTTP %d %s" % (path, status, error_message(body)))
    return body


def action_target(resource, path, name):
    action = (resource.get("Actions") or {}).get("#" + name) or {}
    return action.get("target") or "%s/Actions/%s" % (path, name)


def find_system():
    members = get("/redfish/v1/Systems").get("Members") or []
    if not members:
        raise RedfishError("/redfish/v1/Systems lists no system")
    path = members[0]["@odata.id"]
    return path, get(path)


def virtual_media_collections(system):
    if "VirtualMedia" in system:
        yield system["VirtualMedia"]["@odata.id"]
    managers = [m["@odata.id"] for m in (system.get("Links") or {}).get("ManagedBy") or []]
    if not managers:
        status, body = call("GET", "/redfish/v1/Managers")
        managers = [m["@odata.id"] for m in body.get("Members") or []] if status == 200 else []
    for manager_path in managers:
        status, manager = call("GET", manager_path)
        if status == 200 and "VirtualMedia" in manager:
            yield manager["VirtualMedia"]["@odata.id"]


def find_cd(system):
    for collection in virtual_media_collections(system):
        status, body = call("GET", collection)
        if status != 200:
            continue
        for member in body.get("Members") or []:
            path = member["@odata.id"]
            media = get(path)
            if any(t in ("CD", "DVD") for t in media.get("MediaTypes") or []):
                return path, media
    raise RedfishError("no CD/DVD virtual media found")


def eject(path, media, required):
    if not media.get("Inserted") and not media.get("Image"):
        return
    status, body = call("POST", action_target(media, path, "VirtualMedia.EjectMedia"), {})
    if ok(status):
        log("Ejected the virtual media")
    elif required:
        raise RedfishError("EjectMedia returned HTTP %d %s" % (status, error_message(body)))
    else:
        log("WARNING: EjectMedia returned HTTP %d %s" % (status, error_message(body)))


def insert(path, media):
    target = action_target(media, path, "VirtualMedia.InsertMedia")
    for body in ({"Image": ISO_URL, "Inserted": True, "WriteProtected": True}, {"Image": ISO_URL}):
        status, reply = call("POST", target, body)
        if ok(status):
            log("Inserted %s" % ISO_URL)
            return
        log("InsertMedia returned HTTP %d %s" % (status, error_message(reply)))
    raise RedfishError("could not insert the virtual media")


def set_boot(system_path, target, modes):
    for mode in modes:
        status, body = call("PATCH", system_path, {
            "Boot": {"BootSourceOverrideTarget": target, "BootSourceOverrideEnabled": mode}})
        if ok(status):
            log("Boot source override: %s (%s)" % (target, mode))
            return
        log("Setting boot %s (%s) returned HTTP %d %s" % (target, mode, status, error_message(body)))
    raise RedfishError("could not set the boot source to %s" % target)


def power_state(system_path):
    return get(system_path).get("PowerState", "")


def reset(system_path, system, kind):
    status, body = call("POST", action_target(system, system_path, "ComputerSystem.Reset"),
                        {"ResetType": kind})
    if not ok(status):
        raise RedfishError("Reset %s returned HTTP %d %s" % (kind, status, error_message(body)))
    log("Reset: %s" % kind)


def wait_power(system_path, wanted, timeout):
    start = time.time()
    last = None
    while True:
        state = power_state(system_path)
        if state != last:
            log("Power state: %s" % (state or "unknown"))
            last = state
        if state == wanted:
            return
        if time.time() - start >= timeout:
            raise RedfishError("timed out after %ds waiting for power state %s" % (timeout, wanted))
        time.sleep(15)


def main():
    system_path, system = find_system()
    log("System %s" % system_path)
    media_path, media = find_cd(system)
    log("Virtual media %s" % media_path)

    eject(media_path, media, required=False)
    insert(media_path, media)
    set_boot(system_path, "Cd", ("Once", "Continuous"))
    if power_state(system_path) != "Off":
        # A restart doesn't always pick up new media (sushy-tools' libvirt driver); a power cycle does.
        reset(system_path, system, "ForceOff")
        wait_power(system_path, "Off", 300)
    reset(system_path, system, "On")
    wait_power(system_path, "On", 300)

    log("Waiting up to %ds for the installer to power the host off" % INSTALL_TIMEOUT)
    wait_power(system_path, "Off", INSTALL_TIMEOUT)

    media = get(media_path)
    eject(media_path, media, required=False)
    set_boot(system_path, "Hdd", ("Continuous", "Once"))
    reset(system_path, system, "On")
    wait_power(system_path, "On", 300)
    log("Installed; the host is booting from disk")


if __name__ == "__main__":
    try:
        main()
    except RedfishError as e:
        log("ERROR: %s" % e)
        sys.exit(1)
