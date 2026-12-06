# Runbook

## What you need

- Linux or WSL2 on x86_64, with Docker Engine running (`docker info` works without sudo).
- make, curl, git, python3 (with venv) and ssh-keygen. The GitHub CLI (`gh`), signed in with admin rights on the
  repo, for `make deploy-key`.
- About 3 GB of free memory: the three nodes with Argo CD, Kyverno, Argo Rollouts and both apps in both
  environments used about 2.6 GiB (`docker stats`).
- No sudo and no cloud account. `make tools` downloads every pinned tool into `./bin`, each binary checked against
  its sha256 in `versions.env`; yamllint and Checkov install from PyPI at their pinned versions into `./.venv`. The
  cluster's kubeconfig is `./.kube/config`, so `~/.kube/config` is never touched.

## Bring it up from zero

```sh
git clone https://github.com/yashverma-cloud/gitops-platform.git
cd gitops-platform
make deploy-key   # once per clone
make up
make sync-prod
make status
```

- `make deploy-key` creates an SSH key in `.secrets/` (git-ignored) and registers its public half on the repo as a
  read-only deploy key: Argo CD can read this one repo and nothing else. Without `gh` it prints the public key to add
  by hand under Settings > Deploy keys.
- `make up`:
  1. creates the kind cluster `gitops` (one control plane, two workers) from the node image pinned by digest;
  2. downloads the Argo CD install manifest for the pinned tag, checks its sha256, applies it server-side, waits
     until every Argo CD component is available, and adds a health check for Applications to `argocd-cm`
     (`bootstrap/argocd-cm.yaml`);
  3. stores the deploy key as an Argo CD repository secret (in the cluster only);
  4. applies `bootstrap/root-app.yaml`. Argo CD reads `apps/` from Git and creates the apps a wave at a time, each
     wave once the apps before it are Synced and Healthy: `kyverno` and `argo-rollouts`, then `kyverno-policies`,
     then `podinfo-dev`, `podinfo-prod`, `whoami-dev` and `whoami-prod`. So Kyverno's CRDs and the Rollout CRD exist
     before any policy, and the policies are ready before any workload. dev syncs on its own; prod stays OutOfSync
     and Missing until `make sync-prod`. `make up` waits until Kyverno, Argo Rollouts, the policies and both dev
     apps are Synced and Healthy.

  It is safe to run again: an existing cluster is kept and the rest is re-applied. From an empty cluster it took
  343 s at the last run, with the kind node image already downloaded. Most of that is Kyverno: Healthy 171 s after
  the root app, with Argo Rollouts; the policies were ready 8 s later, and both dev apps 25 s after that. Every new
  cluster pulls the Argo CD, Kyverno, Argo Rollouts, podinfo and whoami images again.
- The root app is the one thing Argo CD does not manage from Git: `make up` applies `bootstrap/root-app.yaml`. After
  changing that file, run `make up` again.
