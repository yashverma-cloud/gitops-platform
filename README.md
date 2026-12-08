# gitops-platform

GitOps on a laptop. A three-node kind cluster runs Argo CD, and one root Application (app of apps) deploys two
teams' apps to dev and prod from Kustomize overlays. Git is the only way to change either environment: dev follows
Git on its own and reverts anything changed by hand; prod shows drift but changes only when a person syncs it.

Policy guardrails check every change twice. Kyverno, installed by the same app of apps, checks what reaches the
cluster in every namespace that is not a system one: dev namespaces record and warn, all others refuse. CI runs the
same rules (Conftest), Checkov and the Kyverno tests on every pull request, so a violation fails the pull request
before anyone reviews it.

Releases to prod are canaries. Argo Rollouts moves podinfo to a new version a few pods at a time, and between steps
an automatic check of the new version's page promotes a good release or aborts a bad one. No one approves a step.

| | dev | prod |
|---|---|---|
| podinfo | a Deployment, 1 replica | an Argo Rollouts canary, 5 replicas over both workers, with a PodDisruptionBudget |
| whoami, a second team's app | 1 replica in namespace `whoami-dev` | 2 replicas in `whoami-prod`, with a PodDisruptionBudget |
| Sync | automatic, with prune and selfHeal | manual (`make sync-prod` or Sync in the UI) |
| A new podinfo release | replaces the pod at once | 20 percent, check, 50 percent, check, 100 percent; a failed check aborts it |
| Change made by hand in the cluster | reverted by Argo CD within seconds | shown as OutOfSync, left for a person |
| Resource that breaks a policy | let through, with a warning and a policy report | refused, with the policy's message |
| Kyverno itself down | changes go through (fail open) | refused until it is back, replacement pods included (fail closed) |

[docs/architecture.md](docs/architecture.md) has the diagrams: what runs where, a change from pull request to prod,
and which rules apply to a namespace.

## Layout

| Path | What it is |
|---|---|
| `cluster/kind.yaml` | kind cluster: one control plane, two workers |
| `bootstrap/` | The root Application, and the Argo CD setting that makes it create the apps in order; `scripts/bootstrap.sh` installs Argo CD and applies both |
| `apps/` | The child Applications the root app creates: Kyverno, its policies, Argo Rollouts, and one app per team and environment |
| `workloads/podinfo/` | Kustomize base (podinfo with probes, requests and limits, non-root, a NetworkPolicy); the dev overlay, and the prod overlay that makes it a Rollout with its canary Services, AnalysisTemplate and PodDisruptionBudget |
| `workloads/whoami/` | A second team's app, each environment in its own namespace |
| `policies/kyverno/` | Five Kyverno policies (base: every namespace but the system ones), the dev (Audit) and prod (Enforce) overlays picked by a namespace label, their `kyverno test` cases and a namespace scope test |
| `policies/conftest/` | The same rules in Rego for CI, a prod rule that needs every manifest at once, and their unit tests |
| `terraform/` | A small EKS module and an example that calls it; validated and linted in CI, never planned or applied |
| `examples/` | The bad and fixed resources used by `make policy-demo`, and the client used by `make canary-demo` |
| `scripts/` | Tool download, bootstrap, status, manual sync, demos, lint and policy checks |
| `docs/` | [Runbook](docs/runbook.md), [architecture](docs/architecture.md), the [drift](docs/drift-demo.md), [policy](docs/policy-demo.md), [canary](docs/canary-demo.md) and [revert](docs/revert-demo.md) demos, [case study notes](docs/case-study-notes.md), [publish checklist](docs/publish-checklist.md) |
| `versions.env` | Every pinned version, with a sha256 for each binary and manifest download |

## Quick start

Needs Linux or WSL2 on x86_64 with Docker, make, curl, git and python3, and about 3 GB of free memory (the whole
stack used about 2.6 GiB). No sudo: pinned tools download into `./bin` and `./.venv`, and the cluster's kubeconfig
stays in `./.kube`.

