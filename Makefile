# GitOps platform on a local kind cluster. `make help` lists the targets.
SHELL := /bin/bash
.SHELLFLAGS := -euo pipefail -c
.DEFAULT_GOAL := help

CLUSTER  ?= gitops
REVISION ?= main
export CLUSTER REVISION
export PATH := $(CURDIR)/bin:$(PATH)
export KUBECONFIG := $(CURDIR)/.kube/config

.PHONY: help tools deploy-key up down status sync-prod drift-demo policy-demo canary-demo ui password lint policy-check clean

help: ## List the targets
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-13s %s\n", $$1, $$2}'

tools: ## Download every pinned tool into ./bin (Python tools into ./.venv)
	@scripts/tools.sh

deploy-key: ## Create Argo CD's read-only deploy key for this repo (once per clone)
	@scripts/deploy-key.sh

up: ## Create the cluster, install Argo CD, apply the root app (REVISION=<branch> previews a branch)
	@scripts/up.sh

down: ## Delete the cluster
	@scripts/down.sh

status: ## Show the nodes, the Argo CD applications, the policies and each environment's workloads
	@scripts/status.sh

sync-prod: ## Sync prod (podinfo and whoami) by hand; prod never syncs on its own
	@scripts/sync.sh podinfo-prod whoami-prod

drift-demo: ## Scale dev by hand, watch Argo CD revert it, record docs/drift-demo.md
	@scripts/drift-demo.sh

policy-demo: ## Refuse a bad Deployment and Rollout in prod, in any namespace; Conftest and Checkov; docs/policy-demo.md
	@scripts/tools.sh kubectl kustomize kyverno conftest checkov
	@scripts/policy-demo.sh

canary-demo: ## Ship a good release to prod (promoted) and a bad one (aborted); record docs/canary-demo.md
	@scripts/canary-demo.sh

ui: ## Serve the Argo CD UI on https://localhost:8080 (user admin, password from make password)
	@kubectl -n argocd port-forward svc/argocd-server 8080:443

password: ## Print the generated Argo CD admin password (it is never stored in Git)
	@kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo

lint: ## Run the CI checks locally: yamllint, kustomize build, kubeconform
	@scripts/tools.sh kustomize kubeconform yamllint
	@scripts/lint.sh

policy-check: ## Run the CI policy checks locally: kyverno test, Conftest, Checkov, Terraform (never planned)
	@scripts/tools.sh kustomize kyverno conftest checkov terraform tflint
	@scripts/policy-check.sh

clean: down ## Delete the cluster, the downloaded tools and the caches (keeps the deploy key)
	@rm -rf bin .cache .kube .venv
