#!/usr/bin/env python3
"""Writes the JSON schemas kubeconform needs for custom resources, from the CustomResourceDefinitions that define them.

Usage: crd-schemas.py <output folder> <CRD file>...
For each served version of each CRD it writes <output>/<group>/<kind>_<version>.json (kind in lower case), the
layout the -schema-location template in scripts/lint.sh expects. The schema is the CRD's own openAPIV3Schema, made
strict: a field the CRD does not define is an error, as with kubectl's server-side field validation, so a misspelled
setWeight or count fails CI instead of being dropped by the API server. Needs PyYAML (installed with yamllint).
"""
import json
import pathlib
import sys

import yaml


def strict(schema: object) -> None:
    """Every object that lists its properties allows no others, unless it keeps unknown fields on purpose."""
    if not isinstance(schema, dict):
        return
    if (
        "properties" in schema
        and "additionalProperties" not in schema
        and not schema.get("x-kubernetes-preserve-unknown-fields")
    ):
        schema["additionalProperties"] = False
    for sub in schema.get("properties", {}).values():
        strict(sub)
    for key in ("items", "additionalProperties", "not"):
        strict(schema.get(key))
    for key in ("allOf", "anyOf", "oneOf"):
        for sub in schema.get(key, []):
            strict(sub)


def main(output: str, *crd_files: str) -> None:
    written = 0
    for crd_file in crd_files:
        for doc in yaml.safe_load_all(pathlib.Path(crd_file).read_text()):
            if not doc or doc.get("kind") != "CustomResourceDefinition":
                continue
            spec = doc["spec"]
            folder = pathlib.Path(output, spec["group"])
            folder.mkdir(parents=True, exist_ok=True)
            for version in spec["versions"]:
                if not version.get("served", True):
                    continue
                schema = version["schema"]["openAPIV3Schema"]
                strict(schema)
                target = folder / f"{spec['names']['kind'].lower()}_{version['name']}.json"
                target.write_text(json.dumps(schema))
                written += 1
    if not written:
        sys.exit(f"no CustomResourceDefinition in {', '.join(crd_files)}")


if __name__ == "__main__":
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