```sh
make up            # kind cluster, Argo CD, root app; then Kyverno and Argo Rollouts, the policies and dev, in order
make sync-prod     # prod waits for a person
make status        # applications Synced and Healthy, policies ready, each namespace's workloads and policy reports
make drift-demo    # change dev by hand and watch Argo CD put it back
make policy-demo   # bad Deployment and Rollout refused in prod and any new namespace; Conftest and Checkov too
make canary-demo   # a good release promoted and a bad one aborted, on their own
make down          # delete the cluster
```

Argo CD reads this repo over anonymous HTTPS: no key or token. To run your own changes, fork it and set `REPO_URL`
in `versions.env` to your fork; `make up` points every app at it.

`make help` lists every target. [docs/runbook.md](docs/runbook.md) covers bringing it up from zero, previewing a
branch, releasing to prod, rolling back by reverting a commit, working with the policies, tearing down and
troubleshooting.

## Canary releases

prod runs podinfo as an Argo Rollouts `Rollout`: the base Deployment with its kind changed by a patch, so dev and
prod run the same pod template. A release goes through four steps:

| Step | Pods (new + old) | What happens |
|---|---|---|
| set weight 20 | 1 + 4 | the podinfo Service spreads requests over every pod, so about one request in five reaches the new version |
| analysis | 1 + 4 | `podinfo-page` loads the page from the new pods six times, five seconds apart; three errors in a row abort the release |
| set weight 50 | 3 + 3 | Argo Rollouts rounds both counts up, so a sixth pod runs for the step |
| analysis | 3 + 3 | the same check |
| promoted | 5 + 0 | the new version is the stable one |

The weights are shares of pods, not of requests: no ingress controller or service mesh is needed. Argo Rollouts
points two extra Services at one version each, `podinfo-canary` and `podinfo-stable`, and the analysis checks the new
version through `podinfo-canary`. It loads the page users load, not `/healthz`: a pod that fails its probes never
gets traffic anyway, and the release worth catching is one that passes its probes and still fails users.

When the check fails, Argo Rollouts aborts on its own: the new version goes back to zero pods and the previous one
gets all five. Argo CD then shows prod Synced and Degraded, because Git still asks for the release that was refused,
and `make sync-prod` stops at once with the reason. The fix goes through Git: a `git revert` of the commit, merged
and synced, which applies at once because it matches the version still running.

dev stays a plain Deployment. It runs one replica, and a canary of one pod is all or nothing; dev is where a change
is meant to be tried, minutes after the merge.

| Demo | Result |
|---|---|
| [canary-demo.md](docs/canary-demo.md): a good release, a bad one, then back to Git | the good one promoted 81 s after the change, with two checks passed; the bad one aborted 31 s after the change, its pod gone at 35 s, the previous version serving throughout. A client loading the page over and over saw no errors on the good releases and 8 errors in 46 requests on the bad one, all from its one pod. |
| [revert-demo.md](docs/revert-demo.md): a bad commit, then its revert | `make sync-prod` to the bad commit stopped after 44 s with the abort; the revert synced both prod apps in 15 s, with no canary steps and no pod replaced |

## Policy guardrails

Five rules, each with a message that says how to fix the resource:

| Policy | Refuses (prod) |
|---|---|
| `disallow-latest-tag` | an image tagged `latest`, or with no tag and no digest |
| `require-requests-limits` | a container or init container without CPU and memory requests and limits |
| `disallow-privileged-host-path` | a privileged container, or a `hostPath` volume |
| `require-labels` | pods without non-empty `app.kubernetes.io/name` and `owner` labels |
| `require-run-as-non-root` | a container that may run as root: `runAsNonRoot` not true, or `runAsUser: 0` |

They apply to Pods and to the Deployments, StatefulSets, DaemonSets, Jobs, CronJobs and Argo Rollouts that create
them, so a bad workload is refused when it is applied, not later when its pods fail to start. A Rollout that points
at a Deployment (`workloadRef`) has no pod template of its own, so it passes; the Deployment it points at is checked.

