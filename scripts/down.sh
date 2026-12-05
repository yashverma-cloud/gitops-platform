#!/usr/bin/env bash
# Deletes the kind cluster and everything in it. The deploy key (in .secrets/ and on GitHub) stays.
source "$(dirname "$0")/lib.sh"

scripts/tools.sh kind
if cluster_exists; then
  kind delete cluster --name "$CLUSTER"
else
  echo "no kind cluster named '$CLUSTER'"
fi
