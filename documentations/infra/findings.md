# Findings

What was measured and observed while running the Helm chart on a local kind cluster, in CI, while setting up AWS, on EKS, and in a security pass over the image, CI and tools. This file is the only place for these numbers: the [decision records](adr/) link here, and each section links to the raw output it comes from.

**Setup on kind** ([evidence 01](evidence/phase-2/01-tools-and-cluster.txt)): a laptop with an x86_64 CPU (8 cores) and 16 GB RAM, running one kind node with Kubernetes 1.37.0. Every number below comes from a single run and varies between runs, so read the numbers as rough sizes, not exact values.

## Model loading

The app loads its model on the first non-empty `/search`, not at startup. `/health` answers before the model is loaded.

### Without protection: errors and double loading

[Evidence 05](evidence/phase-2/05-race.txt). Docker, 2 CPUs, no probes.

| Test | Result |
|---|---|
| Nine requests, sent 0 to 4 s after the first one | The three sent at 0.25 to 0.76 s failed with HTTP 500 (`TypeError: 'NoneType' object is not callable`). The other six returned 200. |
| One request loads the model | Peak memory 784 MiB |
| Two requests at the same moment | Both returned 200. Peak memory 1358 MiB, 1.7 times a single load. |

The cause is in [`_ensure_loaded()`](../../app/main.py#L41-L54). It only checks whether the embeddings are set, and they are set before the ONNX session and the tokenizer:

- A request that arrives in that gap skips loading and calls the tokenizer while it is still `None`.
- A request that arrives before the embeddings are set starts a second full load.

### With the startup probe

- The first `/search` in the pod log comes from the kubelet, before any user request ([evidence 03](evidence/phase-2/03-install.txt)).
- A pod is Ready 12 s after it is created on an idle node ([evidence 03](evidence/phase-2/03-install.txt)), and 27 s after creation while the node is busy ([evidence 07](evidence/phase-2/07-hpa-scale.txt)).

Decision: [ADR 0003](adr/0003-startup-probe-loads-the-model.md).

## CPU and memory per pod

[Evidence 06](evidence/phase-2/06-load-concurrency.txt). Docker with 2 CPUs and no memory limit; the client runs on the host. For each level, the model is loaded first, then N clients send `/search` back to back for 30 s.

| Concurrent requests | Requests/s | p50 | p95 | CPU (cores) | Peak memory |
|---|---|---|---|---|---|
| 1 | 0.98 | 0.98 s | 1.53 s | 2.02 | 802 MiB |
| 2 | 1.13 | 1.62 s | 2.71 s | 2.02 | 848 MiB |
| 4 | 0.70 | 5.78 s | 6.16 s | 2.01 | 931 MiB |
| 8 | 0.66 | 11.31 s | 14.91 s | 2.01 | 1112 MiB |

- **One request already uses both CPUs.** A pod therefore serves about 1 request/s, whatever the concurrency. More concurrent requests only wait longer.
- **Memory grows by about 44 MiB per extra concurrent request** (a straight-line fit over the four levels).
- In kind under load, a pod used up to 931 MiB ([evidence 07](evidence/phase-2/07-hpa-scale.txt), `kubectl top`).

Decision: [ADR 0004](adr/0004-resources-and-autoscaling.md).

## Autoscaling on one node

[Evidence 07](evidence/phase-2/07-hpa-scale.txt). A client pod sends `/search` through the Service from 4 threads for 300 s.

| Time (UTC) | What happened |
|---|---|
| 12:15:26 | Load running; 2 replicas, CPU 0% (metrics not yet updated) |
| 12:15:56 | HPA scales 2 → 4: CPU above target (first reading 130% of the request) |
| 12:16:23 | Both new pods Ready, 27 s after creation |
| 12:21:23 | First CPU reading of 0% after the load ended |
| 12:25:58 | HPA scales 4 → 2 (`All metrics below target`); the two newest pods are removed |

- **No errors:** all 573 requests returned 200.
- **Scale-down timing:** replicas dropped about 5 minutes after CPU fell, which is the default scale-down stabilization window.
- **Throughput did not increase.** It stayed about 2 requests/s with both 2 and 4 pods. The only dip was to 1.47 requests/s at 30 to 60 s, while the new pods were loading the model. On one 8-core node, 4 pods with 2 CPUs each compete for the same cores. So kind proves the scaling mechanism, not added capacity.

## Voluntary disruption

[Evidence 08](evidence/phase-2/08-pdb-drain.txt). `kubectl drain` on the only node, limited to the app pods, with 2 replicas and a PodDisruptionBudget of `maxUnavailable: 1`.

1. **One eviction is allowed.** The first pod is evicted. Its replacement stays `Pending`, because the node is cordoned.
2. **The second eviction is refused.** The PodDisruptionBudget rejects it with `Cannot evict pod as it would violate the pod's disruption budget`, retried every 5 s until the 30 s timeout. One pod stays Ready the whole time.
3. **Recovery after `uncordon`.** The replacement starts, 2 pods are Ready again within 15 s, and the budget allows one disruption again.

## Security

- **Pod Security:** the app namespace enforces the `restricted` profile. A plain pod is rejected for four reasons: privilege escalation, capabilities, non-root, and seccomp ([evidence 02](evidence/phase-2/02-psa-negative-test.txt)).
- **Non-root, read-only filesystem:** the container runs as a non-root user with a read-only root filesystem, and writing to `/tmp` fails ([evidence 04](evidence/phase-2/04-read-only-root-fs.txt), recorded with UID 1000; the app now runs as UID 10001, see [Security pass](#security-pass)).
- **No writable volume needed:** in Docker, the app changed no file after serving all endpoints with the model loaded (`docker diff` lists 0 changes) ([evidence 04](evidence/phase-2/04-read-only-root-fs.txt)).

## Gateway templates (AWS load balancer)

[Evidence 09](evidence/phase-2/09-gateway-dry-run.txt). kind has no AWS Load Balancer Controller, so only the shape of the objects is checked:

- **Valid shape:** all four gateway objects pass a server-side dry run against the Gateway API v1.6.0 CRDs and the AWS Load Balancer Controller CRDs.
- **Schema enforced:** an unsupported target type is rejected by the CRD schema.

## CI (GitHub Actions)

[Evidence phase 3](evidence/phase-3/): one run on a pull request ([01](evidence/phase-3/01-run.txt)) and the full log of each job: [02 checks](evidence/phase-3/02-checks-job.txt) on `ubuntu-24.04` (x64) and [03 image](evidence/phase-3/03-image-job.txt) on `ubuntu-24.04-arm`. The two jobs ran in parallel, for 1m26s and 1m43s.

**What runs**

- **The merge is tested, not the branch head.** The runner checks out the merge of the branch into `main` ([03 L133](evidence/phase-3/03-image-job.txt#L133)), so the image tag is that merge commit.
- **Read-only token:** the job token has `Contents: read` only ([02 L22](evidence/phase-3/02-checks-job.txt#L22)).
- **Same tools as locally:** the six tools pinned in `mise.lock` install in about 2 s, on arm64 as well ([03 L247](evidence/phase-3/03-image-job.txt#L247)).

**Chart checks on a kind cluster inside the runner** ([02](evidence/phase-3/02-checks-job.txt))

| Check | Result |
|---|---|
| `helm lint --strict` | Clean ([L287](evidence/phase-3/02-checks-job.txt#L287)) |
| Render without an image tag | Fails with `image.tag is required` ([L302](evidence/phase-3/02-checks-job.txt#L302)) |
| kind cluster | Node Ready after 19 s ([L329](evidence/phase-3/02-checks-job.txt#L329)) |
| Gateway API and AWS Load Balancer Controller CRD files | Match their pinned sha256 before they are applied ([L353-L354](evidence/phase-3/02-checks-job.txt#L353-L354)) |
| Plain pod in the app namespace | Rejected by Pod Security `restricted` ([L400](evidence/phase-3/02-checks-job.txt#L400)) |
| Server-side dry run of the chart | 5 objects with the gateway off, 9 with it on, no Pod Security warnings ([L420-L433](evidence/phase-3/02-checks-job.txt#L420-L433)) |
| `targetType: pod` | Rejected by the CRD schema; the other 8 objects pass ([L449-L457](evidence/phase-3/02-checks-job.txt#L449-L457)) |

**arm64 image** ([03](evidence/phase-3/03-image-job.txt))

- **Native build without cache in about 50 s,** including the model download. `pip install` took 22.6 s ([L476](evidence/phase-3/03-image-job.txt#L476)). The image is `linux/arm64`, 1.04 GB ([L522](evidence/phase-3/03-image-job.txt#L522)). On the laptop, the same build is limited by the network.
- **Smoke test with no network:** `/health`, `/` and `/search` return 200, and the first `/search` returns 7 results in 1.63 s, model loading included ([L559-L561](evidence/phase-3/03-image-job.txt#L559-L561)). The app log has no request to Hugging Face.
- ONNX Runtime logs a warning about PCI device discovery on the runner VM ([L562](evidence/phase-3/03-image-job.txt#L562)). It does not affect the results.

**Scans (report only in this phase)**

In phase 3 the scans did not fail the build. The findings below were later fixed or accepted, and the scans now fail the build ([Security pass](#security-pass)).

| Scan | Result |
|---|---|
| Dockerfile and chart | 4 low: no Docker `HEALTHCHECK` (Kubernetes uses the chart's probes instead), UID and GID 1000 rather than above 10000, and no namespace in the templates (Helm sets it at install) ([L501](evidence/phase-3/02-checks-job.txt#L501), [L515](evidence/phase-3/02-checks-job.txt#L515)) |
| Secrets in the image | None found ([L589](evidence/phase-3/03-image-job.txt#L589) shows the scan ran) |
| Debian 13.8 packages | 235 CVEs: 0 critical, 54 high, most without a fixed Debian version yet ([L831](evidence/phase-3/03-image-job.txt#L831)) |
| Python packages | 43 CVEs: 2 critical, 11 high ([L1766](evidence/phase-3/03-image-job.txt#L1766)). The critical ones are in `anyio` 4.12.1 and `certifi` 2026.2.25, both fixed in newer versions ([L1775](evidence/phase-3/03-image-job.txt#L1775), [L1783](evidence/phase-3/03-image-job.txt#L1783)) |

The Python dependencies are pinned to the versions the app was first built with, so that it behaves as it did then. Upgrading them is the fix for the Python CVEs; this was done in the [security pass](#security-pass).

## AWS bootstrap layer

[Evidence phase 4](evidence/phase-4/), files 01 to 05. Terraform 1.17.3 and the AWS provider 6.75.0, run from the laptop with the temporary credentials of an `aws login` session. The account ID is masked in every file.

| Step | Result |
|---|---|
| Plan | 10 resources to add ([01 L326](evidence/phase-4/01-bootstrap-plan.txt#L326)). The state bucket name is in the account regional namespace ([L238-L240](evidence/phase-4/01-bootstrap-plan.txt#L238-L240)) |
| Apply, with local state | 10 added ([02 L31](evidence/phase-4/02-bootstrap-apply.txt#L31)). The bucket took longest, 14 s ([L19](evidence/phase-4/02-bootstrap-apply.txt#L19)) |
| Drift check | `plan -detailed-exitcode` returns 0: no changes ([03 L22-L26](evidence/phase-4/03-bootstrap-verify.txt#L22-L26)) |
| Move the state into the bucket | `init -migrate-state` writes a 27,727-byte state object ([04 L24](evidence/phase-4/04-bootstrap-migrate-state.txt#L24)) with the same 10 resources and 4 data sources ([L27-L40](evidence/phase-4/04-bootstrap-migrate-state.txt#L27-L40)). The next plan has no changes and releases the S3 state lock ([L62-L67](evidence/phase-4/04-bootstrap-migrate-state.txt#L62-L67)) |
| `make bootstrap` | `init` and `apply` against the existing layer: 0 added, 0 changed, 0 destroyed ([05 L45](evidence/phase-4/05-make-bootstrap.txt#L45)) |

**Settings read back with the AWS CLI** ([03](evidence/phase-4/03-bootstrap-verify.txt))

- **State bucket:** versioning enabled ([L30](evidence/phase-4/03-bootstrap-verify.txt#L30)), `AES256` encryption ([L36](evidence/phase-4/03-bootstrap-verify.txt#L36)), all four public access blocks on ([L43-L46](evidence/phase-4/03-bootstrap-verify.txt#L43-L46)), and a policy that denies every request without TLS ([L55-L67](evidence/phase-4/03-bootstrap-verify.txt#L55-L67)).
- **ECR repository:** immutable tags, scan on push, `AES256` ([L74-L76](evidence/phase-4/03-bootstrap-verify.txt#L74-L76)).
- **Push role:** trusted only for the audience `sts.amazonaws.com` and the `main` branch of this repository ([L91-L92](evidence/phase-4/03-bootstrap-verify.txt#L91-L92)).

## Pushing the image to ECR

[Evidence 06](evidence/phase-4/06-ecr-first-push.txt): the first push, from CI run 47494267718 on merge commit `450fded`. [Evidence 07](evidence/phase-4/07-ecr-rerun-skip.txt): a re-run of the same run. [Evidence 08](evidence/phase-4/08-terraform-checks-ci.txt): the last pull request run before the merge.

| Check | Result |
|---|---|
| Pull request | Both jobs pass, and the two AWS steps are skipped ([08 L15-L16](evidence/phase-4/08-terraform-checks-ci.txt#L15-L16)) |
| Account ID in the run log | Found 0 times, in the first run and in the re-run ([06 L28](evidence/phase-4/06-ecr-first-push.txt#L28), [07 L28](evidence/phase-4/07-ecr-rerun-skip.txt#L28)). The role ARN, the repository URL and the temporary credentials show as `***` ([06 L33](evidence/phase-4/06-ecr-first-push.txt#L33), [L72-L75](evidence/phase-4/06-ecr-first-push.txt#L72-L75), [L83](evidence/phase-4/06-ecr-first-push.txt#L83)) |
| OIDC | The role is assumed with the token of the `main` branch ([06 L46-L47](evidence/phase-4/06-ecr-first-push.txt#L46-L47)) |
| Push | The tag is not in ECR yet, so all 10 layers are pushed ([06 L84-L94](evidence/phase-4/06-ecr-first-push.txt#L84-L94)). The image job takes 2m11s with the push ([L8](evidence/phase-4/06-ecr-first-push.txt#L8)) |
| Re-run | `tag … is already in ECR, skipping the push` ([07 L35](evidence/phase-4/07-ecr-rerun-skip.txt#L35)). The repository still holds one image, with the same digest and push time ([L38-L46](evidence/phase-4/07-ecr-rerun-skip.txt#L38-L46)) |

**The image in ECR** ([06 L97-L106](evidence/phase-4/06-ecr-first-push.txt#L97-L106))

- **One manifest, no index.** The media type is `application/vnd.docker.distribution.manifest.v2+json`, with no image index and no attestations, so the image is arm64 only.
- **545,384,185 bytes stored,** compressed. The same image is 1.04 GB unpacked on the runner (phase 3). At $0.10 per GB-month this is about $0.05 a month per image.
- **ECR scan on push:** 13 high, 6 medium, 1 low and 1 undefined ([L110-L116](evidence/phase-4/06-ecr-first-push.txt#L110-L116)). Report only; in CI, the Trivy scan is the one that fails the build ([Security pass](#security-pass)). The counts differ from Trivy's, which uses its own vulnerability database.

**Terraform checks on pull requests** ([08](evidence/phase-4/08-terraform-checks-ci.txt))

- `terraform fmt -check` prints no diff ([L44-L54](evidence/phase-4/08-terraform-checks-ci.txt#L44-L54)).
- `init -backend=false -lockfile=readonly` installs the AWS provider 6.75.0, signed by HashiCorp, in 10 s ([L71-L72](evidence/phase-4/08-terraform-checks-ci.txt#L71-L72)), and `validate` succeeds ([L83](evidence/phase-4/08-terraform-checks-ci.txt#L83)).
- TFLint installs the AWS ruleset 0.50.0 and reports no findings ([L98-L99](evidence/phase-4/08-terraform-checks-ci.txt#L98-L99)).

## EKS on Graviton

[Evidence phase 5](evidence/phase-5/), files 01 to 10, recorded in one session of about 1 h 15 min, from `make platform` to `make destroy`. The account ID and the operator's IP address are masked in every file.

**Setup:** Kubernetes 1.37 on EKS ([01 L633](evidence/phase-5/01-platform-apply.txt#L633)). One managed node group of Spot instances, `c7g.xlarge` or `c8g.xlarge` (Graviton, arm64), fixed at 2 nodes ([L1510-L1518](evidence/phase-5/01-platform-apply.txt#L1510-L1518), [L1547-L1550](evidence/phase-5/01-platform-apply.txt#L1547-L1550)). Both nodes came up as `c7g.xlarge` (4 vCPUs, 8 GiB), as seen with `kubectl get nodes` (not recorded). The public API endpoint accepts only the operator's IP address ([L679-L681](evidence/phase-5/01-platform-apply.txt#L679-L681)). The app starts with 2 replicas, one on each node ([05 L17-L20](evidence/phase-5/05-alb-config.txt#L17-L20)).

### Build and tear down

Wall times are in the first line of each file.

| Step | Result | Wall time |
|---|---|---|
| `make platform` | 60 resources added ([01 L2025](evidence/phase-5/01-platform-apply.txt#L2025)). The cluster takes 9m1s ([L1972](evidence/phase-5/01-platform-apply.txt#L1972)), the NAT gateway 1m28s ([L1922](evidence/phase-5/01-platform-apply.txt#L1922)), the node group 1m10s ([L2010](evidence/phase-5/01-platform-apply.txt#L2010)) | 12m52s |
| `make addons` | Both CRD files match their sha256 ([02 L12-L13](evidence/phase-5/02-addons.txt#L12-L13)), the controller is `deployed` ([L67](evidence/phase-5/02-addons.txt#L67)), and the GatewayClass is accepted ([L75-L76](evidence/phase-5/02-addons.txt#L75-L76)) | 2m05s |
| `make app-eks` | The chart is installed with the image from ECR, pulled by digest ([03 L21-L23](evidence/phase-5/03-app-eks.txt#L21-L23)) | 57 s |
| `make verify` | 2 nodes and 14 pods Ready, the Gateway programmed. Through the ALB, `/health` returns 200 and a search returns 7 results ([04 L3-L30](evidence/phase-5/04-verify.txt#L3-L30)) | 1m40s |
| `make destroy` | The app release goes first, so the controller deletes the ALB it created for the Gateway. No load balancer, target group or controller security group is left before Terraform runs ([10 L40-L47](evidence/phase-5/10-destroy.txt#L40-L47)). Then 60 resources are destroyed ([L2339](evidence/phase-5/10-destroy.txt#L2339)), and no cluster, VPC or Elastic IP is left ([L2349-L2350](evidence/phase-5/10-destroy.txt#L2349-L2350)). The node group takes longest, 8m16s ([L2266](evidence/phase-5/10-destroy.txt#L2266)) | 14m29s |

### Load balancer settings

[Evidence 05](evidence/phase-5/05-alb-config.txt), read back with the AWS CLI right after the install, with no load.

- **Pod IPs as targets:** the controller creates a TargetGroupBinding of type `ip` ([L22-L24](evidence/phase-5/05-alb-config.txt#L22-L24)), and each target is a pod IP on port 7860 ([L46-L47](evidence/phase-5/05-alb-config.txt#L46-L47)).
- **Health check from the chart:** `/health` every 15 s, timeout 5 s, 3 checks to become healthy or unhealthy, codes 200-399 ([L31-L36](evidence/phase-5/05-alb-config.txt#L31-L36)). The values are set explicitly, so they do not depend on controller defaults.
- **Deregistration delay 30 s** ([L41](evidence/phase-5/05-alb-config.txt#L41)) instead of the default 300 s, to match the pod's 30 s termination grace period.
- **The first two pods have no readiness gate** ([L18-L20](evidence/phase-5/05-alb-config.txt#L18-L20)). The controller's webhook adds the gate when a pod is created, and only once the TargetGroupBinding exists, which happens after the chart is installed. Pods created later have it (`1/1`, [06 L119](evidence/phase-5/06-per-pod-load.txt#L119)).

### CPU and memory per pod on Graviton

[Evidence 06](evidence/phase-5/06-per-pod-load.txt). Same levels and duration as on x86 ([CPU and memory per pod](#cpu-and-memory-per-pod)), with the chart's 2-CPU limit. A client pod sends `/search` straight to one pod's IP (no Service, no ALB), 30 s per level. CPU comes from the pod's cgroup counter (`cpu.stat`) over the real load time. Peak memory is `memory.peak`, which only grows from container start.

| Concurrent requests | Requests/s | p50 | CPU (cores) | Peak memory | Evidence |
|---|---|---|---|---|---|
| 1 | 2.07 | 0.49 s | 2.01 | 803 MiB | [L72-L80](evidence/phase-5/06-per-pod-load.txt#L72-L80) |
| 2 | 1.83 | 0.98 s | 2.01 | 850 MiB | [L82-L90](evidence/phase-5/06-per-pod-load.txt#L82-L90) |
| 4 | 2.07 | 1.91 s | 2.01 | 936 MiB | [L92-L100](evidence/phase-5/06-per-pod-load.txt#L92-L100) |
| 8 | 2.13 | 3.49 s | 2.00 | 1116 MiB | [L102-L110](evidence/phase-5/06-per-pod-load.txt#L102-L110) |

- **About twice the x86 laptop:** one request takes 0.49 s instead of 0.98 s, so a pod serves about 2 requests/s instead of 1. The CPU limit is the same, so this compares the two setups, not CPU families in general.
- **Same shape as on x86:** throughput is the same at every level, and more concurrent requests only wait longer.
- **Memory:** 1116 MiB at 8 concurrent requests, 73% of the 1536 MiB limit.
- **Startup:** both pods are Ready 21 to 22 s after creation, model loading included ([L61-L64](evidence/phase-5/06-per-pod-load.txt#L61-L64)).
- The client pod used 0.3 s of CPU per level ([L76](evidence/phase-5/06-per-pod-load.txt#L76)), so it did not limit the test.

### Autoscaling through the ALB

[Evidence 07](evidence/phase-5/07-hpa-alb.txt). A client pod sends `/search` to the ALB hostname from 4 threads for 300 s, like the kind test ([Autoscaling on one node](#autoscaling-on-one-node)).

| Time (UTC) | What happened |
|---|---|
| 10:54:05 | Load running; 2 replicas, CPU 0% (metrics not yet updated) ([L75-L81](evidence/phase-5/07-hpa-alb.txt#L75-L81)) |
| 10:54:30 | The HPA reads 108% and has added 2 pods, one on each node ([L82-L88](evidence/phase-5/07-hpa-alb.txt#L82-L88)) |
| 10:54:54 | Both new pods Ready, 29 s after creation ([L330](evidence/phase-5/07-hpa-alb.txt#L330), [L332](evidence/phase-5/07-hpa-alb.txt#L332)) |

- **No errors:** all 1456 requests returned 200 ([L201](evidence/phase-5/07-hpa-alb.txt#L201)).
- **Throughput increased, unlike on kind:** from 3.77 requests/s with 2 pods to about 5 with 4, and p50 fell from 1.03 s to about 0.75 s ([L203-L212](evidence/phase-5/07-hpa-alb.txt#L203-L212)). Each node has its own CPUs.
- **The client set the limit, not the cluster.** 4 threads that each wait about 0.75 s per reply can send at most 4 / 0.75 ≈ 5.3 requests/s (Little's law). Each pod used 1.3 to 1.6 cores, below its 2-core limit ([L146-L156](evidence/phase-5/07-hpa-alb.txt#L146-L156)). 4 pods should serve about 8 requests/s; that needs a client with more threads.

### Rollout under load

[Evidence 08](evidence/phase-5/08-rollout-under-load.txt). The same 4-thread client through the ALB. Once 4 replicas are Ready, `kubectl rollout restart`. The chart sets a 10 s `preStop` sleep, a 30 s termination grace period, a 30 s deregistration delay and the readiness gate. The `DELETING` column shows a pod's deadline: the deletion time plus 30 s.

| Time (UTC) | What happened |
|---|---|
| 11:07:45 | `rollout restart` ([L129-L130](evidence/phase-5/08-rollout-under-load.txt#L129-L130)): one old pod is deleted and two new pods are created |
| 11:07:47 | The old pod's target is `draining` while the pod is still in its `preStop` sleep ([L133-L144](evidence/phase-5/08-rollout-under-load.txt#L133-L144)) |
| 11:07:58 | One new target is `initial`, the other already `healthy`; neither new pod is Ready yet ([L145-L157](evidence/phase-5/08-rollout-under-load.txt#L145-L157)) |
| 11:08:15 | Both new pods Ready ([L526-L527](evidence/phase-5/08-rollout-under-load.txt#L526-L527)), and only then are the next two old pods deleted ([L177-L180](evidence/phase-5/08-rollout-under-load.txt#L177-L180)). The first old target is gone, about 30 s after its pod was deleted ([L171-L176](evidence/phase-5/08-rollout-under-load.txt#L171-L176)) |
| 11:08:50 | Last new pod Ready ([L528](evidence/phase-5/08-rollout-under-load.txt#L528)): the rollout took about 65 s |
| 11:09:14 | 4 new targets healthy, no old target left ([L234-L238](evidence/phase-5/08-rollout-under-load.txt#L234-L238)) |

- **No errors:** all 1390 requests returned 200 ([L324](evidence/phase-5/08-rollout-under-load.txt#L324)), at 3.83 to 5.10 requests/s in each 30 s window ([L326-L335](evidence/phase-5/08-rollout-under-load.txt#L326-L335)).
- **Old pods leave the ALB before they stop:** the target is `draining` within 2 s, so the ALB sends it no new requests. Meanwhile the `preStop` sleep keeps the app running for requests already in flight.
- **New pods join the ALB before they count as Ready:** the readiness gate holds a pod until its target is healthy, and the rollout deletes the next old pod only after that.

### Node drain under load

[Evidence 09](evidence/phase-5/09-drain-under-load.txt). 2 replicas, one per node. One client thread through the ALB for 180 s, placed on the other node, because `kubectl drain` refuses to evict a pod without a controller. The app's PodDisruptionBudget allows 1 disruption ([L25-L29](evidence/phase-5/09-drain-under-load.txt#L25-L29)).

- **Drain in 17 s:** the app pod, a controller pod, a CoreDNS pod and a metrics-server pod are evicted ([L70-L91](evidence/phase-5/09-drain-under-load.txt#L70-L91)).
- **The ALB follows:** the evicted pod's target is `draining` in the next sample ([L79-L80](evidence/phase-5/09-drain-under-load.txt#L79-L80)). The replacement on the other node has a healthy target at 11:19:17 and is Ready by 11:19:28 ([L101-L113](evidence/phase-5/09-drain-under-load.txt#L101-L113)), 22 to 33 s after the eviction.
- **No errors:** all 399 requests returned 200, p50 0.42 to 0.48 s ([L175-L182](evidence/phase-5/09-drain-under-load.txt#L175-L182)).
- **Nothing moves back after `uncordon`:** all three app pods (the HPA added a third during the drain), both controller pods, both CoreDNS pods and both metrics-server pods stay on one node ([L268-L289](evidence/phase-5/09-drain-under-load.txt#L268-L289)). Topology spread applies only when a pod is scheduled.
- **The controller has no PodDisruptionBudget** ([L25-L29](evidence/phase-5/09-drain-under-load.txt#L25-L29)), so with both its pods on one node, a drain evicts both at once.

## Security pass

[Evidence security](evidence/security/), files 01 to 09: commands on the laptop, and the CI runs of one pull request. Files 01, 02, 04 and 09 run the same search script: the home page, then three queries, printing the IDs of the returned paragraphs (`curid`) and their scores.

Decision: [ADR 0011](adr/0011-security-gates.md).

### Dependency upgrade

- **Python 3.11.18 to 3.14.10.** Every locked package is relocked to its newest release published before 2026-11-29, one week before the upgrade. For example, FastAPI goes from 0.135.1 to 0.165.0 and ONNX Runtime from 1.24.3 to 1.32.0 ([01 L33](evidence/security/01-baseline-search.txt#L33), [02 L44](evidence/security/02-upgrade-search.txt#L44)).
- **Same answers:** the three queries return the same paragraphs, in the same order, with the same scores ([01 L20-L30](evidence/security/01-baseline-search.txt#L20-L30), [02 L26-L36](evidence/security/02-upgrade-search.txt#L26-L36)).

### No outbound traffic at runtime

[Evidence 03](evidence/security/03-runtime-egress.txt). The container runs with network access. `tcpdump` captures all of its traffic except the app port for 90 s, during and after the three queries.

- **ONNX Runtime 1.32 sends telemetry by default.** After the first search, the container looks up `mobile.events.data.microsoft.com` and opens an HTTPS connection to it: 35 packets ([L60-L92](evidence/security/03-runtime-egress.txt#L60-L92)).
- **`ORT_DISABLE_TELEMETRY=1` stops it.** The image now sets this variable. The capture then shows only 2 ARP packets from the container itself ([L96-L117](evidence/security/03-runtime-egress.txt#L96-L117)).

### UID 10001

- Image and chart now use UID and GID 10001 instead of 1000. This clears the two low Trivy findings about UIDs below 10000 ([CI](#ci-github-actions)).
- On kind, both pods run as 10001, both endpoints are ready, and a search through the Service returns 7 results ([04 L30-L39](evidence/security/04-kind-deploy.txt#L30-L39), [L53-L54](evidence/security/04-kind-deploy.txt#L53-L54)).

### HTMX with Subresource Integrity

The page loads HTMX from unpkg with an `integrity` hash. Tested in Chrome, not recorded:

- With the hash from the repository, the search runs as an HTMX request.
- With a changed hash, Chrome blocks the script (`Failed to find a valid digest`). The search form falls back to a normal page load of `/search`, which still shows the results.

### Scans that fail the build

| Gate | Passes | Fails when it should |
|---|---|---|
| Trivy config scan | Exit 0 with `.trivyignore` ([07 L19-L23](evidence/security/07-trivy-config-gate.txt#L19-L23)) | Exit 1 with an empty ignore file: 13 findings of the 9 accepted IDs ([07 L25-L37](evidence/security/07-trivy-config-gate.txt#L25-L37)) |
| Trivy image scan, high and critical with a fix | 0 Debian and 0 Python findings ([08 L117-L119](evidence/security/08-ci-runs.txt#L117-L119)) | The first run as a gate: one OpenSSL CVE in 3 Debian packages, and 4 findings in packages vendored inside pip ([08 L51-L100](evidence/security/08-ci-runs.txt#L51-L100)) |
| Secret scan of the pull request commits (trufflehog) | 56 chunks, 0 findings, in CI ([08 L140](evidence/security/08-ci-runs.txt#L140)) | A fake GitHub token, committed and deleted in the next commit, is still found: exit 183 ([05 L33-L52](evidence/security/05-secret-scan.txt#L33-L52)) |
| Publisher signatures of the pinned tools | 10 downloads verified in CI ([08 L143-L153](evidence/security/08-ci-runs.txt#L143-L153)), and locally in 30 s ([06 L16-L32](evidence/security/06-tool-signatures.txt#L16-L32)) | A wrong checksum in `mise.lock`, Helm pinned to another valid key, and a wrong kubectl signer each stop the script ([06 L36-L64](evidence/security/06-tool-signatures.txt#L36-L64)) |

- **Full git history:** 84 commits, 485 chunks, no secret found ([05 L16-L24](evidence/security/05-secret-scan.txt#L16-L24)).
- **Exceptions with an end date:** three Debian CVEs are fixed in Debian, but not yet in the pinned Python base image. They are ignored until 2026-12-21 ([07 L5-L8](evidence/security/07-trivy-config-gate.txt#L5-L8)). After that date the image scan fails again, unless the base image has been updated.

### Image without pip

- **pip was only needed at build time.** It came with the base image, together with its own vendored packages, which the first gate run flagged ([08 L56-L100](evidence/security/08-ci-runs.txt#L56-L100)). The runtime image now has no pip ([09 L48-L78](evidence/security/09-image-without-pip.txt#L48-L78)). Its files remain in the base image layer; the runtime stage only removes them from the final filesystem.
- **Smaller:** the arm64 image in CI goes from 997,344,338 to 985,860,308 bytes ([08 L49](evidence/security/08-ci-runs.txt#L49), [L115](evidence/security/08-ci-runs.txt#L115)). Locally it goes from 989 MB to 977 MB ([09 L27-L28](evidence/security/09-image-without-pip.txt#L27-L28)).
- **Same answers** as after the upgrade, still as UID 10001 ([09 L45-L46](evidence/security/09-image-without-pip.txt#L45-L46), [L81](evidence/security/09-image-without-pip.txt#L81)).

## Issues met while building

Most of these were observed during setup and not recorded again as evidence.

| Issue | What happened | Fix |
|---|---|---|
| metrics-server could not read node metrics | `x509: cannot validate certificate for 172.25.0.2 because it doesn't contain any IP SANs`, so `kubectl top` failed | For kind only: `--kubelet-insecure-tls` in [`deploy/kind/metrics-server-values.yaml`](../../deploy/kind/metrics-server-values.yaml) |
| Slow image downloads on a slow network | The kind node image took about 73 min, and kind shows no download progress. The metrics-server image took 13 min 47 s, past the Deployment's 600 s progress deadline, but the kubelet kept pulling and the pod started. | None needed. The progress deadline only marks the rollout as failed; it does not stop the pull. |
| The Trivy vulnerability database could not be downloaded locally | The 142 MiB download failed three times: twice at the default 5 min timeout, and once with `connection reset by peer` after 7.5 min. Trivy does not resume a download. | The CVE scan runs only in CI, where the download took 8 s. The secret and config scans need no database and also run locally. |
| Tool downloads failed on the home network | `mise lock` for Terraform, TFLint and the AWS CLI failed after 32 min. Long downloads from GitHub releases dropped after about 300 s. | Downloaded over a phone connection at about 730 KB/s: `mise lock` took 6 min 48 s and `mise install --locked` 212 s. |
| CPU metrics trail the load | `kubectl top` and the HPA trail by 15 to 30 s: the HPA still read 0% CPU with the load already running ([07 L75-L76](evidence/phase-5/07-hpa-alb.txt#L75-L76)), so a 30 s load level can read as idle | CPU per load level is read from the pod's cgroup counter, divided by the real load time ([06 L72-L80](evidence/phase-5/06-per-pod-load.txt#L72-L80)) |
| The Resource Groups Tagging API lists deleted resources | After `terraform destroy`, it still listed a NAT gateway, a security group, a subnet and two VPC endpoints that were already deleted ([10 L2342-L2347](evidence/phase-5/10-destroy.txt#L2342-L2347)). In an earlier session, it still listed them 21 min after deletion. | The destroy script checks for leftovers with the EKS, EC2 and ELB APIs, and prints the Tagging API list only as a report |
| Account ID in raw Terraform output | `apply` and `destroy` print the account ID in refresh lines (data source IDs, IAM and KMS ARNs). The output of `terraform destroy` cannot be piped through a filter, because its `yes` prompt has no newline and would not show. | Only masked copies of the logs are kept and published; the raw logs are deleted |

## Not proven yet

The three gaps left on kind (Graviton numbers, added capacity on separate nodes, and the ALB with draining) are covered in [EKS on Graviton](#eks-on-graviton). Still open:

- **Full capacity of 4 pods**, about 8 requests/s through the ALB. The 4-thread client stopped at about 5 ([Autoscaling through the ALB](#autoscaling-through-the-alb)).
- **Spreading pods again after a node comes back.** Nothing moves them; they spread only when they are recreated ([Node drain under load](#node-drain-under-load)).
- **The VPC CNI on its own IAM role through EKS Pod Identity,** instead of the node role. The Terraform change passes `validate`, TFLint and the Trivy config scan, but has not been applied yet.
- **The weekly scheduled CI run.** It runs only from `main`, so it can run only after the merge.
- **The signature job on a pull request that does not change `mise.lock`.** The job should skip the downloads; no such pull request has run yet.
