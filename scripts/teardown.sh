#!/usr/bin/env bash
set -euo pipefail

CLUSTER_NAME="gpu-lab"

if kind get clusters 2>/dev/null | grep -qx "${CLUSTER_NAME}"; then
  kind delete cluster --name "${CLUSTER_NAME}"
else
  echo "No kind cluster named ${CLUSTER_NAME}."
fi
