# ADR 0007: The Terraform bootstrap layer

**Status:** Accepted

## Context

- EKS and its network are created per work session and destroyed after, to keep the bill low.
- Some things must outlive them and exist first: Terraform state, image registry, CI push identity.
- One operator, no long-lived access keys.

## Decision

Separate layer, [`infra/terraform/bootstrap`](../../../infra/terraform/bootstrap/), created once and kept.

| Resource | Settings |
|---|---|
| S3 bucket for Terraform state | Account regional namespace name, versioning, SSE-S3, all public access blocked, bucket policy denies non-TLS requests, `force_destroy` at its default (off) |
| ECR repository | Immutable tags, scan on push, AES-256, lifecycle: untagged images expire after 1 day, only the 3 most recent kept |
| GitHub OIDC provider and IAM role | Assumable only by GitHub Actions on `main` of this repository; can only push to this ECR repository ([ADR 0008](0008-push-image-to-ecr.md)) |

- **Plain resources, no modules:** ten `hashicorp/aws` resources. A community module would add unneeded inputs and nested resources and hide what is created. The platform layer (VPC, EKS) uses community modules ([ADR 0009](0009-eks-platform-layer.md)).
- **Pinned and guarded:** Terraform `1.17.3`, AWS provider `6.75.0`, lock file committed. `allowed_account_ids` refuses any account but the one in `terraform.tfvars`; every resource tagged `Project`, `Layer`, `ManagedBy`.
- **State in its own bucket:** `bootstrap/terraform.tfstate`, S3 native locking (`use_lockfile`). Bucket name and region in a git-ignored `backend.hcl` (backend blocks cannot use variables).
- **Account regional bucket name:** shared-namespace names are global, so another account could take a predictable name first or reuse it after deletion. AWS recommends the account regional namespace (`…-<account id>-<region>-an`), owned only by this account ([bucket naming](https://docs.aws.amazon.com/AmazonS3/latest/userguide/bucketnamingrules.html)).
- **SSE-S3 and AES-256, no KMS key:** a customer managed key costs $1/month in a layer never destroyed. State holds no secrets; access already limited by IAM, public access block, TLS-only policy.
- **Credentials from the environment:** none in the code. On the laptop, temporary credentials of an `aws login` session via `AWS_PROFILE` when [`make bootstrap`](../../../Makefile) ran.

## Consequences

- **Created once, rarely changed:** first apply with local state (bucket did not exist yet), then `terraform init -migrate-state`; plan afterwards: no changes ([evidence 04](../evidence/phase-4/04-bootstrap-migrate-state.txt#L1-L62)). Later `make bootstrap` (`init`, then `apply` showing the plan and asking): no changes ([findings](../findings.md#aws-bootstrap-layer)). A first apply in an empty account was not repeated.
- **Hard to delete by accident:** with `force_destroy` off, Terraform cannot delete a bucket that holds objects.
- **No hourly cost:** state files and at most three images ([findings](../findings.md#pushing-the-image-to-ecr)).
- **Accepted scanner findings** ([`.trivyignore`](../../../.trivyignore), with reasons): no customer managed KMS key on bucket and repository; no access logging on the state bucket (would need a second bucket). State access can be audited with CloudTrail data events if needed.
