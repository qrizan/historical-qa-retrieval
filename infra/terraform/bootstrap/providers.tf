locals {
  project = "historical-qa-retrieval"
}

provider "aws" {
  region = var.region

  # Refuse to run against any other account, e.g. when the wrong profile is active.
  allowed_account_ids = [var.account_id]

  # Applied to every taggable resource; used to find leftovers after destroy.
  default_tags {
    tags = {
      Project   = local.project
      Layer     = "bootstrap"
      ManagedBy = "terraform"
    }
  }
}
