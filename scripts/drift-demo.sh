#!/usr/bin/env bash
# Drift demo: scales the dev Deployment by hand, then shows Argo CD (automated sync with selfHeal) putting it back to
# what Git declares. Prints as it runs and records the run in docs/drift-demo.md.
source "$(dirname "$0")/lib.sh"

ns=dev app=podinfo-dev deploy=podinfo drift=3 out=docs/drift-demo.md
cluster_exists || die "no kind cluster named '$CLUSTER' (run make up)"
[[ "$(app_state "$app")" == "Synced/Healthy" ]] || die "$app is '$(app_state "$app")', expected Synced/Healthy"

transcript=$(mktemp)
trap 'rm -f "$transcript"' EXIT
say() { printf '%s\n' "$*" | tee -a "$transcript"; }
replicas() { kubectl -n "$ns" get deployment "$deploy" -o jsonpath='{.spec.replicas}'; }
field() { kubectl -n argocd get application "$app" -o jsonpath="$1"; }

want=$(replicas)
commit=$(field '{.status.sync.revision}')
say "Git (commit ${commit:0:7}) declares ${want} replica for dev. ${app} is $(app_state "$app")."
say ""
say "\$ kubectl -n ${ns} scale deployment/${deploy} --replicas=${drift}"
kubectl -n "$ns" scale deployment/"$deploy" --replicas="$drift" | tee -a "$transcript"
start=$SECONDS last=""
say ""
say "  seconds  spec.replicas  argo cd sync/health"
while :; do
  r=$(replicas)
  s=$(app_state "$app")
  if [[ "$r $s" != "$last" ]]; then
    say "$(printf '  %7s  %13s  %s' "$((SECONDS - start))" "$r" "$s")"
    last="$r $s"
  fi
  [[ "$r" == "$want" && "$s" == "Synced/Healthy" ]] && break
  (( SECONDS - start < 180 )) || die "dev was not put back within 180s"
  sleep 1
done
elapsed=$((SECONDS - start))

say ""
say "What Argo CD recorded for the sync that put it back:"
if [[ "$(field '{.status.operationState.operation.initiatedBy.automated}')" == "true" ]]; then
  say "  initiated by  automated sync (selfHeal), not a person"
else
  say "  initiated by  $(field '{.status.operationState.operation.initiatedBy.username}')"
fi
say "  phase         $(field '{.status.operationState.phase}')"
say "  message       $(field '{.status.operationState.message}')"
say "  deployment    $(field '{.status.operationState.syncResult.resources[?(@.kind=="Deployment")].message}')"

{
  printf '# Drift demo\n\n'
  printf 'Recorded by `make drift-demo` (scripts/drift-demo.sh) on %s: kind, Kubernetes %s, Argo CD %s.\n\n' \
    "$(date -u '+%Y-%m-%d %H:%M UTC')" "$KUBERNETES_VERSION" "$ARGOCD_VERSION"
  printf '%s\n\n' "Someone scales the dev Deployment by hand. Git declares ${want} replica, so that change is drift.\
 dev has automated sync with selfHeal: Argo CD marks the app OutOfSync and syncs it back to Git without anyone doing\
 anything. (prod has no automated sync: the same change there shows as OutOfSync and stays until a person syncs.)"
  printf '```text\n'
  cat "$transcript"
  printf '```\n\n'
  printf 'Result: dev was back to %s replica %s seconds after the manual change.\n' "$want" "$elapsed"
} > "$out"
log "recorded in $out: put back after ${elapsed}s"
