# Unit tests for prod.rego (conftest verify). Input is shaped as conftest --combine passes it.
package prod_test

import data.prod

deployment(namespace) := {
	"kind": "Deployment",
	"metadata": {"name": "web", "namespace": namespace},
	"spec": {"template": {"metadata": {"labels": {"app.kubernetes.io/name": "web", "owner": "team-web"}}}},
}

rollout(namespace) := object.union(deployment(namespace), {"apiVersion": "argoproj.io/v1alpha1", "kind": "Rollout"})

namespace(name, labels) := {"kind": "Namespace", "metadata": {"name": name, "labels": labels}}

pdb(namespace, match_labels) := {
	"kind": "PodDisruptionBudget",
	"metadata": {"name": "web", "namespace": namespace},
	"spec": {"minAvailable": 1, "selector": {"matchLabels": match_labels}},
}

combined(documents) := [{"path": "rendered.yaml", "contents": d} | some d in documents]

test_deployment_with_matching_pdb_passes if {
	count(prod.deny) == 0 with input as combined([deployment("prod"), pdb("prod", {"app.kubernetes.io/name": "web"})])
}

test_deployment_without_pdb_denied if {
	denies := prod.deny with input as combined([deployment("prod")])
	count(denies) == 1
	some msg in denies
	contains(msg, "Deployment prod/web has no PodDisruptionBudget")
}

test_pdb_for_other_pods_does_not_count if {
	count(prod.deny) == 1 with input as combined([deployment("prod"), pdb("prod", {"app.kubernetes.io/name": "api"})])
}

test_pdb_in_another_namespace_does_not_count if {
	count(prod.deny) == 1 with input as combined([deployment("prod"), pdb("dev", {"app.kubernetes.io/name": "web"})])
}

test_rollout_without_pdb_denied if {
	denies := prod.deny with input as combined([namespace("prod", {"gitops-platform/env": "prod"}), rollout("prod")])
	count(denies) == 1
	some msg in denies
	contains(msg, "Rollout prod/web has no PodDisruptionBudget")
}

test_rollout_with_matching_pdb_passes if {
	count(prod.deny) == 0 with input as combined([rollout("prod"), pdb("prod", {"app.kubernetes.io/name": "web"})])
}

test_dev_namespace_needs_no_pdb if {
	count(prod.deny) == 0 with input as combined([namespace("dev", {"gitops-platform/env": "dev"}), deployment("dev")])
}

# Like the Kyverno policies: only a namespace labelled dev is dev.
test_namespace_without_env_label_counts_as_prod if {
	count(prod.deny) == 1 with input as combined([namespace("new-team", {}), deployment("new-team")])
}

test_undeclared_namespace_counts_as_prod if {
	count(prod.deny) == 1 with input as combined([deployment("new-team")])
}
