#!/usr/bin/env bash
# The checks CI runs on every pull request: yamllint on all YAML, the versions pinned outside versions.env, a build of
# the app of apps and of the policies, and a kustomize build of each overlay validated by kubeconform (strict)
# against the pinned Kubernetes version. The policy checks are in scripts/policy-check.sh.
source "$(dirname "$0")/lib.sh"
# Each check runs on its own line: with set -e, a failure on the left of `cmd && echo ok` does not stop the script.

log "yamllint"
yamllint --strict .
echo "    ok"

log "versions pinned where the tools read them match versions.env"
# pin <file> <extended regex>: the file must contain a line matching the regex.
pin() { grep -qE "$2" "$1" || die "$1 does not pin the version in versions.env (expected /$2/)"; }
pin apps/kyverno.yaml "^ +targetRevision: ${KYVERNO_CHART_VERSION//./\\.}( |$)"
pin terraform/examples/dev/versions.tf "^ +version += \"${AWS_PROVIDER_VERSION//./\\.}\""
pin terraform/examples/dev/.terraform.lock.hcl "^ +version += \"${AWS_PROVIDER_VERSION//./\\.}\""
pin terraform/.tflint.hcl "^ +version += \"${TFLINT_RULESET_AWS_VERSION//./\\.}\""
echo "    ok"

log "kustomize build apps (the Argo CD Applications) and policies/kyverno (the Kyverno policies)"
kustomize build apps >/dev/null
kustomize build policies/kyverno >/dev/null
echo "    ok"

mkdir -p .cache/kubeconform
for overlay in workloads/podinfo/overlays/*/; do
  overlay=${overlay%/}
  log "kustomize build $overlay | kubeconform, Kubernetes $KUBERNETES_VERSION"
  kustomize build "$overlay" \
    | kubeconform -strict -summary -cache .cache/kubeconform -kubernetes-version "$KUBERNETES_VERSION" -
done
