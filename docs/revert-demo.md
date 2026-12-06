# Revert demo

Shown once, by hand, on 2026-12-06: kind, Kubernetes 1.37.0, Argo CD v3.6.4, Argo Rollouts v1.10.2. This is the
documented way to undo a bad release that came from Git ([runbook](runbook.md), Rollback). The canary stops the bad
release on its own. The revert brings Git back to what prod still runs, so Argo CD agrees with prod again. The output
below is the real output, shortened only where marked.

| Step | Took | Result |
|---|---|---|
| Sync prod to a bad commit (`make sync-prod`) | 44 s | aborted by the analysis; the previous version kept serving |
| Sync prod to the revert (`make sync-prod`) | 15 s, both prod apps | Synced/Healthy; no canary steps, no pod replaced |

## 1. A bad commit reaches prod

The commit adds one environment variable to prod's podinfo, the same mistake the [canary demo](canary-demo.md)
makes: the page folder points where the image has no page. The pods pass their probes, and the page answers 500.

```text
$ git show --stat --format='%h %s' 12850b7
12850b7 Serve prod's page from /srv/ui (a deliberately bad release, for the revert demo)

 workloads/podinfo/overlays/prod/deployment-patch.yaml | 2 ++
 1 file changed, 2 insertions(+)
```

It was pushed to the branch Argo CD tracks. The pull request that added this demo holds the commit and its revert;
main has them only if that pull request was merged without squashing. Argo CD checks Git every two to three
minutes; here it was asked to check at once (`argocd.argoproj.io/refresh`, [runbook](runbook.md), Make a change).
Then prod was synced:

```text
$ make sync-prod
==> syncing podinfo-prod to 12850b7699df (OutOfSync/Healthy before)
    sync Succeeded after 3s
    podinfo-prod     Synced/Progressing
    podinfo-prod     Synced/Degraded
error: prod/podinfo: RolloutAborted: Rollout aborted update to revision 11: Step-based analysis phase error/failed: Metric "page" assessed Error due to consecutiveErrors (3) > consecutiveErrorLimit (2): "Error Message: received non 2xx response code: 500"
The previous version keeps serving. Revert the commit in Git and sync again: docs/runbook.md, Rollback.
make: *** [Makefile:33: sync-prod] Error 1
```

44 seconds from the start of the sync to the error. No one approved or stopped anything: the new version got one pod
of five, the analysis loaded its page three times and got 500 three times, and Argo Rollouts aborted the release.
`make sync-prod` stops as soon as a release is aborted, so whoami-prod was not synced this time.

```text
$ kubectl -n argocd get application podinfo-prod -o jsonpath='{.status.sync.status}/{.status.health.status} at {.status.sync.revision}'
Synced/Degraded at 12850b7699df419eef59eb0bf4637e313c86adee

$ kubectl -n prod get rollout podinfo -o jsonpath='{.status.phase}, stable {.status.stableRS}, asked for {.status.currentPodHash}'
Degraded, stable 5f445cd68b, asked for 8484765d55

$ kubectl -n prod get pods -L rollouts-pod-template-hash
NAME                       READY   STATUS    RESTARTS   AGE     ROLLOUTS-POD-TEMPLATE-HASH
podinfo-5f445cd68b-7dv4j   1/1     Running   0          43s     5f445cd68b
podinfo-5f445cd68b-rm5zt   1/1     Running   0          10m     5f445cd68b
podinfo-5f445cd68b-s9x5h   1/1     Running   0          10m     5f445cd68b
podinfo-5f445cd68b-vfcx9   1/1     Running   0          10m     5f445cd68b
podinfo-5f445cd68b-vgf4z   1/1     Running   0          9m17s   5f445cd68b
```

Every pod runs the previous version. The youngest one replaced the pod that made room for the canary at 20 percent.
Argo CD says Synced, because prod holds what Git declares, and Degraded, because the Rollout asks for a version
it refused to roll out. That state stays until Git changes.

## 2. The revert

```text
$ git revert --no-commit 12850b7
$ git commit -m "Revert \"Serve prod's page from /srv/ui (a deliberately bad release, for the revert demo)\""
$ git push        # on main: a pull request, checked by CI and reviewed like any change
```

`git revert 12850b7` alone does the same with git's two-line message. This repo keeps commit messages to one line.

```text
$ make sync-prod
==> syncing podinfo-prod to 22e3c81d442b (OutOfSync/Degraded before)
    sync Succeeded after 6s
    podinfo-prod     Synced/Healthy after 0s

==> syncing whoami-prod to 22e3c81d442b (Synced/Healthy before)
    sync Succeeded after 4s
    whoami-prod      Synced/Healthy after 0s

$ kubectl -n prod get rollout podinfo -o jsonpath='{.status.phase}, stable {.status.stableRS}, asked for {.status.currentPodHash}'
Healthy, stable 5f445cd68b, asked for 5f445cd68b

$ kubectl -n prod get pods -L rollouts-pod-template-hash
NAME                       READY   STATUS    RESTARTS   AGE     ROLLOUTS-POD-TEMPLATE-HASH
podinfo-5f445cd68b-7dv4j   1/1     Running   0          2m33s   5f445cd68b
podinfo-5f445cd68b-rm5zt   1/1     Running   0          11m     5f445cd68b
podinfo-5f445cd68b-s9x5h   1/1     Running   0          12m     5f445cd68b
podinfo-5f445cd68b-vfcx9   1/1     Running   0          11m     5f445cd68b
podinfo-5f445cd68b-vgf4z   1/1     Running   0          11m     5f445cd68b
```

15 seconds for both prod apps. The reverted pod template is the one the stable version already runs, so Argo
Rollouts had nothing to roll out: no canary steps, no analysis, and the same five pods kept running. The revert
changed Git, not prod. Prod was safe from the moment of the abort. The revert made Git say so again, with the
reason in the commit history.
