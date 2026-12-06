#!/usr/bin/env bash
# Shows the nodes, every Argo CD Application with its sync and health status, the Kyverno policies, and the dev and
# prod workloads with their policy report counts.
source "$(dirname "$0")/lib.sh"

cluster_exists || { echo "no kind cluster named '$CLUSTER' (run make up)"; exit 0; }

log "nodes"
kubectl get nodes

log "Argo CD applications"
kubectl -n argocd get applications -o custom-columns='NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status,TRACKS:.spec.source.targetRevision,AUTOMATED:.spec.syncPolicy.automated,COMMIT:.status.sync.revision'

log "Kyverno policies (dev: Audit and Warn, prod: Deny)"
if kubectl get crd validatingpolicies.policies.kyverno.io >/dev/null 2>&1; then
  kubectl get validatingpolicies -o custom-columns='NAME:.metadata.name,ACTIONS:.spec.validationActions,NAMESPACE:.spec.matchConstraints.namespaceSelector.matchLabels.kubernetes\.io/metadata\.name,READY:.status.conditionStatus.ready'
else
  echo "    Kyverno is not installed yet"
fi

for ns in dev prod; do
  log "$ns"
  if kubectl get namespace "$ns" >/dev/null 2>&1; then
    kubectl -n "$ns" get deployment podinfo
    kubectl -n "$ns" get pods -o custom-columns='POD:.metadata.name,PHASE:.status.phase,READY:.status.containerStatuses[0].ready,NODE:.spec.nodeName'
    echo "    policy reports (one per resource; FAIL in dev means a warning that prod would refuse):"
    kubectl -n "$ns" get policyreports 2>/dev/null | sed 's/^/    /' || true
  else
    echo "    namespace $ns does not exist yet"
  fi
done
