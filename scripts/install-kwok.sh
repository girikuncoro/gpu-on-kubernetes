#!/usr/bin/env bash
set -euo pipefail

LABS=(nebius-gpu-labs coreweave-gpu-labs onprem-gpu-labs)
KWOK_VERSION="v0.8.0"
KWOK_IMAGE="registry.k8s.io/kwok/kwok:${KWOK_VERSION}"

if [[ $# -eq 0 ]]; then
  set -- "${LABS[@]}"
fi

install_one() {
  local CLUSTER_NAME="$1"
  kubectl config use-context "kind-${CLUSTER_NAME}"

kubectl apply -f "https://github.com/kubernetes-sigs/kwok/releases/download/${KWOK_VERSION}/kwok.yaml"

kubectl apply -f "https://github.com/kubernetes-sigs/kwok/releases/download/${KWOK_VERSION}/stage-fast.yaml"

echo "Waiting for kwok-controller (${KWOK_IMAGE})."
ready=0
pull_failed=0
for _ in $(seq 1 45); do
  available="$(kubectl -n kube-system get deploy kwok-controller -o jsonpath='{.status.availableReplicas}' 2>/dev/null || true)"
  if [[ "${available}" == "1" ]]; then
    ready=1
    break
  fi
  reason="$(kubectl -n kube-system get pods -l app=kwok-controller -o jsonpath='{.items[0].status.containerStatuses[0].state.waiting.reason}' 2>/dev/null || true)"
  if [[ "${reason}" == "ImagePullBackOff" || "${reason}" == "ErrImagePull" ]]; then
    pull_failed=1
    break
  fi
  sleep 2
done

if [[ "${ready}" -ne 1 && "${pull_failed}" -eq 1 ]]; then
  echo "The kind node could not pull ${KWOK_IMAGE}. Importing it from the host."
  docker pull "${KWOK_IMAGE}"
  docker save "${KWOK_IMAGE}" | docker exec -i "${CLUSTER_NAME}-control-plane" ctr --namespace=k8s.io images import -
  kubectl -n kube-system delete pod -l app=kwok-controller --wait=true
fi

if [[ "${ready}" -ne 1 ]]; then
  kubectl -n kube-system rollout status deploy/kwok-controller --timeout=180s
fi

kubectl -n kube-system get pods -l app=kwok-controller
}

for CLUSTER_NAME in "$@"; do
  install_one "${CLUSTER_NAME}"
done
