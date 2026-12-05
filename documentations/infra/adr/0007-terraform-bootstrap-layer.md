# ADR 0007: The Terraform bootstrap layer

**Status:** Accepted

## Context

The EKS cluster and its network will be created for a working session and destroyed afterwards, to keep the AWS bill low. A few things must outlive them: the Terraform state, the image registry, and the identity CI uses to push images. They must also exist first, because Terraform needs somewhere to keep the state of everything else. One person operates the AWS account, without long-lived access keys.

## Decision

A separate Terraform layer, [`infra/terraform/bootstrap`](../../../infra/terraform/bootstrap/), applied once and kept.

| Resource | Settings |
|---|---|
| S3 bucket for Terraform state | Name in the account regional namespace, versioning, SSE-S3 encryption, all public access blocked, a bucket policy that denies requests without TLS, `force_destroy` off |
| ECR repository | Immutable tags, scan on push, AES-256 encryption, and a lifecycle policy: untagged images expire after 1 day, and only the 3 most recent images are kept |
| GitHub OIDC provider and IAM role | Only GitHub Actions on the `main` branch of this repository can assume the role, and it can only push to this ECR repository ([ADR 0008](0008-push-image-to-ecr.md)) |

**Plain resources, no modules.** The layer is ten resources from the `hashicorp/aws` provider. A community module would add inputs and nested resources this layer does not need, and hide what is created. Modules pay off for large, well-known building blocks such as a VPC or an EKS cluster.

**Pinned and guarded.** Terraform `1.17.3` and the AWS provider `6.75.0` are pinned exactly, and the provider lock file is committed. The provider refuses to run against any account other than the one in `terraform.tfvars` (`allowed_account_ids`), and tags every resource with `Project`, `Layer` and `ManagedBy`.

**State in the bucket it creates.** The state is stored as `bootstrap/terraform.tfstate` in the layer's own bucket, with S3 native locking (`use_lockfile`). The bucket name and region come from a git-ignored `backend.hcl`, because a backend block cannot use variables.

**Account regional bucket name.** S3 bucket names are global, so anyone could create a bucket with a predictable name first. A name in the account regional namespace (`…-<account id>-<region>-an`) can only be created by this account, in this region.

**SSE-S3 and AES-256, not a KMS key.** A customer managed KMS key costs $1 a month per key, in a layer that is never destroyed. The state holds no secrets, and access is already limited by IAM, the public access block and the TLS-only policy.

**Credentials from the environment.** The code has no credentials and no profile. Locally, Terraform uses the temporary credentials of an `aws login` session, and [`make bootstrap`](../../../Makefile) reads `AWS_PROFILE` from the environment.

## Consequences

- **Applied once, then rarely changed.** `make bootstrap` runs `init` and an interactive `apply`, which shows the plan and asks for confirmation before changing anything. On the existing layer it reports no changes ([findings](../findings.md#aws-bootstrap-layer)).
- **The first apply needs local state.** The bucket that holds the state is created by this layer, so the first apply ran with local state, which was then moved into the bucket with `terraform init -migrate-state`. The evidence records this path. Starting again in an empty account would follow it too, but that has not been repeated.
- **Hard to delete by accident.** With `force_destroy` off, Terraform cannot delete the bucket while it holds state.
- **Almost free.** A few KB of state, and ECR storage for at most three images ([findings](../findings.md#pushing-the-image-to-ecr)).
- **Accepted scanner findings:** no customer managed KMS key on the bucket and the repository, and no access logging on the state bucket, which would need a second bucket. Access to the state can be audited with CloudTrail data events if needed.
