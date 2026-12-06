# Runbook

## What you need

- Linux or WSL2 on x86_64, with Docker Engine running (`docker info` works without sudo).
- make, curl, git, python3 (with venv) and ssh-keygen. The GitHub CLI (`gh`), signed in with admin rights on the
  repo, for `make deploy-key`.
- About 3 GB of free memory: the three nodes with Argo CD, Kyverno and podinfo in both environments used about
  2.2 GiB (`docker stats`).
- No sudo and no cloud account. `make tools` downloads every pinned tool into `./bin`, each binary checked against
  its sha256 in `versions.env`; yamllint and Checkov install from PyPI at their pinned versions into `./.venv`. The cluster's kubeconfig is
  `./.kube/config`, so `~/.kube/config` is never touched.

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
  2. downloads the Argo CD install manifest for the pinned tag, checks its sha256, applies it server-side and waits
     until every Argo CD component is available;
  3. stores the deploy key as an Argo CD repository secret (in the cluster only);
  4. applies `bootstrap/root-app.yaml`. Argo CD reads `apps/` from Git and creates `kyverno`, `kyverno-policies`,
     `podinfo-dev` and `podinfo-prod`. Kyverno, its policies and dev sync straight away (the policies retry until
     Kyverno's CRDs exist); prod stays OutOfSync and Missing until `make sync-prod`. `make up` waits until Kyverno,
     the policies and dev are Synced and Healthy.

  It is safe to run again: an existing cluster is kept and the rest is re-applied. From an empty cluster it took
  365 to 385 s in three runs, with the kind node image already downloaded (162 s before Kyverno); pulling the Argo CD
  image alone took about 95 s. Kyverno was Healthy 145 to 161 s after the root app, with all ten policies ready at the same moment. Every new cluster pulls the
  Argo CD, Kyverno and podinfo images again.
- The root app is the one thing Argo CD does not manage from Git: `make up` applies `bootstrap/root-app.yaml`. After
  changing that file, run `make up` again.
- `make sync-prod` syncs prod to the commit Argo CD last compared and waits for Synced and Healthy. By then the prod
  policies are enforcing, so prod is checked from its very first sync.
- `make status` lists the nodes, every application (sync, health, tracked revision, commit), the ten policies with
  their action and readiness, and per environment the pods with the node each runs on and the policy reports.

Argo CD UI: `make ui`, then open https://localhost:8080 (self-signed certificate). User `admin`, password from
`make password`. The password is generated at install time and never stored in Git.

kubectl from your own shell: `export KUBECONFIG=$PWD/.kube/config PATH=$PWD/bin:$PATH`.

## Preview a branch before merging

Argo CD reads from GitHub, so push the branch first, then:

```sh
make up REVISION=my-branch
```

The root app then reads `apps/` from the branch, and a Kustomize patch in the root app points every child app that
reads this repo (label `gitops-platform/source=this-repo`: the policies, dev and prod) at the same branch. The
`kyverno` app reads its Helm chart and keeps its pinned version. `make up` without `REVISION` switches everything
back to `main`.

## Make a change

1. Edit the manifests, for example the replica count in `workloads/podinfo/overlays/dev/kustomization.yaml`, and open
   a pull request. CI runs the validate, policy and terraform jobs (see the README); `make lint` and
   `make policy-check` run the same checks locally.
2. Merge. Argo CD checks Git every two to three minutes (two minutes plus up to one minute of jitter); no webhook can
   reach a laptop. To check now:
   `kubectl -n argocd annotate application podinfo-dev argocd.argoproj.io/refresh=normal --overwrite`.
3. dev syncs on its own. prod shows OutOfSync until `make sync-prod`.

## Roll back by reverting a commit

```sh
git revert <commit>   # a new commit that undoes the change
git push              # then open a pull request and merge it
```

dev goes back on its next sync; prod after `make sync-prod`. Argo CD's own rollback (History and Rollback in the UI,
`argocd app rollback`) is refused while automated sync is on, and it leaves the cluster different from Git until
someone fixes Git. A revert keeps Git the record of what runs, with the reason in the commit history.

## Policies

Kyverno and its policies are child applications of the root app, like the environments. Both sync on their own with
selfHeal: a policy deleted or edited by hand in the cluster comes back from Git within seconds.

- What is loaded: `make status` lists the ten policies (five per environment) with their action and whether each is
  ready; `kubectl get validatingpolicies` shows the same.
- What dev let through: dev runs the policies in Audit and Warn. A violating resource is applied, `kubectl` prints the
  policy's message as a warning, and the result lands in a policy report: `kubectl -n dev get policyreports` (one
  report per resource, with PASS and FAIL counts), `kubectl -n dev describe policyreport <name>` for the messages.
  Anything that fails in dev would be refused in prod.
- A change refused in prod: the API server returns the policy's message, which says what to change. Fix the
  manifest in Git and sync again. There are no policy exceptions; to change a rule, change the policy.
- Changing a policy: edit `policies/kyverno/base/` (the rule) or an overlay (where it applies and what it does), add
  or adjust its cases in `policies/kyverno/tests/`, and the matching Rego in `policies/conftest/` with its unit
  tests. `make policy-check` runs everything CI runs. Merge, and Argo CD applies it.
- If Kyverno is down: dev changes go through unchecked (failurePolicy Ignore) and are caught by the next background
  scan; prod changes are refused until it is back (failurePolicy Fail), and so are replacement pods, for example
  after a node drain. One admission controller replica is a laptop choice; a production cluster runs three. Kyverno's webhooks never see `kube-system` or
  `argocd`, so Argo CD keeps working either way.

`make policy-demo` (cluster up, after `make sync-prod`) shows a bad Deployment refused in prod, let through with
warnings in dev, and failed by Conftest and Checkov, then the fixed version passing. It records the run in
[policy-demo.md](policy-demo.md) and leaves nothing in the cluster.

## Checks before review

`make lint` and `make policy-check` run the three CI jobs locally (see the README). `make policy-check` downloads its
tools on first use: the Kyverno CLI, Conftest, Checkov (into `./.venv`), Terraform and tflint, and Terraform's AWS
provider and tflint's AWS ruleset into `./.cache`. The Terraform checks use no AWS credentials: `init` skips the
backend, and nothing is planned or applied.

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
| `kyverno-policies` shows `no matches for kind "ValidatingPolicy"` on a new cluster | Expected for the first minute or two: the policies need Kyverno's CRDs, which come from the `kyverno` app. The app retries on its own. |
| `kyverno-policies` stays Degraded; `kubectl get validatingpolicies` shows READY false | `kubectl get validatingpolicy <name> -o jsonpath='{.status.conditionStatus.conditions}'` names what is missing. "missing permissions" means Kyverno's reports controller cannot read a resource the policy matches: add it under `reportsController.rbac.clusterRole.extraResources` in `apps/kyverno.yaml`. Kyverno checks this when a policy is created, so recreate the policy (or the cluster) after the fix. |
| A change to prod is refused with `admission webhook ... denied the request` | A policy refused it, and the message says what to change. See [Policies](#policies). |
