# State lives in the bucket this layer creates. Bucket and region come from
# backend.hcl (git-ignored), because a backend block cannot use variables:
#   terraform init -backend-config=backend.hcl
terraform {
  backend "s3" {
    key          = "bootstrap/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}
