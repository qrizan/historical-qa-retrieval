# ADR 0010: Graceful rollout and drain behind the ALB

**Status:** Accepted

## Context

The ALB sends traffic straight to pod IPs ([ADR 0005](0005-gateway-api-alb-ip-targets.md)), so a pod joins and leaves the load balancer through the AWS Load Balancer Controller, not through kube-proxy. A rollout, the HPA scaling down, and a node drain all delete pods while users are sending requests.

**When a pod is deleted:**

- Kubernetes sends SIGTERM to the container and removes the pod from the Service's endpoints at the same time.
- The controller then deregisters the pod's target from the ALB, through the AWS API, which takes seconds.
- The app's server (uvicorn) stops accepting new connections on SIGTERM. So the ALB could still send new requests to a pod that refuses them.

**When a pod is created:** its readiness probe only checks that the app answers. The pod can count as Ready before its ALB target is healthy, and the rollout could then delete an old pod while the ALB has no new one to use.

**On the first EKS run:**

- The target group kept the default deregistration delay of 300 s. Old targets stayed `draining` for about 5 minutes after their pods were gone.
- The health check values set by the controller matched neither the ALB defaults nor the controller's documentation.

## Decision

Five settings, all in the chart or the namespace manifest:

| Setting | Value | Where | Why |
|---|---|---|---|
| `preStop` sleep | 10 s | Deployment (`shutdown.preStopSleepSeconds`) | Delays SIGTERM, so the target is draining before the app stops. The kubelet runs the sleep, so the image needs no `sleep` binary. EKS best practices give the same pattern |
| Termination grace period | 30 s, set explicitly | Deployment (`shutdown.terminationGracePeriodSeconds`) | Includes the `preStop` sleep, and leaves 20 s for requests in flight. A search takes a few seconds even at 8 concurrent requests ([findings](../findings.md#cpu-and-memory-per-pod-on-graviton)) |
| Pod readiness gate | Namespace label `elbv2.k8s.aws/pod-readiness-gate-inject: enabled` | [`deploy/namespace.yaml`](../../../deploy/namespace.yaml) | A new pod counts as Ready only once its ALB target is healthy, so the rollout waits for the ALB before deleting the next old pod |
| Deregistration delay | 30 s, equal to the grace period | TargetGroupConfiguration | After the grace period the pod is gone, so a longer delay only keeps a dead target in the target group |
| Health check | `/health`, every 15 s, timeout 5 s, 3 checks to become healthy or unhealthy, codes 200-399 | TargetGroupConfiguration | The values the controller set on the first run, now written in the chart, so they no longer depend on undocumented defaults |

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

- **Handling SIGTERM in the app,** for example by serving for a while after the signal. The app is a black box in this project, and the `preStop` sleep does the same from Kubernetes.
- **A longer sleep.** Every pod deletion waits for the full sleep. The target was draining within 2 s, so 10 s leaves room to spare.
- **No readiness gate.** The readiness probe alone cannot see the ALB.

## Consequences

- **Proven under load through the ALB:**
  - in a rollout of 4 replicas, all 1390 requests returned 200 ([findings](../findings.md#rollout-under-load));
  - in a full node drain, all 399 requests returned 200 ([findings](../findings.md#node-drain-under-load)).
- **The readiness gate works with the Gateway API,** although the controller's documentation describes it only for Ingress and Service backends.
- **Not every pod has the gate:**
  - The controller's webhook adds the gate when a pod is created, and only once the TargetGroupBinding exists. So the first pods of a fresh install have no gate ([findings](../findings.md#load-balancer-settings)). The next rollout replaces them.
  - If the controller is down when a pod is created, the pod starts without a gate.
- **Every pod deletion takes 10 s longer,** because of the sleep.
- **A request still running after the 30 s grace period is cut.** A search takes seconds, so this only matters if the app hangs.
