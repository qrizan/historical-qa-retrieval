variable "region" {
  description = "AWS region for the platform resources."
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

variable "availability_zone_ids" {
  description = "Two Availability Zone IDs such as use1-az6. IDs, not names: a zone name maps to a different zone in each account. EKS does not allow use1-az3."
  type        = list(string)

  validation {
    condition     = length(var.availability_zone_ids) == 2
    error_message = "availability_zone_ids must list exactly two zones."
  }
}

variable "cluster_endpoint_allowed_cidrs" {
  description = "CIDR blocks allowed to reach the public EKS API endpoint, normally the operator's public IP as /32."
  type        = list(string)

  validation {
    condition = length(var.cluster_endpoint_allowed_cidrs) > 0 && alltrue([
      for cidr in var.cluster_endpoint_allowed_cidrs : can(cidrhost(cidr, 0)) && cidr != "0.0.0.0/0"
    ])
    error_message = "cluster_endpoint_allowed_cidrs must list at least one valid CIDR block, and not 0.0.0.0/0."
  }
}
