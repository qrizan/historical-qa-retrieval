# ADR 0010: Graceful rollout and drain behind the ALB

**Status:** Accepted

## Context

The ALB sends straight to pod IPs ([ADR 0005](0005-gateway-api-alb-ip-targets.md)): pods join and leave the load balancer through the Load Balancer Controller, not kube-proxy. Rollout, HPA scale-down and node drain delete pods while users send requests.

**Pod deleted:**

- Kubernetes starts shutdown and removes the pod from the Service endpoints at the same time.
- The controller then deregisters the target through the AWS API, which takes time.
- Without `preStop`, uvicorn gets SIGTERM at once and stops accepting connections while the ALB may still send requests.

**Pod created:** the readiness probe only checks that the app answers. The pod can be Ready before its ALB target is healthy; a rollout could then delete an old pod with no new target serving.

**First EKS deploy (not recorded):**

- Default deregistration delay 300 s: deleted pods' targets stayed `draining` that long.
- Health check values applied by the controller matched neither the ALB defaults nor the controller docs.

## Decision

Five settings, in the chart or the namespace manifest:

| Setting | Value | Where | Why |
|---|---|---|---|
| `preStop` sleep | 10 s | Deployment (`shutdown.preStopSleepSeconds`) | Delays SIGTERM so the target is already draining when the app stops. Run by the kubelet: no `sleep` binary needed. Same pattern as the EKS best practices guide |
| Termination grace period | 30 s, explicit | Deployment (`shutdown.terminationGracePeriodSeconds`) | Covers the sleep, leaves 20 s for requests in flight. Median search: 3.49 s at 8 concurrent requests on one pod ([findings](../findings.md#cpu-and-memory-per-pod-on-graviton)) |
| Pod readiness gate | Namespace label `elbv2.k8s.aws/pod-readiness-gate-inject: enabled` | [`deploy/namespace.yaml`](../../../deploy/namespace.yaml) | Pod Ready only once its ALB target is healthy; the rollout waits for the ALB before deleting the next old pod |
| Deregistration delay | 30 s, = grace period | TargetGroupConfiguration | After the grace period the pod is gone; longer only keeps a dead target |
| Health check | `/health`, every 15 s, timeout 5 s, 3 checks healthy/unhealthy, codes 200-399 | TargetGroupConfiguration | The values the controller applied on the first deploy, now explicit, not dependent on undocumented defaults |

```mermaid
sequenceDiagram
    participant K as Kubernetes
    participant P as Old pod
    participant C as Load Balancer Controller
    participant A as ALB
    K->>P: delete: preStop sleep starts (10 s)
    K->>C: pod leaves the Service endpoints
    C->>A: deregister the target
    Note over A: target draining: no new requests
    Note over P: requests in flight still complete
    K->>P: SIGTERM after the sleep
    Note over P: uvicorn finishes open requests and exits
    Note over A: target removed after the 30 s delay
```

**Not chosen:**

- **SIGTERM handling in the app** (keep serving after the signal): an app change; `preStop` does the same from Kubernetes.
- **Longer sleep:** every deletion waits the full sleep. In the recorded rollout the first deleted pod's target was already `draining` at the first check, about 2 s after deletion ([evidence 08](../evidence/phase-5/08-rollout-under-load.txt#L129-L140)).
- **No readiness gate:** the readiness probe cannot see the ALB.

## Consequences

- **Under load through the ALB:**
  - rollout of 4 replicas: 1390 requests, all 200 ([findings](../findings.md#rollout-under-load))
  - full node drain: 399 requests, all 200 ([findings](../findings.md#node-drain-under-load))
- **Readiness gate works with the Gateway API,** though the controller docs describe it only for Ingress and Service.
- **Not every pod has the gate:**
  - The webhook adds it at pod creation, only once the TargetGroupBinding exists: the first two pods of a fresh install had none, later pods had one ([findings](../findings.md#load-balancer-settings)).
  - Webhook failure policy `Ignore`: a pod created while the controller is down starts without a gate.
- **Every pod deletion takes 10 s longer** (the sleep).
- **A request still running after 30 s is cut.** A search takes seconds; this only matters if the app hangs.