- `make sync-prod` syncs `podinfo-prod`, then `whoami-prod`, each to the commit Argo CD last compared, and waits for
  Synced and Healthy. When podinfo's pod template changed, that includes its canary (about 90 s, see
  [Release to prod](#release-to-prod)); if Argo Rollouts aborts the release, `make sync-prod` stops at once with the
  reason, before `whoami-prod`, so run it again after the fix. By then the prod policies are enforcing, so prod is
  checked from its very first sync.
- `make status` lists the nodes, every application (sync, health, tracked revision, commit), the ten policies with
  their action, the namespaces they select and their readiness, every namespace's env label, and per namespace the
  Deployments, the Rollout (step, pods, stable and current version), the pods with the node each runs on and the
  policy reports.

Argo CD UI: `make ui`, then open https://localhost:8080 (self-signed certificate). User `admin`, password from
`make password`. The password is generated at install time and never stored in Git.

kubectl from your own shell: `export KUBECONFIG=$PWD/.kube/config PATH=$PWD/bin:$PATH`.

## Preview a branch before merging

Argo CD reads from GitHub, so push the branch first, then:

```sh
make up REVISION=my-branch
```

The root app then reads `apps/` from the branch, from its first sync on a new cluster, and a Kustomize patch in the
root app points every child app that reads this repo (label `gitops-platform/source=this-repo`: the policies and both
apps in dev and prod) at the same branch. The `kyverno` and `argo-rollouts` apps read their Helm charts and keep their
pinned versions. `make up` without `REVISION` switches everything back to `main`.

## Make a change

1. Edit the manifests, for example the replica count in `workloads/podinfo/overlays/dev/kustomization.yaml`, and open
   a pull request. CI runs the validate, policy and terraform jobs (see the README); `make lint` and
   `make policy-check` run the same checks locally.
2. Merge. Argo CD checks Git every two to three minutes (two minutes plus up to one minute of jitter); no webhook can
   reach a laptop. To check now:
   `kubectl -n argocd annotate application podinfo-dev argocd.argoproj.io/refresh=normal --overwrite`.
3. dev syncs on its own. prod shows OutOfSync until `make sync-prod`.

## Release to prod

prod's podinfo is an Argo Rollouts canary: `workloads/podinfo/overlays/prod/rollout.yaml` (the steps) and
`analysis-template.yaml` (the check). When a sync changes its pod template, the release runs on its own:

1. One pod of five runs the new version (set weight 20). The podinfo Service sends it about one request in five.
2. The analysis loads the page from the new pods six times, five seconds apart, through `podinfo-canary`, the Service
   Argo Rollouts points at the new version only. Three errors in a row (an answer that is not 2xx, or none in five
   seconds) abort the release.
3. Three new pods and three old (set weight 50), and the same analysis again.
4. Promoted: the new version gets all five pods and becomes the stable one.

A good release takes 80 to 95 s. To watch one: `make status`, or

```sh
kubectl -n prod get rollout podinfo -w
kubectl -n prod get analysisruns                     # one per analysis step, named <rollout>-<hash>-<revision>-<step>
kubectl -n prod describe analysisrun <name>          # each measurement, and why it failed
```

When the analysis fails, Argo Rollouts aborts the release: the new version goes back to zero pods and the previous one
gets all five. A release whose pods never become ready gets no analysis; it is aborted after two minutes without
progress (`progressDeadlineAbort`). Either way, Argo CD shows prod Synced and Degraded, `make sync-prod` stops with
the reason, and the previous version keeps serving. Then revert the commit ([Rollback](#rollback-revert-the-commit)).
Do not retry or promote the release by hand: a retry runs the same bad version again, and a promotion skips the
check.

The other prod apps (whoami) are plain Deployments with a rolling update: a new pod starts before an old one stops
(`maxSurge` 1, `maxUnavailable` 0). Their PodDisruptionBudgets limit evictions, such as a node drain, not updates.

Argo Rollouts 1.10 is tested upstream on Kubernetes 1.32 to 1.34; here it runs on 1.37, and every demo passed on it.
Read its release notes before upgrading either (`versions.env`).

`make canary-demo` (cluster up, after `make sync-prod`) ships a good release (promoted), a bad one (aborted) and
then syncs prod back to Git, while a client loads the page over and over. It changes the live Rollout directly
rather than committing, so prod shows OutOfSync until its last step. It records the run in
[canary-demo.md](canary-demo.md); [revert-demo.md](revert-demo.md) shows the same through Git, with a revert.

## Rollback: revert the commit

```sh
git revert <commit>   # a new commit that undoes the change
git push              # then open a pull request and merge it
```

dev goes back on its next sync; prod after `make sync-prod`. When the canary aborted the release, prod still runs the
previous version, so the revert applies at once: its pod template is the one the stable pods already run, and Argo
Rollouts skips the steps. In the [revert demo](revert-demo.md) that sync took 15 s and replaced no pod.

Argo CD's own rollback (History and Rollback in the UI, `argocd app rollback`) is refused while automated sync is on,
and it leaves the cluster different from Git until someone fixes Git. A revert keeps Git the record of what runs,
with the reason in the commit history.

## Policies

Kyverno and its policies are child applications of the root app, like the environments. Both sync on their own with
selfHeal: a policy deleted or edited by hand in the cluster comes back from Git within seconds.

- Where they apply: every namespace except the system ones (`kube-system`, `kube-public`, `kube-node-lease`,
  `argocd`, `kyverno`, `argo-rollouts`, `local-path-storage`). A namespace labelled `gitops-platform/env: dev` gets
  the dev set; any other namespace, labelled or not, gets the prod set.
- A new team or namespace: give the namespace its env label in the team's overlay, as `workloads/whoami/` does. No
  policy changes. A namespace created without the label gets prod's rules. The label decides between refusing and
  warning, so only those who may relax a namespace's rules should be able to set it to `dev` (RBAC, or a policy that
  guards the label).
- The system list is in two places: the policies (`policies/kyverno/base/kustomization.yaml`) and Kyverno's webhook
  settings (`apps/kyverno.yaml`). `make lint` fails if they differ. Only cluster admins should be able to create
  anything in a system namespace: nothing checks them.

- What is loaded: `make status` lists the ten policies (five per environment) with their action, the namespaces
  they select and whether each is ready; `kubectl get validatingpolicies` shows the same.
- What dev let through: dev namespaces run the policies in Audit and Warn. A violating resource is applied, `kubectl`
  prints the policy's message as a warning, and the result lands in a policy report: `kubectl -n dev get
  policyreports` (one report per resource, with PASS and FAIL counts), `kubectl -n dev describe policyreport <name>`
  for the messages. Anything that fails in dev would be refused in prod.
- A change refused in prod: the API server returns the policy's message, which says what to change. Fix the
  manifest in Git and sync again. There are no policy exceptions; to change a rule, change the policy.
- Changing a policy: edit `policies/kyverno/base/` (the rule) or an overlay (where it applies and what it does), add
  or adjust its cases in `policies/kyverno/tests/` (Deployments and Rollouts, for each policy) and
  `policies/kyverno/scope-test/` (which namespaces each set covers), and the matching Rego in `policies/conftest/`
  with its unit tests. `make policy-check` runs everything CI runs. Merge, and Argo CD applies it.
- If Kyverno is down: dev changes go through unchecked (failurePolicy Ignore) and are caught by the next background
  scan; prod changes are refused until it is back (failurePolicy Fail), and so are replacement pods, for example
  after a node drain. One admission controller replica is a laptop choice; a production cluster runs three. Kyverno's
  webhooks never see the system namespaces, so Argo CD and Argo Rollouts keep working either way.

`make policy-demo` (cluster up, after `make sync-prod`) shows a bad Deployment refused in prod, let through with
warnings in dev, and failed by Conftest and Checkov, then the fixed version passing; the same for a Rollout; and the
bad Deployment refused in `whoami-prod` and in a namespace it creates with no label, warned in `whoami-dev`, and not
checked in `kube-system`. It records the run in [policy-demo.md](policy-demo.md) and leaves nothing in the cluster.

## Checks before review

`make lint` and `make policy-check` run the three CI jobs locally (see the README). `make lint` downloads the pinned
Argo Rollouts CRDs (checked against their sha256) into `./.cache` and makes kubeconform schemas from them.
`make policy-check` downloads its tools on first use: the Kyverno CLI, Conftest, Checkov (into `./.venv`), Terraform
and tflint, and Terraform's AWS provider and tflint's AWS ruleset into `./.cache`. The Terraform checks use no AWS
credentials: `init` skips the backend, and nothing is planned or applied.

## Tear down

```sh
make down    # deletes the kind cluster: Argo CD, both environments and the repository secret
make clean   # also removes ./bin, ./.cache, ./.kube and ./.venv
```

Both keep the deploy key, so the next `make up` works without `make deploy-key`. To remove it completely, delete it
on GitHub (Settings > Deploy keys) and then delete `.secrets/`.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `make up` stops with "no deploy key" | Run `make deploy-key` first. |
| An application stays `Unknown`; its conditions mention SSH or authentication (`kubectl -n argocd get application podinfo-dev -o jsonpath='{.status.conditions}'`) | The deploy key is missing on GitHub, or the repo URL differs from the one in the repository secret. Run `make deploy-key`; check `REPO` in `scripts/lib.sh` and `repoURL` in `bootstrap/` and `apps/`. |
| A branch preview shows nothing new | The branch is not pushed, or Argo CD has not checked Git yet: push it, then refresh as above. |
| Pods fail with "too many open files" | inotify limits too low for a multi-node kind cluster (a known kind issue): `sudo sysctl fs.inotify.max_user_instances=512 fs.inotify.max_user_watches=524288`. |
| Pods restart or stay Pending, `docker stats` near the memory limit | Not enough memory for the three nodes. Stop other containers or give the VM more memory. |
| `make ui` says port 8080 is in use | `kubectl -n argocd port-forward svc/argocd-server 8081:443` and open https://localhost:8081. |
| `kyverno-policies` shows `no matches for kind "ValidatingPolicy"` on a new cluster | The policies need Kyverno's CRDs, from the `kyverno` app. The root app creates `kyverno-policies` only once Kyverno is Synced and Healthy, so this shows only after a sync by hand before that; the app retries on its own. |
| `kyverno-policies` stays Degraded; `kubectl get validatingpolicies` shows READY false | `kubectl get validatingpolicy <name> -o jsonpath='{.status.conditionStatus.conditions}'` names what is missing. "missing permissions" means Kyverno's reports controller cannot read a resource the policy matches: add it under `reportsController.rbac.clusterRole.extraResources` in `apps/kyverno.yaml`. Kyverno checks this when a policy changes or its admission controller starts, so after the fix run `kubectl -n kyverno rollout restart deployment kyverno-admission-controller`. The same message for `rollouts` alone, on a cluster whose RBAC is fine, means the policies came before Argo Rollouts' CRD: the root app's waves prevent that (`bootstrap/argocd-cm.yaml`), and the restart clears it. |
| A change to prod is refused with `admission webhook ... denied the request` | A policy refused it, and the message says what to change. See [Policies](#policies). |
| `make sync-prod` stops with `RolloutAborted` | The canary check failed, or the new pods never became ready, and the previous version is serving. `kubectl -n prod describe analysisrun <name>` shows each measurement; then revert the commit ([Rollback](#rollback-revert-the-commit)). |
| prod's podinfo has a Deployment next to the Rollout, and Argo CD marks the Deployment as needing pruning | The cluster was created before prod became a Rollout, and manual syncs do not prune. Recreate it (`make down`, `make up`, `make sync-prod`), or sync `podinfo-prod` in the UI with Prune ticked. |
| A good release aborts with analysis errors such as `connection refused` or `no such host` | The analysis could not reach `podinfo-canary`. Check that the Service exists and selects the new pods (`kubectl -n prod get endpointslices -l kubernetes.io/service-name=podinfo-canary`), and that nothing (a NetworkPolicy) blocks the `argo-rollouts` namespace. |
