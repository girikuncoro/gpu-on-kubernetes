#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LABS=(nebius-gpu-labs coreweave-gpu-labs onprem-gpu-labs)

if [[ $# -eq 0 ]]; then
  set -- "${LABS[@]}"
fi

apply_one() {
  local CLUSTER_NAME="$1"
  kubectl config use-context "kind-${CLUSTER_NAME}"

  kubectl apply -f "${ROOT}/manifests/nodes"
  kubectl apply --server-side --subresource=status -f "${ROOT}/manifests/nodes"

  kubectl apply -f "${ROOT}/manifests/topology/nodes.yaml"
  kubectl apply --server-side --subresource=status -f "${ROOT}/manifests/topology/nodes.yaml"

  kubectl apply -f "${ROOT}/manifests/failures/nodes.yaml"
  kubectl apply --server-side --subresource=status -f "${ROOT}/manifests/failures/nodes.yaml"

  kubectl apply -f "${ROOT}/manifests/dra/deviceclasses.yaml"
  kubectl apply -f "${ROOT}/manifests/dra/resourceslices.yaml"
  kubectl apply -f "${ROOT}/manifests/topology/slices.yaml"
  kubectl apply -f "${ROOT}/manifests/failures/slices.yaml"

  kubectl wait --for=condition=Ready \
    node/nvidia-gb300 node/nvidia-b300 node/amd-gpu node/google-tpu \
    node/gpu-rack-a-a1-0 node/gpu-rack-a-a1-1 node/gpu-rack-a-a2-0 node/gpu-rack-b-b1-0 \
    node/gpu-rack-c-c1-0 \
    --timeout=90s

  echo
  echo "Nodes on ${CLUSTER_NAME}. The control-plane row is the real kind node."
  kubectl get nodes -o wide
}

for CLUSTER_NAME in "$@"; do
  apply_one "${CLUSTER_NAME}"
done
