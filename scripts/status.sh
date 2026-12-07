#!/usr/bin/env bash
# Shows the nodes, every Argo CD Application with its sync and health status, the Kyverno policies, and per
# environment each namespace's workloads (prod's canary Rollout included) with their policy report counts.
source "$(dirname "$0")/lib.sh"

cluster_exists || { echo "no kind cluster named '$CLUSTER' (run make up)"; exit 0; }

log "nodes"
kubectl get nodes

log "Argo CD applications"
kubectl -n argocd get applications -o custom-columns='NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status,TRACKS:.spec.source.targetRevision,AUTOMATED:.spec.syncPolicy.automated,COMMIT:.status.sync.revision'

log "Kyverno policies (dev: Audit and Warn on namespaces labelled env dev; prod: Deny on every other non-system one)"
if kubectl get crd validatingpolicies.policies.kyverno.io >/dev/null 2>&1; then
  kubectl get validatingpolicies -o custom-columns='NAME:.metadata.name,ACTIONS:.spec.validationActions,ENV-LABEL:.spec.matchConstraints.namespaceSelector.matchExpressions[1].operator,VALUES:.spec.matchConstraints.namespaceSelector.matchExpressions[1].values,READY:.status.conditionStatus.ready'
else
  echo "    Kyverno is not installed yet"
fi

log "namespaces and their env label"
kubectl get namespaces -L gitops-platform/env

for env in dev prod; do
  namespaces=$(kubectl get namespaces -l "gitops-platform/env=$env" -o jsonpath='{.items[*].metadata.name}')
  [[ -n "$namespaces" ]] || { log "$env"; echo "    no namespace labelled gitops-platform/env=$env yet"; continue; }
  for ns in $namespaces; do
    log "$env: namespace $ns"
    kubectl -n "$ns" get deployments 2>/dev/null | sed 's/^/    /'
    if kubectl get crd rollouts.argoproj.io >/dev/null 2>&1 && [[ -n "$(kubectl -n "$ns" get rollouts -o name)" ]]; then
      kubectl -n "$ns" get rollouts -o custom-columns='ROLLOUT:.metadata.name,PHASE:.status.phase,STEP:.status.currentStepIndex,DESIRED:.spec.replicas,READY:.status.readyReplicas,STABLE:.status.stableRS,CURRENT:.status.currentPodHash' \
        | sed 's/^/    /'
    fi
    kubectl -n "$ns" get pods -o custom-columns='POD:.metadata.name,PHASE:.status.phase,READY:.status.containerStatuses[0].ready,NODE:.spec.nodeName' \
      | sed 's/^/    /'
    echo "    policy reports (one per resource; FAIL in dev means a warning that prod would refuse):"
    kubectl -n "$ns" get policyreports 2>/dev/null | sed 's/^/    /' || true
  done
done

# A namespace with no env label is under prod's rules unless it is a system one.
system=" $(system_namespaces policies/kyverno/base/kustomization.yaml | tr -d ' ' | tr ',' ' ') "
unlabelled=""
for ns in $(kubectl get namespaces -l '!gitops-platform/env' -o jsonpath='{.items[*].metadata.name}'); do
  [[ "$system" == *" $ns "* ]] || unlabelled+=" $ns"
done
log "namespaces with no env label, under prod's rules"
echo "   ${unlabelled:- none}"
