# Canary demo

Recorded by `make canary-demo` (scripts/canary-demo.sh) on 2026-12-06 13:51 UTC: kind, Kubernetes 1.37.0, Argo CD v3.6.4,
Argo Rollouts v1.10.2, podinfo 6.17.0.

prod runs podinfo as an Argo Rollouts canary: 5 pods, and each release goes 20 percent, analysis,
50 percent, analysis, 100 percent. The analysis (workloads/podinfo/overlays/prod/analysis-template.yaml) loads the
page from the new version's pods six times, five seconds apart, on a new connection each time; three errors in a
row abort the release. A client loaded the page through the podinfo Service twice a second for the whole demo,
as users would.

| Release | Outcome, with no one approving a step | Time from the change | What the client got |
|---|---|---|---|
| 1: new page message | promoted | 91 s | 124 requests, 0 not 200 |
| 2: page folder missing | aborted; release 1 kept serving | aborted at 28 s, its pod gone at 33 s | 44 requests, 2 not 200 (HTTP 500: 2) |
| back to Git (make sync-prod) | promoted | 95 s | 131 requests, 0 not 200 |

## Release 1: a good release, promoted on its own

The change: the page message, from `prod` to `prod, release 1`. Nothing else, and no one approves a step.

```text
seconds  state
      1  set weight 20%    new version: 1 of 5 pods; available: 5   
      6  set weight 20%    new version: 1 of 5 pods; available: 6   analysis Running, 0 ok, 0 errors
      8  analysis at 20%   new version: 1 of 5 pods; available: 5   analysis Running, 0 ok, 0 errors
     10  analysis at 20%   new version: 1 of 5 pods; available: 5   analysis Running, 1 ok, 0 errors
     16  analysis at 20%   new version: 1 of 5 pods; available: 5   analysis Running, 2 ok, 0 errors
     20  analysis at 20%   new version: 1 of 5 pods; available: 5   analysis Running, 3 ok, 0 errors
     26  analysis at 20%   new version: 1 of 5 pods; available: 5   analysis Running, 4 ok, 0 errors
     31  analysis at 20%   new version: 1 of 5 pods; available: 5   analysis Running, 5 ok, 0 errors
     36  set weight 50%    new version: 2 of 5 pods; available: 5   analysis Successful, 6 ok, 0 errors
     40  set weight 50%    new version: 3 of 5 pods; available: 5   analysis Successful, 6 ok, 0 errors
     48  analysis at 50%   new version: 3 of 5 pods; available: 6   analysis Running, 0 ok, 0 errors
     52  analysis at 50%   new version: 3 of 5 pods; available: 6   analysis Running, 1 ok, 0 errors
     58  analysis at 50%   new version: 3 of 5 pods; available: 6   analysis Running, 2 ok, 0 errors
     62  analysis at 50%   new version: 3 of 5 pods; available: 6   analysis Running, 3 ok, 0 errors
     68  analysis at 50%   new version: 3 of 5 pods; available: 6   analysis Running, 4 ok, 0 errors
     72  analysis at 50%   new version: 3 of 5 pods; available: 6   analysis Running, 5 ok, 0 errors
     78  promoted (100%)   new version: 4 of 5 pods; available: 5   analysis Successful, 6 ok, 0 errors
     87  promoted (100%)   new version: 5 of 5 pods; available: 5   analysis Successful, 6 ok, 0 errors
     91  done: the new version is the stable one, on all 5 pods
```

Promoted 91 s after the change, with two analysis runs passed. What the client got meanwhile: 124 requests, 0 not 200.

```text
$ kubectl -n dev exec canary-demo-traffic -- curl -s http://podinfo-stable.prod.svc.cluster.local:9898/api/info | grep -E '"(message|version)"'
  "version": "6.17.0",
  "message": "prod, release 1",
```

Every analysis request reached a pod of release 1 (`7cc6c8b49b`) through the canary Service. Requests per pod, from the page title, where podinfo puts the pod's name:

```text
      9 podinfo-7cc6c8b49b-28fpv
      3 podinfo-7cc6c8b49b-6sdqk
```


## Release 2: a bad release, aborted on its own

The change: the page message again, and `PODINFO_UI_PATH=/srv/ui`, a folder this image does not have (podinfo keeps its page in ./ui). The pods start, `/healthz` and `/readyz` answer 200, so Kubernetes marks them Ready. The page answers 500.

```text
seconds  state
      1  set weight 20%    new version: 1 of 5 pods; available: 5   
```

The new version's pod, as soon as it was Ready (the table goes on below):

```text
$ kubectl -n prod get pods -l rollouts-pod-template-hash=766675d894
NAME                       READY   STATUS    RESTARTS   AGE
podinfo-766675d894-77kxf   1/1     Running   0          4s
$ curl -s -o /dev/null -w "%{http_code}" http://podinfo-canary.prod.svc.cluster.local:9898/readyz
200
$ curl -s -o /dev/null -w "%{http_code}" -A Mozilla/5.0 http://podinfo-canary.prod.svc.cluster.local:9898/
500
```

```text
seconds  state
     11  analysis at 20%   new version: 1 of 5 pods; available: 5   analysis Running, 0 ok, 1 errors
     19  analysis at 20%   new version: 1 of 5 pods; available: 5   analysis Running, 0 ok, 2 errors
     28  aborted           new version: 1 of 5 pods; available: 5   analysis Error, 0 ok, 3 errors
     33  aborted           new version: 0 of 5 pods; available: 5   analysis Error, 0 ok, 3 errors
     33  done: the new version has no pods left; the stable one has all 5
```

