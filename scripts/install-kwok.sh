#!/usr/bin/env bash
# Install upstream KWOK into the kind cluster.
# KWOK (Kubernetes WithOut Kubelet) heartbeats nodes that carry the
# annotation kwok.x-k8s.io/node=fake, so they stay Ready with no kubelet.
set -euo pipefail

CLUSTER_NAME="gpu-lab"
# Pin the release whose stage-fast.yaml we relied on. node-initialize copies
# an existing status.allocatable and status.capacity, including extended
# resources. It does not invent nvidia.com/gpu on its own.
KWOK_VERSION="v0.8.0"
KWOK_IMAGE="registry.k8s.io/kwok/kwok:${KWOK_VERSION}"

# Do not install into a different cluster that happens to be current.
kubectl config use-context "kind-${CLUSTER_NAME}"

# Controller, CRDs, and RBAC. manageNodesWithAnnotationSelector limits KWOK
# to annotated nodes, so the real kind control-plane node is left alone.
kubectl apply -f "https://github.com/kubernetes-sigs/kwok/releases/download/${KWOK_VERSION}/kwok.yaml"

# Upstream node and pod stages. We do not replace node-initialize.
kubectl apply -f "https://github.com/kubernetes-sigs/kwok/releases/download/${KWOK_VERSION}/stage-fast.yaml"

# The kind node pulls the controller image itself. Wait until it is Ready,
# or until the pull has failed and retrying will not help.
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
  # Some nested networks can reach registry.k8s.io from the host but time out
  # from inside the kind node. Pull on the host and import the tarball into
  # the node's containerd. `kind load docker-image` uses `ctr import
  # --all-platforms`, which fails for this index because the other
  # architecture's blob is not in the local image.
  echo "The kind node could not pull ${KWOK_IMAGE}. Importing it from the host."
  docker pull "${KWOK_IMAGE}"
  docker save "${KWOK_IMAGE}" | docker exec -i "${CLUSTER_NAME}-control-plane" ctr --namespace=k8s.io images import -
  # Drop the pod that is stuck in ImagePullBackOff so the kubelet retries
  # against the image now present in containerd.
  kubectl -n kube-system delete pod -l app=kwok-controller --wait=true
fi

if [[ "${ready}" -ne 1 ]]; then
  kubectl -n kube-system rollout status deploy/kwok-controller --timeout=180s
fi

kubectl -n kube-system get pods -l app=kwok-controller
