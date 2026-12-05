#!/usr/bin/env bash
# Creates the SSH key Argo CD uses to read this private repo and registers it on GitHub as a read-only deploy key:
# access to this one repo, read only. The private key stays in .secrets/ (git-ignored) and in the local cluster.
# Registering it needs the GitHub CLI (gh) signed in with admin rights on the repo; without gh, add the printed
# public key by hand under Settings > Deploy keys (leave "Allow write access" off).
source "$(dirname "$0")/lib.sh"

key=".secrets/argocd-deploy-key"
mkdir -p .secrets
chmod 700 .secrets
if [[ ! -f "$key" ]]; then
  ssh-keygen -q -t ed25519 -N "" -C "argocd-read-only" -f "$key"
  echo "created $key (private) and $key.pub"
fi

if ! command -v gh >/dev/null; then
  echo "gh is not installed. Add this public key to ${REPO} as a read-only deploy key:"
  cat "$key.pub"
  exit 0
fi

pubkey=$(cut -d' ' -f1,2 "$key.pub")  # GitHub returns keys without the comment
if gh api "repos/${REPO}/keys" --jq '.[].key' | grep -qxF "$pubkey"; then
  echo "the deploy key is already registered on ${REPO}"
else
  gh api -X POST "repos/${REPO}/keys" -f title="argocd (local kind cluster)" -f key="$pubkey" -F read_only=true \
    --jq '"registered deploy key \(.id) on '"$REPO"', read_only=\(.read_only)"'
fi
