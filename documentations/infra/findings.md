# Findings

Measured results, each linked to recorded output in [`evidence/`](evidence/). Design reasons: [decision records](adr/). Numbers are from single runs. "Not recorded" = seen during the work, not saved as evidence.

## Summary

| Result | Evidence |
|---|---|
| Model loads on the first request; without protection early requests fail with 500. A startup probe running a real search loads it before the pod gets traffic | [race](#without-protection-errors-and-double-loading), [probe](#with-the-startup-probe) |
| One request already uses a pod's 2 CPUs; more concurrency adds latency and memory, not throughput | [per pod](#cpu-and-memory-per-pod) |
| One request: 0.49 s on EKS Graviton, 0.98 s on the x86 laptop | [per pod](#cpu-and-memory-per-pod) |
| HPA 2 → 4 → 2 pods; through the ALB 3.8 → about 5 requests/s | [kind](#autoscaling-on-one-node), [EKS](#autoscaling-through-the-alb) |
| Rollout and node drain under load: 1390 and 399 requests, all 200 | [rollout](#rollout-under-load), [drain](#node-drain-under-load) |
| CI fails on new scanner findings, leaked secrets, unverified tool signatures | [security pass](#security-pass) |
| Only `main` pushes to ECR (OIDC); account ID not in run logs | [push](#pushing-the-image-to-ecr) |
| Rebuild from a fresh clone: same versions and image digest, `terraform plan` clean | [rebuild](#running-cluster-and-rebuild-from-zero) |
| `make destroy` leaves no cluster, VPC, load balancer or Elastic IP | [teardown](#build-and-tear-down) |

## On the laptop (Docker and kind)

x86_64, 8 cores, 15 GiB RAM. Containers in Docker; cluster tests on one kind node, Kubernetes 1.37.0 ([evidence](evidence/phase-2/01-tools-and-cluster.txt#L3-L34)).

### Without protection: errors and double loading

Docker, no probes:

- 9 requests in the first 4 s: the 3 sent while the first one loads the model get HTTP 500 ([05 L26-L43](evidence/phase-2/05-race.txt#L26-L43))
- Separate test, 2 requests at the same moment: both 200, model loaded twice, peak memory 1358 MiB vs 784 MiB ([05 L52-L70](evidence/phase-2/05-race.txt#L52-L70))
- Cause: [`_ensure_loaded()`](../../app/main.py#L41-L54) checks only the embeddings, set before the tokenizer and ONNX session

### With the startup probe

- First `/search` in the pod log comes from the kubelet ([03 L58-L65](evidence/phase-2/03-install.txt#L58-L65))
- Ready after creation: 12 s on kind ([03 L34-L36](evidence/phase-2/03-install.txt#L34-L36)), 21–22 s on EKS incl. image pull ([p6/03 L6-L9](evidence/phase-6/03-startup-probe.txt#L6-L9))
- Design: [ADR 0003](adr/0003-startup-probe-loads-the-model.md)

### CPU and memory per pod

<a id="cpu-and-memory-per-pod-on-graviton"></a>

One instance, 2-CPU limit, 30 s per level. Laptop: Docker, client on the host ([evidence](evidence/phase-2/06-load-concurrency.txt#L46-L73)). EKS: client in the cluster, to the pod IP ([evidence](evidence/phase-5/06-per-pod-load.txt#L72-L110)).

| Concurrent requests | Laptop x86: requests/s, median, memory | EKS Graviton: requests/s, median, memory |
|---|---|---|
| 1 | 0.98, 0.98 s, 802 MiB | 2.07, 0.49 s, 803 MiB |
| 2 | 1.13, 1.62 s, 848 MiB | 1.83, 0.98 s, 850 MiB |
| 4 | 0.70, 5.78 s, 931 MiB | 2.07, 1.91 s, 936 MiB |
| 8 | 0.66, 11.31 s, 1112 MiB | 2.13, 3.49 s, 1116 MiB |

- CPU about 2.0 cores at every level; about +44 MiB per extra concurrent request
- 1116 MiB = 73% of the 1536 MiB limit ([ADR 0004](adr/0004-resources-and-autoscaling.md))
- Two setups compared, not two CPU families

### Autoscaling on one node

4 client threads, 300 s ([07 L62-L109](evidence/phase-2/07-hpa-scale.txt#L62-L109)):

- HPA 2 → 4, back to 2 about 5 min after CPU drops; 573 requests, all 200
- Throughput about 2 requests/s with 2 and with 4 pods: one laptop, so kind shows the mechanism, not added capacity

### Voluntary disruption

`kubectl drain` with PodDisruptionBudget `maxUnavailable: 1`: second eviction refused, one pod keeps running until uncordon ([08 L11-L59](evidence/phase-2/08-pdb-drain.txt#L11-L59)).

### Pod security and Gateway templates

- Namespace enforces Pod Security `restricted`; a plain pod is rejected ([02 L4-L13](evidence/phase-2/02-psa-negative-test.txt#L4-L13))
- App writes no file, runs with a read-only root filesystem ([04](evidence/phase-2/04-read-only-root-fs.txt#L5-L26)). Design: [ADR 0002](adr/0002-chart-and-namespace-security.md)
- Gateway objects pass a server-side dry run against the CRDs; a wrong `targetType` is rejected ([09 L41-L54](evidence/phase-2/09-gateway-dry-run.txt#L41-L54)). No load balancer controller on kind; tested on EKS ([ADR 0005](adr/0005-gateway-api-alb-ip-targets.md))

## CI (GitHub Actions)

- Pull request: chart lint and render, Pod Security and server-side dry run in a kind cluster in the runner ([02 L287-L457](evidence/phase-3/02-checks-job.txt#L287-L457)); native arm64 build without cache in about 50 s, smoke test without network ([03 L276-L561](evidence/phase-3/03-image-job.txt#L276-L561))
- A pull request run tests the merge into `main` ([03 L133](evidence/phase-3/03-image-job.txt#L133))
- Secret scan, tool signatures and failing scans added in the [security pass](#security-pass). Design: [ADR 0006](adr/0006-ci-pipeline.md)
- Pull request that does not change `mise.lock`: the signature job skips its install and verify steps ([run 48061694498](https://github.com/qrizan/historical-qa-retrieval/actions/runs/48061694498))
- `main` takes changes only through a pull request whose four jobs passed, with no bypass: merge refused while checks ran, accepted after they passed ([security/10](evidence/security/10-main-ruleset.txt#L2-L23)). Design: [ADR 0006](adr/0006-ci-pipeline.md)

## AWS bootstrap layer

10 resources, permanent ([01 L326](evidence/phase-4/01-bootstrap-plan.txt#L326)):

- S3 state bucket: versioning, encryption, public access blocked, TLS only
- ECR: immutable tags, scan on push
- GitHub OIDC role, trusted only for `main` of this repository
- Settings read back with the AWS CLI ([03 L30-L92](evidence/phase-4/03-bootstrap-verify.txt#L30-L92)); `make bootstrap` again: no changes ([05 L45](evidence/phase-4/05-make-bootstrap.txt#L45)). Design: [ADR 0007](adr/0007-terraform-bootstrap-layer.md)

### Pushing the image to ECR

- Only push-to-`main` runs push. First image job on `main`: 2m11s incl. push; re-run skips the push; pull requests skip the AWS steps ([06 L8](evidence/phase-4/06-ecr-first-push.txt#L8), [L46-L94](evidence/phase-4/06-ecr-first-push.txt#L46-L94), [07](evidence/phase-4/07-ecr-rerun-skip.txt#L35-L46), [08](evidence/phase-4/08-terraform-checks-ci.txt#L15-L16))
- Account ID in the logs of both runs: 0 ([06 L26-L28](evidence/phase-4/06-ecr-first-push.txt#L26-L28), [07 L26-L28](evidence/phase-4/07-ecr-rerun-skip.txt#L26-L28))
- arm64 image: 545 MB compressed in ECR ([06 L97-L106](evidence/phase-4/06-ecr-first-push.txt#L97-L106))
- ECR basic scanning covers OS packages only ([AWS docs](https://docs.aws.amazon.com/AmazonECR/latest/userguide/image-scanning.html), checked 7 Dec 2026); Python packages are scanned by Trivy in CI. Design: [ADR 0008](adr/0008-push-image-to-ecr.md)

## EKS on Graviton

Kubernetes 1.37, 1 managed node group, 2 Spot arm64 nodes (`c7g.xlarge` or `c8g.xlarge`), API endpoint open only to the operator's IP ([01 L633](evidence/phase-5/01-platform-apply.txt#L633), [L679-L681](evidence/phase-5/01-platform-apply.txt#L679-L681), [L1510-L1551](evidence/phase-5/01-platform-apply.txt#L1510-L1551)). Design: [ADR 0009](adr/0009-eks-platform-layer.md).

### Build and tear down

Wall time per `make` target. Phase 5: first build. Phase 7: rebuild from zero.

| Target | Phase 5 | Phase 7 |
|---|---|---|
| `make bootstrap` (existing layer) | | [1m05s](evidence/phase-7/03-bootstrap.txt#L57) |
| `make platform` | [12m52s](evidence/phase-5/01-platform-apply.txt#L1) | [20m34s](evidence/phase-7/04-platform-apply.txt#L2218) |
| `make addons` | [2m05s](evidence/phase-5/02-addons.txt#L1) | [2m22s](evidence/phase-7/06-addons.txt#L78) |
| `make app-eks` | [57s](evidence/phase-5/03-app-eks.txt#L1) | [1m08s](evidence/phase-7/07-app-eks.txt#L26) |
| `make verify` | [1m40s](evidence/phase-5/04-verify.txt#L1) | [25s](evidence/phase-7/08-verify.txt#L32) |
| `make destroy` | [14m29s](evidence/phase-5/10-destroy.txt#L1) | [18m04s](evidence/phase-7/01-destroy-phase-6.txt#L2482) (phase 6 cluster), last teardown [15m46s](evidence/phase-8/01-destroy.txt#L2477) |

- Most of the build is the EKS control plane: [9m1s](evidence/phase-5/01-platform-apply.txt#L1972) (phase 5), [15m6s](evidence/phase-7/04-platform-apply.txt#L2142) (phase 7)
- `make destroy` removes the app first, so the controller deletes the load balancer before Terraform runs; nothing left ([10 L40-L47](evidence/phase-5/10-destroy.txt#L40-L47), [L2339-L2350](evidence/phase-5/10-destroy.txt#L2339-L2350))

### Load balancer settings

- Target type `ip` (pod IP:7860), health check `/health`, deregistration delay 30 s ([05 L22-L47](evidence/phase-5/05-alb-config.txt#L22-L47))
- First two pods: no readiness gate; pods created later: gate present ([05 L18-L20](evidence/phase-5/05-alb-config.txt#L18-L20), [06 L117-L120](evidence/phase-5/06-per-pod-load.txt#L117-L120)). Design: [ADR 0010](adr/0010-graceful-rollout-behind-the-alb.md)

### Autoscaling through the ALB

4 client threads, 300 s ([07 L82-L212](evidence/phase-5/07-hpa-alb.txt#L82-L212)):

- HPA adds 2 pods at 108% CPU, one per node, Ready 29 s later
- 1456 requests, all 200; 3.77 → about 5 requests/s
- Pods at 1.3–1.6 of 2 cores: the 4-thread client was the limit

### Rollout under load

`kubectl rollout restart`, 4 replicas, 4 client threads ([08](evidence/phase-5/08-rollout-under-load.txt#L129-L335)):

- 1390 requests, all 200
- Old pod's target draining while the pod sleeps in `preStop`; next old pod goes only after new ones are Ready
- Rollout about 65 s

### Node drain under load

- 1 client thread; drain of one node takes 17 s; 399 requests, all 200 ([09 L70-L182](evidence/phase-5/09-drain-under-load.txt#L70-L182))
- After `uncordon`, pods stay on one node until rescheduled; the load balancer controller has no PodDisruptionBudget ([09 L25-L29](evidence/phase-5/09-drain-under-load.txt#L25-L29), [L268-L290](evidence/phase-5/09-drain-under-load.txt#L268-L290))

## Security pass

Design: [ADR 0011](adr/0011-security-gates.md).

| Result | Evidence |
|---|---|
| Python 3.11 → 3.14, newer dependencies; same queries return the same paragraphs and scores | [01](evidence/security/01-baseline-search.txt#L21-L33), [02](evidence/security/02-upgrade-search.txt#L27-L44) |
| ONNX Runtime 1.32 connects to Microsoft's telemetry endpoint by default; with `ORT_DISABLE_TELEMETRY=1`, only 2 ARP packets in 90 s | [03](evidence/security/03-runtime-egress.txt#L50-L117) |
| Runs as UID 10001; no pip in the image | [04](evidence/security/04-kind-deploy.txt#L30-L54), [09](evidence/security/09-image-without-pip.txt#L33-L81) |
| Trivy config and image scans fail the build. Accepted findings with reasons in `.trivyignore`; its 3 Debian CVEs expire 2026-12-21. First gated run failed on an OpenSSL CVE and 4 HIGH inside pip; fixed by listing the CVE with an expiry and removing pip | [07](evidence/security/07-trivy-config-gate.txt#L5-L37), [08](evidence/security/08-ci-runs.txt#L51-L137) |
| Secret scan: full history 0 findings; a fake token committed then deleted is still found | [05](evidence/security/05-secret-scan.txt#L16-L52) |
| Publisher signatures of 5 tools verified; wrong checksum, key or signer stops the script | [06](evidence/security/06-tool-signatures.txt#L16-L64) |
| HTMX loaded with an `integrity` hash; Chrome blocks it when the hash is changed (not recorded) | [`index.html`](../../app/templates/index.html#L10) |

## Running cluster and rebuild from zero

- **Phase 6**, fresh clone of `main` at `fb44f64`: `terraform plan` clean; one `c7g.xlarge` and one `c8g.xlarge` node; image pulled by digest; VPC CNI permissions via Pod Identity; both ALB targets healthy. Wall times not recorded. [Evidence index](evidence/phase-6/README.md)
- **Phase 7**, destroyed and cloned again, same `make` targets (times above): `make verify` passes, `terraform plan` clean. Same kubelet, OS, kernel and image digest as phase 6; AMI, add-ons and controller chart at the pinned versions. [Evidence index](evidence/phase-7/README.md)
- Tools came from the laptop's cache: a fresh checkout, not a clean machine ([p7/02 L41-L56](evidence/phase-7/02-fresh-clone.txt#L41-L56))

## Last teardown

`make destroy` removed all 62 platform resources, nothing left ([p8/01 L2458-L2477](evidence/phase-8/01-destroy.txt#L2458-L2477)). Bootstrap layer kept, no hourly cost.

## Issues met while building

| Issue | What was done |
|---|---|
| CPU metrics trail the load: HPA still read 0% after load started ([p5/07 L75-L76](evidence/phase-5/07-hpa-alb.txt#L75-L76)) | CPU per load level from the container's cgroup counter |
| Tagging API still lists deleted resources ([p5/10 L2342-L2350](evidence/phase-5/10-destroy.txt#L2342-L2350)) | Leftovers checked with the EKS and EC2 APIs |
| Operator's network changed while the API endpoint allowed only the old IP ([p7/05](evidence/phase-7/05-endpoint-ip-change.txt)) | IP updated and applied: 1 change ([incidents](incidents.md)) |
| Trivy table prints one CVE once for several packages ([security/08 L57-L76](evidence/security/08-ci-runs.txt#L57-L76)) | Counts read from the summary rows |
| metrics-server on kind failed TLS to the kubelet (not recorded) | `--kubelet-insecure-tls` in a [kind-only values file](../../deploy/kind/metrics-server-values.yaml) |
| Large downloads slow or broken on the home network; Trivy CVE database could not be downloaded (not recorded) | Downloads over a phone connection; CVE scans only in CI |

## Not proven yet

- Full capacity of 4 pods through the ALB: the 4-thread client stopped at about 5 requests/s
- Destroy script's wait loop: the load balancer was always gone at the first check
- Encryption of the attached node volumes (only the launch template setting was checked)
- Load balancer controller Helm chart: pinned by version, signature not verified
- Cause of a `FailedBuildModel` warning on the Gateway right after deploy in phase 6, followed by `Successfully reconciled` about 2 min later ([p6/03 L23-L37](evidence/phase-6/03-startup-probe.txt#L23-L37))
- Weekly scheduled CI run
- Spot interruption
