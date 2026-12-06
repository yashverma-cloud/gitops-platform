# Publish checklist

What to verify before this repository is made public. It is private, and nothing here makes it public: changing the
visibility is the owner's decision, made once every box below is ticked.

## Secrets and keys

- [ ] Scan every commit on every branch for keys and tokens with a secret scanner, for example
  `gitleaks git --log-opts=--all .` (gitleaks 8 or later). Expect no findings.
- [ ] Argo CD's deploy key was never committed. `git check-ignore -v .secrets/` names the `.gitignore` rule, and
  `git log --all --oneline -- .secrets` prints nothing.
- [ ] No private key or kubeconfig anywhere in the history:
  `git log --all -p -- . ':!docs/publish-checklist.md' | grep -c 'PRIVATE KEY'` prints 0, and
  `git log --all --oneline -- .kube` prints nothing. The kind cluster's certificates live only in `./.kube`, which is
  git-ignored. (This file is left out of the search because it names the patterns.)
- [ ] No cloud credentials:
  `git log --all -p -- . ':!docs/publish-checklist.md' | grep -cE 'AKIA[0-9A-Z]{16}|aws_secret_access_key'` prints 0.
  The Terraform code is never planned or applied, and CI has no credentials.
- [ ] The Argo CD admin password exists only in the cluster (`make password` reads it from there); no recorded demo
  output shows it.

## Personal and employer references

- [ ] No employer or client name, internal host name, ticket number or account ID in any file or commit message:
  search the working tree and `git log --all --format=%B` for each name that must not appear.
- [ ] Commit identities: `git log --all --format='%an <%ae>%n%cn <%ce>' | sort -u` shows only the identity meant to
  be public, for example a GitHub noreply address.
- [ ] No local paths and no editor or local-notes files: `git ls-files` lists only project files, and a search of
  the files and the history for home-folder paths and drive letters finds nothing.
- [ ] The recorded demos (`docs/*-demo.md`) hold only data from the local kind cluster: pod names, hashes, times,
  and pod addresses from kind's private pod network (10.244.0.0/16).

## How readers run it

- [ ] Decide how Argo CD reads a public repo. A deploy key still works, but each reader needs their own fork and
  key: `REPO` in `scripts/lib.sh` and every `repoURL` in `bootstrap/` and `apps/` name this repo. Anonymous HTTPS
  would remove `make deploy-key` and the repository secret.
- [ ] The README's quick start works from a fresh clone, or from a fork, on a machine that never ran it.

## License

- [ ] Choose a license and add `LICENSE` at the root: MIT, short and permissive, or Apache-2.0, permissive with an
  explicit patent grant. Nothing third-party is vendored: the images, the Argo CD install manifest, the Helm charts
  and the Argo Rollouts CRDs are referenced by version and downloaded at run time, each under its own license.

## GitHub settings

- [ ] Protect `main`: pull requests only, with the validate, policy and terraform checks required. On GitHub Free,
  branch protection is enforced on public repositories.
- [ ] Turn on secret scanning and push protection (free for public repositories).
- [ ] Actions: require approval before workflows run for first-time contributors. The workflow token is already
  read-only (`permissions: contents: read`).
- [ ] Deploy keys: keep only the ones in use, all read-only.

## History

- [ ] Keep the history as it is, or squash it. It includes a deliberately bad commit and its revert, which
  [revert-demo.md](revert-demo.md) refers to; squashing removes that evidence.
