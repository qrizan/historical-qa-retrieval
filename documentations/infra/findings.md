# Findings: local Kubernetes on kind

What was measured and observed while running the Helm chart on a local kind cluster. This file is the only place for these numbers: the [decision records](adr/) link here, and each section links to the raw output it comes from.

**Setup** ([evidence 01](evidence/phase-2/01-tools-and-cluster.txt)): a laptop with an x86_64 CPU (8 cores) and 16 GB RAM, running one kind node with Kubernetes 1.37.0. Every number below comes from a single run and varies between runs, so read the numbers as rough sizes, not exact values.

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

## Issues met while building

These two were observed during setup and were not recorded again as evidence.

| Issue | What happened | Fix |
|---|---|---|
| metrics-server could not read node metrics | `x509: cannot validate certificate for 172.25.0.2 because it doesn't contain any IP SANs`, so `kubectl top` failed | For kind only: `--kubelet-insecure-tls` in [`deploy/kind/metrics-server-values.yaml`](../../deploy/kind/metrics-server-values.yaml) |
| Slow image downloads on a slow network | The kind node image took about 73 min, and kind shows no download progress. The metrics-server image took 13 min 47 s, past the Deployment's 600 s progress deadline, but the kubelet kept pulling and the pod started. | None needed. The progress deadline only marks the rollout as failed; it does not stop the pull. |

## Not proven on kind

These are checked on EKS:

- CPU and memory numbers on Graviton (arm64).
- Added capacity from more pods on separate nodes, and replicas spread over two nodes.
- The ALB created from the Gateway: pod IP targets, health checks, and connection draining during a rollout.