They cover every namespace except a fixed list of system ones: `kube-system`, `kube-public`, `kube-node-lease`,
`argocd`, `kyverno`, `argo-rollouts` and `local-path-storage`. A namespace's `gitops-platform/env` label picks the
rules: `dev` gets Audit and Warn; any other value, or no label, gets Deny, so forgetting the label cannot switch
prod's rules off. A new team's namespace is covered the moment it exists, with no policy edit: whoami's namespaces
are covered that way, and the policy demo shows it for a namespace created by hand. On this one cluster, dev and
prod are namespaces standing in for two clusters; [docs/architecture.md](docs/architecture.md) shows how the same
repo maps to one cluster per environment.

The same rules run in four places:

| Where | When | What |
|---|---|---|
| Kyverno `ValidatingPolicy` (CEL), in the cluster | every create and update; background scans | dev namespaces: Audit and Warn. Every other non-system namespace: Deny |
| `kyverno test`, in CI | every pull request | each policy against passing and failing Deployments and Rollouts; which namespaces each set covers; then the dev and prod policy sets as deployed against the workloads as deployed |
| Conftest (Rego), in CI | every pull request, on the rendered manifests | the same five rules, plus one the cluster cannot check: a prod Deployment or Rollout without a PodDisruptionBudget |
| Checkov, in CI | every pull request | its own Kubernetes checks on the rendered manifests (Rollouts as Deployments: Checkov does not know Rollouts), and its AWS checks on `terraform/` |

[docs/policy-demo.md](docs/policy-demo.md) shows one Deployment with three mistakes stopped by all three layers, the
same for a Rollout, the fixed versions passing, and the bad Deployment refused or warned in other teams' namespaces.

## CI

Four jobs run on every pull request, each with its tools at the versions pinned in `versions.env`:

| Job | Checks | Locally |
|---|---|---|
| validate | yamllint; versions pinned outside `versions.env` match it; every app that reads this repo carries the label that points it at `REPO_URL`; the policies and Kyverno's webhooks skip the same system namespaces; kustomize build of the app of apps and the policies; kubeconform (strict, with schemas made from the pinned Argo Rollouts CRDs) on every overlay | `make lint` |
| secrets | gitleaks over every commit (full-history checkout) and the working tree; fails on any key or token | `make secret-scan` |
| policy | `kyverno test` and the namespace scope test; the deployed policy sets against the deployed workloads; Conftest unit tests and rules; Checkov on the rendered manifests | `make policy-check` |
| terraform | `terraform fmt`, `init` with no backend and no credentials, `validate`, tflint with the AWS ruleset, Checkov | `make policy-check` |

The only third-party action is `actions/checkout`, pinned by commit SHA, and the job token is read-only. No AWS
credentials exist anywhere in this repository or its CI: the Terraform module is never planned or applied.

## Limits

What a production setup would do differently:

- One cluster: dev and prod are namespaces told apart by a label. A real setup runs a cluster per environment, each
  with its own Argo CD applying one overlay of this repo.
- The canary weighs pods, not requests: 20 percent means one pod of five, and while a bad pod exists about one
  request in five fails. Finer steps (1 percent) need traffic routing through an ingress controller or a mesh.
- The analysis checks one page's status code. A real one reads error rates and latency from metrics (Prometheus or
  the cloud provider's) over more requests.
- prod syncs by hand, and Argo CD polls Git every two to three minutes: no webhook can reach a laptop, and there are
  no notifications.
- On one cluster, the env label is part of the trust boundary: whoever may label a namespace `dev` moves it to the
  rules that only warn. A real setup limits who may set it, with RBAC or a policy that guards the label; with one
  cluster per environment, the label no longer decides.
- Nothing checks the system namespaces: only cluster admins should be able to create anything there (RBAC).
- Kyverno runs one admission replica, and Argo Rollouts one controller.
- Argo Rollouts 1.10 is tested upstream on Kubernetes 1.32 to 1.34. Here it runs on 1.37, where every demo passed;
  read its release notes before upgrading either.

## License

[MIT](LICENSE).
