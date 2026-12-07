# Infrastructure

How the app is packaged, checked, and run on Kubernetes. The app is a stateless FastAPI server on port 7860. Its model and data are baked into the image, so at runtime it needs no secrets and no access to Hugging Face.

**Status:** the Helm chart runs on a local [kind](https://kind.sigs.k8s.io/) cluster. CI checks every pull request, fails on security findings, and after a merge pushes the image to Amazon ECR. The AWS bootstrap layer (Terraform state, ECR, and the CI identity) is kept. The EKS platform layer has run the app behind a public ALB; it is created for a work session and destroyed at the end, so it is usually not running.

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

## What CI checks

Every pull request to `main` runs [`ci.yml`](../../.github/workflows/ci.yml). The jobs run in parallel and need no AWS access. A merge to `main` runs only the `image` job, which then pushes the image to ECR with short-lived credentials from GitHub OIDC ([ADR 0008](adr/0008-push-image-to-ecr.md)). Every Monday, the `image` job also rebuilds the image from `main` and scans it again, without a push.

```mermaid
flowchart LR
    pr["Pull request to main"] --> checks
    pr --> image
    pr --> secrets
    pr --> sigs
    merge["Merge to main"] --> image
    weekly["Every Monday"] --> image
    subgraph checks["checks (x64 runner)"]
        direction TB
        c1["ruff"] --> c2["helm lint"] --> c3["terraform fmt,<br/>validate, TFLint"] --> c4["kind cluster:<br/>Pod Security and<br/>server-side dry run"] --> c5["Trivy config scan"]
    end
    subgraph image["image (arm64 runner)"]
        direction TB
        i1["native arm64 build"] --> i2["smoke test<br/>without network"] --> i3["Trivy image scan"] --> i4["after a merge only:<br/>push through OIDC"]
    end
    secrets["secrets:<br/>trufflehog on the<br/>pull request commits"]
    sigs["tool-signatures:<br/>publisher signatures,<br/>when mise.lock changes"]
    i4 --> ecr[("Amazon ECR")]
```

A security finding fails its job. The accepted Trivy findings are listed, each with its reason, in [`.trivyignore`](../../.trivyignore). Why the pipeline looks like this: [ADR 0006](adr/0006-ci-pipeline.md) and [ADR 0011](adr/0011-security-gates.md). What it showed: [findings](findings.md#ci-github-actions), the [security pass](findings.md#security-pass), and for the push, [pushing the image to ECR](findings.md#pushing-the-image-to-ecr).

## AWS bootstrap layer

Terraform in [`infra/terraform/bootstrap`](../../infra/terraform/bootstrap/) creates what must outlive any cluster. It is applied once and kept ([ADR 0007](adr/0007-terraform-bootstrap-layer.md)).

```mermaid
flowchart LR
    make["make bootstrap<br/>(laptop, aws login)"] -->|creates, keeps its state in| s3[("S3 bucket<br/>Terraform state")]
    make -->|creates| ecr[("ECR repository<br/>immutable tags")]
    make -->|creates| role["IAM role<br/>trusts GitHub OIDC,<br/>main branch only"]
    gha["GitHub Actions<br/>after a merge"] -->|OIDC token| role
    role -->|push| ecr
```

You need an AWS account, a session from `aws login`, and the tools from mise. The per-account values live in two git-ignored files, copied from the examples:

```bash
cd infra/terraform/bootstrap
cp terraform.tfvars.example terraform.tfvars   # region, account ID, GitHub repository
cp backend.hcl.example backend.hcl             # state bucket name and region
cd -
AWS_PROFILE=<profile> make bootstrap
```

`make bootstrap` shows the plan and asks before it changes anything. The state bucket is created by this layer, so in an empty account it does not exist yet. This layer was first applied with local state, before the backend block was added, and the state was then moved into the bucket with `terraform init -migrate-state` ([findings](findings.md#aws-bootstrap-layer)). In a new account, the first apply needs the S3 backend switched off, for example with a `backend_override.tf` that sets a local backend. That path has not been tested.

## EKS platform layer

Terraform in [`infra/terraform/platform`](../../infra/terraform/platform/) creates the VPC, the EKS cluster with two Graviton Spot nodes, and the IAM roles of the AWS Load Balancer Controller and the VPC CNI. It is billed per hour, so it exists only during a work session ([ADR 0009](adr/0009-eks-platform-layer.md)). Make targets run each step in order:

```mermaid
flowchart LR
    p["make platform<br/>VPC, EKS, nodes,<br/>controller IAM role"] --> a["make addons<br/>CRDs, Load Balancer<br/>Controller, GatewayClass"]
    a --> app["make app-eks<br/>chart with the ECR image<br/>by digest, ALB from the Gateway"]
    app --> v["make verify<br/>nodes, pods, Gateway,<br/>search through the ALB"]
    v --> d["make destroy<br/>app and controller first,<br/>then terraform destroy"]
```

You need the bootstrap layer, an image in ECR (CI pushes one after each merge), and a session from `aws login`. The per-account values live in two git-ignored files, copied from the examples:

```bash
cd infra/terraform/platform
cp terraform.tfvars.example terraform.tfvars   # region, account ID, zone IDs, your public IP as /32
cp backend.hcl.example backend.hcl             # the bootstrap layer's state bucket and region
cd -
export AWS_PROFILE=<profile>   # exported, because kubectl also gets its EKS token through the AWS CLI
make platform                  # shows the plan and asks; billed per hour from here
make addons
make app-eks IMAGE_TAG=<full commit SHA of an image in ECR>
make verify                    # prints the ALB address
make destroy                   # shows the plan and asks; keeps the bootstrap layer
```

Building and destroying each take about 15 minutes ([findings](findings.md#build-and-tear-down)). The cluster API accepts only the IP address in `terraform.tfvars`, so update it and apply again if your IP changes. `make platform` writes the kubeconfig context `eks-historical-qa-retrieval`, for example `mise exec -- kubectl --context eks-historical-qa-retrieval get pods -A`.

## Run it on kind

You need Docker and [mise](https://mise.jdx.dev/). mise installs the pinned tools, including kind, kubectl, and Helm. Building the image downloads about 470 MB of model files from Hugging Face.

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

To validate the Gateway templates without AWS, install the CRDs. `make crds` downloads the Gateway API and controller CRD files, checks their sha256, and applies them. [Evidence 09](evidence/phase-2/09-gateway-dry-run.txt) shows the dry-run commands.

```bash
make crds
```

## Documents

- [Findings](findings.md): what was measured and the issues met, with links to the raw output.
- Decision records:
  - [0001](adr/0001-validate-on-kind-before-eks.md): validate the chart on kind before EKS
  - [0002](adr/0002-chart-and-namespace-security.md): chart and namespace security
  - [0003](adr/0003-startup-probe-loads-the-model.md): the startup probe loads the model
  - [0004](adr/0004-resources-and-autoscaling.md): resources, autoscaling and disruption budget
  - [0005](adr/0005-gateway-api-alb-ip-targets.md): public access through Gateway API, an ALB and pod IP targets
  - [0006](adr/0006-ci-pipeline.md): the CI pipeline
  - [0007](adr/0007-terraform-bootstrap-layer.md): the Terraform bootstrap layer
  - [0008](adr/0008-push-image-to-ecr.md): pushing the image to ECR from CI
  - [0009](adr/0009-eks-platform-layer.md): the EKS platform layer
  - [0010](adr/0010-graceful-rollout-behind-the-alb.md): graceful rollout and drain behind the ALB
  - [0011](adr/0011-security-gates.md): security gates in CI and a hardened image
- Evidence, the raw output behind the findings:
  - [phase 2](evidence/phase-2/): commands on kind. Each file begins with a note on what was run. `kubectl` and `helm` were run through mise against the kind context.
  - [phase 3](evidence/phase-3/): one CI run and the full log of each job.
  - [phase 4](evidence/phase-4/): Terraform and AWS CLI commands run from the laptop, and the CI runs around the first push to ECR. The account ID is masked.
  - [phase 5](evidence/phase-5/): one EKS session, from `make platform` to `make destroy`, with load tests, a rollout and a node drain through the ALB. Each file begins with a note on what was run. The account ID and the operator's IP address are masked.
  - [security](evidence/security/): the security pass. Search results before and after the upgrade, runtime traffic, the secret scan and signature check with their negative tests, the Trivy config gate, and the CI runs of the pull request. Each file begins with a note on what was run.

## Files

| Path | Purpose |
|---|---|
| [`Makefile`](../../Makefile) | `make bootstrap`, `make platform`, `make addons`, `make app-eks`, `make verify`, `make destroy`: the AWS lifecycle. `make app`: install or upgrade the chart on kind. `make crds`: the Gateway API and controller CRDs |
| [`versions.mk`](../../versions.mk) | Pinned versions and sha256 of the CRD files, and the controller chart version, used by make and CI |
| [`infra/terraform/bootstrap/`](../../infra/terraform/bootstrap/) | Terraform bootstrap layer: state bucket, ECR repository, GitHub OIDC role |
| [`infra/terraform/platform/`](../../infra/terraform/platform/) | Terraform platform layer: VPC, EKS cluster and nodes, the IAM roles of the controller and the VPC CNI |
| [`scripts/destroy.sh`](../../scripts/destroy.sh) | The safe destroy order, run by `make destroy` |
| [`scripts/verify-tool-signatures.sh`](../../scripts/verify-tool-signatures.sh), [`scripts/keys/`](../../scripts/keys/) | Check the publisher signatures of the pinned tools against `mise.lock`, with the publishers' public keys |
| [`.trivyignore`](../../.trivyignore) | Accepted Trivy findings, each with its reason, and an end date for CVEs awaiting a base image update |
| [`infra/terraform/.tflint.hcl`](../../infra/terraform/.tflint.hcl) | TFLint config shared by every Terraform layer |
| [`mise.toml`](../../mise.toml), `mise.lock` | Pinned tool versions with checksums, for local work and CI |
| [`ruff.toml`](../../ruff.toml) | Python lint rules used locally and in CI |
| [`.github/workflows/ci.yml`](../../.github/workflows/ci.yml) | The CI pipeline |
| [`deploy/namespace.yaml`](../../deploy/namespace.yaml) | App namespace with Pod Security labels |
| [`deploy/helm/historical-qa-retrieval/`](../../deploy/helm/historical-qa-retrieval/) | The Helm chart |
| [`deploy/kind/`](../../deploy/kind/) | kind cluster config and kind-only values |
| [`deploy/eks/`](../../deploy/eks/) | EKS-only values: the controller, its GatewayClass, and the app with the Gateway on |
