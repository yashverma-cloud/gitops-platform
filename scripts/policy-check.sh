#!/usr/bin/env bash
# The policy checks CI runs on every pull request; `make policy-check` runs the same ones locally.
#   kyverno    kyverno test on every policy, then the deployed policy sets against the deployed workloads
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

# The manifests Argo CD applies: both workload overlays and the dev and prod policy sets.
render() {
  mkdir -p .cache/rendered
  for env in dev prod; do
    kustomize build "workloads/podinfo/overlays/$env" > ".cache/rendered/$env.yaml"
  done
  kustomize build policies/kyverno > .cache/rendered/policies.yaml
}

check_kyverno() {
  local out not_evaluated evaluated total summary policies
  log "kyverno test: every policy against passing and failing resources"
  out=$(kyverno test policies/kyverno/tests --require-tests --detailed-results --remove-color 2>&1) \
    || { echo "$out"; die "kyverno test failed"; }
  # kyverno test reports a resource the policy never evaluated (REASON Excluded or Skip) as a pass. That would hide a
  # policy that stopped matching what it is meant to check, so every result must have REASON Ok, and the number of
  # such rows must equal the number of tests, so that a change in the table layout cannot make this pass silently.
  not_evaluated=$(awk -F'│' 'NF > 8 && $2 ~ /[0-9]/ && $7 !~ /^ *Ok *$/' <<< "$out")
  [[ -z "$not_evaluated" ]] || { echo "$not_evaluated"; die "kyverno test: results above were not evaluated"; }
  evaluated=$(awk -F'│' 'NF > 8 && $2 ~ /[0-9]/ && $7 ~ /^ *Ok *$/' <<< "$out" | wc -l)
  total=$(sed -nE 's/^Test Summary: ([0-9]+) tests passed and 0 tests failed.*/\1/p' <<< "$out")
  [[ -n "$total" && "$evaluated" -eq "$total" ]] \
    || { echo "$out"; die "kyverno test: $evaluated results with REASON Ok, expected ${total:-one per test}"; }
  echo "    $total tests passed, every one evaluated"

  render
  log "kyverno apply: the deployed policy sets against the deployed dev and prod workloads"
  policies=$(grep -c '^kind: ValidatingPolicy' .cache/rendered/policies.yaml)
  out=$(kyverno apply .cache/rendered/policies.yaml --resource .cache/rendered/dev.yaml \
    --resource .cache/rendered/prod.yaml --remove-color 2>&1) || { echo "$out"; die "a deployed policy rejects a workload"; }
  summary=$(grep -E '^pass: ' <<< "$out")
  # Each policy covers one environment, and each environment has one Deployment: one pass per policy, nothing else.
  [[ "$summary" =~ ^pass:\ ${policies},\ fail:\ 0,\ warn:\ 0,\ error:\ 0,\ skip:\ 0 ]] \
    || { echo "$out"; die "expected one pass per policy ($policies), got: $summary"; }
  echo "    $policies policies, $summary"
}

check_conftest() {
  log "conftest verify: unit tests of the Rego rules"
  conftest verify --policy policies/conftest --no-color
  render
  for env in dev prod; do
    log "conftest: workload rules over the rendered $env manifests"
    conftest test --policy policies/conftest --namespace workloads --no-color ".cache/rendered/$env.yaml"
  done
  log "conftest: prod rules that need every document at once (--combine)"
  conftest test --policy policies/conftest --namespace prod --combine --no-color .cache/rendered/prod.yaml
}

check_checkov() {
  render
  log "checkov: the rendered dev and prod manifests"
  checkov --framework kubernetes -f .cache/rendered/dev.yaml -f .cache/rendered/prod.yaml "${checkov_flags[@]}"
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
