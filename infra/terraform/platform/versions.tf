terraform {
  # Same version as mise.toml; Terraform refuses to run with any other version.
  required_version = "= 1.17.3"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "= 6.75.0"
    }
    # Not used directly: the EKS module requires them with open version ranges.
    # Pinned here so this layer, not the module, decides every provider version.
    tls = {
      source  = "hashicorp/tls"
      version = "= 4.4.2"
    }
    time = {
      source  = "hashicorp/time"
      version = "= 0.14.2"
    }
    cloudinit = {
      source  = "hashicorp/cloudinit"
      version = "= 2.4.1"
    }
    null = {
      source  = "hashicorp/null"
      version = "= 3.3.2"
    }
  }
}
