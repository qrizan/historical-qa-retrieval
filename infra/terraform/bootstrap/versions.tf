terraform {
  # Same version as mise.toml; Terraform refuses to run with any other version.
  required_version = "= 1.17.3"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "= 6.75.0"
    }
  }
}
