# Architecture

Four diagrams: what runs where, what happens to a change from pull request to production, how the policies decide
which rules apply to a namespace, and how the same repo maps to one cluster per environment. The
[README](../README.md) has the commands, and the [runbook](runbook.md) the day-to-day operations.

## What runs where

```mermaid
flowchart LR
  person["Engineer"]
  repo[("GitHub repo<br/>gitops-platform")]
  ci["GitHub Actions<br/>validate · policy · terraform"]
  tf["terraform/<br/>EKS module"]

  subgraph cluster["kind cluster: 1 control plane, 2 workers"]
    subgraph system["System namespaces: never checked"]
      argocd["Argo CD<br/>root app of apps"]
      kyverno["Kyverno<br/>admission and reports"]
      rollouts["Argo Rollouts<br/>controller"]
    end
    subgraph devenv["dev: namespaces labelled env dev"]
      devpods["podinfo Deployment<br/>whoami Deployment"]
    end
    subgraph prodenv["prod: every other namespace"]
      prodpods["podinfo Rollout + AnalysisTemplate<br/>whoami Deployment"]
    end
  end

  person -->|pull request| repo
  repo -->|every pull request| ci
  tf -.->|validate, tflint, Checkov<br/>never planned or applied| ci
  repo -->|anonymous HTTPS, read only| argocd
  argocd -->|syncs on its own| kyverno
  argocd -->|syncs on its own| rollouts
  argocd -->|syncs on its own| devenv
  argocd -->|syncs when a person asks| prodenv
  kyverno -.->|warns| devenv
  kyverno -.->|refuses| prodenv
  rollouts -->|canary steps| prodpods
```

- Git is the only way in: `make up` installs Argo CD (with one setting, a health check for Applications) and
  the root Application; Argo CD reads the repo over anonymous HTTPS, with no credential. Everything else comes from
  the repo through Argo CD, a wave at a time: Kyverno and Argo Rollouts, then the policies, then the workloads.
- CI and the cluster run the same rules: a violation fails the pull request (Conftest, Checkov, `kyverno test`)
  before review, and Kyverno refuses it at admission if it gets that far.
- The platform (Argo CD, Kyverno, Argo Rollouts) runs in system namespaces that the policies and Kyverno's webhooks
  skip, so a broken policy or a stopped Kyverno can never stop the tools that fix them.
- The Terraform module is only ever checked; nothing in this repo has cloud credentials.

## From pull request to production

```mermaid
flowchart TD
  pr["Pull request"] --> checks{"CI policy checks<br/>kyverno test, Conftest, Checkov,<br/>kubeconform"}
  checks -->|fail| fix["Fix the change"]
  fix --> pr
  checks -->|pass| review["Review"]
  review --> merge["Merge to main"]
  merge --> sync["Argo CD sync<br/>dev: on its own<br/>prod: make sync-prod"]
  sync --> admission{"Kyverno admission"}
  admission -->|prod: refused| fix
  admission -->|admitted| w20["Canary 20 percent<br/>1 of 5 pods"]
  w20 --> a20{"Analysis<br/>the canary's page"}
  a20 -->|passes| w50["Canary 50 percent"]
  w50 --> a50{"Analysis<br/>the canary's page"}
  a50 -->|passes| promote["Promoted: 100 percent"]
  a20 -->|fails| abort["Aborted: canary back to 0 pods,<br/>the stable version keeps serving"]
  a50 -->|fails| abort
  abort --> revert["git revert in a pull request"]
  revert --> checks
```

- A change can be stopped in three places: CI (before review), Kyverno admission (prod refuses), and the canary
  analysis (after the pods start, before most users get the new version).
- dev has no canary: it is a plain Deployment that follows main within minutes. The canary runs in prod only.
- No step waits for a person once prod is synced: the analysis promotes a good release and aborts a bad one.
- An abort protects users but leaves Git asking for the bad release. The fix goes through Git like any change: a
  revert, which Argo Rollouts applies at once because it matches the version still running.

## Which rules apply to a namespace

```mermaid
flowchart LR
  ns["A namespace"] --> sys{"In the system list?<br/>kube-system, kube-public,<br/>kube-node-lease, argocd, kyverno,<br/>argo-rollouts, local-path-storage"}
  sys -->|yes| skip["Not checked"]
  sys -->|no| env{"Label<br/>gitops-platform/env"}
  env -->|dev| devset["dev policy set<br/>Audit and Warn"]
  env -->|any other value, or none| prodset["prod policy set<br/>Deny, fail closed"]
```

- The rules are written once (base), and the overlays only choose where they apply and what they do: dev warns and
  records, prod refuses.
- A new namespace is covered the moment it exists, with no policy edit; its env label picks the set. A namespace with
  no label gets prod's rules, so forgetting the label cannot switch them off.
- The system list is kept in two places, the policies and Kyverno's webhook settings (`apps/kyverno.yaml`), and
  `make lint` fails if they differ.

## The same repo, one cluster per environment

```mermaid
flowchart TB
  base["policies/kyverno/base<br/>the five rules"] --> devov["overlays/dev"]
  base --> prodov["overlays/prod"]
  subgraph kind["This repo: one kind cluster"]
    kdev["dev namespaces<br/>labelled env dev"]
    kprod["prod namespaces<br/>every other"]
  end
  subgraph real["A real setup: one cluster per environment"]
    rdev["dev cluster's Argo CD<br/>applies overlays/dev"]
    rprod["prod cluster's Argo CD<br/>applies overlays/prod"]
  end
  devov --> kdev
  prodov --> kprod
  devov --> rdev
  prodov --> rprod
```

- On kind, dev and prod are namespaces standing in for two clusters, told apart by the label.
- In a real setup each cluster's Argo CD applies one overlay from this same repo: the dev cluster's applies
  `overlays/dev`, the prod cluster's `overlays/prod`.
- The label is then no longer needed: prod's set already covers unlabelled namespaces, and a dev cluster would drop
  the label from the dev overlay's selector.
