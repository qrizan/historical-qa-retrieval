# ADR 0008: Pushing the image to ECR from CI

**Status:** Accepted

## Context

Until now, CI built and tested the image, then discarded it ([ADR 0006](0006-ci-pipeline.md)). EKS will pull the image from ECR, so CI has to push it there, which needs AWS credentials inside GitHub Actions. Long-lived access keys stored in GitHub can leak and must be rotated by hand. Only reviewed code should reach the registry. The repository will become public, and its workflow logs with it.

## Decision

**Push only from `main`.** [`ci.yml`](../../../.github/workflows/ci.yml) also runs on push to `main`, which happens when a pull request is merged. On that event the `checks` job is skipped, because the pull request already tested the merge of the branch into `main`. The `image` job builds, smoke tests and scans the image as on a pull request, then pushes it tagged with the commit SHA.

**Short-lived credentials through OIDC.** The job asks GitHub for an OIDC token, and `aws-actions/configure-aws-credentials` exchanges it for credentials of the push role, valid for one hour. The role's trust policy accepts only tokens with the audience `sts.amazonaws.com` and the subject `repo:qrizan/historical-qa-retrieval:ref:refs/heads/main`. A pull request token has a different subject, so a pull request cannot push. Only the `image` job may request a token (`id-token: write`), and the role can push to this one repository only.

**Login with the AWS CLI.** `aws ecr get-login-password | docker login …`, with the AWS CLI pinned in `mise.lock`. This needs one third-party action fewer.

**Secrets for values that contain the account ID.** The role ARN and the repository URL are repository secrets, and the region is a repository variable. GitHub shows variables in logs as they are, and prints the inputs of each step before it runs, so with variables the account ID would appear in every run log. Secrets are masked. GitHub does not guarantee that parts of a secret are masked, so `mask-aws-account-id` is set as well. AWS does not treat the account ID as secret, but this project keeps it out of public output.

**Skip a tag that already exists.** Tags are immutable, so pushing the same tag twice fails. Before pushing, the job looks the tag up with `batch-get-image`, which is one of the push permissions (`DescribeImages` is not), and skips the push if the tag is there. A re-run of a finished run therefore succeeds without changing the registry.

## Consequences

- **Only merged code reaches ECR,** each image tagged with the merge commit it was built from.
- **No AWS keys anywhere:** not in GitHub, not on the laptop. There is nothing to rotate.
- **The push path runs only after a merge.** On a pull request the two AWS steps are skipped, so a mistake in them shows up on `main`. The first push and a re-run were checked there ([findings](../findings.md#pushing-the-image-to-ecr)).
- **arm64 only.** The image has a single `linux/arm64` manifest, so the nodes that pull it must be arm64 (Graviton).
- **Every merge adds an image** of about 0.5 GB in ECR. The lifecycle policy keeps the three most recent.
- **The secrets cannot be read back** from GitHub. Their source is the output of the bootstrap layer ([ADR 0007](0007-terraform-bootstrap-layer.md)).
