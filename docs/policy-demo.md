# Policy demo

Recorded by `make policy-demo` (scripts/policy-demo.sh) on 2026-12-06 14:30 UTC: kind, Kubernetes 1.37.0, Argo CD v3.6.4, Kyverno v1.20.0,
Conftest v0.71.1, Checkov 3.4.14.

A Deployment with three mistakes (the image tag latest, no resource limits, a privileged container) is
stopped three times: Kyverno refuses it in prod, and the Conftest and Checkov checks that CI runs on every pull
request fail it. The same Deployment with the mistakes fixed passes all three. A Rollout gets the same checks, and
so does every namespace that is not a system one: whoami's, and one created by hand with no env label. The demo
leaves nothing behind: the bad resources are refused, the other cluster steps are server-side dry runs, and the
namespace it creates is deleted.

## The three mistakes

`examples/policy-demo/bad-deployment.yaml` is `examples/policy-demo/fixed-deployment.yaml` with three changes:

```diff
@@ -26,7 +26,7 @@
           type: RuntimeDefault
       containers:
         - name: podinfo
-          image: ghcr.io/stefanprodan/podinfo:6.17.0@sha256:fa2f27c1a8561097e5144bfc0853eba6054d743b68b03de4cad4675616ddefb0
+          image: ghcr.io/stefanprodan/podinfo:latest
           ports:
             - name: http
               containerPort: 9898
@@ -42,11 +42,8 @@
             requests:
               cpu: 50m
               memory: 64Mi
-            limits:
-              cpu: 250m
-              memory: 128Mi
           securityContext:
-            allowPrivilegeEscalation: false
+            privileged: true
             readOnlyRootFilesystem: true
             capabilities:
               drop:
```


## Kyverno in the cluster

prod enforces the policies: the API server refuses the Deployment and returns each policy's message.

```text
$ kubectl apply -f examples/policy-demo/bad-deployment.yaml
Error from server: error when creating "examples/policy-demo/bad-deployment.yaml": admission webhook "vpol.validate.kyverno.svc-fail-2815b249" denied the request: Policy disallow-privileged-host-path-prod failed: Remove securityContext.privileged: true from container(s) podinfo. If a container needs one specific kernel capability, add only that one under securityContext.capabilities.add.; Policy require-requests-limits-prod failed: Set resources.requests and resources.limits for both cpu and memory on container(s) podinfo, for example requests cpu: 50m and memory: 64Mi, limits cpu: 250m and memory: 128Mi, sized from what the container really uses.; Policy disallow-latest-tag-prod failed: Use a version tag or a digest, for example nginx:1.27.3 or nginx@sha256:<digest>, instead of latest or no tag for: podinfo (ghcr.io/stefanprodan/podinfo:latest).
```

dev audits the same policies: the Deployment is let through, with the same messages as warnings (shown on a server-side dry run, so nothing is stored).

```text
$ sed 's/namespace: prod/namespace: dev/' examples/policy-demo/bad-deployment.yaml | kubectl apply --dry-run=server -f -
Warning: Policy require-requests-limits-dev failed: Set resources.requests and resources.limits for both cpu and memory on container(s) podinfo, for example requests cpu: 50m and memory: 64Mi, limits cpu: 250m and memory: 128Mi, sized from what the container really uses.
Warning: Policy disallow-latest-tag-dev failed: Use a version tag or a digest, for example nginx:1.27.3 or nginx@sha256:<digest>, instead of latest or no tag for: podinfo (ghcr.io/stefanprodan/podinfo:latest).
Warning: Policy disallow-privileged-host-path-dev failed: Remove securityContext.privileged: true from container(s) podinfo. If a container needs one specific kernel capability, add only that one under securityContext.capabilities.add.
deployment.apps/policy-demo created (server dry run)
```

The fixed Deployment passes every policy in prod (a dry run: prod only runs what Git declares).

```text
$ kubectl apply --dry-run=server -f examples/policy-demo/fixed-deployment.yaml
deployment.apps/policy-demo created (server dry run)
```


## Conftest

The same five rules in Rego. CI runs them on the rendered manifests of every pull request; here they run on the demo files.

