#!/usr/bin/env bash
# Shows the nodes, every Argo CD Application with its sync and health status, and the dev and prod workloads.
source "$(dirname "$0")/lib.sh"

cluster_exists || { echo "no kind cluster named '$CLUSTER' (run make up)"; exit 0; }

log "nodes"
kubectl get nodes

log "Argo CD applications"
kubectl -n argocd get applications -o custom-columns='NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status,TRACKS:.spec.source.targetRevision,AUTOMATED:.spec.syncPolicy.automated,COMMIT:.status.sync.revision'

for ns in dev prod; do
  log "$ns"
  if kubectl get namespace "$ns" >/dev/null 2>&1; then
    kubectl -n "$ns" get deployment podinfo
    kubectl -n "$ns" get pods -o custom-columns='POD:.metadata.name,PHASE:.status.phase,READY:.status.containerStatuses[0].ready,NODE:.spec.nodeName'
  else
    echo "    namespace $ns does not exist yet"
  fi
done
