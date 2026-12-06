#!/usr/bin/env bash
# Installs Argo CD from the pinned upstream manifest, gives it read-only access to this repo, and applies the root
# Application. From then on Argo CD creates everything else from Git. Safe to run again.
source "$(dirname "$0")/lib.sh"

manifest=".cache/argocd-install-${ARGOCD_VERSION}.yaml"
key=".secrets/argocd-deploy-key"
[[ -f "$key" ]] || die "no deploy key at $key: run 'make deploy-key' first"
[[ "$REVISION" =~ ^[A-Za-z0-9._/-]+$ ]] || die "REVISION must be a branch, tag or commit, got '$REVISION'"

log "Argo CD ${ARGOCD_VERSION}: upstream install manifest, checked against its pinned sha256"
if [[ ! -f "$manifest" ]]; then
  mkdir -p .cache
  curl -fsSL --retry 3 -o "$manifest.part" \
    "https://raw.githubusercontent.com/argoproj/argo-cd/${ARGOCD_VERSION}/manifests/install.yaml"
  mv "$manifest.part" "$manifest"
fi
if ! echo "${ARGOCD_INSTALL_SHA256}  ${manifest}" | sha256sum --check --quiet -; then
  rm -f "$manifest"
  die "the downloaded Argo CD manifest does not match ARGOCD_INSTALL_SHA256"
fi
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f - >/dev/null
# Server-side apply, as upstream documents: the ApplicationSet CRD is too large for a client-side apply.
kubectl apply -n argocd --server-side --force-conflicts -f "$manifest" >/dev/null
kubectl -n argocd wait --for=condition=Available deployment --all --timeout=300s >/dev/null
kubectl -n argocd rollout status statefulset/argocd-application-controller --timeout=300s >/dev/null
# A health check for Applications, so the root app's sync waves wait for Kyverno, Argo Rollouts and the policies
# (bootstrap/argocd-cm.yaml says why). Set before the root app exists, so its first sync already waits.
kubectl -n argocd patch configmap argocd-cm --type merge --patch-file bootstrap/argocd-cm.yaml >/dev/null
echo "    Argo CD is running, with a health check for the apps the root app waits for"

log "repo access: read-only deploy key for ${REPO}"
kubectl -n argocd create secret generic repo-gitops-platform \
  --from-literal=type=git --from-literal=url="$REPO_URL" --from-file=sshPrivateKey="$key" \
  --dry-run=client -o yaml \
  | kubectl label --local -f - argocd.argoproj.io/secret-type=repository -o yaml \
  | kubectl apply -f - >/dev/null
echo "    repository secret applied (the key itself stays out of Git)"

log "root Application (app of apps), tracking ${REVISION}"
if [[ "$REVISION" == "main" ]]; then
  patch='{"spec":{"source":{"targetRevision":"main","kustomize":null}}}'
else
  # Preview a branch before it is merged: the root app reads apps/ from the branch, and a Kustomize patch points
  # every child Application that reads this repo (label gitops-platform/source=this-repo) at the same branch. The
  # kyverno app reads a Helm repository, so its chart version is left alone. `make up` without REVISION switches back
  # to main.
  patch=$(printf '{"spec":{"source":{"targetRevision":"%s","kustomize":{"patches":[{"target":{"kind":"Application","labelSelector":"gitops-platform/source=this-repo"},"patch":"- op: replace\\n  path: /spec/source/targetRevision\\n  value: %s"}]}}}}' \
    "$REVISION" "$REVISION")
fi
# Created with the revision already set, so that even its first sync reads apps/ from that revision (created from
# the file as it is, it first synced main's apps, before the patch). The same patch on the live app then removes a
# branch preview's Kustomize patch when switching back to main, which kubectl apply alone would keep.
kubectl patch --local -f bootstrap/root-app.yaml --type merge -p "$patch" -o yaml | kubectl apply -f - >/dev/null
kubectl -n argocd patch application root --type merge -p "$patch" >/dev/null

log "waiting for Argo CD to create the apps from Git, a wave at a time: Kyverno and Argo Rollouts, the policies, dev"
wait_app kyverno Synced/Healthy 420
wait_app argo-rollouts Synced/Healthy 300
wait_app kyverno-policies Synced/Healthy 300
wait_app root Synced/Healthy 300
for app in $DEV_APPS; do
  wait_app "$app" Synced/Healthy 300
done
for app in $PROD_APPS; do
  printf '    %-16s %s (prod syncs only by hand: make sync-prod)\n' "$app" "$(app_state "$app")"
done
