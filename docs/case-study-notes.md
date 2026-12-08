# Case study notes

Facts for a later write-up: no story yet, only what the problem is, what was built, what was measured and where it
stops. Three steps: 1, the cluster, Argo CD, the app of apps and two environments; 2, policy guardrails; 3, canary
releases with automatic analysis, and the policies widened to every namespace.

## Problem

- When people change a cluster by hand, environments drift from what anyone can read, and nobody can say what is
  running or why.
- dev should follow every merged change at once; prod should change only when a person decides.
- Mistakes in manifests should fail before review and before they reach a cluster, not after.
- Rules such as "no latest tags" or "nothing privileged" are only real if something enforces them: reviewers miss
  them, and a rule that only lives in a wiki does not stop a `kubectl apply`.
- Some bad releases pass every check: valid manifests, healthy pods, and still a page that fails. Released to every
  pod at once, they reach every user before anyone notices. Only the running release can show it, so the release has
  to be gradual, and stopping it has to be automatic.
- Rules pinned to the namespaces that exist today miss the next team's namespace. Real clusters have many namespaces
  per environment, and usually one cluster per environment.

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
- Access to the repo: Argo CD reads it over anonymous HTTPS, so no repository credential exists (it used a read-only
  deploy key while the repo was private). The URL is one line, `REPO_URL` in `versions.env`, so a fork changes only
  that. The Argo CD admin password is generated at install and never stored.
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
  port that is not a tag, and owner labels on a Deployment or CronJob but not on the pods it creates. A second check
  runs the ten policies as deployed against the workloads as deployed: exactly one pass per policy.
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

## What was built (step 3: canary releases and wider policy scope)

- Argo Rollouts 1.10.2 (Helm chart 2.43.12), installed by the app of apps like Kyverno, pinned: the controller only,
  one replica, no dashboard. Its namespace is one of the system namespaces that no policy and no Kyverno webhook
  checks.
- prod's podinfo is a Rollout: the same base Deployment, its kind changed by a JSON patch, so dev and prod run the
  same pod template. 5 replicas spread 3 and 2 over the workers, the PodDisruptionBudget kept (at most 1 unavailable).
  Steps: 20 percent (1 pod), analysis, 50 percent (3 new and 3 old: both counts round up), analysis, 100 percent.
  Replica-weighted: the weight is a share of pods behind the one podinfo Service, so no ingress controller or mesh.
  `maxSurge` 1 and `maxUnavailable` 0; a release whose pods never become ready is aborted after 120 s without progress.
- The analysis (`AnalysisTemplate`, web provider, no Prometheus) loads podinfo's page with a browser User-Agent
  through `podinfo-canary`, a Service Argo Rollouts points at the new version only: six requests, five seconds apart,
  after five seconds; a non-2xx answer or none within 5 s is an error, and three in a row abort the release. It
  checks the page, not `/healthz`: a pod that fails its probes never gets traffic, so the probes already cover that.
- dev stays a plain Deployment: one replica makes a canary all or nothing, and dev is where a change is tried.
- `make sync-prod` stops as soon as a release is aborted and says what to do (revert), instead of waiting out its
  timeout.
- The guardrails cover Rollouts. The five Kyverno policies match `argoproj.io` Rollouts (their CEL reads
  `spec.template` as for a Deployment), and Kyverno's reports controller may read them. Conftest checks kind Rollout
  like a Deployment, and its prod rule needs a PodDisruptionBudget for a Rollout too. A Rollout that points at a
  Deployment (`workloadRef`) has no pod template of its own: it passes, and the Deployment it points at is checked as
  a Deployment. Checkov does not know Rollouts, so CI hands them to it as Deployments. kubeconform validates Rollouts
  and AnalysisTemplates against schemas made from the pinned Argo Rollouts CRDs (sha256-checked) and made strict, so a
  misspelled field fails.
- Policy scope: every namespace except seven system ones (`kube-system`, `kube-public`, `kube-node-lease`, `argocd`,
  `kyverno`, `argo-rollouts`, `local-path-storage`). The overlays choose the set by the namespace's
  `gitops-platform/env` label: `dev` gets Audit and Warn, failing open; any other value, or none, gets Deny, failing
  closed, so a forgotten label cannot switch prod's rules off. Kyverno's own webhooks skip the same system list, set
  in its Helm values; `make lint` fails if the two lists differ.
