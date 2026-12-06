# Same state bucket as the bootstrap layer, under its own key, so each layer has
# its own state and lock. Bucket and region come from backend.hcl (git-ignored):
#   terraform init -backend-config=backend.hcl
terraform {
  backend "s3" {
    key          = "platform/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}
