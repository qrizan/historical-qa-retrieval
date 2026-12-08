# ADR 0006: The CI pipeline

**Status:** Accepted. Extended by [ADR 0008](0008-push-image-to-ecr.md) (push to ECR after a merge) and [ADR 0011](0011-security-gates.md) (failing scans, two more jobs, weekly run).

## Context

- Every change (chart, Dockerfile, Terraform, app) checked the same way, on a clean machine, before merge, without AWS access.
- Image runs on Graviton (arm64) on EKS; the laptop is x86.
- Private repository while building: CI minutes count against a free account's monthly allowance.

## Decision

One workflow, [`ci.yml`](../../../.github/workflows/ci.yml), two main jobs in parallel. [ADR 0011](0011-security-gates.md) added a secret scan and a signature check.

| Job | Runner | Steps |
|---|---|---|
| `checks` | `ubuntu-24.04` (x64) | ruff, `helm lint`, `terraform fmt` and `validate`, TFLint, kind cluster with server-side dry runs and negative tests, Trivy config scan (Dockerfile, chart, Terraform) |
| `image` | `ubuntu-24.04-arm` | Native arm64 build, smoke test without network, Trivy image scan, push to ECR on `main` |

**Triggers:**

- Pull request to `main`: every job; a newer push cancels the run in progress
- Push to `main` (merged pull request): `image` only, with the push ([ADR 0008](0008-push-image-to-ecr.md))
- Manual (`workflow_dispatch`): `checks` and `image`, no push
- Weekly: [ADR 0011](0011-security-gates.md)

**Chart checked against a real API server:** `checks` creates a kind cluster from the same [`deploy/kind/cluster.yaml`](../../../deploy/kind/cluster.yaml) as the laptop, installs CRDs with the same `make crds`, then a server-side dry run checks the rendered chart against Pod Security `restricted` and the Gateway API and Load Balancer Controller CRD schemas.

**Negative tests:** three commands must fail with the expected error: render without image tag, plain pod in the app namespace, invalid target type.

**Supply chain:**

- Actions pinned to a full commit SHA, version in a comment. Tags can be moved: in March 2026 most tags of a widely used scanner action were moved to malicious commits ([GHSA-69fq-xp46-6x23](https://github.com/aquasecurity/trivy/security/advisories/GHSA-69fq-xp46-6x23)).
- Tools from `mise.lock` (same as the laptop, checksums for both runner platforms), mise version pinned; each job installs only what it uses.
- Terraform providers must match the committed lock file (`init -lockfile=readonly`); TFLint AWS plugin pinned in [`.tflint.hcl`](../../../infra/terraform/.tflint.hcl).
- CRD files checked against a pinned sha256 before apply.
- Read-only workflow token, not kept on disk by checkout.

**Lint errors, not style:** [`ruff.toml`](../../../ruff.toml) selects error-level rules only. Ruff's default set changes between releases; without an explicit list the result depends on the Ruff version.

**Scans first reported, then blocking:** Trivy first ran without `--exit-code`, so findings could be fixed before they failed runs; the recorded image scan listed 2 critical CVEs in Python packages ([evidence](../evidence/phase-3/03-image-job.txt#L1766-L1783)). Blocking since [ADR 0011](0011-security-gates.md). TFLint fails on any finding, warnings included.

## Consequences

- **Same checks as the laptop:** same tools, versions, cluster config and commands.
- **Pod Security and CRD schemas checked on every pull request,** which a static check such as kubeconform cannot do. Cost: a kind cluster per run; node Ready after 19 s in the recorded run ([evidence](../evidence/phase-3/02-checks-job.txt#L327-L329)).
- **Fast without a build cache:** arm64 build about 50 s; jobs 1m26s and 1m43s ([findings](../findings.md#ci-github-actions), [run](../evidence/phase-3/01-run.txt#L8-L9)).
- **Built on every pull request, pushed only from `main`:** on a pull request the image is built, tested, discarded ([ADR 0008](0008-push-image-to-ecr.md)).
- **Enforced on `main`:** a ruleset ([`.github/rulesets/main.json`](../../../.github/rulesets/main.json), applied through the GitHub API) accepts changes only through a pull request, merged with a merge commit after the four jobs pass; no force push, no deletion, no bypass, administrators included. A merge was refused while checks ran and went through after they passed ([evidence](../evidence/security/10-main-ruleset.txt#L2-L23)).
