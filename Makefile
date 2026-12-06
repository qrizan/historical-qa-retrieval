# Single entry point for the infrastructure lifecycle.
# Each target wraps plain terraform/kubectl/helm/aws commands; tool versions come from mise.toml.
# AWS credentials come from the environment, e.g. AWS_PROFILE=<profile> make bootstrap.

TERRAFORM := mise exec -- terraform
KUBECTL   := mise exec -- kubectl
HELM      := mise exec -- helm
AWS       := mise exec -- aws

# Pinned versions of what is installed into the cluster.
include versions.mk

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

# Gateway API CRDs and the controller's own gateway CRDs (versions.mk). Each
# file is checked against its sha256 before it is applied; the files are
# downloaded once, so the checked file is the one that is applied.
# The Gateway API file also holds a ValidatingAdmissionPolicy and its binding,
# which have no Established condition, so the wait selects CRDs only.
GATEWAY_API_CRDS := https://github.com/kubernetes-sigs/gateway-api/releases/download/$(GATEWAY_API_VERSION)/standard-install.yaml
LBC_CRDS         := https://raw.githubusercontent.com/kubernetes-sigs/aws-load-balancer-controller/$(LBC_VERSION)/config/crd/gateway/gateway-crds.yaml

.PHONY: crds
crds:
	tmp=$$(mktemp -d) && trap 'rm -rf "$$tmp"' EXIT && \
	  curl -fsSL -o "$$tmp/gateway-api.yaml" $(GATEWAY_API_CRDS) && \
	  curl -fsSL -o "$$tmp/lbc-crds.yaml" $(LBC_CRDS) && \
	  printf '%s  %s\n' $(GATEWAY_API_SHA256) "$$tmp/gateway-api.yaml" $(LBC_CRDS_SHA256) "$$tmp/lbc-crds.yaml" \
	    | sha256sum --check && \
	  $(KUBECTL) --context $(KUBE_CONTEXT) apply --server-side -f "$$tmp/gateway-api.yaml" -f "$$tmp/lbc-crds.yaml" && \
	  $(KUBECTL) --context $(KUBE_CONTEXT) wait --for condition=Established --timeout=60s crd --all

# Cluster add-ons on EKS, after make platform: the CRDs first (the controller
# enables its Gateway API support only when they exist), then the AWS Load
# Balancer Controller with cluster values from terraform output, then its
# GatewayClass. The chart installs its own CRDs (TargetGroupBinding) only on
# first install; helm upgrade does not update them.
LBC_CHART_REPO := https://aws.github.io/eks-charts
TF_OUTPUT      := $(TERRAFORM) -chdir=$(PLATFORM_DIR) output -raw

.PHONY: addons
addons:
	$(MAKE) crds KUBE_CONTEXT=$(EKS_CONTEXT)
	namespace=$$($(TF_OUTPUT) lbc_namespace) && \
	  cluster=$$($(TF_OUTPUT) cluster_name) && \
	  region=$$($(TF_OUTPUT) region) && \
	  vpc=$$($(TF_OUTPUT) vpc_id) && \
	  service_account=$$($(TF_OUTPUT) lbc_service_account) && \
	  project=$$($(TF_OUTPUT) project) && \
	  $(HELM) upgrade --install $(LBC_RELEASE) aws-load-balancer-controller \
	    --repo $(LBC_CHART_REPO) --version $(LBC_CHART_VERSION) \
	    --kube-context $(EKS_CONTEXT) --namespace "$$namespace" \
	    --values deploy/eks/lbc-values.yaml \
	    --set clusterName="$$cluster" --set region="$$region" --set vpcId="$$vpc" \
	    --set serviceAccount.name="$$service_account" --set defaultTags.Project="$$project" \
	    --wait=watcher --timeout 5m
	$(KUBECTL) --context $(EKS_CONTEXT) apply --server-side -f deploy/eks/gatewayclass.yaml
	$(KUBECTL) --context $(EKS_CONTEXT) wait --for condition=Accepted --timeout=60s gatewayclass/alb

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

# The app on EKS, after make addons. The image is pulled from ECR by digest: the
# repository URL (bootstrap output) and the digest of IMAGE_TAG are looked up
# here and kept in shell variables, because the URL contains the account ID and
# make prints every command it runs. A tag that is not in ECR stops the target.
# ECR is in the same region as the cluster; ${repo#*/} is the repository name.
.PHONY: app-eks
app-eks:
	@test -n "$(IMAGE_TAG)" || { echo "IMAGE_TAG is required: full git commit SHA of an image in ECR"; exit 1; }
	repo=$$($(TERRAFORM) -chdir=$(BOOTSTRAP_DIR) output -raw ecr_repository_url) && \
	  region=$$($(TF_OUTPUT) region) && \
	  digest=$$($(AWS) ecr describe-images --region "$$region" --repository-name "$${repo#*/}" \
	    --image-ids imageTag=$(IMAGE_TAG) --query 'imageDetails[0].imageDigest' --output text) && \
	  $(KUBECTL) --context $(EKS_CONTEXT) apply --server-side -f deploy/namespace.yaml && \
	  $(HELM) upgrade --install $(APP_NAME) $(APP_CHART) \
	    --kube-context $(EKS_CONTEXT) \
	    --namespace $(APP_NAMESPACE) \
	    --values deploy/eks/app-values.yaml \
	    --set image.repository="$$repo" \
	    --set image.tag=$(IMAGE_TAG) \
	    --set image.digest="$$digest" \
	    --wait=watcher \
	    --timeout 10m

# Checks the running system on EKS, after make app-eks: nodes and pods Ready,
# the Gateway programmed (its ALB exists), then /health and one search through
# the ALB. A new ALB name can take a few minutes to resolve, so curl retries;
# -f makes an HTTP error fail, and grep -c fails when the search has no results.
.PHONY: verify
verify:
	$(KUBECTL) --context $(EKS_CONTEXT) wait --for condition=Ready nodes --all --timeout=60s
	$(KUBECTL) --context $(EKS_CONTEXT) wait --for condition=Ready pods --all --all-namespaces --timeout=120s
	$(KUBECTL) --context $(EKS_CONTEXT) --namespace $(APP_NAMESPACE) wait --for condition=Programmed gateway/$(APP_NAME) --timeout=300s
	host=$$($(KUBECTL) --context $(EKS_CONTEXT) --namespace $(APP_NAMESPACE) get gateway $(APP_NAME) \
	    -o jsonpath='{.status.addresses[0].value}') && \
	  echo "ALB: http://$$host/" && test -n "$$host" && \
	  curl -fsS --retry 30 --retry-delay 10 --retry-all-errors -o /dev/null \
	    -w '/health: HTTP %{http_code}\n' "http://$$host/health" && \
	  curl -fsS --max-time 60 "http://$$host/search?q=Sumpah+Pemuda" | grep -c 'curid='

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
