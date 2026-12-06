locals {
  vpc_cidr = "10.0.0.0/16"
}

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "6.9.0"

  name = local.project
  cidr = local.vpc_cidr
  azs  = var.availability_zone_ids

  # Nodes and pods live in the private subnets. With the VPC CNI every pod takes
  # an IP from its subnet, so these are wide: 10.0.0.0/20 and 10.0.16.0/20.
  private_subnets = [for i, _ in var.availability_zone_ids : cidrsubnet(local.vpc_cidr, 4, i)]
  # Public subnets only hold the ALB and the NAT gateway: 10.0.48.0/24 and 10.0.49.0/24.
  public_subnets = [for i, _ in var.availability_zone_ids : cidrsubnet(local.vpc_cidr, 8, 48 + i)]

  # Nodes reach EKS, ECR and public registries through one NAT gateway. One NAT
  # for the whole VPC is cheaper; if its zone fails, private subnets lose
  # internet access, which is accepted for a short-lived demo.
  enable_nat_gateway = true
  single_nat_gateway = true

  # The AWS Load Balancer Controller picks subnets by these tags.
  public_subnet_tags = {
    "kubernetes.io/role/elb" = "1"
  }
  private_subnet_tags = {
    "kubernetes.io/role/internal-elb" = "1"
  }
}

module "vpc_endpoints" {
  source  = "terraform-aws-modules/vpc/aws//modules/vpc-endpoints"
  version = "6.9.0"

  vpc_id = module.vpc.vpc_id

  endpoints = {
    # Gateway endpoints are free. ECR stores image layers in S3, so image pulls
    # from the private subnets do not go through the NAT gateway.
    s3 = {
      service         = "s3"
      service_type    = "Gateway"
      route_table_ids = module.vpc.private_route_table_ids
      tags            = { Name = "${local.project}-s3" }
    }
  }
}
