#!/usr/bin/env bash
# Creates the kind cluster if it does not exist yet, then runs the bootstrap. Safe to run again.
source "$(dirname "$0")/lib.sh"
start=$SECONDS

scripts/tools.sh kind kubectl
if cluster_exists; then
  log "kind cluster '$CLUSTER' already exists"
else
  log "creating kind cluster '$CLUSTER': 1 control plane, 2 workers, ${KIND_NODE_IMAGE%@*}"
  mkdir -p "$(dirname "$KUBECONFIG")"
  kind create cluster --name "$CLUSTER" --config cluster/kind.yaml --image "$KIND_NODE_IMAGE" --wait 180s
fi
kubectl config use-context "kind-$CLUSTER" >/dev/null

scripts/bootstrap.sh
log "up in $((SECONDS - start))s. Next: make sync-prod, make status, make ui"
