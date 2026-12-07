# ADR 0009: The EKS platform layer

**Status:** Accepted. Amended by [ADR 0011](0011-security-gates.md): the VPC CNI gets its own EKS Pod Identity role instead of the node role.

## Context

The chart is proven on kind ([ADR 0001](0001-validate-on-kind-before-eks.md)). On AWS it needs a cluster, a network and an identity for the AWS Load Balancer Controller, within a total AWS budget below $10. The EKS control plane and the NAT gateway are billed per hour even when idle, and an EKS cluster cannot be paused. One person operates the account, without long-lived access keys ([ADR 0007](0007-terraform-bootstrap-layer.md)).

Each app pod requests 1 CPU and 1536 MiB, with a 2-CPU limit ([ADR 0004](0004-resources-and-autoscaling.md)). A rollout, the HPA going from 2 to 4 replicas, and a node drain all need room for pods beyond the 2 minimum replicas.

## Decision

A second Terraform layer, [`infra/terraform/platform`](../../../infra/terraform/platform/). It is created with `make platform` at the start of a work session and removed with `make destroy` at the end. It is built from the community modules `terraform-aws-modules/vpc` 6.9.0, `eks` 21.30.2 and `eks-pod-identity` 2.12.0, with the AWS provider 6.75.0. Its state is in the bootstrap bucket, under its own key.

```mermaid
flowchart LR
    op["Operator laptop"] -->|"kubectl and helm, one IP only"| api["EKS API endpoint"]
    user["User"] -->|"HTTP :80"| alb
    subgraph vpc["VPC 10.0.0.0/16, two zones"]
        subgraph public["Public subnets"]
            alb["ALB"]
            nat["NAT gateway, one zone"]
        end
        subgraph private["Private subnets"]
            n1["Node: Spot, Graviton"]
            n2["Node: Spot, Graviton"]
        end
        s3["S3 gateway endpoint"]
    end
    alb -->|"pod IPs"| n1 & n2
    n1 & n2 -->|"join the cluster, pull from public registries"| nat
    n1 & n2 -->|"ECR image layers"| s3
```

| Part | Setting | Why |
|---|---|---|
| Zones | Two zones, chosen by zone ID (such as `use1-az6`), not by name | An ALB needs subnets in at least two zones. A zone name maps to a different zone in each account; a zone ID does not |
| Subnets | Nodes and pods in private `/20` subnets; the ALB and the NAT gateway in public `/24` subnets | With the VPC CNI, every pod takes an IP from its subnet |
| Outbound traffic | One NAT gateway for the VPC, and an S3 gateway endpoint | Nodes need outbound access to join the cluster and pull images. One NAT gateway costs half of one per zone. ECR serves image layers from S3, and a gateway endpoint is free, so image pulls skip the NAT gateway |
| Cluster | EKS 1.37 with standard support; not EKS Auto Mode, not Fargate | The newest version in standard support. Extended support costs $0.60 per hour instead of $0.10. Auto Mode and Fargate hide the nodes and the controllers this project sets up |
| API endpoint | Public, limited to the operator's IP (`0.0.0.0/0` is rejected by validation); private endpoint on | `kubectl` runs from the laptop. Nodes reach the API server inside the VPC |
| Cluster access | EKS access entries; the identity that runs `apply` gets cluster admin | The `aws-auth` ConfigMap is deprecated. The admin entry is visible in the state |
| Nodes | One managed node group: 2 Spot nodes, `c7g.xlarge` or `c8g.xlarge` (Graviton, 4 vCPUs, 8 GiB), fixed size, AMI release pinned, encrypted root volume | See below |
| Add-ons | VPC CNI, kube-proxy, CoreDNS, EKS Pod Identity Agent and metrics-server as EKS add-ons, with exact versions | They are created and deleted with the cluster, and every rebuild gets the same versions |
| Pod identities | EKS Pod Identity roles for the AWS Load Balancer Controller, with the controller's IAM policy, and for the VPC CNI, with the CNI policy instead of on the node role ([ADR 0011](0011-security-gates.md)). Each trust policy accepts only its own namespace and service account | EKS best practices recommend Pod Identity, so there is no IRSA OIDC provider. The app itself has no AWS role |
| Logs | Control plane logs off | CloudWatch logs are billed, and the log group can outlive the cluster. Evidence comes from `kubectl` instead |

**Why two `c7g.xlarge` nodes.** Node size follows the sum of CPU requests, not the number of pods:

- **A `c7g.large` (2 vCPUs) is too small.** It fits only one app pod next to the system pods. Two nodes would then hold exactly the 2 minimum replicas, so a rollout, the HPA and a drain would have no room.
- **A `c7g.xlarge` fits three app pods,** so all three work without changing the chart.
- **Graviton and Spot are the cheapest options for EKS nodes.** A Spot interruption is acceptable for a demo.
- **Two equivalent instance types,** so Spot capacity is not tied to one type.
- **Not T4g:** a burstable instance throttles this CPU-bound app once its credits run out.
- **No node autoscaling:** two 4-vCPU nodes already use the account's Spot vCPU quota of 8.

**Applied from the laptop, not from CI.** Teams usually run `terraform apply` from a pipeline, after review. Here one operator creates the layer at the start of a session and destroys it at the end, and the cluster API accepts only the operator's IP. CI checks the Terraform code (`fmt`, `validate`, TFLint, Trivy) without AWS access. Applying from a pipeline would need a Terraform role in AWS with wide permissions, and explicit access entries instead of the creator's admin access. It is left for later.

**Destroyed in a safe order.** [`make destroy`](../../../Makefile) runs [`scripts/destroy.sh`](../../../scripts/destroy.sh):

1. Uninstall the app release. Its Gateway owns the ALB, so the controller deletes the ALB.
2. Wait until the ELB and EC2 APIs show no load balancer, target group or controller security group in the VPC.
3. Uninstall the controller.
4. Run `terraform destroy`, which shows the plan and asks for confirmation.
5. Check for a leftover cluster, VPC or Elastic IP.

If Terraform deleted the cluster first, the controller could not delete the ALB, and the ALB would block deleting the VPC.

## Consequences

- **Proven in one session:** built in 12m52s, used, and destroyed in 14m29s with nothing left ([findings](../findings.md#build-and-tear-down)).
- **About $0.33 to $0.35 per hour while it exists.** This covers the control plane, the NAT gateway, the ALB, public IPv4 addresses and two Spot nodes, from AWS prices checked on 5 December 2026. EBS, load balancer capacity units and data transfer come on top. Spot prices change.
- **Every session starts from nothing.** Each rebuild gets a new API endpoint, so `make platform` rewrites the kubeconfig. The operator's IP is checked against `terraform.tfvars` before each session.
- **Recreated, not upgraded.** The vCPU quota leaves no room for an extra node during a node group update.
- **Single points of failure, accepted for a short-lived demo:** if the NAT gateway's zone fails, the private subnets lose outbound access. A Spot interruption has not been tested.
- **Pods do not spread again after a drain** ([findings](../findings.md#node-drain-under-load)).
- **Accepted scanner findings:**
  - no VPC Flow Logs and no control plane logs (both billed, and both can outlive the cluster);
  - a public API endpoint, limited to one IP and still requiring IAM authentication;
  - node egress to any address, which the nodes need to reach AWS services and public registries. Teams usually restrict egress with a firewall or an egress proxy, which is out of scope here.
