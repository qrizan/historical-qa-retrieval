locals {
  # Service account of the AWS Load Balancer Controller. The controller's Helm
  # values set the same name, so the association matches the pods it creates.
  lbc_namespace       = "kube-system"
  lbc_service_account = "aws-load-balancer-controller"
}

module "aws_lb_controller_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "2.12.0"

  name = "${local.project}-aws-lbc"

  # The controller's published IAM policy for v3.7.1, plus the read-only
  # wafv2:ListWebACLs action.
  attach_aws_lb_controller_policy = true

  # Only this service account may use the role, even if another Pod Identity
  # association points at it.
  trust_policy_conditions = [
    {
      test     = "StringEquals"
      variable = "aws:RequestTag/kubernetes-namespace"
      values   = [local.lbc_namespace]
    },
    {
      test     = "StringEquals"
      variable = "aws:RequestTag/kubernetes-service-account"
      values   = [local.lbc_service_account]
    },
  ]

  associations = {
    controller = {
      cluster_name    = module.eks.cluster_name
      namespace       = local.lbc_namespace
      service_account = local.lbc_service_account
    }
  }
}



# Role for the VPC CNI (aws-node), so its ENI and IP permissions are not on the
# node role, where any process on the node could use them. The vpc-cni add-on
# in cluster.tf creates the Pod Identity association.
module "vpc_cni_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "2.12.0"

  name = "${local.project}-vpc-cni"

  # ec2:CreateTags on network interfaces plus the IPv4 permissions; without
  # the IPv4 flag the policy has no IP address permissions at all.
  attach_aws_vpc_cni_policy = true
  aws_vpc_cni_enable_ipv4   = true

  trust_policy_conditions = [
    {
      test     = "StringEquals"
      variable = "aws:RequestTag/kubernetes-namespace"
      values   = ["kube-system"]
    },
    {
      test     = "StringEquals"
      variable = "aws:RequestTag/kubernetes-service-account"
      values   = ["aws-node"]
    },
  ]
}
