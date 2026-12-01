#!/usr/bin/env bash
set -euo pipefail

CLUSTER_NAME="${1:-nebius-gpu-labs}"
JOBSET_VERSION="v0.13.1"

kubectl config use-context "kind-${CLUSTER_NAME}"

if ! kubectl get --raw /apis/scheduling.k8s.io/v1beta1 >/dev/null 2>&1; then
  echo "scheduling.k8s.io/v1beta1 is not enabled. Recreate the cluster so kind/cluster.yaml takes effect."
  exit 1
fi

kubectl apply --server-side -f "https://github.com/kubernetes-sigs/jobset/releases/download/${JOBSET_VERSION}/manifests.yaml"

kubectl -n jobset-system patch configmap jobset-manager-config --type merge -p '{"data":{"controller_manager_config.yaml":"apiVersion: config.jobset.x-k8s.io/v1alpha1\nkind: Configuration\nleaderElection:\n  leaderElect: true\ninternalCertManagement:\n  enable: true\nfeatureGates:\n  JobSetWorkloadAwareSchedulingAPI: true\n"}}'

kubectl -n jobset-system rollout restart deploy/jobset-controller-manager
kubectl -n jobset-system rollout status deploy/jobset-controller-manager --timeout=180s
kubectl delete stage pod-complete --ignore-not-found
kubectl -n jobset-system get pods -l control-plane=controller-manager
