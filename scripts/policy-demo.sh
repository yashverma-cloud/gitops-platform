#!/usr/bin/env bash
# Policy demo: a Deployment with three deliberate mistakes (the image tag latest, no resource limits, a privileged
# container) meets the policy layers: Kyverno in the cluster, and the Conftest and Checkov checks that CI runs on
# every pull request. Then the fixed version passes all of them. The same again for an Argo Rollouts Rollout, and the
# bad Deployment in other namespaces: whoami's, a new one with no env label, and a system one. Prints as it runs and
# records the run in docs/policy-demo.md.
# Nothing is left in the cluster: the bad resources are refused, the others are server-side dry runs that go through
# admission but are not stored, so every environment keeps exactly what Git declares, and the namespace the demo
# creates is deleted at the end.
source "$(dirname "$0")/lib.sh"

demo=examples/policy-demo out=docs/policy-demo.md
bad=$demo/bad-deployment.yaml fixed=$demo/fixed-deployment.yaml netpol=$demo/networkpolicy.yaml
bad_rollout=$demo/bad-rollout.yaml fixed_rollout=$demo/fixed-rollout.yaml
new_ns=new-team
export CKV_SKIP_PACKAGE_UPDATE_CHECK=true NO_COLOR=1 ANSI_COLORS_DISABLED=1

cluster_exists || die "no kind cluster named '$CLUSTER' (run make up)"
[[ "$(app_state kyverno-policies)" == "Synced/Healthy" ]] \
  || die "kyverno-policies is '$(app_state kyverno-policies)', expected Synced/Healthy"
# The demo applies to the prod namespace, which exists once prod has been synced.
for app in $PROD_APPS; do
  [[ "$(app_state "$app")" == "Synced/Healthy" ]] \
    || die "$app is '$(app_state "$app")', expected Synced/Healthy (run make sync-prod)"
done
! kubectl get namespace "$new_ns" >/dev/null 2>&1 || die "namespace $new_ns exists already; the demo creates and deletes it"

md=$(mktemp)
# If Kyverno ever let a bad resource in, the demo stops; this removes it again (Git never uses these names), and the
# namespace the demo creates.
cleanup() {
  rm -f "$md"
  kubectl -n prod delete deployment policy-demo --ignore-not-found >/dev/null 2>&1 || true
  kubectl -n prod delete rollout policy-demo --ignore-not-found >/dev/null 2>&1 || true
  kubectl -n whoami-prod delete deployment policy-demo --ignore-not-found >/dev/null 2>&1 || true
  kubectl delete namespace "$new_ns" --ignore-not-found --wait=false >/dev/null 2>&1 || true
}
trap cleanup EXIT
heading() { log "$1"; printf '\n## %s\n\n' "$1" >> "$md"; }
note() { printf '%s\n\n' "$*" >> "$md"; }
# run <refused|accepted> <command line> <text the output must contain> [text it must not contain]: runs it, shows
# and records it with its output, and stops the demo unless it ended as expected and for the expected reason.
run() {
  local expect=$1 cmd=$2 must_contain=$3 must_not_contain=${4:-} output status=0
  output=$(bash -o pipefail -c "$cmd" 2>&1) || status=$?
  printf '    $ %s\n%s\n\n' "$cmd" "$(sed 's/^/    /' <<< "$output")"
  printf '```text\n$ %s\n%s\n```\n\n' "$cmd" "$output" >> "$md"
  case $expect in
    refused) (( status != 0 )) || die "expected a refusal, but the command succeeded" ;;
    accepted) (( status == 0 )) || die "expected success, got exit code $status" ;;
  esac
  [[ "$output" == *"$must_contain"* ]] || die "expected the output to contain: $must_contain"
  [[ -z "$must_not_contain" || "$output" != *"$must_not_contain"* ]] \
    || die "expected the output not to contain: $must_not_contain"
}

heading "The three mistakes"
note "\`$bad\` is \`$fixed\` with three changes:"
printf '```diff\n%s\n```\n\n' "$(diff -u <(grep -v '^#' "$fixed") <(grep -v '^#' "$bad") | tail -n +3 || true)" >> "$md"

heading "Kyverno in the cluster"
note "prod enforces the policies: the API server refuses the Deployment and returns each policy's message."
run refused "kubectl apply -f $bad" "denied the request"
note "dev audits the same policies: the Deployment is let through, with the same messages as warnings (shown on a" \
  "server-side dry run, so nothing is stored)."
run accepted "sed 's/namespace: prod/namespace: dev/' $bad | kubectl apply --dry-run=server -f -" "Warning: Policy"
note "The fixed Deployment passes every policy in prod (a dry run: prod only runs what Git declares)."
run accepted "kubectl apply --dry-run=server -f $fixed" "created (server dry run)"

heading "Conftest"
note "The same five rules in Rego. CI runs them on the rendered manifests of every pull request; here they run on" \
  "the demo files."
