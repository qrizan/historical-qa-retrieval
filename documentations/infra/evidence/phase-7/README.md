# Evidence: phase 7, rebuild from zero

Recorded on 2026-12-07. The phase 6 cluster is destroyed, then a second fresh clone of `main` at `fb44f64` rebuilds everything with the same `make` targets. The rebuilt cluster is then compared with phase 6. "From zero" means the platform layer: the bootstrap layer (state bucket, ECR, GitHub OIDC role) stays, as designed. The account ID is masked as `XXXXXXXXXXXX` and the operator's IP address as `x.x.x.x/32`; the home directory is shown as `~`. Results and numbers are in [findings](../../findings.md).

## Steps

| File | Step | What it shows |
|---|---|---|
| [01-destroy-phase-6.txt](01-destroy-phase-6.txt) | `make destroy` of the phase 6 cluster | The app release goes first, so the controller deletes the ALB it created ([L40-L44](01-destroy-phase-6.txt#L40-L44)). Then `terraform destroy` removes all 62 resources ([L2240](01-destroy-phase-6.txt#L2240), [L2467-L2468](01-destroy-phase-6.txt#L2467-L2468)), and the leftover check finds no cluster, VPC or Elastic IP ([L2477-L2478](01-destroy-phase-6.txt#L2477-L2478)). The Tagging API report can still list resources deleted minutes earlier ([L2470](01-destroy-phase-6.txt#L2470)). Wall time: [L2482](01-destroy-phase-6.txt#L2482) |
| [02-fresh-clone.txt](02-fresh-clone.txt) | Fresh clone and local files | A clean checkout of `fb44f64` ([L5-L9](02-fresh-clone.txt#L5-L9)) with no `.terraform` directory and no local files ([L11-L40](02-fresh-clone.txt#L11-L40)). Tools are installed from `mise.lock`; they were already in the laptop's cache ([L42-L57](02-fresh-clone.txt#L42-L57)), so this proves a fresh checkout, not a clean machine. The git-ignored files are written from the committed example files ([L68-L72](02-fresh-clone.txt#L68-L72)). The mask also hides the example placeholders in those commands. Compared with the phase 6 clone, only the operator IP differs ([L77-L83](02-fresh-clone.txt#L77-L83)) |
| [03-bootstrap.txt](03-bootstrap.txt) | `make bootstrap` | `terraform init` downloads the pinned provider ([L12](03-bootstrap.txt#L12)). `apply` finds `No changes` ([L43](03-bootstrap.txt#L43), [L49](03-bootstrap.txt#L49)): the bootstrap layer matches the code. This step is also what lets `make app-eks` read the ECR URL in a fresh clone. Wall time: [L57](03-bootstrap.txt#L57) |
| [04-platform-apply.txt](04-platform-apply.txt) | `make platform` | 62 resources, the same count as the phase 6 cluster ([L1922](04-platform-apply.txt#L1922), [L2201](04-platform-apply.txt#L2201); phase 6 destroy plan: [01 L2240](01-destroy-phase-6.txt#L2240)). The NAT gateway ([L2055](04-platform-apply.txt#L2055)), the EKS cluster ([L2142](04-platform-apply.txt#L2142)) and the node group ([L2186](04-platform-apply.txt#L2186)), then the kubeconfig context ([L2216](04-platform-apply.txt#L2216)). Wall time: [L2218](04-platform-apply.txt#L2218) |
| [05-endpoint-ip-change.txt](05-endpoint-ip-change.txt) | Operator IP changed | [Interruption: the operator IP changed](#interruption-the-operator-ip-changed) |
| [06-addons.txt](06-addons.txt) | `make addons` | Both CRD files match their pinned sha256 ([L12-L13](06-addons.txt#L12-L13)). The controller chart is `deployed` ([L67](06-addons.txt#L67)) and the GatewayClass is accepted ([L76](06-addons.txt#L76)). Wall time: [L78](06-addons.txt#L78) |
| [07-app-eks.txt](07-app-eks.txt) | `make app-eks` | The chart is installed with the image of the cloned commit, looked up in ECR and pulled by digest ([L5-L13](07-app-eks.txt#L5-L13), [L21](07-app-eks.txt#L21)). Wall time: [L26](07-app-eks.txt#L26) |
| [08-verify.txt](08-verify.txt) | `make verify` | Nodes, pods and the Gateway are ready ([L4-L22](08-verify.txt#L4-L22)). Through the new ALB, `/health` answers 200 and a search returns results ([L28-L30](08-verify.txt#L28-L30)). Wall time: [L32](08-verify.txt#L32) |
| [09-plan-no-changes.txt](09-plan-no-changes.txt) | `terraform plan` after the rebuild | `No changes` ([L110](09-plan-no-changes.txt#L110)), exit code 0 ([L115](09-plan-no-changes.txt#L115)) |
| [10-compare-with-phase-6.txt](10-compare-with-phase-6.txt) | Comparison | [Same result as phase 6](#same-result-as-phase-6) |

## Interruption: the operator IP changed

The public API endpoint of the cluster accepts only the operator's IP address (`/32`). After `make platform`, the laptop moved to a different network. `make addons` then timed out reaching the cluster endpoint, while `terraform plan` still worked, because Terraform talks to the AWS APIs and not to the cluster. Those failed runs are not kept here. The IP had also changed between the two clones ([02 L81-L83](02-fresh-clone.txt#L81-L83)).

The fix is made in code, not in the console ([05-endpoint-ip-change.txt](05-endpoint-ip-change.txt)):

1. The new IP does not match `terraform.tfvars` ([L2-L3](05-endpoint-ip-change.txt#L2-L3)).
2. The new IP is written to `terraform.tfvars` without printing it ([L5-L8](05-endpoint-ip-change.txt#L5-L8)), and the formatting check passes ([L10-L11](05-endpoint-ip-change.txt#L10-L11)).
3. `make platform` updates the cluster in place: only `public_access_cidrs` changes, and nothing is created or destroyed ([L224-L242](05-endpoint-ip-change.txt#L224-L242), [L271](05-endpoint-ip-change.txt#L271)). Wall time: [L288](05-endpoint-ip-change.txt#L288).

The rebuild then continues from `make addons`.

## Same result as phase 6

From [10-compare-with-phase-6.txt](10-compare-with-phase-6.txt):

- **Nodes:** the same kubelet, OS image, kernel and container runtime as in phase 6 ([L2-L9](10-compare-with-phase-6.txt#L2-L9)). Spot may pick either allowed instance type: both rebuilt nodes are `c7g.xlarge`, while phase 6 had one `c7g.xlarge` and one `c8g.xlarge`.
- **Node group:** the pinned AMI release, capacity type, instance types and size, as pinned in the code ([L17-L20](10-compare-with-phase-6.txt#L17-L20), [L22-L36](10-compare-with-phase-6.txt#L22-L36)).
- **Add-ons:** the five pinned versions, all `ACTIVE` ([L11-L16](10-compare-with-phase-6.txt#L11-L16), [L38-L43](10-compare-with-phase-6.txt#L38-L43)).
- **Helm charts:** the controller chart `3.7.1` and the app chart ([L45-L48](10-compare-with-phase-6.txt#L45-L48)).
- **App image:** the same digest as in phase 6 ([L50-L54](10-compare-with-phase-6.txt#L50-L54)).