```text
$ conftest test --policy policies/conftest --namespace workloads --no-color examples/policy-demo/bad-deployment.yaml
FAIL - examples/policy-demo/bad-deployment.yaml - workloads - Deployment policy-demo: container podinfo has no resources limits.cpu, limits.memory. Set resources.requests and resources.limits for both cpu and memory, sized from what the container really uses.
FAIL - examples/policy-demo/bad-deployment.yaml - workloads - Deployment policy-demo: container podinfo is privileged. Remove securityContext.privileged: true; if it needs one specific kernel capability, add only that one under securityContext.capabilities.add.
FAIL - examples/policy-demo/bad-deployment.yaml - workloads - Deployment policy-demo: container podinfo uses ghcr.io/stefanprodan/podinfo:latest. Use a version tag or a digest, for example nginx:1.27.3 or nginx@sha256:<digest>, instead of latest or no tag.

9 tests, 6 passed, 0 warnings, 3 failures, 0 exceptions
```

```text
$ conftest test --policy policies/conftest --namespace workloads --no-color examples/policy-demo/fixed-deployment.yaml

9 tests, 9 passed, 0 warnings, 0 failures, 0 exceptions
```


## Checkov

Checkov's own Kubernetes checks, which CI also runs on every pull request. They overlap with the policies and add their own (a digest, privilege escalation).

```text
$ checkov --framework kubernetes -f examples/policy-demo/bad-deployment.yaml -f examples/policy-demo/networkpolicy.yaml --compact --quiet --skip-download
kubernetes scan results:

Passed checks: 83, Failed checks: 6, Skipped checks: 0

Check: CKV_K8S_16: "Container should not be privileged"
	FAILED for resource: Deployment.prod.policy-demo
	File: /examples/policy-demo/bad-deployment.yaml:3-52
Check: CKV_K8S_11: "CPU limits should be set"
	FAILED for resource: Deployment.prod.policy-demo
	File: /examples/policy-demo/bad-deployment.yaml:3-52
Check: CKV_K8S_20: "Containers should not run with allowPrivilegeEscalation"
	FAILED for resource: Deployment.prod.policy-demo
	File: /examples/policy-demo/bad-deployment.yaml:3-52
Check: CKV_K8S_43: "Image should use digest"
	FAILED for resource: Deployment.prod.policy-demo
	File: /examples/policy-demo/bad-deployment.yaml:3-52
Check: CKV_K8S_13: "Memory limits should be set"
	FAILED for resource: Deployment.prod.policy-demo
	File: /examples/policy-demo/bad-deployment.yaml:3-52
Check: CKV_K8S_14: "Image Tag should be fixed - not latest or blank"
	FAILED for resource: Deployment.prod.policy-demo
	File: /examples/policy-demo/bad-deployment.yaml:3-52
```

```text
$ checkov --framework kubernetes -f examples/policy-demo/fixed-deployment.yaml -f examples/policy-demo/networkpolicy.yaml --compact --quiet --skip-download
kubernetes scan results:

Passed checks: 89, Failed checks: 0, Skipped checks: 0
```


## A Rollout gets the same checks

prod runs podinfo as an Argo Rollouts Rollout. `examples/policy-demo/bad-rollout.yaml` is the bad Deployment as a Rollout, with the same three mistakes; `examples/policy-demo/fixed-rollout.yaml` is the fixed one.

```text
$ kubectl apply -f examples/policy-demo/bad-rollout.yaml
Error from server: error when creating "examples/policy-demo/bad-rollout.yaml": admission webhook "vpol.validate.kyverno.svc-fail-2815b249" denied the request: Policy require-requests-limits-prod failed: Set resources.requests and resources.limits for both cpu and memory on container(s) podinfo, for example requests cpu: 50m and memory: 64Mi, limits cpu: 250m and memory: 128Mi, sized from what the container really uses.; Policy disallow-latest-tag-prod failed: Use a version tag or a digest, for example nginx:1.27.3 or nginx@sha256:<digest>, instead of latest or no tag for: podinfo (ghcr.io/stefanprodan/podinfo:latest).; Policy disallow-privileged-host-path-prod failed: Remove securityContext.privileged: true from container(s) podinfo. If a container needs one specific kernel capability, add only that one under securityContext.capabilities.add.
```

