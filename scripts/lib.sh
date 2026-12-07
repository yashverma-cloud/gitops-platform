# Shared setup for the scripts in this folder. Sourced, not run.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
# shellcheck source=../versions.env
source versions.env

export PATH="$ROOT/bin:$PATH"
export KUBECONFIG="${KUBECONFIG:-$ROOT/.kube/config}"
CLUSTER="${CLUSTER:-gitops}"
REVISION="${REVISION:-main}"
# The repo Argo CD reads. If you fork, change it here and the repoURL in bootstrap/ and apps/.
REPO="${REPO:-yashverma-cloud/gitops-platform}"
REPO_URL="git@github.com:${REPO}.git"
# The workload Applications per environment (apps/): dev syncs on its own, prod only through make sync-prod.
DEV_APPS="podinfo-dev whoami-dev"
PROD_APPS="podinfo-prod whoami-prod"

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

cluster_exists() { kind get clusters 2>/dev/null | grep -qx "$CLUSTER"; }

# app_state <application>: prints "<sync>/<health>", for example "Synced/Healthy".
app_state() {
  kubectl -n argocd get application "$1" -o jsonpath='{.status.sync.status}/{.status.health.status}' 2>/dev/null || true
}

# system_namespaces <file>: the system namespaces the policies skip, as written in the list on the line after the
# kubernetes.io/metadata.name key (policies/kyverno/base/kustomization.yaml, apps/kyverno.yaml).
system_namespaces() { grep -A2 'key: kubernetes.io/metadata.name' "$1" | sed -nE 's/^ +values: \[(.*)\]$/\1/p' || true; }

# wait_app <application> <sync>/<health> <timeout seconds> [check]: waits until the application reaches that state.
# check, a function given the application's name, runs on every try; whatever it prints ends the wait as a failure.
wait_app() {
  local app=$1 want=$2 timeout=$3 check=${4:-} start=$SECONDS seen="" now problem
  while :; do
    now=$(app_state "$app")
    [[ "$now" == "$want" ]] && break
    if [[ "$now" != "$seen" ]]; then
      printf '    %-16s %s\n' "$app" "${now:-not created yet}"
      seen=$now
    fi
    if [[ -n "$check" ]]; then
      problem=$("$check" "$app") || true  # a check that cannot run this time (an API hiccup) is no verdict
      [[ -z "$problem" ]] || die "$problem"
    fi
    (( SECONDS - start < timeout )) || die "$app is '${now}' after ${timeout}s, expected $want"
    sleep 3
  done
  printf '    %-16s %s after %ss\n' "$app" "$want" "$((SECONDS - start))"
}
