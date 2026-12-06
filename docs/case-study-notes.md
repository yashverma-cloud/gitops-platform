# Case study notes

Facts for a later write-up: no story yet, only what the problem is, what was built and what was measured. Steps 1
(cluster, Argo CD, app of apps, two environments) and 2 (policy guardrails) of 3; step 3 (canary releases) will add
its own sections.

## Problem

- When people change a cluster by hand, environments drift from what anyone can read, and nobody can say what is
  running or why.
- dev should follow every merged change at once; prod should change only when a person decides.
- Mistakes in manifests should fail before review and before they reach a cluster, not after.
- Rules such as "no latest tags" or "nothing privileged" are only real if something enforces them: reviewers miss
  them, and a rule that only lives in a wiki does not stop a `kubectl apply`.

## What was built (step 1)

- A local kind cluster: one control plane and two workers, Kubernetes 1.37.0 from a node image pinned by digest.
- Argo CD 3.6.4 installed from the upstream manifest. The bootstrap script checks the manifest's sha256 before
  applying it (server-side apply, as upstream documents).
- App of apps: one root Application, applied once by the bootstrap, creates the child Applications from `apps/` in
  Git. Adding an environment is a pull request, not a kubectl command.
- Two environments from one Kustomize base:
  - dev: 1 replica; automated sync with prune and selfHeal; a finalizer so deleting the Application removes the
    workload.
  - prod: 2 replicas, one per worker (topology spread), a PodDisruptionBudget; manual sync; no finalizer, so deleting
    the Application leaves prod running.
- Workload (podinfo 6.17.0, pinned by digest): requests and limits, readiness and liveness probes, non-root user,
  read-only root filesystem, all capabilities dropped, RuntimeDefault seccomp.
- Access to the private repo: a read-only deploy key that can read this one repo. The private key never goes into
  Git; the Argo CD admin password is generated at install and never stored.
- Branch preview: `make up REVISION=<branch>` points the root app and, through a Kustomize patch, every child app at
  an unmerged branch.
- CI on every pull request: yamllint, kustomize build of the app of apps and both overlays, kubeconform in strict
  mode against Kubernetes 1.37.0. The checkout action is pinned by commit SHA and the job token is read-only. A
  manifest with a wrong type or an unknown field fails the check.
- Reproducible tooling: every version and sha256 in one file (`versions.env`); tools download into the repo folder;
  no sudo; the kubeconfig stays in the repo folder.

## Results (measured 5 Dec 2026 on a laptop: WSL2, 8 vCPU, 3.9 GB RAM)

- From nothing to both environments running: `make up` 162 s with the kind node image already downloaded (280 s on
  the very first run), then `make sync-prod` 16 s to Synced and Healthy. `make down` 8 s, leaving no cluster and no
  containers behind.
- Drift in dev (scaled from 1 to 3 replicas by hand): OutOfSync within 1 s, back to 1 replica and Synced 3 s after
  the change, through an automated selfHeal sync. Same result in two separate runs.
- Drift in prod (scaled from 2 to 3 by hand): OutOfSync within 5 s, with Argo CD naming `Deployment/podinfo` as the
  resource that differs; still 3 replicas after 43 s of watching; `make sync-prod` restored 2 (sync done in 3 s).
- Resource use: about 1.9 GiB of memory for the three nodes with Argo CD and three podinfo pods (`docker stats`:
  control plane 991 MiB, workers 721 MiB and 224 MiB).
- CI catches bad manifests before review: a Deployment with a string replica count and an unknown field fails
  kubeconform (exit 1). On the first pull request every check passed in 9 s of job time, tool downloads included.

## What was built (step 2: policy guardrails)

- Kyverno 1.20.0 (Helm chart 3.10.0), installed by the app of apps like any other child app, pinned. Server-side
  apply and server-side diff, as Kyverno advises for Argo CD. Only the admission and reports controllers run (the
  background and cleanup controllers serve policy types not used here). Kyverno's webhooks never see `kube-system`
  or `argocd`, so Kyverno being down can never stop Argo CD.
- Five policies as Kyverno `ValidatingPolicy` resources (CEL): no `latest` or untagged images; CPU and memory
  requests and limits; no privileged containers or `hostPath` volumes; non-empty `app.kubernetes.io/name` and
  `owner` labels; no root containers (`runAsNonRoot`, no `runAsUser: 0`). Each failure message names the container
  or volume and says how to fix it. They cover Pods and the Deployments, StatefulSets, DaemonSets, Jobs and CronJobs
  that create them, in the dev and prod namespaces; the image, privileged and root checks also cover `kubectl
  debug` containers.
- One Kustomize base and two overlays, each a single JSON patch: dev runs Audit and Warn (let through, warned,
  recorded in a policy report) and fails open if Kyverno is down; prod runs Deny and fails closed. Both sets are
  deployed by one auto-synced app with selfHeal, which retries until Kyverno's CRDs exist on a new cluster.
- `kyverno test`: 26 results, a passing and failing set per policy, including init containers, CronJobs, a registry
  port that is not a tag, and owner labels on a Deployment or CronJob but not on the pods it creates. A second check runs the ten
  policies as deployed against the workloads as deployed: exactly one pass per policy.
- Conftest (OPA 1.21, Rego v1): the same five rules for CI, with 21 unit tests, plus one rule the cluster cannot
  check: every prod Deployment needs a PodDisruptionBudget whose selector matches its pods. Admission sees one object
  at a time; Conftest sees the whole rendered overlay at once.
