#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLUSTER_NAME="gpu-lab"

if kind get clusters 2>/dev/null | grep -qx "${CLUSTER_NAME}"; then
  echo "Cluster ${CLUSTER_NAME} already exists. Run scripts/teardown.sh first to start over."
  kubectl config use-context "kind-${CLUSTER_NAME}"
  exit 0
fi

kind create cluster --config "${ROOT}/kind/cluster.yaml"