Aborted 28 s after the change; the pod of release 2 was gone 33 s after it. What the client got meanwhile: 44 requests, 2 not 200 (HTTP 500: 2). Release 1 kept serving throughout; only the one pod of release 2 answered 500, while it existed.

```text
$ kubectl -n prod get rollout podinfo -o jsonpath='{.status.message}'
RolloutAborted: Rollout aborted update to revision 9: Step-based analysis phase error/failed: Metric "page" assessed Error due to consecutiveErrors (3) > consecutiveErrorLimit (2): "Error Message: received non 2xx response code: 500"
```

```text
$ kubectl -n prod get analysisrun podinfo-766675d894-9-1 -o custom-columns='RUN:.metadata.name,PHASE:.status.phase,MEASUREMENTS:.status.metricResults[0].measurements[*].phase'
RUN                      PHASE   MEASUREMENTS
podinfo-766675d894-9-1   Error   Error,Error,Error
```

```text
$ kubectl -n prod get analysisrun podinfo-766675d894-9-1 -o jsonpath='{.status.message}'
Metric "page" assessed Error due to consecutiveErrors (3) > consecutiveErrorLimit (2): "Error Message: received non 2xx response code: 500"
```

```text
$ kubectl -n prod get pods -L rollouts-pod-template-hash
NAME                       READY   STATUS    RESTARTS   AGE     ROLLOUTS-POD-TEMPLATE-HASH
podinfo-7cc6c8b49b-28fpv   1/1     Running   0          2m15s   7cc6c8b49b
podinfo-7cc6c8b49b-6sdqk   1/1     Running   0          96s     7cc6c8b49b
podinfo-7cc6c8b49b-chmxl   1/1     Running   0          50s     7cc6c8b49b
podinfo-7cc6c8b49b-d58kx   1/1     Running   0          9s      7cc6c8b49b
podinfo-7cc6c8b49b-xvmlk   1/1     Running   0          100s    7cc6c8b49b
```

```text
$ kubectl -n argocd get application podinfo-prod -o jsonpath='{.status.sync.status}/{.status.health.status}'
OutOfSync/Degraded
```

Argo CD shows prod Degraded: the Rollout still asks for release 2, which it refused to roll out. When the bad release came from Git, the fix is a `git revert` of that commit and a sync: docs/revert-demo.md shows it once. Here the change was made directly, so syncing prod to Git is enough.


## Back to Git: make sync-prod

Git still declares the original page message. Syncing prod applies it: a third release, through the same steps.

```text
seconds  state
      6  set weight 20%    new version: 0 of 5 pods; available: 5   
      8  set weight 20%    new version: 1 of 5 pods; available: 5   
     10  analysis at 20%   new version: 1 of 5 pods; available: 5   analysis Running, 0 ok, 0 errors
     14  analysis at 20%   new version: 1 of 5 pods; available: 5   analysis Running, 1 ok, 0 errors
     20  analysis at 20%   new version: 1 of 5 pods; available: 5   analysis Running, 2 ok, 0 errors
     24  analysis at 20%   new version: 1 of 5 pods; available: 5   analysis Running, 3 ok, 0 errors
     30  analysis at 20%   new version: 1 of 5 pods; available: 5   analysis Running, 4 ok, 0 errors
     34  analysis at 20%   new version: 1 of 5 pods; available: 5   analysis Running, 5 ok, 0 errors
     40  set weight 50%    new version: 2 of 5 pods; available: 5   analysis Successful, 6 ok, 0 errors
     48  set weight 50%    new version: 3 of 5 pods; available: 5   analysis Successful, 6 ok, 0 errors
     54  set weight 50%    new version: 3 of 5 pods; available: 5   analysis Running, 0 ok, 0 errors
     56  analysis at 50%   new version: 3 of 5 pods; available: 6   analysis Running, 0 ok, 0 errors
     58  analysis at 50%   new version: 3 of 5 pods; available: 6   analysis Running, 1 ok, 0 errors
     64  analysis at 50%   new version: 3 of 5 pods; available: 6   analysis Running, 2 ok, 0 errors
     69  analysis at 50%   new version: 3 of 5 pods; available: 6   analysis Running, 3 ok, 0 errors
     73  analysis at 50%   new version: 3 of 5 pods; available: 6   analysis Running, 4 ok, 0 errors
     79  analysis at 50%   new version: 3 of 5 pods; available: 6   analysis Running, 5 ok, 0 errors
     83  analysis at 50%   new version: 3 of 5 pods; available: 6   analysis Successful, 6 ok, 0 errors
     85  promoted (100%)   new version: 4 of 5 pods; available: 5   analysis Successful, 6 ok, 0 errors
     91  promoted (100%)   new version: 5 of 5 pods; available: 5   analysis Successful, 6 ok, 0 errors
     95  done: the new version is the stable one, on all 5 pods
```

Promoted 95 s after the sync started. What the client got meanwhile: 131 requests, 0 not 200.

```text
$ kubectl -n argocd get application podinfo-prod -o jsonpath='{.status.sync.status}/{.status.health.status}'
Synced/Healthy
```

