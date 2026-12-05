# Case study notes

Facts for a later write-up: no story yet, only what the problem is, what was built and what was measured. Step 1 of
3 (cluster, Argo CD, app of apps, two environments). Steps 2 (policy guardrails) and 3 (canary releases) will add
their own sections.

## Problem

- When people change a cluster by hand, environments drift from what anyone can read, and nobody can say what is
  running or why.
- dev should follow every merged change at once; prod should change only when a person decides.
- Mistakes in manifests should fail before review and before they reach a cluster, not after.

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

## Found along the way

- A sync requested by setting the Application's `.operation` field uses only the sync options it carries; it does not
  read the app's own. The first manual prod sync failed with `namespaces "prod" not found` although the app sets
  `CreateNamespace=true`. The sync script now copies the app's options, which is what the UI and CLI do through the
  API.
