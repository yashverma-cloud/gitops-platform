#!/usr/bin/env bash
# Policy demo: a Deployment with three deliberate mistakes (the image tag latest, no resource limits, a privileged
# container) meets the policy layers: Kyverno in the cluster, and the Conftest and Checkov checks that CI runs on
# every pull request. Then the fixed version passes all of them. Prints as it runs and records the run in
# docs/policy-demo.md.
# Nothing is left in the cluster: the bad Deployment is refused, and the others are server-side dry runs that go
# through admission but are not stored, so dev and prod keep exactly what Git declares.
source "$(dirname "$0")/lib.sh"

demo=examples/policy-demo out=docs/policy-demo.md
bad=$demo/bad-deployment.yaml fixed=$demo/fixed-deployment.yaml netpol=$demo/networkpolicy.yaml
export CKV_SKIP_PACKAGE_UPDATE_CHECK=true NO_COLOR=1 ANSI_COLORS_DISABLED=1

cluster_exists || die "no kind cluster named '$CLUSTER' (run make up)"
[[ "$(app_state kyverno-policies)" == "Synced/Healthy" ]] \
  || die "kyverno-policies is '$(app_state kyverno-policies)', expected Synced/Healthy"
# The demo applies to the prod namespace, which exists once prod has been synced.
[[ "$(app_state podinfo-prod)" == "Synced/Healthy" ]] \
  || die "podinfo-prod is '$(app_state podinfo-prod)', expected Synced/Healthy (run make sync-prod)"

md=$(mktemp)
# If Kyverno ever let the bad Deployment in, the demo stops; this removes it again (Git never uses this name).
trap 'rm -f "$md"; kubectl -n prod delete deployment policy-demo --ignore-not-found >/dev/null 2>&1 || true' EXIT
heading() { log "$1"; printf '\n## %s\n\n' "$1" >> "$md"; }
note() { printf '%s\n\n' "$*" >> "$md"; }
# run <refused|accepted> <command line> <text the output must contain>: runs it, shows and records it with its
# output, and stops the demo unless it ended as expected and for the expected reason.
run() {
  local expect=$1 cmd=$2 must_contain=$3 output status=0
  output=$(bash -o pipefail -c "$cmd" 2>&1) || status=$?
  printf '    $ %s\n%s\n\n' "$cmd" "$(sed 's/^/    /' <<< "$output")"
  printf '```text\n$ %s\n%s\n```\n\n' "$cmd" "$output" >> "$md"
  case $expect in
    refused) (( status != 0 )) || die "expected a refusal, but the command succeeded" ;;
    accepted) (( status == 0 )) || die "expected success, got exit code $status" ;;
  esac
  [[ "$output" == *"$must_contain"* ]] || die "expected the output to contain: $must_contain"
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

{
  printf '# Policy demo\n\n'
  printf 'Recorded by `make policy-demo` (scripts/policy-demo.sh) on %s: kind, Kubernetes %s, Argo CD %s, Kyverno %s,\n' \
    "$(date -u '+%Y-%m-%d %H:%M UTC')" "$KUBERNETES_VERSION" "$ARGOCD_VERSION" "$KYVERNO_VERSION"
  printf 'Conftest %s, Checkov %s.\n\n' "$CONFTEST_VERSION" "$CHECKOV_VERSION"
  printf '%s\n' "A Deployment with three mistakes (the image tag latest, no resource limits, a privileged container) is" \
    "stopped three times: Kyverno refuses it in prod, and the Conftest and Checkov checks that CI runs on every pull" \
    "request fail it. The same Deployment with the mistakes fixed passes all three. The demo leaves nothing behind: the bad" \
    "Deployment is refused, and the other cluster steps are server-side dry runs."
  cat "$md"
} > "$out"
log "recorded in $out"
