# A rule the cluster cannot check: when the API server admits a Deployment or a Rollout it sees that one object, not
# the PodDisruptionBudget that may arrive a moment later in the same sync. conftest sees every rendered prod manifest
# at once (run with --combine: input is a list of {path, contents}, one entry per document).
package prod

documents := [entry.contents | some entry in input]

# Workloads that serve requests from several replicas: Deployments, and Argo Rollouts' Rollouts.
serving_kinds := {"Deployment", "Rollout"}

# The namespaces the manifests declare as dev. Every other namespace counts as prod, including one the manifests do
# not declare or that has no env label: the same rule as the Kyverno policies (policies/kyverno/overlays/prod).
dev_namespaces contains d.metadata.name if {
	some d in documents
	d.kind == "Namespace"
	object.get(d, ["metadata", "labels", "gitops-platform/env"], "") == "dev"
}

deny contains msg if {
	some d in documents
	d.kind in serving_kinds
	namespace := object.get(d, ["metadata", "namespace"], "default")
	not namespace in dev_namespaces
	not covered_by_pdb(d, namespace)
	msg := sprintf(
		"%s %s/%s has no PodDisruptionBudget. Add one whose selector matches its pods, for example maxUnavailable: 1, so that a node drain or an upgrade keeps it serving.",
		[d.kind, namespace, d.metadata.name],
	)
}

# A PodDisruptionBudget in the same namespace whose matchLabels all appear on the workload's pods.
covered_by_pdb(d, namespace) if {
	some p in documents
	p.kind == "PodDisruptionBudget"
	object.get(p, ["metadata", "namespace"], "default") == namespace
	selector := object.get(p, ["spec", "selector", "matchLabels"], {})
	count(selector) > 0
	pod_labels := object.get(d, ["spec", "template", "metadata", "labels"], {})
	every key, value in selector {
		pod_labels[key] == value
	}
}
