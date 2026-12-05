variable "region" {
  description = "AWS region for the bootstrap resources."
  type        = string
}

variable "account_id" {
  description = "AWS account ID that Terraform is allowed to change."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.account_id))
    error_message = "account_id must be a 12-digit AWS account ID."
  }
}

variable "github_repository" {
  description = "GitHub repository (owner/name) whose main branch may push images to ECR."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$", var.github_repository))
    error_message = "github_repository must look like owner/name."
  }
}
