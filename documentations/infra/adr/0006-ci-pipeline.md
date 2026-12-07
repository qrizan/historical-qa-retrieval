# ADR 0006: The CI pipeline

**Status:** Accepted. Amended by [ADR 0008](0008-push-image-to-ecr.md): the image is pushed to ECR after a merge to `main`. Amended by [ADR 0011](0011-security-gates.md): the scans fail the build, two jobs and a weekly run are added.

## Context

Every change to the chart, the Dockerfile, the Terraform code, or the app should be checked the same way, on a clean machine, before it is merged. The checks must not need AWS. The image runs on Graviton (arm64) nodes on EKS, while the laptop is x86. The repository is private while it is being built, so every CI minute counts against a monthly allowance.

## Decision

One GitHub Actions workflow, [`ci.yml`](../../../.github/workflows/ci.yml), with two main jobs that run in parallel. [ADR 0011](0011-security-gates.md) adds two smaller jobs, a secret scan and a signature check.

| Job | Runner | Steps |
|---|---|---|
| `checks` | `ubuntu-24.04` (x64) | ruff, `helm lint`, `terraform fmt` and `validate`, TFLint, a kind cluster with server-side dry runs and negative tests, Trivy config scan of the Dockerfile, chart and Terraform |
| `image` | `ubuntu-24.04-arm` | Native arm64 build, smoke test without network, Trivy image scan, and after a merge, push to ECR |

**Trigger.** Pull requests to `main`, and manual runs. A newer push to the same pull request cancels the run in progress. A push to `main`, which is a merged pull request, runs only the `image` job and pushes the image ([ADR 0008](0008-push-image-to-ecr.md)).

**Validate the chart against a real API server.** The `checks` job creates a kind cluster from the same [`deploy/kind/cluster.yaml`](../../../deploy/kind/cluster.yaml) used locally. A server-side dry run then checks the rendered chart against the Pod Security `restricted` profile and against the Gateway API and AWS Load Balancer Controller CRD schemas.

**Negative tests.** Three commands must fail, and the job checks that each fails with the expected message: rendering without an image tag, a plain pod in the app namespace, and an invalid target type.

**Supply chain.**

- Actions are pinned to a full commit SHA, with the version in a comment. A tag can be moved to other code; a commit cannot. In March 2026, most tags of a widely used scanner action were moved to malicious commits ([GHSA-69fq-xp46-6x23](https://github.com/aquasecurity/trivy/security/advisories/GHSA-69fq-xp46-6x23)).
- Tools (ruff, Trivy, kind, kubectl, Helm, Terraform, TFLint, the AWS CLI, and since ADR 0011 trufflehog and cosign) come from `mise.lock`, the same as locally, with checksums for both runner platforms. Each job installs only the tools it uses. The mise version is pinned too.
- The Terraform provider must match the committed lock file (`init -lockfile=readonly`), and the TFLint AWS plugin version is pinned in [`.tflint.hcl`](../../../infra/terraform/.tflint.hcl).
- The CRD files are checked against a pinned sha256 before they are applied.
- The job token is read-only, and checkout does not keep it on disk.

**Lint errors, not style.** [`ruff.toml`](../../../ruff.toml) selects error-level rules only. Ruff's default rule set changes between releases, so without an explicit list the result would depend on the Ruff version, not on the code.

**Scans first reported, then blocked.** Trivy first ran without `--exit-code`, so its findings could be reviewed and fixed before they could fail a run ([findings](../findings.md#ci-github-actions)). Since [ADR 0011](0011-security-gates.md), they fail the build. TFLint is a linter, not a scan: any finding, warnings included, fails the job.

## Consequences

- **The checks are the ones run locally.** The same tools, versions, cluster config, and commands, so a failure in CI can be reproduced on the laptop.
- **Pod Security and CRD schemas are checked on every pull request,** which a static schema check such as kubeconform cannot do. The cost is a kind cluster in every run; its node was Ready after 19 s.
- **Fast enough without a build cache.** The native arm64 build takes about 50 s, and a pull request run takes about 2 minutes ([findings](../findings.md#ci-github-actions)). A cache would add complexity for little gain.
- **Pushed only after a merge.** On a pull request the image is built and tested, then discarded. After the merge, the same job pushes it to ECR ([ADR 0008](0008-push-image-to-ecr.md)).
- **Not enforced yet.** No branch protection requires the jobs to pass.
