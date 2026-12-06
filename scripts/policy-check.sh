#!/usr/bin/env bash
# The policy checks CI runs on every pull request; `make policy-check` runs the same ones locally.
#   kyverno    kyverno test on every policy; the deployed policy sets against one bad Deployment in six namespaces
#              (which namespaces each set covers); then each deployed set against the deployed workloads
#   conftest   the Rego unit tests, then the rules over the rendered dev and prod manifests
#   checkov    Checkov over the rendered dev and prod manifests
#   terraform  fmt, then init (no backend, no credentials), validate, tflint and Checkov over terraform/
# Nothing here talks to a cluster or a cloud account. Usage: scripts/policy-check.sh [check...]   (default: all)
source "$(dirname "$0")/lib.sh"
# Each check runs on its own line: with set -e, a failure on the left of `cmd && echo ok` does not stop the script.

checks=("$@")
(( ${#checks[@]} )) || checks=(kyverno conftest checkov terraform)

# Offline: no update checks, and Checkov downloads no guidelines or custom policies.
export CKV_SKIP_PACKAGE_UPDATE_CHECK=true CHECKPOINT_DISABLE=1 TF_IN_AUTOMATION=1
checkov_flags=(--compact --quiet --skip-download)
rendered=.cache/rendered
workload_kinds='^kind: (Pod|Deployment|StatefulSet|DaemonSet|Job|CronJob|Rollout)$'

# What Argo CD applies: every app's dev and prod overlay, one file per environment; the policy sets, together and one
# file per environment; and the namespaces' labels, for the Kyverno CLI, which cannot read them from the manifests.
render() {
  local env overlay
  mkdir -p "$rendered"
  for env in dev prod; do
    : > "$rendered/$env.yaml"
    for overlay in workloads/*/overlays/"$env"; do
      { echo "---"; kustomize build "$overlay"; } >> "$rendered/$env.yaml"
    done
    kustomize build "policies/kyverno/overlays/$env" > "$rendered/policies-$env.yaml"
  done
  kustomize build policies/kyverno > "$rendered/policies.yaml"
  .venv/bin/python scripts/namespace-values.py "$rendered/dev.yaml" "$rendered/prod.yaml" > "$rendered/namespaces.yaml"
}

# kyverno_test <folder>: runs kyverno test, and fails unless every result the tests declare as pass or fail was
# really evaluated (REASON Ok) and every one declared as skip was really skipped (REASON Excluded). kyverno test
# reports a resource the policy never evaluated as a pass; without this, a policy that stopped matching what it is
# meant to check would still pass. Comparing the counts with the declarations also stops a change in the table
# layout from making this pass silently.
kyverno_test() {
  local folder=$1 out ok excluded other declared_skip declared_evaluated
  out=$(kyverno test "$folder" --require-tests --detailed-results --remove-color 2>&1) \
    || { echo "$out"; die "kyverno test failed: $folder"; }
  # Evaluated: reason Ok. Skipped: outside the policy's namespaces (reason Excluded), or left out by one of its match
  # conditions (reason Ok, message "skip").
  ok=$(awk -F'│' 'NF > 8 && $2 ~ /^ *[0-9]+ *$/ && $7 ~ /^ *Ok *$/ && $8 !~ /^ *skip *$/' <<< "$out" | wc -l)
  excluded=$(awk -F'│' 'NF > 8 && $2 ~ /^ *[0-9]+ *$/ &&
    ($7 ~ /^ *Excluded *$/ || ($7 ~ /^ *Ok *$/ && $8 ~ /^ *skip *$/))' <<< "$out" | wc -l)
  other=$(awk -F'│' 'NF > 8 && $2 ~ /^ *[0-9]+ *$/ && $7 !~ /^ *(Ok|Excluded) *$/' <<< "$out")
  [[ -z "$other" ]] || { echo "$other"; die "kyverno test: unexpected results above"; }
  # Each results entry lists its resources on one line, followed by its result.
  read -r declared_evaluated declared_skip < <(find "$folder" -name kyverno-test.yaml -exec awk '
    /^ +resources: \[/ { line = $0; sub(/.*\[/, "", line); sub(/\].*/, "", line); n = split(line, names, ",") }
    /^ +result: skip *$/ { skip += n; next }
    /^ +result: / { evaluated += n }
    END { print evaluated + 0, skip + 0 }' {} + | awk '{ e += $1; s += $2 } END { print e + 0, s + 0 }')
  [[ "$ok" -eq "$declared_evaluated" && "$excluded" -eq "$declared_skip" ]] || { echo "$out"; die \
    "kyverno test $folder: $ok evaluated and $excluded skipped, the tests declare $declared_evaluated and $declared_skip"; }
  echo "    $(grep -E '^Test Summary' <<< "$out"): $ok evaluated, $excluded skipped, as declared"
}

check_kyverno() {
  local env out summary policies workloads expected
  log "kyverno test: every policy against passing and failing resources, Deployments and Rollouts"
  kyverno_test policies/kyverno/tests

  render
  log "kyverno test: the deployed policy sets against one bad Deployment in six namespaces"
  rm -rf .cache/scope-test
  cp -r policies/kyverno/scope-test .cache/scope-test
  cp "$rendered/policies.yaml" .cache/scope-test/policies.yaml
  kyverno_test .cache/scope-test

  # Each set gets both environments' manifests: one that also matched the other environment's workloads would show
  # more results than its own.
  for env in dev prod; do
    log "kyverno apply: the deployed $env policy set against the deployed dev and prod workloads"
    policies=$(grep -c '^kind: ValidatingPolicy' "$rendered/policies-$env.yaml")
    workloads=$(grep -cE "$workload_kinds" "$rendered/$env.yaml")
    expected=$((policies * workloads))
    out=$(kyverno apply "$rendered/policies-$env.yaml" --resource "$rendered/dev.yaml" --resource "$rendered/prod.yaml" \
      --values-file "$rendered/namespaces.yaml" --remove-color 2>&1) || { echo "$out"; die "a deployed policy rejects a workload"; }
    summary=$(grep -E '^pass: ' <<< "$out")
    [[ "$summary" =~ ^pass:\ ${expected},\ fail:\ 0,\ warn:\ 0,\ error:\ 0,\ skip:\ 0 ]] \
      || { echo "$out"; die "expected one pass per $env policy and $env workload ($expected), got: $summary"; }
    echo "    $policies policies x $workloads workloads: $summary"
  done
}

check_conftest() {
  local env
  log "conftest verify: unit tests of the Rego rules"
  conftest verify --policy policies/conftest --no-color
  render
  for env in dev prod; do
    log "conftest: workload rules over the rendered $env manifests"
    conftest test --policy policies/conftest --namespace workloads --no-color "$rendered/$env.yaml"
  done
  log "conftest: prod rules that need every document at once (--combine)"
  conftest test --policy policies/conftest --namespace prod --combine --no-color "$rendered/prod.yaml"
}

# as_deployments <file>: Checkov has no Argo Rollouts support. It skips kind Rollout, containers and all, so a
# privileged Rollout would pass it. A Rollout's pod template is a Deployment's, so Checkov is given each Rollout as a
# Deployment of the same name: every container check then applies (make policy-demo shows the difference).
as_deployments() { sed -E 's/^kind: Rollout$/kind: Deployment/' "$1"; }

check_checkov() {
  local env
  render
  for env in dev prod; do
    as_deployments "$rendered/$env.yaml" > "$rendered/$env-checkov.yaml"
  done
  log "checkov: the rendered dev and prod manifests, Rollouts as Deployments"
  checkov --framework kubernetes -f "$rendered/dev-checkov.yaml" -f "$rendered/prod-checkov.yaml" "${checkov_flags[@]}"
}

check_terraform() {
  # No AWS credentials reach Terraform or tflint, and nothing is planned or applied: init skips the backend, and
  # validate and tflint only read the code.
  local -a no_aws=(env -u AWS_PROFILE -u AWS_ACCESS_KEY_ID -u AWS_SECRET_ACCESS_KEY -u AWS_SESSION_TOKEN
    AWS_CONFIG_FILE=/dev/null AWS_SHARED_CREDENTIALS_FILE=/dev/null AWS_EC2_METADATA_DISABLED=true)
  local dir
  export TF_PLUGIN_CACHE_DIR="$ROOT/.cache/terraform-plugins" TFLINT_PLUGIN_DIR="$ROOT/.cache/tflint-plugins"
  mkdir -p "$TF_PLUGIN_CACHE_DIR" "$TFLINT_PLUGIN_DIR"

  log "terraform fmt"
  terraform fmt -check -recursive -diff terraform
  echo "    ok"
  for dir in terraform/examples/*/; do
    dir=${dir%/}
    log "terraform init (no backend, no credentials) and validate: $dir"
    "${no_aws[@]}" terraform -chdir="$dir" init -backend=false -input=false -lockfile=readonly -no-color >/dev/null
    "${no_aws[@]}" terraform -chdir="$dir" validate -no-color
  done

  log "tflint: Terraform language rules and the AWS ruleset, module and example"
  # --config must be absolute: with --recursive a relative one is looked up in each folder, and the AWS ruleset
  # would silently not run in the module.
  (
    cd terraform
    tflint --init >/dev/null
    "${no_aws[@]}" tflint --recursive --config "$ROOT/terraform/.tflint.hcl" --format compact
  )
  echo "    ok"

  log "checkov: terraform/"
  checkov --framework terraform -d terraform "${checkov_flags[@]}"
}

for check in "${checks[@]}"; do
  case $check in
    kyverno|conftest|checkov|terraform) "check_$check" ;;
    *) die "unknown check: $check" ;;
  esac
done
log "policy checks passed: ${checks[*]}"
