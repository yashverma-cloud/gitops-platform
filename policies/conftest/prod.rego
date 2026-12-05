# A rule the cluster cannot check: when the API server admits a Deployment it sees that one object, not the
# PodDisruptionBudget that may arrive a moment later in the same sync. conftest sees the whole rendered overlay at
# once (run with --combine: input is a list of {path, contents}, one entry per document).
package prod

documents := [entry.contents | some entry in input]

deny contains msg if {
	some d in documents
	d.kind == "Deployment"
	object.get(d, ["metadata", "namespace"], "") == "prod"
	not covered_by_pdb(d)
	msg := sprintf(
		"Deployment %s/%s has no PodDisruptionBudget. Add one whose selector matches its pods, for example minAvailable: 1, so that a node drain or an upgrade keeps it serving.",
		[d.metadata.namespace, d.metadata.name],
	)
}

# A PodDisruptionBudget in the same namespace whose matchLabels all appear on the Deployment's pods.
covered_by_pdb(d) if {
	some p in documents
	p.kind == "PodDisruptionBudget"
	object.get(p, ["metadata", "namespace"], "") == d.metadata.namespace
	selector := object.get(p, ["spec", "selector", "matchLabels"], {})
	count(selector) > 0
	pod_labels := object.get(d, ["spec", "template", "metadata", "labels"], {})
	every key, value in selector {
		pod_labels[key] == value
	}
}
