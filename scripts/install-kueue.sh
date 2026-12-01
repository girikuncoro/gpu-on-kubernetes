#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLUSTER_NAME="${1:-nebius-gpu-labs}"
KUEUE_VERSION="v0.21.0"

kubectl config use-context "kind-${CLUSTER_NAME}"

kubectl apply --server-side -f "https://github.com/kubernetes-sigs/kueue/releases/download/${KUEUE_VERSION}/manifests.yaml"

kubectl -n kueue-system create configmap kueue-manager-config \
  --from-file=controller_manager_config.yaml="${ROOT}/manifests/kueue/controller-config.yaml" \
  --dry-run=client -o yaml | kubectl apply --server-side --force-conflicts -f -

kubectl -n kueue-system rollout restart deploy/kueue-controller-manager
kubectl -n kueue-system rollout status deploy/kueue-controller-manager --timeout=180s
kubectl -n kueue-system get pods -l control-plane=controller-manager
