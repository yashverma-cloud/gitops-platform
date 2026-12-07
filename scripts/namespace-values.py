#!/usr/bin/env python3
"""Prints a Kyverno CLI values file that gives each Namespace in the given manifests its labels.

The Kyverno CLI does not read Namespace objects from the resources it checks. Without this file every namespace looks
unlabelled to it, so the policies, which pick their namespaces by label (policies/kyverno), would be checked against
the wrong ones. kubernetes.io/metadata.name is added as the API server adds it to every namespace.
Usage: namespace-values.py <manifest>... > values.yaml      Needs PyYAML (installed with yamllint and Checkov).
"""
import pathlib
import sys

import yaml


def main(*manifests: str) -> None:
    namespaces = []
    for manifest in manifests:
        for doc in yaml.safe_load_all(pathlib.Path(manifest).read_text()):
            if doc and doc.get("kind") == "Namespace":
                name = doc["metadata"]["name"]
                labels = {**doc["metadata"].get("labels", {}), "kubernetes.io/metadata.name": name}
                namespaces.append({"name": name, "labels": labels})
    if not namespaces:
        sys.exit(f"no Namespace in {', '.join(manifests)}")
    values = {
        "apiVersion": "cli.kyverno.io/v1alpha1",
        "kind": "Values",
        "metadata": {"name": "namespaces"},
        "namespaceSelector": namespaces,
    }
    yaml.safe_dump(values, sys.stdout, sort_keys=False)


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    main(*sys.argv[1:])
