# ADR 0004: Resources, autoscaling and disruption budget

**Status:** Accepted

## Context

Load tests, one instance, 2-CPU limit, x86 laptop and EKS Graviton ([findings](../findings.md#cpu-and-memory-per-pod)):

- **One request already uses about 2 CPUs.** More concurrency adds waiting, not throughput: about 1 request/s on the laptop, about 2 on Graviton.
- **Memory:** about 800 MiB with the model loaded, about +44 MiB per extra concurrent request.

Capacity has to come from more pods, not bigger pods.

## Decision

All values in [`values.yaml`](../../../deploy/helm/historical-qa-retrieval/values.yaml), same on kind and EKS.

| Setting | Value | Why |
|---|---|---|
| CPU limit | 2 | Same as the load tests, so their timings apply. ONNX Runtime starts one thread per physical core by default ([docs](https://onnxruntime.ai/docs/performance/tune-performance/threading.html)); the limit keeps one pod from taking a whole node |
| CPU request | 1 | Busy pod about 2 CPUs, idle almost none; 1 = busy about half the time |
| Memory request and limit | 1536Mi, equal | Above the 8-request peak: 1112 MiB x86, 1116 MiB Graviton. Over the limit the container is killed, not slowed. Request = limit: the node reserves all of it, and under memory pressure the kubelet evicts pods above their request first, which this pod never is |
| HPA | 2 to 4 replicas, CPU target 70% | Below |
| PodDisruptionBudget | `maxUnavailable: 1` | A drain takes at most one pod at a time |
| Topology spread | one pod per node preferred (`ScheduleAnyway`) | One node failure does not take every replica; still schedules when spreading is impossible (one kind node) |
| `replicas` in the Deployment | not set | HPA owns the count; a set value would be reset on every `helm upgrade` |

### Autoscaling numbers

HPA measures CPU against the request (1 CPU), so a busy pod reads about 200%. Pods are added when the average is above 70%:

```text
desired replicas = ceil(current replicas × current CPU% / 70)
```

kind: 130% with 2 pods → `ceil(2 × 130 / 70) = 4` ([evidence 07](../evidence/phase-2/07-hpa-scale.txt#L44)).

- **Min 2:** the PodDisruptionBudget can release one pod while the other serves.
- **Max 4:** fits the 8-core kind node (4 × 2 CPUs at the limit) and the two EKS nodes (CPU requests leave room for three app pods per node).
- **Scale-down:** Kubernetes default, 5 minutes after CPU drops; a short pause does not remove pods.

`maxUnavailable` over `minAvailable`: "one at a time" stays true while the HPA changes the replica count.

## Consequences

- **kind:** HPA 2 → 4 → 2; PodDisruptionBudget kept one pod running during a drain ([autoscaling](../findings.md#autoscaling-on-one-node), [disruption](../findings.md#voluntary-disruption)). Throughput about 2 requests/s with 2 and with 4 pods on one laptop.
- **EKS:** HPA added 2 pods, one per node; through the ALB 3.77 → about 5 requests/s, limited by the 4-thread client ([findings](../findings.md#autoscaling-through-the-alb)). Node drain under load: only HTTP 200 ([findings](../findings.md#node-drain-under-load)).
- **Memory headroom on Graviton:** 8-request peak 1116 MiB = 73% of 1536 MiB.
- **Overload is not rejected:** no concurrency limit in the app, so requests wait instead of failing fast. Changing that is an app change, not made here.
