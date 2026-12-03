#!/usr/bin/env python3
import json
import subprocess
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HOST = "127.0.0.1"
PORT = 8765
ROOT = Path(__file__).resolve().parent
CONTEXTS = (
    "kind-nebius-gpu-labs",
    "kind-coreweave-gpu-labs",
    "kind-onprem-gpu-labs",
)
KWOK_TAINT = "kwok.x-k8s.io/node"


def kubectl(context, args):
    proc = subprocess.run(
        ["kubectl", "--context", context, *args],
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout or "kubectl failed").strip()
        raise RuntimeError(detail)
    if not proc.stdout.strip():
        return None
    return json.loads(proc.stdout)


def kueue_installed(context):
    proc = subprocess.run(
        ["kubectl", "--context", context, "api-resources", "--api-group=kueue.x-k8s.io", "-o", "name"],
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        return False
    return "clusterqueues" in proc.stdout


def attr(device, name):
    raw = (device.get("attributes") or {}).get(name) or {}
    return raw.get("string") or ""


def as_number(value):
    text = str(value).strip()
    if text.isdigit():
        return int(text)
    return None


def queue_role(name):
    lowered = (name or "").lower()
    if "training" in lowered:
        return "training"
    if "inference" in lowered:
        return "inference"
    return "other"


def classify(capacity, allocated, failed, banned):
    if failed and banned:
        state = "failed-banned"
    elif failed:
        state = "failed"
    elif banned:
        state = "banned"
    elif capacity > 0 and allocated >= capacity:
        state = "full"
    elif allocated > 0:
        state = "partial"
    else:
        state = "idle"
    ratio = (allocated / capacity) if capacity else 0.0
    if state == "full":
        heat = 4
    elif state == "partial":
        if ratio <= (1 / 3):
            heat = 1
        elif ratio <= (2 / 3):
            heat = 2
        else:
            heat = 3
    else:
        heat = 0
    return state, ratio, heat


def product_name(products, driver, labels):
    if products:
        return ", ".join(sorted(products))
    labeled = (labels or {}).get("nvidia.com/gpu.product") or ""
    if labeled:
        return labeled
    lowered = driver.lower()
    if "amd" in lowered:
        return "AMD GPU"
    if "tpu" in lowered:
        return "TPU"
    return ""


def taint_text(taint):
    key = taint.get("key") or ""
    value = taint.get("value") or ""
    effect = taint.get("effect") or ""
    if value:
        return f"{key}={value}:{effect}"
    return f"{key}:{effect}"


def quotas_of(queue):
    status = queue.get("status") or {}
    used_map = {}
    for flavor in status.get("flavorsUsage") or []:
        flavor_name = flavor.get("name") or ""
        for resource in flavor.get("resources") or []:
            used_map[(flavor_name, resource.get("name") or "")] = str(resource.get("total") or "0")
    quotas = []
    for group in (queue.get("spec") or {}).get("resourceGroups") or []:
        for flavor in group.get("flavors") or []:
            flavor_name = flavor.get("name") or ""
            for resource in flavor.get("resources") or []:
                resource_name = resource.get("name") or ""
                nominal = str(resource.get("nominalQuota") or "0")
                used = used_map.get((flavor_name, resource_name), "0")
                nominal_n = as_number(nominal)
                used_n = as_number(used)
                percent = None
                if nominal_n and used_n is not None and nominal_n > 0:
                    percent = round(used_n * 100 / nominal_n)
                quotas.append(
                    {
                        "flavor": flavor_name,
                        "resource": resource_name,
                        "nominalQuota": nominal,
                        "used": used,
                        "percent": percent,
                    }
                )
    return quotas


def queue_report(context):
    if not kueue_installed(context):
        return {
            "installed": False,
            "note": "Queues are not installed.",
            "clusterQueues": [],
            "localQueues": [],
        }
    cluster_raw = kubectl(context, ["get", "clusterqueues.kueue.x-k8s.io", "-o", "json"])["items"]
    local_raw = kubectl(context, ["get", "localqueues.kueue.x-k8s.io", "-A", "-o", "json"])["items"]
    cluster_queues = []
    for queue in cluster_raw:
        status = queue.get("status") or {}
        name = queue["metadata"]["name"]
        cluster_queues.append(
            {
                "name": name,
                "role": queue_role(name),
                "admitted": int(status.get("admittedWorkloads") or 0),
                "waiting": int(status.get("pendingWorkloads") or 0),
                "quotas": quotas_of(queue),
            }
        )
    cluster_queues.sort(key=lambda item: ({"training": 0, "inference": 1}.get(item["role"], 2), item["name"]))
    local_queues = []
    for queue in local_raw:
        status = queue.get("status") or {}
        name = queue["metadata"]["name"]
        local_queues.append(
            {
                "name": name,
                "namespace": queue["metadata"].get("namespace") or "",
                "role": queue_role(name),
                "clusterQueue": (queue.get("spec") or {}).get("clusterQueue") or "",
                "admitted": int(status.get("admittedWorkloads") or 0),
                "waiting": int(status.get("pendingWorkloads") or 0),
            }
        )
    local_queues.sort(key=lambda item: ({"training": 0, "inference": 1}.get(item["role"], 2), item["namespace"], item["name"]))
    return {
        "installed": True,
        "note": "",
        "clusterQueues": cluster_queues,
        "localQueues": local_queues,
    }


def cluster_report(context):
    name = context.removeprefix("kind-")
    nodes = kubectl(context, ["get", "nodes", "-o", "json"])["items"]
    slices = kubectl(context, ["get", "resourceslices", "-o", "json"])["items"]
    claims = kubectl(context, ["get", "resourceclaims", "-A", "-o", "json"])["items"]
    pods = kubectl(context, ["get", "pods", "-A", "-o", "json"])["items"]
    running = {
        pod["metadata"]["uid"]
        for pod in pods
        if (pod.get("status") or {}).get("phase") == "Running"
    }
    by_name = {node["metadata"]["name"]: node for node in nodes}
    devices = {}
    per_node = {}
    for sl in slices:
        spec = sl["spec"]
        node_name = spec.get("nodeName") or spec["pool"]["name"]
        bucket = per_node.setdefault(
            node_name,
            {"drivers": set(), "products": set(), "slots": []},
        )
        for device in spec.get("devices") or []:
            key = (spec["driver"], spec["pool"]["name"], device["name"])
            if key in devices:
                continue
            devices[key] = node_name
            bucket["drivers"].add(spec["driver"])
            product = attr(device, "product")
            if product:
                bucket["products"].add(product)
            bucket["slots"].append(
                {
                    "name": device["name"],
                    "driver": spec["driver"],
                    "key": key,
                }
            )
    held = set()
    for claim in claims:
        status = claim.get("status") or {}
        allocation = status.get("allocation") or {}
        results = (allocation.get("devices") or {}).get("results") or []
        owners = {
            ref.get("uid")
            for ref in status.get("reservedFor") or []
            if ref.get("uid")
        }
        if not owners & running:
            continue
        for result in results:
            key = (result.get("driver"), result.get("pool"), result.get("device"))
            if key in devices:
                held.add(key)
    rows = []
    for node_name, bucket in per_node.items():
        node = by_name.get(node_name) or {}
        meta = node.get("metadata") or {}
        labels = meta.get("labels") or {}
        spec = node.get("spec") or {}
        conditions = (node.get("status") or {}).get("conditions") or []
        ready = any(cond.get("type") == "Ready" and cond.get("status") == "True" for cond in conditions)
        nvlink_error = any(cond.get("type") == "NVLinkError" and cond.get("status") == "True" for cond in conditions)
        failed = (not ready) or nvlink_error
        taints = [taint_text(taint) for taint in spec.get("taints") or []]
        failure_taints = []
        for taint in spec.get("taints") or []:
            if taint.get("effect") == "NoSchedule" and taint.get("key") != KWOK_TAINT:
                failure_taints.append(taint_text(taint))
        unschedulable = bool(spec.get("unschedulable"))
        banned = bool(failure_taints) or unschedulable
        allocated = sum(1 for slot in bucket["slots"] if slot["key"] in held)
        capacity = len(bucket["slots"])
        state, ratio, heat = classify(capacity, allocated, failed, banned)
        driver = ", ".join(sorted(bucket["drivers"]))
        rows.append(
            {
                "node": node_name,
                "rack": labels.get("topology.kuncoro.io/rack") or "",
                "nvlink": labels.get("topology.kuncoro.io/nvlink") or "",
                "driver": driver,
                "product": product_name(bucket["products"], driver, labels),
                "capacity": capacity,
                "allocated": allocated,
                "free": capacity - allocated,
                "ratio": round(ratio, 4),
                "heat": heat,
                "state": state,
                "ready": ready,
                "nvlinkError": nvlink_error,
                "unschedulable": unschedulable,
                "conditions": [
                    {
                        "type": cond.get("type") or "",
                        "status": cond.get("status") or "",
                        "reason": cond.get("reason") or "",
                        "message": cond.get("message") or "",
                    }
                    for cond in conditions
                ],
                "taints": taints,
                "failureTaints": failure_taints,
                "slots": [
                    {
                        "name": slot["name"],
                        "driver": slot["driver"],
                        "allocated": slot["key"] in held,
                    }
                    for slot in sorted(bucket["slots"], key=lambda item: item["name"])
                ],
            }
        )
    rows.sort(key=lambda item: (item["rack"] or "zzz", item["nvlink"] or "zzz", item["node"]))
    failed_n = sum(1 for row in rows if row["state"] in ("failed", "failed-banned"))
    banned_n = sum(1 for row in rows if row["state"] in ("banned", "failed-banned"))
    both_n = sum(1 for row in rows if row["state"] == "failed-banned")
    return {
        "context": context,
        "name": name,
        "nodes": rows,
        "queues": queue_report(context),
        "totals": {
            "capacity": sum(row["capacity"] for row in rows),
            "allocated": sum(row["allocated"] for row in rows),
            "free": sum(row["free"] for row in rows),
            "failed": failed_n,
            "banned": banned_n,
            "failedBanned": both_n,
        },
    }


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.split("?", 1)[0] == "/api/clusters":
            body = []
            for context in CONTEXTS:
                try:
                    body.append(cluster_report(context))
                except Exception as exc:
                    body.append(
                        {
                            "context": context,
                            "name": context.removeprefix("kind-"),
                            "error": str(exc),
                        }
                    )
            payload = json.dumps(body).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
            return
        data = (ROOT / "index.html").read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, fmt, *args):
        return


if __name__ == "__main__":
    server = ThreadingHTTPServer((HOST, PORT), Handler)
    print(f"http://{HOST}:{PORT}")
    server.serve_forever()
