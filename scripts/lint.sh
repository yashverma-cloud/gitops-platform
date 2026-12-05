#!/usr/bin/env bash
# The checks CI runs on every pull request: yamllint on all YAML, a build of the app of apps, and a kustomize build
# of each overlay validated by kubeconform (strict) against the pinned Kubernetes version.
source "$(dirname "$0")/lib.sh"

log "yamllint"
yamllint --strict . && echo "    ok"

log "kustomize build apps (the Argo CD Applications)"
kustomize build apps >/dev/null && echo "    ok"

mkdir -p .cache/kubeconform
for overlay in workloads/podinfo/overlays/*/; do
  overlay=${overlay%/}
  log "kustomize build $overlay | kubeconform, Kubernetes $KUBERNETES_VERSION"
  kustomize build "$overlay" \
    | kubeconform -strict -summary -cache .cache/kubeconform -kubernetes-version "$KUBERNETES_VERSION" -
done
