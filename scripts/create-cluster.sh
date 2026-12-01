#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LABS=(nebius-gpu-labs coreweave-gpu-labs onprem-gpu-labs)

if [[ $# -eq 0 ]]; then
  set -- "${LABS[@]}"
fi

for CLUSTER_NAME in "$@"; do
  if kind get clusters 2>/dev/null | grep -qx "${CLUSTER_NAME}"; then
    echo "Cluster ${CLUSTER_NAME} already exists."
    kubectl config use-context "kind-${CLUSTER_NAME}"
    continue
  fi
  kind create cluster --name "${CLUSTER_NAME}" --config "${ROOT}/kind/cluster.yaml"
done
