# Single entry point for the infrastructure lifecycle.
# Each target wraps plain terraform/kubectl/helm commands; tool versions come from mise.toml.
# AWS credentials come from the environment, e.g. AWS_PROFILE=<profile> make bootstrap.

TERRAFORM := mise exec -- terraform
KUBECTL   := mise exec -- kubectl
HELM      := mise exec -- helm

BOOTSTRAP_DIR := infra/terraform/bootstrap

# Target cluster and its values file. Defaults point to the local kind cluster.
KUBE_CONTEXT ?= kind-historical-qa-retrieval
APP_VALUES   ?= deploy/kind/app-values.yaml

APP_NAME      := historical-qa-retrieval
APP_NAMESPACE := historical-qa-retrieval
APP_CHART     := deploy/helm/historical-qa-retrieval

# Full git commit SHA the image was built from. Required: the chart rejects an empty tag.
IMAGE_TAG ?=

# State bucket, ECR repository and GitHub OIDC role. Needs the state bucket to
# exist already; apply shows the plan and asks for confirmation.
.PHONY: bootstrap
bootstrap:
	@test -f $(BOOTSTRAP_DIR)/backend.hcl || { echo "missing $(BOOTSTRAP_DIR)/backend.hcl (see backend.hcl.example)"; exit 1; }
	@test -f $(BOOTSTRAP_DIR)/terraform.tfvars || { echo "missing $(BOOTSTRAP_DIR)/terraform.tfvars (see terraform.tfvars.example)"; exit 1; }
	$(TERRAFORM) -chdir=$(BOOTSTRAP_DIR) init -backend-config=backend.hcl
	$(TERRAFORM) -chdir=$(BOOTSTRAP_DIR) apply

.PHONY: app
app:
	$(KUBECTL) --context $(KUBE_CONTEXT) apply --server-side -f deploy/namespace.yaml
	$(HELM) upgrade --install $(APP_NAME) $(APP_CHART) \
	  --kube-context $(KUBE_CONTEXT) \
	  --namespace $(APP_NAMESPACE) \
	  --values $(APP_VALUES) \
	  --set image.tag=$(IMAGE_TAG) \
	  --wait=watcher \
	  --timeout 10m
