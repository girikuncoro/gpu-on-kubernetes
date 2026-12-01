#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLUSTER_NAME="${1:-nebius-gpu-labs}"
LWS_VERSION="v1.0.0"

kubectl config use-context "kind-${CLUSTER_NAME}"

if ! kubectl get --raw /apis/scheduling.k8s.io/v1beta1 >/dev/null 2>&1; then
  echo "scheduling.k8s.io/v1beta1 is not enabled. Recreate the cluster so kind/cluster.yaml takes effect."
  exit 1
fi

kubectl apply --server-side -f "https://github.com/kubernetes-sigs/lws/releases/download/${LWS_VERSION}/manifests.yaml"

kubectl -n lws-system create configmap lws-manager-config \
  --from-file=controller_manager_config.yaml="${ROOT}/manifests/lws/controller-config.yaml" \
  --dry-run=client -o yaml | kubectl apply --server-side --force-conflicts -f -

kubectl -n lws-system rollout restart deploy/lws-controller-manager
kubectl -n lws-system rollout status deploy/lws-controller-manager --timeout=180s
kubectl -n lws-system get pods -l control-plane=controller-manager