```text
$ kubectl apply --dry-run=server -f examples/policy-demo/fixed-rollout.yaml
rollout.argoproj.io/policy-demo created (server dry run)
```

```text
$ conftest test --policy policies/conftest --namespace workloads --no-color examples/policy-demo/bad-rollout.yaml
FAIL - examples/policy-demo/bad-rollout.yaml - workloads - Rollout policy-demo: container podinfo has no resources limits.cpu, limits.memory. Set resources.requests and resources.limits for both cpu and memory, sized from what the container really uses.
FAIL - examples/policy-demo/bad-rollout.yaml - workloads - Rollout policy-demo: container podinfo is privileged. Remove securityContext.privileged: true; if it needs one specific kernel capability, add only that one under securityContext.capabilities.add.
FAIL - examples/policy-demo/bad-rollout.yaml - workloads - Rollout policy-demo: container podinfo uses ghcr.io/stefanprodan/podinfo:latest. Use a version tag or a digest, for example nginx:1.27.3 or nginx@sha256:<digest>, instead of latest or no tag.

9 tests, 6 passed, 0 warnings, 3 failures, 0 exceptions
```

```text
$ conftest test --policy policies/conftest --namespace workloads --no-color examples/policy-demo/fixed-rollout.yaml

9 tests, 9 passed, 0 warnings, 0 failures, 0 exceptions
```

Checkov has no Argo Rollouts support: it skips kind Rollout, containers and all. The bad Rollout passes: nothing is printed (--quiet shows only failures) and the exit code is 0.

```text
$ checkov --framework kubernetes -f examples/policy-demo/bad-rollout.yaml -f examples/policy-demo/networkpolicy.yaml --compact --quiet --skip-download; echo "exit code $?"

exit code 0
```

So CI gives Checkov each Rollout as a Deployment with the same pod template (scripts/policy-check.sh), and its container checks apply:

```text
$ sed -E 's/^kind: Rollout$/kind: Deployment/' examples/policy-demo/bad-rollout.yaml > .cache/bad-rollout.yaml && checkov --framework kubernetes -f .cache/bad-rollout.yaml -f examples/policy-demo/networkpolicy.yaml --compact --quiet --skip-download
kubernetes scan results:

Passed checks: 83, Failed checks: 6, Skipped checks: 0

Check: CKV_K8S_16: "Container should not be privileged"
	FAILED for resource: Deployment.prod.policy-demo
	File: /.cache/bad-rollout.yaml:4-58
Check: CKV_K8S_11: "CPU limits should be set"
	FAILED for resource: Deployment.prod.policy-demo
	File: /.cache/bad-rollout.yaml:4-58
Check: CKV_K8S_20: "Containers should not run with allowPrivilegeEscalation"
	FAILED for resource: Deployment.prod.policy-demo
	File: /.cache/bad-rollout.yaml:4-58
Check: CKV_K8S_43: "Image should use digest"
	FAILED for resource: Deployment.prod.policy-demo
	File: /.cache/bad-rollout.yaml:4-58
Check: CKV_K8S_13: "Memory limits should be set"
	FAILED for resource: Deployment.prod.policy-demo
	File: /.cache/bad-rollout.yaml:4-58
Check: CKV_K8S_14: "Image Tag should be fixed - not latest or blank"
	FAILED for resource: Deployment.prod.policy-demo
	File: /.cache/bad-rollout.yaml:4-58
```

```text
$ sed -E 's/^kind: Rollout$/kind: Deployment/' examples/policy-demo/fixed-rollout.yaml > .cache/fixed-rollout.yaml && checkov --framework kubernetes -f .cache/fixed-rollout.yaml -f examples/policy-demo/networkpolicy.yaml --compact --quiet --skip-download
kubernetes scan results:

Passed checks: 89, Failed checks: 0, Skipped checks: 0
```


## Every namespace, with no policy edit

