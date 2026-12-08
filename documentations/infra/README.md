# Infrastructure

Stateless FastAPI app on port 7860. Model and data are baked into the image; runtime needs no secrets and no Hugging Face access.

**Status:** ran on kind (laptop) and on EKS. EKS is billed per hour, so it was created per work session and destroyed after; not running now. Results: [findings](findings.md#summary).

## Overview

```mermaid
flowchart LR
    dev["Pull request"] --> ci["CI: lint, kind checks,<br/>arm64 build, scans"]
    merge["Merge to main"] --> push["CI image job"]
    push -->|"OIDC role, main only"| ecr[("ECR")]
    op["Operator laptop:<br/>make + Terraform"] -->|"make bootstrap"| boot["S3 state bucket,<br/>ECR, OIDC role"]
    op -->|"make platform, addons,<br/>app-eks, destroy"| eks
    subgraph eks["AWS VPC, 2 zones"]
        alb["ALB<br/>(public subnets)"] --> pods["App pods, 2 to 4<br/>on 2 Graviton Spot nodes<br/>(private subnets)"]
    end
    user["Browser"] -->|HTTP| alb
    ecr -->|"image by digest"| pods
```

| Part | What | Lifetime |
|---|---|---|
| CI ([`ci.yml`](../../.github/workflows/ci.yml)) | Checks pull requests without AWS access; pushes to ECR from `main` via OIDC; weekly rebuild and scan of `main` | — |
| Bootstrap ([`infra/terraform/bootstrap`](../../infra/terraform/bootstrap/)) | State bucket, ECR, CI role | Created once, kept |
| Platform ([`infra/terraform/platform`](../../infra/terraform/platform/)) | VPC, 1 NAT gateway, EKS, 2 Spot arm64 nodes, Pod Identity roles for the Load Balancer Controller and the VPC CNI. ALB created from the chart's Gateway, targets are pod IPs | Per session |

AWS steps and the chart install are `make` targets ([`Makefile`](../../Makefile)); kind setup is plain commands. Versions: tools in [`mise.toml`](../../mise.toml), CRDs and controller chart in [`versions.mk`](../../versions.mk).

## CI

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

A security finding fails the job unless it is accepted; accepted Trivy findings and reasons: [`.trivyignore`](../../.trivyignore).

## On kind

Laptop, no cost. Needs Docker and [mise](https://mise.jdx.dev/) (installs the pinned kind, kubectl, Helm). The image build downloads about 470 MB of model files.

```bash
mise trust && mise install --locked
mise exec -- kind create cluster --config deploy/kind/cluster.yaml --wait 5m

mise exec -- helm repo add metrics-server https://kubernetes-sigs.github.io/metrics-server/
mise exec -- helm upgrade --install metrics-server metrics-server/metrics-server \
  --version 3.14.0 --namespace kube-system -f deploy/kind/metrics-server-values.yaml

IMAGE_TAG=$(git rev-parse HEAD)
docker build -t "historical-qa-retrieval:$IMAGE_TAG" .
mise exec -- kind load docker-image "historical-qa-retrieval:$IMAGE_TAG" --name historical-qa-retrieval
make app IMAGE_TAG="$IMAGE_TAG"   # returns when the pods are Ready

# Service is cluster-internal: request sent from inside a pod
mise exec -- kubectl -n historical-qa-retrieval exec deploy/historical-qa-retrieval -- \
  python -c "import urllib.request as u; print(u.urlopen('http://historical-qa-retrieval/search?q=Sumpah+Pemuda').status)"
```

## On AWS

Run from the laptop: `aws login` session, tools from mise. Per-account values in git-ignored `terraform.tfvars` and `backend.hcl` per layer; format in the `.example` files.

- **Bootstrap:** created once with local state, then moved to its own bucket (`terraform init -migrate-state`). Later `make bootstrap` runs: no changes. Not tested: a first apply in a new account with the S3 backend already in the code.
- **Platform:** created and destroyed per session with these targets:

```bash
export AWS_PROFILE=<profile>   # kubectl gets its EKS token through the AWS CLI
make platform                  # shows the plan and asks
make addons                    # CRDs, Load Balancer Controller, GatewayClass
make app-eks IMAGE_TAG=<full commit SHA of an image in ECR>
make verify                    # prints the ALB address
make destroy                   # app and controller first, then terraform destroy; bootstrap kept
```

Build and teardown times: [findings](findings.md#build-and-tear-down).

## Files

App code: [`app/`](../../app/).

**Image**

| File | Purpose |
|---|---|
| [`Dockerfile`](../../Dockerfile) | Multi-stage: hash-locked packages, model download, runtime without pip as UID 10001, Hugging Face offline, ONNX Runtime telemetry off. Base image pinned by digest |
| [`scripts/download_models.py`](../../scripts/download_models.py) | Build time: model files at a pinned revision, then the tokenizer; fails if the tokenizer is not at the expected commit |
| [`requirements.txt`](../../requirements.txt), [`requirements.lock`](../../requirements.lock) | Direct dependencies; full hash-locked set (lock command in its header) |
| [`.dockerignore`](../../.dockerignore) | Keeps git data, secrets, local artifacts and caches out of the build context |

**Kubernetes**

| File | Purpose |
|---|---|
| [`deploy/helm/historical-qa-retrieval/`](../../deploy/helm/historical-qa-retrieval/) | Chart: Deployment, Service, HPA, PodDisruptionBudget, ServiceAccount, Gateway objects (off by default) |
| [`deploy/namespace.yaml`](../../deploy/namespace.yaml) | Namespace with Pod Security `restricted` labels, applied outside the chart |
| [`deploy/kind/`](../../deploy/kind/) | kind config (node image pinned by digest), app and metrics-server values |
| [`deploy/eks/`](../../deploy/eks/) | App values (Gateway on), Load Balancer Controller values, `alb` GatewayClass |

**AWS (Terraform)**

| File | Purpose |
|---|---|
| [`infra/terraform/bootstrap/`](../../infra/terraform/bootstrap/) | `state.tf` state bucket, `ecr.tf` ECR and lifecycle policy, `github-oidc.tf` OIDC provider and push role, `*.example` per-account values |
| [`infra/terraform/platform/`](../../infra/terraform/platform/) | `network.tf` VPC, NAT, S3 endpoint; `cluster.tf` EKS, node group, add-ons; `pod-identity.tf` controller and VPC CNI roles |
| `.terraform.lock.hcl` (each layer) | Provider versions and checksums |
| [`infra/terraform/.tflint.hcl`](../../infra/terraform/.tflint.hcl) | TFLint rules, both layers |

**Lifecycle**

| File | Purpose |
|---|---|
| [`Makefile`](../../Makefile) | `bootstrap`, `platform`, `crds`, `addons`, `app` (kind), `app-eks`, `verify`, `destroy` |
| [`versions.mk`](../../versions.mk) | Gateway API and controller CRD versions with sha256, controller chart version |
| [`scripts/destroy.sh`](../../scripts/destroy.sh) | `make destroy` order: app, wait for the controller to delete the ALB, controller, `terraform destroy`, leftover check |
| [`mise.toml`](../../mise.toml), [`mise.lock`](../../mise.lock) | Pinned tools with per-platform checksums, laptop and CI |

**CI and checks**

| File | Purpose |
|---|---|
| [`.github/workflows/ci.yml`](../../.github/workflows/ci.yml) | Pipeline in the [CI](#ci) diagram |
| [`.github/rulesets/main.json`](../../.github/rulesets/main.json) | Ruleset on `main`, applied through the GitHub API: pull request with a merge commit, the four CI jobs required, no force push, deletion or bypass |
| [`.trivyignore`](../../.trivyignore) | Accepted Trivy findings with reasons; CVEs have an end date |
| [`ruff.toml`](../../ruff.toml) | Python lint rules |
| [`scripts/verify-tool-signatures.sh`](../../scripts/verify-tool-signatures.sh), [`scripts/keys/`](../../scripts/keys/) | Publisher signatures vs `mise.lock`: Terraform, Helm, AWS CLI (GPG keys in `scripts/keys/`); kubectl, trufflehog (cosign) |
| [`.gitignore`](../../.gitignore) | Keeps Terraform state, `*.tfvars`, `backend.hcl`, `.env`, artifacts out of git |

**Other**

| File | Purpose |
|---|---|
| [`.github/workflows/deploy-to-hf.yml`](../../.github/workflows/deploy-to-hf.yml) | Hugging Face Space deploy; manual only, not part of this infrastructure |
| [`DATA_LICENSE.md`](../../DATA_LICENSE.md) | Data license and model source; no license claimed for the model weights |

## Documents

- [Findings](findings.md): measurements and issues, linked to recorded output
- [Incidents](incidents.md)
- Decision records:
  - [0001](adr/0001-validate-on-kind-before-eks.md) Validate the chart on kind before EKS
  - [0002](adr/0002-chart-and-namespace-security.md) Chart and namespace security
  - [0003](adr/0003-startup-probe-loads-the-model.md) Startup probe loads the model
  - [0004](adr/0004-resources-and-autoscaling.md) Resources, autoscaling, disruption budget
  - [0005](adr/0005-gateway-api-alb-ip-targets.md) Gateway API, ALB, pod IP targets
  - [0006](adr/0006-ci-pipeline.md) CI pipeline
  - [0007](adr/0007-terraform-bootstrap-layer.md) Terraform bootstrap layer
  - [0008](adr/0008-push-image-to-ecr.md) Push to ECR from CI
  - [0009](adr/0009-eks-platform-layer.md) EKS platform layer
  - [0010](adr/0010-graceful-rollout-behind-the-alb.md) Graceful rollout and drain behind the ALB
  - [0011](adr/0011-security-gates.md) Security gates and a hardened image
- Evidence: terminal output recorded with `tee`, a note at the top of each file (phase 3 job logs are raw GitHub logs). Account ID and operator IP masked. Phases 0–1 (first build, dependency pinning, Dockerfile) were not recorded.
  - [phase 2](evidence/phase-2/): Docker and kind
  - [phase 3](evidence/phase-3/): one CI run, log per job
  - [phase 4](evidence/phase-4/): bootstrap layer, first push to ECR
  - [phase 5](evidence/phase-5/): EKS session: load tests, rollout, node drain
  - [security](evidence/security/): security pass
  - [phase 6](evidence/phase-6/README.md): running system, console screenshots
  - [phase 7](evidence/phase-7/README.md): rebuild from zero
  - [phase 8](evidence/phase-8/README.md): last teardown
