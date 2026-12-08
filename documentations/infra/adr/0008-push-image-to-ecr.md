# ADR 0008: Pushing the image to ECR from CI

**Status:** Accepted

## Context

- CI built, tested and discarded the image ([ADR 0006](0006-ci-pipeline.md)); EKS pulls from ECR, so CI must push, which needs AWS credentials in GitHub Actions.
- Long-lived access keys stored in GitHub can leak and need manual rotation.
- Only reviewed code should reach the registry.
- The repository, and its workflow logs, will become public.

## Decision

- **Push only from `main`:** [`ci.yml`](../../../.github/workflows/ci.yml) also runs on push to `main` (a merged pull request). `checks` is skipped there (the pull request already tested the merge into `main`). `image` builds, smoke-tests and scans as on a pull request, then pushes, tagged with the commit SHA.
- **Short-lived credentials via OIDC:** the job gets a GitHub OIDC token; `aws-actions/configure-aws-credentials` exchanges it for temporary credentials of the push role. Trust policy accepts only audience `sts.amazonaws.com` and subject `repo:qrizan/historical-qa-retrieval:ref:refs/heads/main`; a pull request token has another subject and cannot push. Only `image` may request a token (`id-token: write`); the role can push to this one repository only ([`github-oidc.tf`](../../../infra/terraform/bootstrap/github-oidc.tf)).
- **Login with the AWS CLI:** `aws ecr get-login-password | docker login …`, AWS CLI pinned in `mise.lock`; one third-party action fewer.
- **Secrets for values containing the account ID:** role ARN and repository URL are repository secrets, region a variable. GitHub prints variables as is and masks secrets, but does not guarantee masking of values derived from a secret (the registry address cut from the repository URL), so `mask-aws-account-id` is set too. AWS does not treat the account ID as secret; this project keeps it out of public output.
- **Skip an existing tag:** tags are immutable, a second push of the same tag fails. Before pushing, the job checks the tag with `batch-get-image` (part of the push permissions; `DescribeImages` is not) and skips if present. A re-run succeeds without changing the registry.

## Consequences

- **Only merged code in ECR,** each image tagged with its merge commit.
- **No AWS access keys** in GitHub or on the laptop; nothing to rotate.
- **Push path runs only after a merge:** pull requests skip both AWS steps, so a mistake there shows up on `main`. First push and a re-run checked there; account ID in both run logs: 0 ([findings](../findings.md#pushing-the-image-to-ecr)).
- **arm64 only:** single `linux/arm64` manifest; nodes must be arm64 (Graviton).
- **Every merge adds an image** ([size](../findings.md#pushing-the-image-to-ecr)); lifecycle keeps the three most recent ([ADR 0007](0007-terraform-bootstrap-layer.md)).
- **Secrets cannot be read back** from GitHub: set from the bootstrap outputs, set again if that layer is recreated.
