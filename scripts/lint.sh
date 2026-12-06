#!/usr/bin/env bash
# The checks CI runs on every pull request: yamllint on all YAML, the versions pinned outside versions.env, the system
# namespace list kept in two places, a build of the app of apps and of the policies, and a kustomize build of each
# workload overlay validated by kubeconform (strict) against the pinned Kubernetes version and, for the Argo Rollouts
# kinds, against the CRDs of the pinned Rollouts release. The policy checks are in scripts/policy-check.sh.
source "$(dirname "$0")/lib.sh"
# Each check runs on its own line: with set -e, a failure on the left of `cmd && echo ok` does not stop the script.

log "yamllint"
yamllint --strict .
echo "    ok"

log "versions pinned where the tools read them match versions.env"
# pin <file> <extended regex>: the file must contain a line matching the regex.
pin() { grep -qE "$2" "$1" || die "$1 does not pin the version in versions.env (expected /$2/)"; }
pin apps/kyverno.yaml "^ +targetRevision: ${KYVERNO_CHART_VERSION//./\\.}( |$)"
pin apps/argo-rollouts.yaml "^ +targetRevision: ${ARGO_ROLLOUTS_CHART_VERSION//./\\.}( |$)"
pin terraform/examples/dev/versions.tf "^ +version += \"${AWS_PROVIDER_VERSION//./\\.}\""
pin terraform/examples/dev/.terraform.lock.hcl "^ +version += \"${AWS_PROVIDER_VERSION//./\\.}\""
pin terraform/.tflint.hcl "^ +version += \"${TFLINT_RULESET_AWS_VERSION//./\\.}\""
echo "    ok"

log "the policies and Kyverno's webhooks skip the same system namespaces"
# system_namespaces <file>: the list on the line after the kubernetes.io/metadata.name key, as written.
system_namespaces() { grep -A2 'key: kubernetes.io/metadata.name' "$1" | sed -nE 's/^ +values: \[(.*)\]$/\1/p'; }
policy_list=$(system_namespaces policies/kyverno/base/kustomization.yaml)
webhook_list=$(system_namespaces apps/kyverno.yaml)
[[ -n "$policy_list" && "$policy_list" == "$webhook_list" ]] \
  || die "system namespaces differ: policies [$policy_list], apps/kyverno.yaml [$webhook_list]"
echo "    ok: $policy_list"

log "kustomize build apps (the Argo CD Applications) and policies/kyverno (the Kyverno policies)"
kustomize build apps >/dev/null
kustomize build policies/kyverno >/dev/null
echo "    ok"

# kubeconform knows the built-in kinds; for Rollout and AnalysisTemplate it needs schemas, made from the CRDs of the
# pinned Argo Rollouts release (each file checked against its sha256) by scripts/crd-schemas.py.
crds=".cache/kubeconform/crds/$ARGO_ROLLOUTS_VERSION"
if [[ ! -f "$crds/.complete" ]]; then
  log "JSON schemas for the Argo Rollouts kinds, from the $ARGO_ROLLOUTS_VERSION CRDs"
  rm -rf "$crds" && mkdir -p "$crds"
  for crd in "rollout:$ARGO_ROLLOUTS_ROLLOUT_CRD_SHA256" "analysis-template:$ARGO_ROLLOUTS_ANALYSISTEMPLATE_CRD_SHA256"; do
    curl -fsSL --retry 3 -o "$crds/${crd%%:*}-crd.yaml" \
      "https://raw.githubusercontent.com/argoproj/argo-rollouts/$ARGO_ROLLOUTS_VERSION/manifests/crds/${crd%%:*}-crd.yaml"
    echo "${crd#*:}  $crds/${crd%%:*}-crd.yaml" | sha256sum --check --quiet - \
      || die "sha256 mismatch for the $ARGO_ROLLOUTS_VERSION ${crd%%:*} CRD"
  done
  .venv/bin/python scripts/crd-schemas.py "$crds" "$crds"/*-crd.yaml
  touch "$crds/.complete"
fi

for overlay in workloads/*/overlays/*/; do
  overlay=${overlay%/}
  log "kustomize build $overlay | kubeconform, Kubernetes $KUBERNETES_VERSION"
  # The CRD schemas first: kubeconform looks a kind up in each location in turn.
  kustomize build "$overlay" \
    | kubeconform -strict -summary -cache .cache/kubeconform -kubernetes-version "$KUBERNETES_VERSION" \
      -schema-location "$crds/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json" -schema-location default -
done
