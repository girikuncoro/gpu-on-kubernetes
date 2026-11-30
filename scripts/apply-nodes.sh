#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLUSTER_NAME="gpu-lab"

kubectl config use-context "kind-${CLUSTER_NAME}"

kubectl apply -f "${ROOT}/manifests/nodes"

kubectl apply --server-side --subresource=status -f "${ROOT}/manifests/nodes"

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