run refused "conftest test --policy policies/conftest --namespace workloads --no-color $bad" "3 failures"
run accepted "conftest test --policy policies/conftest --namespace workloads --no-color $fixed" "0 failures"

heading "Checkov"
note "Checkov's own Kubernetes checks, which CI also runs on every pull request. They overlap with the policies and" \
  "add their own (a digest, privilege escalation)."
run refused "checkov --framework kubernetes -f $bad -f $netpol --compact --quiet --skip-download" "FAILED for resource"
run accepted "checkov --framework kubernetes -f $fixed -f $netpol --compact --quiet --skip-download" "Failed checks: 0"

heading "A Rollout gets the same checks"
note "prod runs podinfo as an Argo Rollouts Rollout. \`$bad_rollout\` is the bad Deployment as a Rollout, with the" \
  "same three mistakes; \`$fixed_rollout\` is the fixed one."
run refused "kubectl apply -f $bad_rollout" "denied the request"
run accepted "kubectl apply --dry-run=server -f $fixed_rollout" "created (server dry run)"
run refused "conftest test --policy policies/conftest --namespace workloads --no-color $bad_rollout" "3 failures"
run accepted "conftest test --policy policies/conftest --namespace workloads --no-color $fixed_rollout" "0 failures"
note "Checkov has no Argo Rollouts support: it skips kind Rollout, containers and all. The bad Rollout passes: nothing" \
  "is printed (--quiet shows only failures) and the exit code is 0."
run accepted "checkov --framework kubernetes -f $bad_rollout -f $netpol --compact --quiet --skip-download; echo \"exit code \$?\"" \
  "exit code 0"
note "So CI gives Checkov each Rollout as a Deployment with the same pod template (scripts/policy-check.sh), and its" \
  "container checks apply:"
run refused "sed -E 's/^kind: Rollout\$/kind: Deployment/' $bad_rollout > .cache/bad-rollout.yaml && checkov --framework kubernetes -f .cache/bad-rollout.yaml -f $netpol --compact --quiet --skip-download" "FAILED for resource"
run accepted "sed -E 's/^kind: Rollout\$/kind: Deployment/' $fixed_rollout > .cache/fixed-rollout.yaml && checkov --framework kubernetes -f .cache/fixed-rollout.yaml -f $netpol --compact --quiet --skip-download" "Failed checks: 0"

heading "Every namespace, with no policy edit"
note "The policies cover every namespace except the system ones. The env label of a namespace picks the rules:" \
  "dev's warn, prod's refuse, and a namespace with no env label gets prod's. whoami, a second team's app, has its" \
  "own namespace in each environment; nothing in policies/ names it."
run accepted "kubectl get namespaces -L gitops-platform/env" "whoami-prod"
run refused "sed 's/namespace: prod/namespace: whoami-prod/' $bad | kubectl apply -f -" "denied the request"
run accepted "sed 's/namespace: prod/namespace: whoami-dev/' $bad | kubectl apply --dry-run=server -f -" "Warning: Policy"
note "A namespace someone creates by hand, with no env label: prod's rules apply."
run accepted "kubectl create namespace $new_ns" "created"
run refused "sed 's/namespace: prod/namespace: $new_ns/' $bad | kubectl apply -f -" "denied the request"
note "A system namespace is not checked at all: the policies skip it, and so do Kyverno's webhooks, so that Kyverno" \
  "can never stop the tools that run the cluster. Only cluster admins should be able to create anything there (RBAC)."
run accepted "sed 's/namespace: prod/namespace: kube-system/' $bad | kubectl apply --dry-run=server -f -" \
  "created (server dry run)" "Warning"

{
  printf '# Policy demo\n\n'
  printf 'Recorded by `make policy-demo` (scripts/policy-demo.sh) on %s: kind, Kubernetes %s, Argo CD %s, Kyverno %s,\n' \
    "$(date -u '+%Y-%m-%d %H:%M UTC')" "$KUBERNETES_VERSION" "$ARGOCD_VERSION" "$KYVERNO_VERSION"
  printf 'Conftest %s, Checkov %s.\n\n' "$CONFTEST_VERSION" "$CHECKOV_VERSION"
  printf '%s\n' "A Deployment with three mistakes (the image tag latest, no resource limits, a privileged container) is" \
    "stopped three times: Kyverno refuses it in prod, and the Conftest and Checkov checks that CI runs on every pull" \
    "request fail it. The same Deployment with the mistakes fixed passes all three. A Rollout gets the same checks, and" \
    "so does every namespace that is not a system one: whoami's, and one created by hand with no env label. The demo" \
    "leaves nothing behind: the bad resources are refused, the other cluster steps are server-side dry runs, and the" \
    "namespace it creates is deleted."
  cat "$md"
} > "$out"
log "recorded in $out"
