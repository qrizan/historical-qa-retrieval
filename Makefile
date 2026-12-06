# Single entry point for the infrastructure lifecycle.
# Each target wraps plain terraform/kubectl/helm/aws commands; tool versions come from mise.toml.
# AWS credentials come from the environment, e.g. AWS_PROFILE=<profile> make bootstrap.

TERRAFORM := mise exec -- terraform
KUBECTL   := mise exec -- kubectl
HELM      := mise exec -- helm
AWS       := mise exec -- aws

BOOTSTRAP_DIR := infra/terraform/bootstrap
PLATFORM_DIR  := infra/terraform/platform

# kubeconfig context and user that `make platform` writes for the EKS cluster:
# a fixed name instead of the default cluster ARN, which contains the account ID.
EKS_CONTEXT := eks-historical-qa-retrieval

# Helm release of the AWS Load Balancer Controller.
LBC_RELEASE := aws-load-balancer-controller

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

# VPC, EKS cluster, nodes and the controller's IAM role. Billed per hour while it
# exists: destroy it at the end of every session. apply shows the plan and asks
# for confirmation; the kubeconfig is written only after a successful apply.
.PHONY: platform
platform:
	@test -f $(PLATFORM_DIR)/backend.hcl || { echo "missing $(PLATFORM_DIR)/backend.hcl (see backend.hcl.example)"; exit 1; }
	@test -f $(PLATFORM_DIR)/terraform.tfvars || { echo "missing $(PLATFORM_DIR)/terraform.tfvars (see terraform.tfvars.example)"; exit 1; }
	$(TERRAFORM) -chdir=$(PLATFORM_DIR) init -backend-config=backend.hcl
	$(TERRAFORM) -chdir=$(PLATFORM_DIR) apply
	$(AWS) eks update-kubeconfig \
	  --name "$$($(TERRAFORM) -chdir=$(PLATFORM_DIR) output -raw cluster_name)" \
	  --region "$$($(TERRAFORM) -chdir=$(PLATFORM_DIR) output -raw region)" \
	  --alias $(EKS_CONTEXT) \
	  --user-alias $(EKS_CONTEXT)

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

# Removes the platform layer in a safe order (see scripts/destroy.sh): Kubernetes
# objects that own AWS load balancers first, then terraform destroy, which shows
# the plan and asks for confirmation, then a check for leftover tagged resources.
# The bootstrap layer stays.
.PHONY: destroy
destroy:
	@test -f $(PLATFORM_DIR)/backend.hcl || { echo "missing $(PLATFORM_DIR)/backend.hcl (see backend.hcl.example)"; exit 1; }
	@test -f $(PLATFORM_DIR)/terraform.tfvars || { echo "missing $(PLATFORM_DIR)/terraform.tfvars (see terraform.tfvars.example)"; exit 1; }
	PLATFORM_DIR=$(PLATFORM_DIR) EKS_CONTEXT=$(EKS_CONTEXT) LBC_RELEASE=$(LBC_RELEASE) \
	  APP_NAME=$(APP_NAME) APP_NAMESPACE=$(APP_NAMESPACE) \
	  mise exec -- scripts/destroy.sh
