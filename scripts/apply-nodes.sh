#!/usr/bin/env bash
# Add the four fake accelerator nodes.
# Each file is a Node object: labels, the KWOK annotation, a NoSchedule
# taint, and status.capacity / status.allocatable for one extended resource.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLUSTER_NAME="gpu-lab"

kubectl config use-context "kind-${CLUSTER_NAME}"

# On create, the API stores .status from the file. KWOK's node-initialize
# stage then copies that capacity and allocatable and marks the node Ready.
kubectl apply -f "${ROOT}/manifests/nodes"

# A second `kubectl apply` does not update .status, because status is a
# subresource. Write it explicitly so re-running after a count change matches
# the files. KWOK keeps the Ready condition; this only sets the resources.
kubectl apply --server-side --subresource=status -f "${ROOT}/manifests/nodes"

# node-initialize is asynchronous. Wait until KWOK has posted Ready.
kubectl wait --for=condition=Ready \
  node/nvidia-gb300 node/nvidia-b300 node/amd-gpu node/google-tpu \
  --timeout=90s

echo
echo "All nodes. The control-plane row is the real kind node (kubelet version"
echo "is a real Kubernetes version). The other four are KWOK (version kwok-...)."
kubectl get nodes -o wide

echo
echo "Allocatable extended resources. Empty means that node does not advertise it."
kubectl get nodes -o custom-columns='NAME:.metadata.name,READY:.status.conditions[?(@.type=="Ready")].status,PRODUCT:.metadata.labels.nvidia\.com/gpu\.product,NVIDIA:.status.allocatable.nvidia\.com/gpu,AMD:.status.allocatable.amd\.com/gpu,TPU:.status.allocatable.google\.com/tpu'
