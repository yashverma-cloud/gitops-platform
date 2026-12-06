# The five workload rules of policies/kyverno, checked in CI on the rendered manifests before anyone reviews them.
# conftest evaluates one document at a time; every message names the resource and says what to change.
package workloads

# Where the pod is described: a Pod itself, a controller's pod template, or a CronJob's job template. An Argo
# Rollouts Rollout has a pod template like a Deployment's.
templated_kinds := {"Deployment", "StatefulSet", "DaemonSet", "Job", "Rollout"}

pod := input if input.kind == "Pod"

pod := input.spec.template if input.kind in templated_kinds

pod := input.spec.jobTemplate.spec.template if input.kind == "CronJob"

pod_spec := pod.spec

labels_path := "metadata.labels" if input.kind == "Pod"

labels_path := "spec.jobTemplate.spec.template.metadata.labels" if input.kind == "CronJob"

labels_path := "spec.template.metadata.labels" if input.kind in templated_kinds

resource := sprintf("%s %s", [input.kind, input.metadata.name])

# Containers and init containers. Ephemeral containers (kubectl debug) cannot set resources, so the requests and
# limits rule leaves them out; the other rules include them.
regular_containers := array.concat(object.get(pod_spec, "containers", []), object.get(pod_spec, "initContainers", []))

all_containers := array.concat(regular_containers, object.get(pod_spec, "ephemeralContainers", []))

# disallow-latest-tag
deny contains msg if {
	some c in all_containers
	not pinned(c.image)
	msg := sprintf(
		"%s: container %s uses %s. Use a version tag or a digest, for example nginx:1.27.3 or nginx@sha256:<digest>, instead of latest or no tag.",
		[resource, c.name, c.image],
	)
}

pinned(image) if contains(image, "@")

# A tag follows the last ':' in the last path segment, so a registry port (localhost:5000/app) is not one.
pinned(image) if {
	not endswith(image, ":latest")
	segments := split(image, "/")
	contains(segments[count(segments) - 1], ":")
}

# require-requests-limits
deny contains msg if {
	some c in regular_containers
	missing := [sprintf("%s.%s", [section, name]) |
		some section in ["requests", "limits"]
		some name in ["cpu", "memory"]
		object.get(c, ["resources", section, name], null) == null
	]
	count(missing) > 0
	msg := sprintf(
		"%s: container %s has no resources %s. Set resources.requests and resources.limits for both cpu and memory, sized from what the container really uses.",
		[resource, c.name, concat(", ", missing)],
	)
}

# disallow-privileged-host-path
deny contains msg if {
	some c in all_containers
	object.get(c, ["securityContext", "privileged"], false) == true
	msg := sprintf(
		"%s: container %s is privileged. Remove securityContext.privileged: true; if it needs one specific kernel capability, add only that one under securityContext.capabilities.add.",
		[resource, c.name],
	)
}

deny contains msg if {
	some v in object.get(pod_spec, "volumes", [])
	v.hostPath
	msg := sprintf(
		"%s: volume %s is a hostPath volume. Use an emptyDir, configMap, secret or persistentVolumeClaim volume instead.",
		[resource, v.name],
	)
}

# require-labels
deny contains msg if {
	some label in ["app.kubernetes.io/name", "owner"]
	object.get(pod, ["metadata", "labels", label], "") == ""
	msg := sprintf("%s: the pods have no %s label. Add it, with a non-empty value, to %s.", [resource, label, labels_path])
}

# require-run-as-non-root
deny contains msg if {
	object.get(pod_spec, ["securityContext", "runAsNonRoot"], true) == false
	msg := sprintf("%s: the pod sets securityContext.runAsNonRoot: false. Set it to true.", [resource])
}

deny contains msg if {
	some c in all_containers
	pod_setting := object.get(pod_spec, ["securityContext", "runAsNonRoot"], false)
	object.get(c, ["securityContext", "runAsNonRoot"], pod_setting) != true
	msg := sprintf(
		"%s: container %s may run as root. Set securityContext.runAsNonRoot: true (once in the pod securityContext covers every container), and run the image as a non-root user: USER in the Dockerfile, or securityContext.runAsUser above 0.",
		[resource, c.name],
	)
}

deny contains msg if {
	object.get(pod_spec, ["securityContext", "runAsUser"], 1) == 0
	msg := sprintf("%s: the pod sets runAsUser: 0, which is root. Set a non-zero UID, or remove runAsUser to use the image user.", [resource])
}

deny contains msg if {
	some c in all_containers
	object.get(c, ["securityContext", "runAsUser"], 1) == 0
	msg := sprintf(
		"%s: container %s sets runAsUser: 0, which is root. Set a non-zero UID, or remove runAsUser to use the image user.",
		[resource, c.name],
	)
}
