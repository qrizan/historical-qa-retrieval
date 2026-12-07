# Evidence: phase 8, the last destroy

Recorded on 2026-12-07, at the end of the session, from the phase 7 clone. After this step, only the bootstrap layer (state bucket, ECR, GitHub OIDC role) is left, and nothing is billed per hour. The account ID is masked as `XXXXXXXXXXXX` and the operator's IP address as `x.x.x.x/32`; the home directory is shown as `~`. Results and numbers are in [findings](../../findings.md).

| File | What it shows |
|---|---|
| [01-destroy.txt](01-destroy.txt) | `make destroy` checks the AWS identity and access to the cluster ([L7-L38](01-destroy.txt#L7-L38)). It uninstalls the app release first, so the controller deletes the ALB, its target group and its security groups ([L40-L44](01-destroy.txt#L40-L44)), then the controller ([L46](01-destroy.txt#L46)). `terraform destroy` removes all 62 resources and leaves the state empty ([L2240](01-destroy.txt#L2240), [L2458-L2459](01-destroy.txt#L2458-L2459)). The leftover check finds no EKS cluster, VPC or Elastic IP ([L2472-L2473](01-destroy.txt#L2472-L2473)). The Tagging API report can still list resources deleted minutes earlier, so it is a report only ([L2461](01-destroy.txt#L2461)). Wall time: [L2477](01-destroy.txt#L2477) |
