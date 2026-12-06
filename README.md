# gitops-platform

GitOps on a laptop. A three-node kind cluster runs Argo CD, and one root Application (app of apps) deploys the same
workload to dev and prod from Kustomize overlays. Git is the only way to change either environment: dev follows Git
on its own and reverts anything changed by hand; prod shows drift but changes only when a person syncs it.

Policy guardrails check every change to dev and prod twice. Kyverno, installed by the same app of apps, checks what
reaches the cluster: dev records and warns, prod refuses. CI runs the same rules (Conftest), Checkov and the Kyverno tests on
every pull request, so a violation fails the pull request before anyone reviews it.

| | dev | prod |
|---|---|---|
| Replicas | 1 | 2, one per worker, with a PodDisruptionBudget |
| Sync | automatic, with prune and selfHeal | manual (`make sync-prod` or Sync in the UI) |
| Change made by hand in the cluster | reverted by Argo CD within seconds | shown as OutOfSync, left for a person |
| Resource that breaks a policy | let through, with a warning and a policy report | refused, with the policy's message |
| Kyverno itself down | changes go through (fail open) | refused until it is back, replacement pods included (fail closed) |

## Layout

| Path | What it is |
|---|---|
| `cluster/kind.yaml` | kind cluster: one control plane, two workers |
| `bootstrap/root-app.yaml` | The root Application; `scripts/bootstrap.sh` installs Argo CD and applies it |
| `apps/` | The child Applications the root app creates: Kyverno, its policies, and one app per environment |
| `workloads/podinfo/` | Kustomize base (podinfo with probes, requests and limits, non-root, a NetworkPolicy) and the dev and prod overlays |
| `policies/kyverno/` | Five Kyverno policies (base), the dev (Audit) and prod (Enforce) overlays, and their `kyverno test` cases |
| `policies/conftest/` | The same rules in Rego for CI, a prod rule that needs every manifest at once, and their unit tests |
| `terraform/` | A small EKS module and an example that calls it; validated and linted in CI, never planned or applied |
| `examples/policy-demo/` | The bad and the fixed Deployment used by `make policy-demo` |
| `scripts/` | Tool download, bootstrap, status, manual sync, demos, lint and policy checks |
| `docs/` | [Runbook](docs/runbook.md), [drift demo](docs/drift-demo.md), [policy demo](docs/policy-demo.md), case study notes |
| `versions.env` | Every pinned version, with a sha256 for each binary and manifest download |

## Quick start

Needs Linux or WSL2 on x86_64 with Docker, make, curl, git and python3, and about 3 GB of free memory. No sudo:
pinned tools download into `./bin` and `./.venv`, and the cluster's kubeconfig stays in `./.kube`.

```sh
make deploy-key    # once per clone: a read-only deploy key so Argo CD can read this private repo
make up            # kind cluster, Argo CD, root app; Kyverno, its policies and dev sync on their own
make sync-prod     # prod waits for a person
make status        # applications Synced and Healthy, policies ready, policy reports
make drift-demo    # change dev by hand and watch Argo CD put it back
make policy-demo   # a bad Deployment refused in prod and caught by Conftest and Checkov
make down          # delete the cluster
```

`make help` lists every target. [docs/runbook.md](docs/runbook.md) covers bringing it up from zero, previewing a
branch, rolling back by reverting a commit, working with the policies, tearing down and troubleshooting.

## Policy guardrails

Five rules, each with a message that says how to fix the resource:

| Policy | Refuses (prod) |
|---|---|
| `disallow-latest-tag` | an image tagged `latest`, or with no tag and no digest |
| `require-requests-limits` | a container or init container without CPU and memory requests and limits |
| `disallow-privileged-host-path` | a privileged container, or a `hostPath` volume |
| `require-labels` | pods without non-empty `app.kubernetes.io/name` and `owner` labels |
| `require-run-as-non-root` | a container that may run as root: `runAsNonRoot` not true, or `runAsUser: 0` |

They apply to Pods and to the Deployments, StatefulSets, DaemonSets, Jobs and CronJobs that create them, so a bad
Deployment is refused when it is applied, not later when its pods fail to start. They cover the dev and prod
namespaces, where the workloads run; other namespaces are not checked, and a new environment gets its own overlay. The same rules run in four places:

| Where | When | What |
|---|---|---|
| Kyverno `ValidatingPolicy` (CEL), in the cluster | every create and update; background scans | dev: Audit and Warn. prod: Deny |
| `kyverno test`, in CI | every pull request | each policy against passing and failing resources; then the dev and prod policy sets as deployed against the workloads as deployed |
| Conftest (Rego), in CI | every pull request, on the rendered manifests | the same five rules, plus one the cluster cannot check: a prod Deployment without a PodDisruptionBudget |
| Checkov, in CI | every pull request | its own Kubernetes checks on the rendered manifests, and its AWS checks on `terraform/` |

[docs/policy-demo.md](docs/policy-demo.md) shows one Deployment with three mistakes stopped by all three layers, and
the fixed version passing.

## CI

Three jobs run on every pull request, each with its tools at the versions pinned in `versions.env`:

| Job | Checks | Locally |
|---|---|---|
| validate | yamllint; versions pinned outside `versions.env` match it; kustomize build of the app of apps and the policies; kubeconform (strict) on both overlays | `make lint` |
| policy | `kyverno test`; the deployed policy sets against the deployed workloads; Conftest unit tests and rules; Checkov on the rendered manifests | `make policy-check` |
| terraform | `terraform fmt`, `init` with no backend and no credentials, `validate`, tflint with the AWS ruleset, Checkov | `make policy-check` |

The only third-party action is `actions/checkout`, pinned by commit SHA, and the job token is read-only. No AWS
credentials exist anywhere in this repository or its CI: the Terraform module is never planned or applied.

## Next steps

1. Progressive delivery: an Argo Rollouts canary for podinfo, promoted step by step, with the policies extended to
   Rollouts.
