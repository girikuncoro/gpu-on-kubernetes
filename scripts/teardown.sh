#!/usr/bin/env bash
set -euo pipefail

LABS=(nebius-gpu-labs coreweave-gpu-labs onprem-gpu-labs)

if [[ $# -eq 0 ]]; then
  set -- "${LABS[@]}"
fi

for CLUSTER_NAME in "$@"; do
  if kind get clusters 2>/dev/null | grep -qx "${CLUSTER_NAME}"; then
    kind delete cluster --name "${CLUSTER_NAME}"
  else
    echo "No kind cluster named ${CLUSTER_NAME}."
  fi
done
