# Findings

What was measured and observed while running the Helm chart on a local kind cluster, in CI, and while setting up AWS. This file is the only place for these numbers: the [decision records](adr/) link here, and each section links to the raw output it comes from.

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
- **Non-root, read-only filesystem:** the container runs as UID 1000 with a read-only root filesystem, and writing to `/tmp` fails ([evidence 04](evidence/phase-2/04-read-only-root-fs.txt)).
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

**Scans (report only)**

The scans do not fail the build. Every finding is reviewed; fixing them is separate work.

| Scan | Result |
|---|---|
| Dockerfile and chart | 4 low: no Docker `HEALTHCHECK` (Kubernetes uses the chart's probes instead), UID and GID 1000 rather than above 10000, and no namespace in the templates (Helm sets it at install) ([L501](evidence/phase-3/02-checks-job.txt#L501), [L515](evidence/phase-3/02-checks-job.txt#L515)) |
| Secrets in the image | None found ([L589](evidence/phase-3/03-image-job.txt#L589) shows the scan ran) |
| Debian 13.8 packages | 235 CVEs: 0 critical, 54 high, most without a fixed Debian version yet ([L831](evidence/phase-3/03-image-job.txt#L831)) |
| Python packages | 43 CVEs: 2 critical, 11 high ([L1766](evidence/phase-3/03-image-job.txt#L1766)). The critical ones are in `anyio` 4.12.1 and `certifi` 2026.2.25, both fixed in newer versions ([L1775](evidence/phase-3/03-image-job.txt#L1775), [L1783](evidence/phase-3/03-image-job.txt#L1783)) |

The Python dependencies are pinned to the versions the app was first built with, so that it behaves as it did then. Upgrading them is the fix for the Python CVEs.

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
- **ECR scan on push:** 13 high, 6 medium, 1 low and 1 undefined ([L110-L116](evidence/phase-4/06-ecr-first-push.txt#L110-L116)). Report only, like Trivy. The counts differ from Trivy's, which uses its own vulnerability database.

**Terraform checks on pull requests** ([08](evidence/phase-4/08-terraform-checks-ci.txt))

- `terraform fmt -check` prints no diff ([L44-L54](evidence/phase-4/08-terraform-checks-ci.txt#L44-L54)).
- `init -backend=false -lockfile=readonly` installs the AWS provider 6.75.0, signed by HashiCorp, in 10 s ([L71-L72](evidence/phase-4/08-terraform-checks-ci.txt#L71-L72)), and `validate` succeeds ([L83](evidence/phase-4/08-terraform-checks-ci.txt#L83)).
- TFLint installs the AWS ruleset 0.50.0 and reports no findings ([L98-L99](evidence/phase-4/08-terraform-checks-ci.txt#L98-L99)).

## Issues met while building

These were observed during setup and were not recorded again as evidence.

| Issue | What happened | Fix |
|---|---|---|
| metrics-server could not read node metrics | `x509: cannot validate certificate for 172.25.0.2 because it doesn't contain any IP SANs`, so `kubectl top` failed | For kind only: `--kubelet-insecure-tls` in [`deploy/kind/metrics-server-values.yaml`](../../deploy/kind/metrics-server-values.yaml) |
| Slow image downloads on a slow network | The kind node image took about 73 min, and kind shows no download progress. The metrics-server image took 13 min 47 s, past the Deployment's 600 s progress deadline, but the kubelet kept pulling and the pod started. | None needed. The progress deadline only marks the rollout as failed; it does not stop the pull. |
| The Trivy vulnerability database could not be downloaded locally | The 142 MiB download failed three times: twice at the default 5 min timeout, and once with `connection reset by peer` after 7.5 min. Trivy does not resume a download. | The CVE scan runs only in CI, where the download took 8 s. The secret and config scans need no database and also run locally. |
| Tool downloads failed on the home network | `mise lock` for Terraform, TFLint and the AWS CLI failed after 32 min. Long downloads from GitHub releases dropped after about 300 s. | Downloaded over a phone connection at about 730 KB/s: `mise lock` took 6 min 48 s and `mise install --locked` 212 s. |

## Not proven on kind

These are checked on EKS:

- CPU and memory numbers on Graviton (arm64).
- Added capacity from more pods on separate nodes, and replicas spread over two nodes.
- The ALB created from the Gateway: pod IP targets, health checks, and connection draining during a rollout.
