#!/usr/bin/env bash
# Delete the kind cluster, including the KWOK controller and the fake nodes.
# kind delete removes the control-plane container. Node objects live in that
# API server, so they go away with it. The host's pulled KWOK image can stay.
set -euo pipefail

CLUSTER_NAME="gpu-lab"

if kind get clusters 2>/dev/null | grep -qx "${CLUSTER_NAME}"; then
  kind delete cluster --name "${CLUSTER_NAME}"
else
  echo "No kind cluster named ${CLUSTER_NAME}."
fi
