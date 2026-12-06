# Unit tests for workloads.rego (conftest verify): a compliant Deployment passes, and each change that breaks one rule
# is denied by that rule alone.
package workloads_test

import data.workloads

good_deployment := {
	"apiVersion": "apps/v1",
	"kind": "Deployment",
	"metadata": {"name": "web"},
	"spec": {
		"selector": {"matchLabels": {"app.kubernetes.io/name": "web"}},
		"template": {
			"metadata": {"labels": {"app.kubernetes.io/name": "web", "owner": "team-web"}},
			"spec": {
				"securityContext": {"runAsNonRoot": true, "runAsUser": 10001},
				"containers": [{
					"name": "web",
					"image": "nginx:1.27.3",
					"resources": {
						"requests": {"cpu": "50m", "memory": "64Mi"},
						"limits": {"cpu": "250m", "memory": "128Mi"},
					},
				}],
			},
		},
	},
}

# good_deployment with JSON patch operations applied
changed(ops) := json.patch(good_deployment, ops)

container := "/spec/template/spec/containers/0"

# The only message for this input, which must contain the given text.
denied_once(resource, text) if {
	denies := workloads.deny with input as resource
	count(denies) == 1
	some msg in denies
	contains(msg, text)
}

test_compliant_deployment_passes if {
	count(workloads.deny) == 0 with input as good_deployment
}

test_compliant_cronjob_passes if {
	cronjob := {
		"kind": "CronJob",
		"metadata": {"name": "report"},
		"spec": {"jobTemplate": {"spec": {"template": good_deployment.spec.template}}},
	}
	count(workloads.deny) == 0 with input as cronjob
}

# good_deployment as an Argo Rollouts Rollout, as prod runs podinfo.
good_rollout := object.union(good_deployment, {
	"apiVersion": "argoproj.io/v1alpha1",
	"kind": "Rollout",
	"spec": {"strategy": {"canary": {"steps": [{"setWeight": 20}, {"pause": {"duration": "30s"}}]}}},
})

test_compliant_rollout_passes if {
	count(workloads.deny) == 0 with input as good_rollout
}

test_rollout_checked_like_a_deployment if {
	bad := json.patch(good_rollout, [{"op": "add", "path": "/spec/template/spec/containers/0/securityContext", "value": {"privileged": true}}])
	denied_once(bad, "Rollout web: container web is privileged")
}

test_rollout_labels_on_its_pod_template if {
	bad := json.patch(good_rollout, [{"op": "remove", "path": "/spec/template/metadata/labels/owner"}])
	denied_once(bad, "Rollout web: the pods have no owner label. Add it, with a non-empty value, to spec.template.metadata.labels")
}

test_other_kinds_are_ignored if {
	count(workloads.deny) == 0 with input as {"kind": "Service", "metadata": {"name": "web"}, "spec": {}}
}

test_latest_tag_denied if {
	denied_once(changed([{"op": "replace", "path": concat("", [container, "/image"]), "value": "nginx:latest"}]), "uses nginx:latest")
}

test_untagged_image_denied if {
	denied_once(changed([{"op": "replace", "path": concat("", [container, "/image"]), "value": "nginx"}]), "uses nginx.")
}

test_registry_port_is_not_a_tag if {
	denied_once(
		changed([{"op": "replace", "path": concat("", [container, "/image"]), "value": "localhost:5000/web"}]),
		"uses localhost:5000/web",
	)
}

test_digest_and_registry_port_with_tag_pass if {
	every image in ["nginx@sha256:0f3a9b2c1d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8", "localhost:5000/web:2.4.1"] {
		count(workloads.deny) == 0 with input as changed([{"op": "replace", "path": concat("", [container, "/image"]), "value": image}])
	}
}

test_missing_limits_denied if {
	denied_once(changed([{"op": "remove", "path": concat("", [container, "/resources/limits"])}]), "no resources limits.cpu, limits.memory")
}

test_init_container_without_resources_denied if {
	init := {"name": "migrate", "image": "busybox:1.37.0"}
	denied_once(changed([{"op": "add", "path": "/spec/template/spec/initContainers", "value": [init]}]), "container migrate has no resources")
}

test_privileged_denied if {
	denied_once(
		changed([{"op": "add", "path": concat("", [container, "/securityContext"]), "value": {"privileged": true}}]),
		"container web is privileged",
	)
}

test_host_path_denied if {
	volume := {"name": "node-logs", "hostPath": {"path": "/var/log"}}
	denied_once(changed([{"op": "add", "path": "/spec/template/spec/volumes", "value": [volume]}]), "volume node-logs is a hostPath")
}

test_missing_owner_label_denied if {
	denied_once(
		changed([{"op": "remove", "path": "/spec/template/metadata/labels/owner"}]),
		"no owner label. Add it, with a non-empty value, to spec.template.metadata.labels",
	)
}

test_empty_owner_label_denied if {
	denied_once(changed([{"op": "replace", "path": "/spec/template/metadata/labels/owner", "value": ""}]), "no owner label")
}

test_run_as_non_root_unset_denied if {
	denied_once(changed([{"op": "remove", "path": "/spec/template/spec/securityContext/runAsNonRoot"}]), "container web may run as root")
}

test_run_as_user_zero_denied if {
	denied_once(
		changed([{"op": "add", "path": concat("", [container, "/securityContext"]), "value": {"runAsUser": 0}}]),
		"container web sets runAsUser: 0",
	)
}

test_pod_allowing_root_denied_even_if_container_opts_out if {
	denied_once(
		changed([
			{"op": "replace", "path": "/spec/template/spec/securityContext/runAsNonRoot", "value": false},
			{"op": "add", "path": concat("", [container, "/securityContext"]), "value": {"runAsNonRoot": true}},
		]),
		"the pod sets securityContext.runAsNonRoot: false",
	)
}
