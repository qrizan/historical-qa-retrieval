# ADR 0006: The CI pipeline

**Status:** Accepted

## Context

Every change to the chart, the Dockerfile, or the app should be checked the same way, on a clean machine, before it is merged. The checks must not need AWS. The image runs on Graviton (arm64) nodes on EKS, while the laptop is x86. The repository is private while it is being built, so every CI minute counts against a monthly allowance.

## Decision

One GitHub Actions workflow, [`ci.yml`](../../../.github/workflows/ci.yml), with two jobs that run in parallel.

| Job | Runner | Steps |
|---|---|---|
| `checks` | `ubuntu-24.04` (x64) | ruff, `helm lint`, a kind cluster with server-side dry runs and negative tests, Trivy config scan |
| `image` | `ubuntu-24.04-arm` | Native arm64 build, smoke test without network, Trivy image scan |

**Trigger.** Pull requests to `main`, and manual runs. The `pull_request` event already tests the merge of the branch into `main`, and pull requests are merged with a merge commit, so the workflow does not run again on push to `main`. A newer push to the same pull request cancels the run in progress.

**Validate the chart against a real API server.** The `checks` job creates a kind cluster from the same [`deploy/kind/cluster.yaml`](../../../deploy/kind/cluster.yaml) used locally. A server-side dry run then checks the rendered chart against the Pod Security `restricted` profile and against the Gateway API and AWS Load Balancer Controller CRD schemas.

**Negative tests.** Three commands must fail, and the job checks that each fails with the expected message: rendering without an image tag, a plain pod in the app namespace, and an invalid target type.

**Supply chain.**

- Actions are pinned to a full commit SHA, with the version in a comment. A tag can be moved to other code; a commit cannot. In March 2026, most tags of a widely used scanner action were moved to malicious commits ([GHSA-69fq-xp46-6x23](https://github.com/aquasecurity/trivy/security/advisories/GHSA-69fq-xp46-6x23)).
- Tools (ruff, Trivy, kind, kubectl, Helm) come from `mise.lock`, the same as locally, with checksums for both runner platforms. The mise version is pinned too.
- The CRD files are checked against a pinned sha256 before they are applied.
- The job token is read-only, and checkout does not keep it on disk.

**Lint errors, not style.** [`ruff.toml`](../../../ruff.toml) selects error-level rules only. Ruff's default rule set changes between releases, so without an explicit list the result would depend on the Ruff version, not on the code.

**Scans report, they do not block.** Trivy runs without `--exit-code`. Its findings are reviewed and fixed as separate work (see [findings](../findings.md#ci-github-actions)).

## Consequences

- **The checks are the ones run locally.** The same tools, versions, cluster config, and commands, so a failure in CI can be reproduced on the laptop.
- **Pod Security and CRD schemas are checked on every pull request,** which a static schema check such as kubeconform cannot do. The cost is a kind cluster in every run; its node was Ready after 19 s.
- **Fast enough without a build cache.** The native arm64 build takes about 50 s, and a run takes under 2 minutes ([findings](../findings.md#ci-github-actions)). A cache would add complexity for little gain.
- **Nothing is pushed yet.** The image is built and tested, then discarded. Pushing to a registry needs AWS credentials through OIDC, which comes with the AWS setup.
- **Not enforced yet.** No branch protection requires the jobs to pass, and scanner findings do not fail the build.