- Checkov 3.4.14 on the rendered manifests and on `terraform/`.
- `terraform/`: a small EKS module (Secrets and logs encrypted with a rotated customer-managed key, every control plane
  log type kept a year, a private API endpoint by default, access entries with no admin for the cluster creator, IMDSv2
  with a hop limit of 1, encrypted node volumes, an Amazon Linux 2023 managed node group) and an example root with
  an S3 backend and a committed provider lock file. Checked with `terraform fmt`, `init` with no backend and no
  credentials, `validate`, tflint with the AWS ruleset, and Checkov. Never planned or applied; no AWS credentials
  exist in the repo or in CI.
- CI: three parallel jobs (validate, policy, terraform), each running the same script as `make lint` or `make
  policy-check`. Versions that must live outside `versions.env` (the chart, the AWS provider, the tflint ruleset) are
  checked against it.
- The policies changed the workload: podinfo gained an `owner` label, stopped mounting a service account token it
  never used, moved from UID 100 to 10001, and got a NetworkPolicy that admits only its HTTP port.
- `make policy-demo`: one Deployment with three mistakes against all three layers, then the fixed version.

## Results (step 2, measured 5 and 6 Dec 2026 on the same laptop)

- CI on every pull request: the three jobs ran in parallel in 9 s, 43 s and 57 s, tool downloads included, so about
  one minute from push to result. `make policy-check` locally, with the tools already downloaded: 22 s on an idle
  laptop, about 70 s with the cluster running.
- Checkov on the workload before the fixes: 174 passed, 6 failed (three checks in each environment: service account
  token, UID below 10000, no NetworkPolicy). After: 180 passed, 0 failed, 0 skipped.
- Checkov on `terraform/`: 75 passed, 0 failed, 3 skipped with a written reason (see below).
- From an empty cluster, three runs: `make up` 365 to 385 s with the kind node image already downloaded (162 s
  before Kyverno). The root app was Synced 22 to 26 s after it was applied, Kyverno Healthy 145 to 161 s after that,
  and all ten policies ready at the same moment. `make sync-prod` 25 to 31 s to Synced and Healthy: prod's very
  first sync already went through the Deny policies. Every policy report in dev and prod: 5 pass, 0 fail.
  `make down` 6 to 15 s, nothing left behind.
- Policy demo (docs/policy-demo.md): prod refused the bad Deployment in one response that named all three policies
  and the fix for each; dev let the same Deployment through (dry run) with the three messages as warnings;
  Conftest failed 3 of its 9 rules, and Checkov 6 of 89 checks (the three mistakes, plus its own digest and
  privilege-escalation checks). The fixed version passed all three layers, and nothing was left in the cluster.
- A prod policy deleted by hand (`require-labels-prod`) was recreated by an automated selfHeal sync within a
  second, and Kyverno reported it ready again 2.3 s after the delete. The drift demo from step 1 still put dev
  back to 1 replica in 3 s.
- Resource use: about 2.2 GiB for the three nodes with Argo CD, Kyverno (admission and reports controllers) and
  both environments (`docker stats`: control plane 1.26 GiB, workers 616 MiB and 333 MiB), up from 1.9 GiB
  before Kyverno.

## Found along the way

- A sync requested by setting the Application's `.operation` field uses only the sync options it carries; it does not
  read the app's own. The first manual prod sync failed with `namespaces "prod" not found` although the app sets
  `CreateNamespace=true`. The sync script now copies the app's options, which is what the UI and CLI do through the
  API.
- Kyverno 1.20 (November 2026) blocks creating its legacy `kyverno.io/v1` ClusterPolicy and no longer enforces it;
  its CLI refuses legacy policies in `kyverno test`. The policies are written as `ValidatingPolicy`
  (`policies.kyverno.io/v1`, CEL), the type that replaced it.
- `kyverno test` reports a resource that a policy never evaluated (reason "Excluded") as a passing test. A first
  version of three policies matched `pods/ephemeralcontainers`, which switches off Kyverno's automatic coverage of
  controllers: every Deployment in their tests was excluded, and all 25 tests still passed. The policies now name the
  controllers they match, and the check script fails on any result whose reason is not "Ok".
- Those three policies then came up "not ready" in the cluster, and Argo CD showed them Degraded: Kyverno's reports
  controller could not read the `pods/ephemeralcontainers` subresource. The chart's
  `reportsController.rbac.clusterRole.extraResources` grants it. Kyverno does not re-check a policy after an RBAC
  change, so the fix was verified on a new cluster.
- tflint `--recursive` looks for a relative `--config` in each module folder, so the AWS ruleset silently did not run
  on the module. Planting an invalid instance type showed it; the config path is now absolute.
- Checkov's IAM checks (CKV_AWS_109, CKV_AWS_111, CKV_AWS_356) read a KMS key policy as an identity policy and fail
  on `Resource: "*"`, which in a key policy means the key itself. They are skipped inline with that reason.
- Argo CD runs the Kyverno chart's pre-install check for legacy policies as a PreSync hook on every sync of the
  Kyverno app: a Job of 32 s on the first run, 21 s of it pulling its image.
- After the Kyverno app was added, the root app kept turning OutOfSync for a few seconds and syncing itself back. Since
  Argo CD 3.3, the controller adds its own finalizers to a child app whose chart has delete hooks, so that the hooks
  run before the app is deleted. They are not in Git, so root removed them on every sync and the controller added them
  again. The fix, from the Argo CD maintainers (argoproj/argo-cd#27533): root ignores those finalizers only, with
  `RespectIgnoreDifferences=true` so its syncs keep them. Root then stayed Synced for three minutes, a prod sync
  included.
- A reviewer found that four checks of the form `command && echo ok` could not fail the scripts: with `set -e`, a
  failure on the left of `&&` does not stop the script. A formatting error, a tflint finding, a yamllint error or a
  broken policy build would have passed CI. Each now runs on its own line, and each was shown to fail on a planted
  error.
