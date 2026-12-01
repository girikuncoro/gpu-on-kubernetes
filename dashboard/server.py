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
            {"capacity": 0, "allocated": 0},
        )
        for device in spec.get("devices") or []:
            key = (spec["driver"], spec["pool"]["name"], device["name"])
            devices[key] = node_name
            bucket["capacity"] += 1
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
            if key in devices and key not in held:
                held.add(key)
                per_node[devices[key]]["allocated"] += 1
    rows = []
    for node_name, counts in sorted(per_node.items()):
        node = by_name.get(node_name) or {}
        labels = (node.get("metadata") or {}).get("labels") or {}
        conditions = (node.get("status") or {}).get("conditions") or []
        nvlink_error = any(
            cond.get("type") == "NVLinkError" and cond.get("status") == "True"
            for cond in conditions
        )
        taints = []
        for taint in (node.get("spec") or {}).get("taints") or []:
            if taint.get("effect") == "NoSchedule" and taint.get("key") != KWOK_TAINT:
                taints.append(f"{taint.get('key')}={taint.get('value')}:NoSchedule")
        free = counts["capacity"] - counts["allocated"]
        rows.append(
            {
                "node": node_name,
                "rack": labels.get("topology.kuncoro.io/rack") or "",
                "nvlink": labels.get("topology.kuncoro.io/nvlink") or "",
                "capacity": counts["capacity"],
                "allocated": counts["allocated"],
                "free": free,
                "nvlinkError": nvlink_error,
                "failureTaints": taints,
            }
        )
    racks = {}
    for row in rows:
        key = (row["rack"] or "(no rack)", row["nvlink"] or "(no domain)")
        roll = racks.setdefault(
            key,
            {"rack": key[0], "nvlink": key[1], "capacity": 0, "allocated": 0, "free": 0},
        )
        roll["capacity"] += row["capacity"]
        roll["allocated"] += row["allocated"]
        roll["free"] += row["free"]
    failures = [
        {
            "node": row["node"],
            "nvlinkError": row["nvlinkError"],
            "failureTaints": row["failureTaints"],
        }
        for row in rows
        if row["nvlinkError"] or row["failureTaints"]
    ]
    if kueue_installed(context):
        items = []
        for queue in kubectl(context, ["get", "clusterqueues.kueue.x-k8s.io", "-o", "json"])["items"]:
            status = queue.get("status") or {}
            quotas = []
            for group in (queue.get("spec") or {}).get("resourceGroups") or []:
                for flavor in group.get("flavors") or []:
                    for resource in flavor.get("resources") or []:
                        quotas.append(
                            {
                                "flavor": flavor.get("name") or "",
                                "resource": resource.get("name") or "",
                                "nominalQuota": str(resource.get("nominalQuota") or "0"),
                            }
                        )
            items.append(
                {
                    "name": queue["metadata"]["name"],
                    "admitted": status.get("admittedWorkloads") or 0,
                    "waiting": status.get("pendingWorkloads") or 0,
                    "quotas": quotas,
                }
            )
        queues = {"installed": True, "items": items}
    else:
        queues = {"installed": False, "note": "Queues are not installed."}
    return {
        "context": context,
        "name": name,
        "nodes": rows,
        "racks": sorted(racks.values(), key=lambda item: (item["rack"], item["nvlink"])),
        "failures": failures,
        "queues": queues,
        "totals": {
            "capacity": sum(row["capacity"] for row in rows),
            "allocated": sum(row["allocated"] for row in rows),
            "free": sum(row["free"] for row in rows),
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
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
            return
        path = ROOT / "index.html"
        data = path.read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, fmt, *args):
        return


if __name__ == "__main__":
    server = ThreadingHTTPServer((HOST, PORT), Handler)
    print(f"http://{HOST}:{PORT}")
    server.serve_forever()
