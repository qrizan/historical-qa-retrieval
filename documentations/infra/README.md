# Infrastructure

How the app is packaged and run on Kubernetes. The app is a stateless FastAPI server on port 7860. Its model and data are baked into the image, so at runtime it needs no secrets and no access to Hugging Face.

**Status:** the Helm chart runs on a local [kind](https://kind.sigs.k8s.io/) cluster. CI and AWS (EKS) come next.

## What runs on kind

```mermaid
flowchart LR
    make["make app"] --> ns["Namespace<br/>Pod Security: restricted"]
    make --> chart["Helm chart"]
    chart --> deploy["Deployment<br/>2 to 4 pods"]
    chart --> svc["Service<br/>ClusterIP"]
    chart --> hpa["HorizontalPodAutoscaler"]
    chart --> pdb["PodDisruptionBudget"]
    ms["metrics-server"] -->|CPU usage| hpa
    hpa -->|replica count| deploy
    client["Client inside the cluster"] --> svc --> deploy
```

The chart also contains Gateway API objects for an AWS load balancer. They are off on kind ([ADR 0005](adr/0005-gateway-api-alb-ip-targets.md)).

## Run it on kind

You need Docker and [mise](https://mise.jdx.dev/). mise installs the pinned kind, kubectl, and Helm. Building the image downloads about 470 MB of model files from Hugging Face.

```bash
mise trust && mise install --locked
mise exec -- kind create cluster --config deploy/kind/cluster.yaml --wait 5m

mise exec -- helm repo add metrics-server https://kubernetes-sigs.github.io/metrics-server/
mise exec -- helm upgrade --install metrics-server metrics-server/metrics-server \
  --version 3.14.0 --namespace kube-system -f deploy/kind/metrics-server-values.yaml

IMAGE_TAG=$(git rev-parse HEAD)
docker build -t "historical-qa-retrieval:$IMAGE_TAG" .
mise exec -- kind load docker-image "historical-qa-retrieval:$IMAGE_TAG" --name historical-qa-retrieval
make app IMAGE_TAG="$IMAGE_TAG"
```

`make app` returns when the pods are Ready. The Service is internal to the cluster, so test it from inside a pod:

```bash
mise exec -- kubectl -n historical-qa-retrieval exec deploy/historical-qa-retrieval -- \
  python -c "import urllib.request as u; print(u.urlopen('http://historical-qa-retrieval/search?q=Sumpah+Pemuda').status)"
```

To validate the Gateway templates without AWS, install the CRDs. [Evidence 09](evidence/phase-2/09-gateway-dry-run.txt) shows the dry-run commands.

```bash
mise exec -- kubectl apply --server-side -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.6.0/standard-install.yaml
mise exec -- kubectl apply --server-side -f https://raw.githubusercontent.com/kubernetes-sigs/aws-load-balancer-controller/v3.7.1/config/crd/gateway/gateway-crds.yaml
```

## Documents

- [Findings](findings.md): what was measured and the issues met, with links to the raw output.
- Decision records:
  - [0001](adr/0001-validate-on-kind-before-eks.md): validate the chart on kind before EKS
  - [0002](adr/0002-chart-and-namespace-security.md): chart and namespace security
  - [0003](adr/0003-startup-probe-loads-the-model.md): the startup probe loads the model
  - [0004](adr/0004-resources-and-autoscaling.md): resources, autoscaling and disruption budget
  - [0005](adr/0005-gateway-api-alb-ip-targets.md): public access through Gateway API, an ALB and pod IP targets
- [Evidence](evidence/phase-2/): raw command output. Each file begins with a note on what was run. `kubectl` and `helm` were run through mise against the kind context.

## Files

| Path | Purpose |
|---|---|
| [`Makefile`](../../Makefile) | `make app`: apply the namespace, then install or upgrade the chart |
| [`mise.toml`](../../mise.toml), `mise.lock` | Pinned tool versions with checksums |
| [`deploy/namespace.yaml`](../../deploy/namespace.yaml) | App namespace with Pod Security labels |
| [`deploy/helm/historical-qa-retrieval/`](../../deploy/helm/historical-qa-retrieval/) | The Helm chart |
| [`deploy/kind/`](../../deploy/kind/) | kind cluster config and kind-only values |