- A second team's app, whoami (traefik/whoami 1.12.0, pinned by digest, owner `web-team`), in its own namespace per
  environment: `whoami-dev` (1 replica) and `whoami-prod` (2 replicas, a PodDisruptionBudget), each its own Argo CD
  app. No policy file names it.
- Tests: each policy's `kyverno test` gained a good, a bad and a `workloadRef` Rollout (41 results). A scope test runs
  the ten deployed policies against a bad Deployment in six namespaces (both dev ones, both prod ones, a new
  unlabelled one, `kube-system`): 60 results, each declared, 25 of them evaluated and 35 skipped. The deployed sets
  run against the deployed workloads with each namespace's labels: exactly 10 passes per set. Conftest: 28 unit tests.
- Demos: `make canary-demo` (a good release, a bad one, then prod back to Git, with a client loading the page over
  and over) and, once by hand, a bad commit followed by its `git revert` (docs/revert-demo.md). `make policy-demo`
  gained a bad and a fixed Rollout and the namespace cases.
- docs/architecture.md: four Mermaid diagrams (what runs where, pull request to prod, which rules apply to a
  namespace, the same repo on one cluster per environment), each with a few lines on what to look at.

## Results (step 3, measured 6 Dec 2026 on the same laptop)

- From an empty cluster, at the pull request's head: `make up` 343 s with the kind node image already downloaded, the
  apps created a wave at a time: Kyverno and Argo Rollouts first (Kyverno Healthy 171 s after the root app was
  applied), then the policies (ready 8 s later), then both dev apps (25 s). Earlier runs from empty, before the
  ordered start: 420, 432 and 465 s. `make sync-prod` 48 s for both prod apps; on a first sync the Rollout skips its
  steps, as there is no previous version to protect. `make status`: all 8 apps Synced and Healthy, 10 policies ready,
  every policy report 5 pass, 0 fail, the Rollout's own report included. `make down` 12 s.
- Canary demo (docs/canary-demo.md): the good release was promoted 81 s after the change, both analyses passing; a
  client loading the page over and over (1.3 requests a second) got 110 answers, all 200. The bad release (pods Ready,
  `/readyz` 200, page 500) was aborted 31 s after the change, after three errors in a row, and its one pod was gone at
  35 s; the client got 8 errors in 46 requests, all from that pod, and the previous version kept the other four pods
  throughout. Syncing prod back to Git ran a third canary: promoted in 95 s, no errors. Five earlier runs: 80 to 101 s
  to promote, 28 to 36 s to abort.
- Every analysis request of the good release reached a pod of the new version (12 of 12), checked by the demo.
- Revert demo (docs/revert-demo.md): `make sync-prod` to a bad commit stopped 44 s after it started, with the abort
  reason; the revert then synced both prod apps in 15 s, with no canary steps and no pod replaced, because its pod
  template was the one the stable pods already ran.
- Policy demo: a Rollout with the three mistakes was refused in prod with the same messages as the Deployment;
  Conftest failed it 3 of 9. Checkov passed it with no output and exit code 0, since it skips Rollouts; given as a
  Deployment it failed 6 checks, as the Deployment did. The bad Deployment was refused in `whoami-prod` and in a
  namespace created by hand with no label, warned in `whoami-dev`, and not checked in `kube-system`; no policy was
  edited for any of it.
- `make policy-check`: 41 `kyverno test` results, 60 scope results, 10 and 10 passes for the deployed sets, 28
  Conftest unit tests, Conftest over the rendered manifests (72 dev, 117 prod, 1 combined), Checkov 362 passed and 0
  failed on the manifests, 75 passed and 3 skipped on `terraform/`. 83 s with the cluster running. CI on the branch,
  the same checks: validate 17 s, policy 47 s, terraform 47 s.
