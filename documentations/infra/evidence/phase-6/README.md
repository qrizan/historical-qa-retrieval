# Evidence: phase 6, the running system on EKS

Recorded on 2026-12-07 from a fresh clone of `main` at `fb44f64`, after `make platform`, `make addons`, `make app-eks` and `make verify`. The text files are terminal output recorded with `tee`. In them, the account ID is masked as `XXXXXXXXXXXX` and the operator's IP address as `x.x.x.x/32`. In the screenshots, ARNs, URIs, endpoint values and the account ID are covered with white boxes. Results and numbers are in [findings](../../findings.md).

## Terminal output

| File | What it shows |
|---|---|
| [01-plan-no-changes.txt](01-plan-no-changes.txt) | `terraform plan -detailed-exitcode` right after the build: `No changes` ([L110](01-plan-no-changes.txt#L110)), exit code 0 ([L115](01-plan-no-changes.txt#L115)). The real infrastructure matches the code |
| [02-cluster-state.txt](02-cluster-state.txt) | Two arm64 Spot nodes in two zones ([L2-L5](02-cluster-state.txt#L2-L5)). One app pod on each node, the HPA, the Gateway programmed with the ALB address, and the HTTPRoute ([L7-L35](02-cluster-state.txt#L7-L35)) |
| [03-startup-probe.txt](03-startup-probe.txt) | A new pod becomes Ready only after its startup probe, a real search that loads the model. The probe settings ([L3-L4](03-startup-probe.txt#L3-L4)), the pod times ([L6-L9](03-startup-probe.txt#L6-L9)), the first probe refused while the server starts ([L30](03-startup-probe.txt#L30)), and the first `/search` coming from the kubelet ([L46](03-startup-probe.txt#L46), [L55](03-startup-probe.txt#L55)). The events also show a short-lived `FailedBuildModel` warning on the Gateway ([L23](03-startup-probe.txt#L23)), followed by `Successfully reconciled` ([L37](03-startup-probe.txt#L37)) |
| [04-security-in-cluster.txt](04-security-in-cluster.txt) | The security pass, checked on the running cluster. The VPC CNI gets its AWS permissions through Pod Identity: the association ([L2-L7](04-security-in-cluster.txt#L2-L7)), its role's policy ([L9-L17](04-security-in-cluster.txt#L9-L17)), and the credentials URI injected into `aws-node` ([L19-L21](04-security-in-cluster.txt#L19-L21)). The node role has no CNI policy ([L23-L35](04-security-in-cluster.txt#L23-L35)). The app runs as UID 10001 ([L37-L38](04-security-in-cluster.txt#L37-L38)) from an image without pip ([L40-L43](04-security-in-cluster.txt#L40-L43)). It also records the metrics-server TLS setting ([L45-L46](04-security-in-cluster.txt#L45-L46)) and `kubectl top` working ([L48-L51](04-security-in-cluster.txt#L48-L51)). Finally, the ALB target group: target type `ip`, health check on `/health`, both targets healthy ([L53-L67](04-security-in-cluster.txt#L53-L67)) |

## Screenshots

### EKS cluster

![EKS cluster overview](screenshots/01-eks-cluster.png)

EKS console → Clusters → `historical-qa-retrieval`. The cluster is Active on Kubernetes 1.37, platform version `eks.9`, with 2 nodes, 1 node group, 5 add-ons and 2 Pod Identity associations (the load balancer controller and the VPC CNI). Redacted: cluster ARN, API server endpoint, certificate authority, OIDC provider URL and cluster IAM role ARN.

### Nodes and node group

![Nodes and node group](screenshots/02-node-group.png)

EKS console → the cluster → Compute. Two Spot nodes, `c7g.xlarge` and `c8g.xlarge`, both Ready. The node group is Active, with desired size 2 and the pinned AMI release `1.37.1-20261119`. Nothing redacted. The same nodes from the CLI: [02-cluster-state.txt L2-L5](02-cluster-state.txt#L2-L5).

### Application Load Balancer

![Application Load Balancer details](screenshots/03-alb.png)

EC2 console → Load Balancers → the ALB created by the AWS Load Balancer Controller from the Gateway. It is an internet-facing Application Load Balancer, Active, in two Availability Zones, with one listener on HTTP:80. Requests that match no route get a fixed 404; the app's routes are the listener rules. Redacted: load balancer ARN and DNS name.

### Target group

![Target group with two healthy IP targets](screenshots/04-target-group.png)

EC2 console → Target Groups → the group bound to the app Service. Target type IP, and two targets on port 7860, both Healthy. These are the pod IP addresses ([02-cluster-state.txt L13-L14](02-cluster-state.txt#L13-L14)). The same targets from the CLI: [04-security-in-cluster.txt L65-L67](04-security-in-cluster.txt#L65-L67). Redacted: target group ARN.

### Image in ECR and its scan

![ECR image and scan result](screenshots/05-ecr-image-scan.png)

ECR console → `historical-qa-retrieval` → the image tagged with the commit `fb44f64…`. Its digest is the one both pods pulled ([03-startup-probe.txt L28-L29](03-startup-probe.txt#L28-L29)). The ECR basic scan is complete. Basic scanning reports operating system packages only; Python packages are scanned by Trivy in CI. Redacted: image URI.

### GitHub OIDC role

![Trust policy of the GitHub Actions role](screenshots/06-github-oidc-role-trust.png)

IAM console → Roles → `historical-qa-retrieval-github-ecr-push` → Trust relationships. Only the GitHub OIDC provider can assume this role, and only for a token whose `sub` is `repo:qrizan/historical-qa-retrieval:ref:refs/heads/main` and whose `aud` is `sts.amazonaws.com`: a workflow run on `main` of this repository. The role belongs to the bootstrap layer, which stays when the platform layer is destroyed, so this screenshot was taken after the last destroy. Redacted: role ARN and the account ID in the principal.

### The app through the ALB

![The app answering a search through the ALB](screenshots/07-app-via-alb.png)

A browser on the ALB DNS name, with the query "Apa itu Perjanjian Renville?". The app returns the matching paragraph and links to the Wikipedia article, and the footer shows the CC BY-SA 4.0 license of the text. Plain HTTP, because TLS needs a domain and a certificate, which this project does not have.
