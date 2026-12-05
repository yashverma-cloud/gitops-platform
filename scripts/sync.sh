#!/usr/bin/env bash
# Syncs one Argo CD Application by hand, as the Sync button in the UI does, then waits until it is Synced and Healthy.
# It syncs the commit Argo CD last compared, so what you saw as OutOfSync is what gets applied.
# Usage: scripts/sync.sh <application>
source "$(dirname "$0")/lib.sh"

app=${1:?usage: scripts/sync.sh <application>}
kubectl -n argocd get application "$app" >/dev/null || die "no Application named $app"

revision=$(kubectl -n argocd get application "$app" -o jsonpath='{.status.sync.revision}')
[[ -n "$revision" ]] || revision=$(kubectl -n argocd get application "$app" -o jsonpath='{.spec.source.targetRevision}')
log "syncing $app to ${revision:0:12} ($(app_state "$app") before)"
# Setting .operation asks the application controller to run a sync; the UI and CLI do the same through the API.
kubectl -n argocd patch application "$app" --type merge \
  -p "{\"operation\":{\"initiatedBy\":{\"username\":\"make-sync\"},\"sync\":{\"revision\":\"${revision}\"}}}" >/dev/null
wait_app "$app" Synced/Healthy 300