- Resource use: about 2.6 GiB for the three nodes with Argo CD, Kyverno, Argo Rollouts, two apps in each environment
  and 5 prod podinfo pods (`docker stats` after the canary demo: control plane 1.47 GiB, workers 679 MiB and
  502 MiB), up from 2.2 GiB.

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
- The first canary demo promoted the bad release. Argo Rollouts' web provider kept one HTTP connection open between
  measurements, and an open connection stays with the pod it first reached: all 24 requests went to one pod of the
  previous release, through the canary Service, after that Service had moved to the new pods. The analysis now sends
  `Connection: close`, so each request goes through the Service again, and the demo fails unless every request
  reached a pod of the new version. The first request of a run had also reached an old pod, one second after the
  Service switched: the nodes need a moment to follow, hence the five-second `initialDelay`.
- The Kyverno CLI does not read Namespace objects among the resources it checks, so a `namespaceSelector` sees no
  labels there. The check that ran the deployed sets against the deployed workloads still showed one pass per policy
  and workload, for the wrong reason: the dev set matched nothing and the prod set matched both environments. The
  check now gives the CLI each namespace's labels (a values file made from the rendered Namespaces) and expects an
  exact count per set; the scope test does the same.
- kubeconform's strict mode did not catch misspelled Rollout fields (`setWieght`, `cuont`): schemas made from CRDs
  accept any extra field unless they say otherwise. The schema script now adds that, and a misspelling fails.
- Checkov skips kind Rollout entirely: a privileged Rollout with no limits and the `latest` tag passed with no output
  and exit code 0. CI scans each Rollout as a Deployment with the same pod template.
- kustomize's `replicas` field knows only the built-in kinds: after the kind change, the replica count is set in the
  Rollout patch itself.
- A review found that a Rollout pointing at a Deployment (`workloadRef`) made the policies' CEL fail (`no such key:
  containers`): prod would have refused it with an evaluation error instead of a message. The first fix, a match
  condition on each policy, made Kyverno give every policy a webhook of its own, and the API server passes on only one
  webhook's refusal: the policy demo then showed one of the three mistakes instead of all three. Each validation now
  tests for `workloadRef` first, the five prod policies share one webhook again, and a test case in each policy's
  `kyverno test` pins it.
- The final run from an empty cluster failed once: `kyverno-policies` stayed Degraded, every policy "not ready for
  reporting, missing permissions" for Rollouts, although the permission was granted. The Rollout CRD had arrived 2.5
  minutes after the policies (Argo CD fetched that chart late), and Kyverno checks a policy's permissions only when
  the policy changes or its admission controller starts. Earlier runs passed because the chart came sooner: since v1.8
  Argo CD does not wait for a child Application to be healthy before the next sync wave. A health check for
  Applications in `argocd-cm` (`bootstrap/argocd-cm.yaml`), limited to the apps annotated
  `gitops-platform/wait-until-healthy`, now makes the root app create the apps in order and wait for each wave:
  Kyverno and Argo Rollouts, then the policies, then the workloads.
- The next run still created the policies before the Rollout CRD. Argo CD's log showed why: `make up REVISION=<branch>`
  created the root app from its file, which tracks main, and switched it to the branch a moment later, so the first
  sync used main's apps, without the waits. The root app is now created with its revision already set.

## Limits

- One kind cluster: dev and prod are namespaces told apart by a label. A real setup runs one cluster per
  environment, each with its own Argo CD applying one overlay of this repo.
- The canary weighs pods, not requests: 20 percent is one pod of five, and while a bad pod exists about one request
  in five reaches it (11 of 43 in the demo, while it lived). Finer steps need traffic routing (an ingress controller or
  a mesh), and so does keeping users off the canary until it has passed a first check.
- The analysis checks one page's status code, six times. A real one reads error rates and latency from metrics over
  far more requests, and compares the new version with the stable one.
- prod syncs by hand, and Argo CD polls Git every two to three minutes: no webhook reaches a laptop, and nothing
  notifies anyone. One Kyverno admission replica and one Argo Rollouts controller.
- On one cluster, the env label is part of the trust boundary: whoever may label a namespace `dev` moves it to the
  rules that only warn. A real setup limits who may set it (RBAC, or a policy that guards the label).
- Argo Rollouts 1.10 is tested upstream on Kubernetes 1.32 to 1.34; it runs here on 1.37, where every demo passed.
- Nothing checks the system namespaces, by design: Kyverno must never stop the tools that run the cluster. Only
  cluster admins should be able to create anything there (RBAC, not set up here).
- The Terraform module is checked, never applied, so it is not proven against a real AWS account.
