# Policy demo

Recorded by `make policy-demo` (scripts/policy-demo.sh) on 2026-12-06 08:00 UTC: kind, Kubernetes 1.37.0, Argo CD v3.6.4, Kyverno v1.20.0,
Conftest v0.71.1, Checkov 3.4.14.

A Deployment with three mistakes (the image tag latest, no resource limits, a privileged container) is
stopped three times: Kyverno refuses it in prod, and the Conftest and Checkov checks that CI runs on every pull
request fail it. The same Deployment with the mistakes fixed passes all three. The demo leaves nothing behind: the bad
Deployment is refused, and the other cluster steps are server-side dry runs.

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
Error from server: error when creating "examples/policy-demo/bad-deployment.yaml": admission webhook "vpol.validate.kyverno.svc-fail-40e2a66d" denied the request: Policy require-requests-limits-prod failed: Set resources.requests and resources.limits for both cpu and memory on container(s) podinfo, for example requests cpu: 50m and memory: 64Mi, limits cpu: 250m and memory: 128Mi, sized from what the container really uses.; Policy disallow-latest-tag-prod failed: Use a version tag or a digest, for example nginx:1.27.3 or nginx@sha256:<digest>, instead of latest or no tag for: podinfo (ghcr.io/stefanprodan/podinfo:latest).; Policy disallow-privileged-host-path-prod failed: Remove securityContext.privileged: true from container(s) podinfo. If a container needs one specific kernel capability, add only that one under securityContext.capabilities.add.
```

dev audits the same policies: the Deployment is let through, with the same messages as warnings (shown on a server-side dry run, so nothing is stored).

```text
$ sed 's/namespace: prod/namespace: dev/' examples/policy-demo/bad-deployment.yaml | kubectl apply --dry-run=server -f -
Warning: Policy require-requests-limits-dev failed: Set resources.requests and resources.limits for both cpu and memory on container(s) podinfo, for example requests cpu: 50m and memory: 64Mi, limits cpu: 250m and memory: 128Mi, sized from what the container really uses.
Warning: Policy disallow-privileged-host-path-dev failed: Remove securityContext.privileged: true from container(s) podinfo. If a container needs one specific kernel capability, add only that one under securityContext.capabilities.add.
Warning: Policy disallow-latest-tag-dev failed: Use a version tag or a digest, for example nginx:1.27.3 or nginx@sha256:<digest>, instead of latest or no tag for: podinfo (ghcr.io/stefanprodan/podinfo:latest).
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

