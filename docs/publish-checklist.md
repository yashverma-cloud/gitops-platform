# Publish checklist

What was verified before and right after this repository was made public. Stage 1 was done while it was private;
the boxes marked **stage 2** needed it to be public and were done right after the switch. Every box is ticked.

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
- [x] **stage 2** The README's quick start works from a fresh clone over anonymous HTTPS, with no credentials or
  key on the machine: `make up` 407 s, `make sync-prod` 50 s, `make status` 17 s; every application Synced and
  Healthy, all ten policies ready. `make down` 15 s.

## License

- [x] `LICENSE` at the root: MIT. Nothing third-party is vendored: the images, the Argo CD install manifest, the Helm
  charts and the Argo Rollouts CRDs are referenced by version and downloaded at run time, each under its own license.

## GitHub settings

- [x] **stage 2** Protect `main`: pull requests only, with the validate, secrets, policy and terraform checks
  required (by their job names), for administrators too; no force pushes or deletions. On GitHub Free, branch
  protection is enforced on public repositories.
- [x] **stage 2** Turn on secret scanning and push protection (free for public repositories).
- [x] **stage 2** Actions: require approval before workflows run for first-time contributors. The workflow token is
  read-only, both by default and in the workflow (`permissions: contents: read`).
- [x] **stage 2** Deploy keys: Argo CD's old read-only key is removed; the repository has none.

## History

- [x] Keep the history as it is (decided), not squashed. It includes a deliberately bad commit and its revert, which
  [revert-demo.md](revert-demo.md) refers to; squashing removes that evidence.
