# Publish checklist

What to verify before this repository is made public. It is private, and nothing here makes it public: changing the
visibility is the owner's decision. Stage 1 (this file's ticked boxes) is done in the repo; the boxes marked
**stage 2** need the repo to be public and are done right after the switch.

## Secrets and keys

- [x] Scan every commit on every branch, and the working tree, for keys and tokens: `make secret-scan` (gitleaks,
  pinned with its sha256 in `versions.env`). It runs in CI on every pull request too. No findings.
- [x] No repository credential exists: Argo CD reads the repo over anonymous HTTPS. The deploy key it used while the
  repo was private was never committed: `git log --all --oneline -- .secrets` prints nothing.
- [x] No private key or kubeconfig anywhere in the history:
  `git log --all -p -- . ':!docs/publish-checklist.md' | grep -c 'PRIVATE KEY'` prints 0, and
  `git log --all --oneline -- .kube` prints nothing. The kind cluster's certificates live only in `./.kube`, which is
  git-ignored. (This file is left out of the search because it names the patterns.)
- [x] No cloud credentials:
  `git log --all -p -- . ':!docs/publish-checklist.md' | grep -cE 'AKIA[0-9A-Z]{16}|aws_secret_access_key'` prints 0.
  The Terraform code is never planned or applied, and CI has no credentials.
- [x] The Argo CD admin password exists only in the cluster (`make password` reads it from there); no recorded demo
  output shows it.

## Personal and employer references

- [x] No employer or client name, internal host name, ticket number or account ID in any file or commit message:
  search the working tree and `git log --all --format=%B` for each name that must not appear.
- [x] Commit identities: `git log --all --format='%an <%ae>%n%cn <%ce>' | sort -u` shows only identities meant to
  be public. Decided: the existing history keeps its personal address (already public); new commits use the GitHub
  noreply address.
- [x] No local paths and no editor or local-notes files: `git ls-files` lists only project files, and a search of
  the files and the history for home-folder paths and drive letters finds nothing.
- [x] The recorded demos (`docs/*-demo.md`) hold only data from the local kind cluster: pod names, hashes, times,
  and pod addresses from kind's private pod network (10.244.0.0/16).

## How readers run it

- [x] Argo CD reads the repo over anonymous HTTPS, with no key or token. A fork changes one line, `REPO_URL` in
  `versions.env`; `make up` points the root app and every app that reads this repo at it.
- [ ] **stage 2** The README's quick start works from a fresh clone on a machine that never ran it. It cannot sync
  while the repo is private: anonymous HTTPS needs it public.

## License

- [x] `LICENSE` at the root: MIT. Nothing third-party is vendored: the images, the Argo CD install manifest, the Helm
  charts and the Argo Rollouts CRDs are referenced by version and downloaded at run time, each under its own license.

## GitHub settings

- [ ] **stage 2** Protect `main`: pull requests only, with the validate, secrets, policy and terraform checks
  required. On GitHub Free, branch protection is enforced on public repositories.
- [ ] **stage 2** Turn on secret scanning and push protection (free for public repositories).
- [ ] **stage 2** Actions: require approval before workflows run for first-time contributors. The workflow token is
  already read-only (`permissions: contents: read`).
- [ ] **stage 2** Deploy keys: remove Argo CD's old read-only key; nothing uses it now.

## History

- [x] Keep the history as it is (decided), not squashed. It includes a deliberately bad commit and its revert, which
  [revert-demo.md](revert-demo.md) refers to; squashing removes that evidence.
