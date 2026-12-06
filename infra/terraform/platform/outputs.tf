output "cluster_name" {
  description = "EKS cluster name; used for the kubeconfig and the Load Balancer Controller."
  value       = module.eks.cluster_name
}

output "region" {
  description = "AWS region of the cluster; the Load Balancer Controller cannot read it from instance metadata."
  value       = var.region
}

output "vpc_id" {
  description = "VPC of the cluster; the Load Balancer Controller cannot read it from instance metadata."
  value       = module.vpc.vpc_id
}

output "lbc_namespace" {
  description = "Namespace of the Load Balancer Controller service account that its Pod Identity role trusts."
  value       = local.lbc_namespace
}

output "lbc_service_account" {
  description = "Service account name that the Load Balancer Controller Helm release must use."
  value       = local.lbc_service_account
}

output "project" {
  description = "Project name; the Load Balancer Controller tags the AWS resources it creates with it."
  value       = local.project
}
