#!/usr/bin/env bash
# Syncs Argo CD Applications by hand, as the Sync button in the UI does, one after the other, and waits until each is
# Synced and Healthy. Each syncs the commit Argo CD last compared, so what you saw as OutOfSync is what gets applied.
# Usage: scripts/sync.sh <application>...
source "$(dirname "$0")/lib.sh"

(( $# )) || die "usage: scripts/sync.sh <application>..."

sync_app() {
  local app=$1 revision options phase start
  field() { kubectl -n argocd get application "$app" -o jsonpath="$1"; }
  field '{.metadata.name}' >/dev/null || die "no Application named $app"

  revision=$(field '{.status.sync.revision}')
  [[ -n "$revision" ]] || revision=$(field '{.spec.source.targetRevision}')
  # A sync requested through .operation uses only the options it carries, so pass the app's own (CreateNamespace=true).
  options=$(field '{.spec.syncPolicy.syncOptions}')
  log "syncing $app to ${revision:0:12} ($(app_state "$app") before)"
  # Setting .operation asks the application controller to run a sync; the UI and the CLI do the same through the API.
  kubectl -n argocd patch application "$app" --type merge -p \
    "{\"operation\":{\"initiatedBy\":{\"username\":\"make-sync\"},\"sync\":{\"revision\":\"${revision}\",\"syncOptions\":${options:-[]}}}}" \
    >/dev/null

  # The controller clears .operation when the sync has finished.
  start=$SECONDS
  while [[ -n "$(field '{.operation}')" ]]; do
    (( SECONDS - start < 300 )) || die "the sync of $app has not finished after 300s"
    sleep 2
  done
  phase=$(field '{.status.operationState.phase}')
  [[ "$phase" == "Succeeded" ]] || die "sync $phase: $(field '{.status.operationState.message}')"
  echo "    sync Succeeded after $((SECONDS - start))s"
  # A Rollout whose pod template changed now runs its canary steps: Healthy comes when the release is promoted.
  wait_app "$app" Synced/Healthy 420
}

for app in "$@"; do
  sync_app "$app"
done
