# Drift demo

Recorded by `make drift-demo` (scripts/drift-demo.sh) on 2026-12-05 11:42 UTC: kind, Kubernetes 1.37.0, Argo CD v3.6.4.

Someone scales the dev Deployment by hand. Git declares 1 replica, so that change is drift. dev has automated sync with selfHeal: Argo CD marks the app OutOfSync and syncs it back to Git without anyone doing anything. (prod has no automated sync: the same change there shows as OutOfSync and stays until a person syncs.)

```text
Git (commit 7e7a3ad) declares 1 replica for dev. podinfo-dev is Synced/Healthy.

$ kubectl -n dev scale deployment/podinfo --replicas=3
deployment.apps/podinfo scaled

  seconds  spec.replicas  argo cd sync/health
        1              3  OutOfSync/Progressing
        3              1  Synced/Healthy

What Argo CD recorded for the sync that put it back:
  initiated by  automated sync (selfHeal), not a person
  phase         Succeeded
  message       successfully synced (all tasks run)
  deployment    deployment.apps/podinfo configured
```

Result: dev was back to 1 replica 3 seconds after the manual change.
