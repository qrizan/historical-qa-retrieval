module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "21.30.2"

  name               = local.project
  kubernetes_version = "1.37"

  # New clusters default to extended support, which is billed at a higher
  # hourly rate once standard support ends. STANDARD upgrades the cluster instead.
  upgrade_policy = {
    support_type = "STANDARD"
  }

  # kubectl and helm reach the public endpoint, limited to the operator's IP.
  # Nodes reach the API server through the private endpoint inside the VPC.
  endpoint_public_access       = true
  endpoint_private_access      = true
  endpoint_public_access_cidrs = var.cluster_endpoint_allowed_cidrs

  # Access entries only; the aws-auth ConfigMap is deprecated.
  authentication_mode = "API"
  # Cluster admin access entry for the identity that runs terraform apply.
  enable_cluster_creator_admin_permissions = true

  # Pods get AWS credentials through EKS Pod Identity, so no IRSA OIDC provider.
  enable_irsa = false

  # Control plane logs in CloudWatch cost money and the log group can outlive
  # the cluster; kubectl output is used instead.
  enabled_log_types           = []
  create_cloudwatch_log_group = false

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets

  # Exact versions, so every rebuild installs the same add-ons.
  addons = {
    # Installed before the nodes: nodes stay NotReady without the CNI, and
    # pods that use Pod Identity need the agent.
    vpc-cni = {
      addon_version  = "v1.23.2-eksbuild.12"
      before_compute = true
      # aws-node gets its AWS permissions through Pod Identity, not the node role.
      pod_identity_association = [{
        role_arn        = module.vpc_cni_pod_identity.iam_role_arn
        service_account = "aws-node"
      }]
    }
    eks-pod-identity-agent = {
      addon_version  = "v1.5.0-eksbuild.3"
      before_compute = true
    }
    kube-proxy = {
      addon_version = "v1.37.0-eksbuild.39"
    }
    coredns = {
      addon_version = "v1.14.7-eksbuild.35"
    }
    metrics-server = {
      addon_version = "v0.9.1-eksbuild.2"
    }
  }

  eks_managed_node_groups = {
    default = {
      ami_type = "AL2023_ARM_64_STANDARD"
      # Pinned AMI release; otherwise each new node group takes the latest AMI.
      use_latest_ami_release_version = false
      ami_release_version            = "1.37.1-20261119"

      # Spot, with two equivalent 4 vCPU Graviton types so capacity is not
      # tied to a single instance type.
      capacity_type  = "SPOT"
      instance_types = ["c7g.xlarge", "c8g.xlarge"]

      # The VPC CNI policy is on the aws-node Pod Identity role instead.
      iam_role_attach_cni_policy = false

      # Fixed size: no node autoscaling.
      min_size     = 2
      max_size     = 2
      desired_size = 2

      # Same size and type as the AMI's root volume, but encrypted with the
      # account's default EBS key; the AMI's own mapping is unencrypted.
      block_device_mappings = {
        xvda = {
          device_name = "/dev/xvda"
          ebs = {
            volume_size           = 20
            volume_type           = "gp3"
            iops                  = 3000
            throughput            = 125
            encrypted             = true
            delete_on_termination = true
          }
        }
      }
    }
  }
}
