#!/usr/bin/env bash
# Create the kind cluster that will host KWOK.
# kind runs a real Kubernetes API server in one container. The accelerator
# nodes are not extra containers; later scripts add them as Node objects.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Must match `name` in kind/cluster.yaml. kind names the context kind-<name>.
CLUSTER_NAME="gpu-lab"

if kind get clusters 2>/dev/null | grep -qx "${CLUSTER_NAME}"; then
  echo "Cluster ${CLUSTER_NAME} already exists. Run scripts/teardown.sh first to start over."
  # Next scripts should talk to this cluster, not whatever context was current.
  kubectl config use-context "kind-${CLUSTER_NAME}"
  exit 0
fi

kind create cluster --config "${ROOT}/kind/cluster.yaml"
