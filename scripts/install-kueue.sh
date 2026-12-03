#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KUEUE_VERSION="v0.21.0"
LABS=(nebius-gpu-labs coreweave-gpu-labs onprem-gpu-labs)

if [[ $# -eq 0 ]]; then
  set -- "${LABS[@]}"
fi

expected_pods() {
  case "$1" in
    nebius-gpu-labs) echo 3 ;;
    coreweave-gpu-labs) echo 3 ;;
    onprem-gpu-labs) echo 3 ;;
    *) echo 0 ;;
  esac
}

wait_running() {
  local want="$1"
  local have=""
  local i
  for i in $(seq 1 60); do
    have="$(kubectl get pods -l gpu.kuncoro.io/wave=admitted --field-selector=status.phase=Running --no-headers 2>/dev/null | wc -l | tr -d ' ')"
    if [[ "${have}" -ge "${want}" ]]; then
      return 0
    fi
    sleep 3
  done
  kubectl get pods -o wide || true
  kubectl get clusterqueues || true
  kubectl get workloads.kueue.x-k8s.io -A || true
  return 1
}

install_one() {
  local CLUSTER_NAME="$1"
  local want
  want="$(expected_pods "${CLUSTER_NAME}")"
  kubectl config use-context "kind-${CLUSTER_NAME}"

  kubectl apply --server-side -f "https://github.com/kubernetes-sigs/kueue/releases/download/${KUEUE_VERSION}/manifests.yaml"

  kubectl -n kueue-system create configmap kueue-manager-config \
    --from-file=controller_manager_config.yaml="${ROOT}/manifests/kueue/controller-config.yaml" \
    --dry-run=client -o yaml | kubectl apply --server-side --force-conflicts -f -

  kubectl -n kueue-system rollout restart deploy/kueue-controller-manager
  kubectl -n kueue-system rollout status deploy/kueue-controller-manager --timeout=240s
  local i
  for i in $(seq 1 40); do
    if kubectl apply -f "${ROOT}/manifests/kueue/training-inference.yaml"; then
      break
    fi
    if [[ "${i}" -eq 40 ]]; then
      return 1
    fi
    sleep 3
  done
  kubectl delete stage pod-complete --ignore-not-found
  kubectl apply -f "${ROOT}/manifests/jobset/gb300-device.yaml"
  kubectl wait --for=condition=Active clusterqueue/training clusterqueue/inference --timeout=180s

  if [[ "${want}" -eq 0 ]]; then
    return 0
  fi

  kubectl delete job -n default -l kueue.x-k8s.io/queue-name --wait=true
  kubectl apply -f "${ROOT}/manifests/kueue/workloads/${CLUSTER_NAME}-admitted.yaml"
  wait_running "${want}"
  kubectl apply -f "${ROOT}/manifests/kueue/workloads/${CLUSTER_NAME}-waiting.yaml"

  echo
  echo "Queues on ${CLUSTER_NAME}"
  kubectl get clusterqueues
  kubectl get jobs
  kubectl get pods -o wide
}

for CLUSTER_NAME in "$@"; do
  install_one "${CLUSTER_NAME}"
done
