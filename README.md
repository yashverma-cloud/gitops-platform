# gitops-platform

GitOps on a laptop. A three-node kind cluster runs Argo CD, and one root Application (app of apps) deploys the same
workload to dev and prod from Kustomize overlays. Git is the only way to change either environment: dev follows Git
on its own and reverts anything changed by hand; prod shows drift but changes only when a person syncs it.

| | dev | prod |
|---|---|---|
| Replicas | 1 | 2, one per worker, with a PodDisruptionBudget |
| Sync | automatic, with prune and selfHeal | manual (`make sync-prod` or Sync in the UI) |
| Change made by hand in the cluster | reverted by Argo CD within seconds | shown as OutOfSync, left for a person |

## Layout

| Path | What it is |
|---|---|
| `cluster/kind.yaml` | kind cluster: one control plane, two workers |
| `bootstrap/root-app.yaml` | The root Application; `scripts/bootstrap.sh` installs Argo CD and applies it |
| `apps/` | The child Applications the root app creates, one per environment |
| `workloads/podinfo/` | Kustomize base (podinfo with probes, requests and limits, non-root) and the dev and prod overlays |
| `scripts/` | Tool download, bootstrap, status, manual sync, drift demo, lint |
| `docs/` | [Runbook](docs/runbook.md), [drift demo](docs/drift-demo.md), case study notes |
| `versions.env` | Every pinned version, with a sha256 for each download |

## Quick start

Needs Linux or WSL2 on x86_64 with Docker, make, curl, git and python3, and about 2.5 GB of free memory. No sudo:
pinned tools download into `./bin`, and the cluster's kubeconfig stays in `./.kube`.

```sh
make deploy-key   # once per clone: a read-only deploy key so Argo CD can read this private repo
make up           # kind cluster, Argo CD, root app; dev syncs on its own
make sync-prod    # prod waits for a person
make status       # both applications Synced and Healthy
make drift-demo   # change dev by hand and watch Argo CD put it back
make down         # delete the cluster
```

`make help` lists every target. [docs/runbook.md](docs/runbook.md) covers bringing it up from zero, previewing a
branch, rolling back by reverting a commit, tearing down and troubleshooting.

## CI

Every pull request runs yamllint, builds both overlays and the app of apps with kustomize, and validates the output
with kubeconform (strict) against the pinned Kubernetes version. `make lint` runs the same checks locally.

## Next steps

1. Policy guardrails: Kyverno admission policies in the cluster, and policy checks (Conftest, Checkov) in CI, so a
   policy violation fails the pull request before anyone reviews it.
2. Progressive delivery: Argo Rollouts canary for podinfo, promoted step by step.
