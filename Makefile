# Single entry point for the infrastructure lifecycle.
# Each target wraps plain kubectl/helm commands; tool versions come from mise.toml.

KUBECTL := mise exec -- kubectl
HELM    := mise exec -- helm

# Target cluster and its values file. Defaults point to the local kind cluster.
KUBE_CONTEXT ?= kind-historical-qa-retrieval
APP_VALUES   ?= deploy/kind/app-values.yaml

APP_NAME      := historical-qa-retrieval
APP_NAMESPACE := historical-qa-retrieval
APP_CHART     := deploy/helm/historical-qa-retrieval

# Full git commit SHA the image was built from. Required: the chart rejects an empty tag.
IMAGE_TAG ?=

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
