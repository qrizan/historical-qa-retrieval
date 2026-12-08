# ADR 0009: The EKS platform layer

**Status:** Accepted. Changed in the security pass ([ADR 0011](0011-security-gates.md)): the VPC CNI has its own EKS Pod Identity role instead of the node role.

## Context

- Chart tested on kind ([ADR 0001](0001-validate-on-kind-before-eks.md)); AWS needs a cluster, a network and an identity for the Load Balancer Controller.
- Total AWS budget below $10. EKS control plane and NAT gateway are billed per hour even when idle; an EKS cluster cannot be paused.
- One operator, no long-lived access keys ([ADR 0007](0007-terraform-bootstrap-layer.md)).
- App pod: request 1 CPU and 1536 MiB, limit 2 CPUs ([ADR 0004](0004-resources-and-autoscaling.md)). Rollout, HPA 2 → 4 and node drain all need room beyond the 2 minimum replicas.

## Decision

Second layer, [`infra/terraform/platform`](../../../infra/terraform/platform/): `make platform` at the start of a session, `make destroy` at the end. Modules `terraform-aws-modules/vpc` 6.9.0, `eks` 21.30.2, `eks-pod-identity` 2.12.0; AWS provider 6.75.0. State in the bootstrap bucket, own key.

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
    n1 & n2 -->|"AWS APIs and image registries"| nat
    n1 & n2 -->|"ECR image layers"| s3
```

| Part | Setting | Why |
|---|---|---|
| Zones | Two, chosen by zone ID (e.g. `use1-az6`), not name | ALB needs two zones. Zone names map to different zones per account; IDs do not |
| Subnets | Nodes and pods in private `/20`; ALB and NAT in public `/24` | With the VPC CNI every pod takes a subnet IP |
| Outbound | One NAT gateway, S3 gateway endpoint | Nodes need AWS APIs and registries. One NAT costs half of one per zone. ECR layers come from S3; the gateway endpoint is free and skips the NAT |
| Cluster | EKS 1.37, upgrade policy `STANDARD`; not Auto Mode, not Fargate | 1.37 was the EKS default on 5 Dec 2026, standard support until 1 Dec 2027. New clusters default to extended support: $0.60/h instead of $0.10. Auto Mode and Fargate hide the nodes and controllers this project sets up |
| API endpoint | Public, operator's IP only (`0.0.0.0/0` rejected by validation); private endpoint on | `kubectl` from the laptop; nodes reach the API inside the VPC |
| Cluster access | EKS access entries; the identity running `apply` gets cluster admin | `aws-auth` ConfigMap is deprecated; the admin entry is visible in the state |
| Nodes | One managed node group: 2 Spot nodes, `c7g.xlarge` or `c8g.xlarge` (Graviton, 4 vCPUs, 8 GiB), fixed size, AMI release pinned, encrypted root volume | Below |
| Add-ons | VPC CNI, kube-proxy, CoreDNS, Pod Identity Agent, metrics-server as EKS add-ons, exact versions | Created and deleted with the cluster; same versions on every rebuild |
| Pod identities | EKS Pod Identity roles: Load Balancer Controller (published IAM policy plus one read-only action), VPC CNI ([ADR 0011](0011-security-gates.md)). Each trust policy: own namespace and service account only | EKS best practices recommend Pod Identity; no IRSA OIDC provider. The app has no AWS role |
| Logs | Control plane logs off | CloudWatch is billed and the log group can outlive the cluster; evidence from `kubectl` instead |

**Why two 4-vCPU nodes** (sized by the sum of CPU requests, not the pod count):

- `c7g.large` (2 vCPUs): one app pod next to the system pods; two nodes hold exactly the 2 minimum replicas, no room for rollout, HPA or drain.
- `c7g.xlarge`: three app pods per node; all three work without chart changes.
- Graviton and Spot: listed in the EKS cost optimization guide. A Spot interruption is acceptable for a demo.
- Two equivalent types, so Spot capacity is not tied to one. Phase 6 got one `c8g.xlarge` ([findings](../findings.md#running-cluster-and-rebuild-from-zero)).
- Not T4g: the app is CPU-bound; T4g launches in `unlimited` mode by default and bills surplus credits above the baseline.
- No node autoscaling: two 4-vCPU nodes already use the account's Spot vCPU quota of 8.

**Applied from the laptop, not CI.** Teams usually apply from a pipeline after review. Here one operator creates and destroys the layer per session, and the API accepts only the operator's IP. CI checks the code (`fmt`, `validate`, TFLint, Trivy) without AWS access. Pipeline apply would need a wide-permission Terraform role and explicit access entries; not built.

**Destroyed in a fixed order:** [`make destroy`](../../../Makefile) runs [`scripts/destroy.sh`](../../../scripts/destroy.sh):

1. Uninstall the app release; its Gateway owns the ALB, so the controller deletes the ALB
2. Wait until the ELB and EC2 APIs show no load balancer, target group or controller security group in the VPC
3. Uninstall the controller
4. `terraform destroy` (shows the plan, asks)
5. Check for a leftover cluster, VPC or Elastic IP

If the cluster were deleted first, the controller could not delete the ALB, and the ALB would block VPC deletion.

## Consequences

- **Built and destroyed several times:** `make platform` 12m52s and 20m34s, `make destroy` 14m29s to 18m04s, nothing left after any destroy ([findings](../findings.md#build-and-tear-down)). The load balancer was always gone at the first check; the step 2 wait loop never waited ([findings](../findings.md#not-proven-yet)).
- **About $0.33–0.35/h while it exists** (AWS prices on 5 Dec 2026): control plane, NAT gateway, ALB, public IPv4, two Spot nodes. Plus EBS, KMS, load balancer capacity units, data transfer; Spot prices change.
- **Every session starts from nothing:** new API endpoint per rebuild, `make platform` rewrites the kubeconfig. A network change mid-session needed an allow list update ([incidents](../incidents.md)).
- **Recreated, not upgraded:** the vCPU quota leaves no room for an extra node during a node group update.
- **Single points of failure, accepted for a short-lived demo:** NAT gateway zone failure cuts private subnet egress. Spot interruption not tested.
- **Pods do not spread again after a drain** ([findings](../findings.md#node-drain-under-load)).
- **Accepted scanner findings** ([`.trivyignore`](../../../.trivyignore), with reasons):
  - no VPC Flow Logs, no control plane logs (both billed, both leave log groups)
  - public API endpoint, operator's IP only, IAM authentication still required
  - node egress to any address, needed for AWS services and public registries; restricting it (firewall, egress proxy) is out of scope
