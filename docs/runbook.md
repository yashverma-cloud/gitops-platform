# Runbook

## What you need

- Linux or WSL2 on x86_64, with Docker Engine running (`docker info` works without sudo).
- make, curl, git, python3 (with venv) and ssh-keygen. The GitHub CLI (`gh`), signed in with admin rights on the
  repo, for `make deploy-key`.
- About 2.5 GB of free memory: the three nodes with Argo CD and podinfo used about 1.9 GiB (`docker stats`).
- No sudo and no cloud account. `make tools` downloads the pinned kind, kubectl, kustomize, kubeconform and yamllint
  into `./bin`, each checked against its sha256 in `versions.env`. The cluster's kubeconfig is `./.kube/config`, so
  `~/.kube/config` is never touched.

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
  4. applies `bootstrap/root-app.yaml`. Argo CD reads `apps/` from Git and creates `podinfo-dev` and `podinfo-prod`.
     dev syncs straight away; prod stays OutOfSync and Missing until `make sync-prod`.

  It is safe to run again: an existing cluster is kept and the rest is re-applied. The very first run took 280 s,
  most of it image pulls. With the kind node image already downloaded it took 162 s; each new cluster still pulls
  the Argo CD and podinfo images.
- `make sync-prod` syncs prod to the commit Argo CD last compared and waits for Synced and Healthy.
- `make status` lists the nodes, both applications (sync, health, tracked revision, commit) and the pods with the node
  each runs on.

Argo CD UI: `make ui`, then open https://localhost:8080 (self-signed certificate). User `admin`, password from
`make password`. The password is generated at install time and never stored in Git.

kubectl from your own shell: `export KUBECONFIG=$PWD/.kube/config PATH=$PWD/bin:$PATH`.

## Preview a branch before merging

Argo CD reads from GitHub, so push the branch first, then:

```sh
make up REVISION=my-branch
```

The root app then reads `apps/` from the branch, and a Kustomize patch in the root app points both child apps at the
same branch. `make up` without `REVISION` switches everything back to `main`.

## Make a change

1. Edit the manifests, for example the replica count in `workloads/podinfo/overlays/dev/kustomization.yaml`, and open
   a pull request. CI runs yamllint, kustomize build and kubeconform; `make lint` runs the same checks locally.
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