The policies cover every namespace except the system ones. The env label of a namespace picks the rules: dev's warn, prod's refuse, and a namespace with no env label gets prod's. whoami, a second team's app, has its own namespace in each environment; nothing in policies/ names it.

```text
$ kubectl get namespaces -L gitops-platform/env
NAME                 STATUS   AGE     ENV
argo-rollouts        Active   9m10s   
argocd               Active   11m     
default              Active   11m     
dev                  Active   9m14s   dev
kube-node-lease      Active   11m     
kube-public          Active   11m     
kube-system          Active   11m     
kyverno              Active   9m13s   
local-path-storage   Active   11m     
prod                 Active   3m50s   prod
whoami-dev           Active   8m58s   dev
whoami-prod          Active   3m21s   prod
```

```text
$ sed 's/namespace: prod/namespace: whoami-prod/' examples/policy-demo/bad-deployment.yaml | kubectl apply -f -
Error from server: error when creating "STDIN": admission webhook "vpol.validate.kyverno.svc-fail-2815b249" denied the request: Policy disallow-privileged-host-path-prod failed: Remove securityContext.privileged: true from container(s) podinfo. If a container needs one specific kernel capability, add only that one under securityContext.capabilities.add.; Policy require-requests-limits-prod failed: Set resources.requests and resources.limits for both cpu and memory on container(s) podinfo, for example requests cpu: 50m and memory: 64Mi, limits cpu: 250m and memory: 128Mi, sized from what the container really uses.; Policy disallow-latest-tag-prod failed: Use a version tag or a digest, for example nginx:1.27.3 or nginx@sha256:<digest>, instead of latest or no tag for: podinfo (ghcr.io/stefanprodan/podinfo:latest).
```

```text
$ sed 's/namespace: prod/namespace: whoami-dev/' examples/policy-demo/bad-deployment.yaml | kubectl apply --dry-run=server -f -
Warning: Policy disallow-latest-tag-dev failed: Use a version tag or a digest, for example nginx:1.27.3 or nginx@sha256:<digest>, instead of latest or no tag for: podinfo (ghcr.io/stefanprodan/podinfo:latest).
Warning: Policy disallow-privileged-host-path-dev failed: Remove securityContext.privileged: true from container(s) podinfo. If a container needs one specific kernel capability, add only that one under securityContext.capabilities.add.
Warning: Policy require-requests-limits-dev failed: Set resources.requests and resources.limits for both cpu and memory on container(s) podinfo, for example requests cpu: 50m and memory: 64Mi, limits cpu: 250m and memory: 128Mi, sized from what the container really uses.
deployment.apps/policy-demo created (server dry run)
```

A namespace someone creates by hand, with no env label: prod's rules apply.

```text
$ kubectl create namespace new-team
namespace/new-team created
```

```text
$ sed 's/namespace: prod/namespace: new-team/' examples/policy-demo/bad-deployment.yaml | kubectl apply -f -
Error from server: error when creating "STDIN": admission webhook "vpol.validate.kyverno.svc-fail-2815b249" denied the request: Policy disallow-privileged-host-path-prod failed: Remove securityContext.privileged: true from container(s) podinfo. If a container needs one specific kernel capability, add only that one under securityContext.capabilities.add.; Policy require-requests-limits-prod failed: Set resources.requests and resources.limits for both cpu and memory on container(s) podinfo, for example requests cpu: 50m and memory: 64Mi, limits cpu: 250m and memory: 128Mi, sized from what the container really uses.; Policy disallow-latest-tag-prod failed: Use a version tag or a digest, for example nginx:1.27.3 or nginx@sha256:<digest>, instead of latest or no tag for: podinfo (ghcr.io/stefanprodan/podinfo:latest).
```

A system namespace is not checked at all: the policies skip it, and so do Kyverno's webhooks, so that Kyverno can never stop the tools that run the cluster. Only cluster admins should be able to create anything there (RBAC).

```text
$ sed 's/namespace: prod/namespace: kube-system/' examples/policy-demo/bad-deployment.yaml | kubectl apply --dry-run=server -f -
deployment.apps/policy-demo created (server dry run)
```

