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
