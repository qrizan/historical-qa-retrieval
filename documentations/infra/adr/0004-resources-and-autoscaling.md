# ADR 0004: Resources, autoscaling and disruption budget

**Status:** Accepted

## Context

Load tests show how one pod behaves ([findings](../findings.md#cpu-and-memory-per-pod)):

- **One request already uses both CPUs**, so a pod serves about 1 request/s. More concurrent requests only add waiting time.
- **Memory** is about 800 MiB with the model loaded, and grows by about 44 MiB per extra concurrent request.

So capacity comes from more pods, not from bigger pods.

## Decision

All values are in the chart's [`values.yaml`](../../../deploy/helm/historical-qa-retrieval/values.yaml).

| Setting | Value | Why |
|---|---|---|
| CPU limit | 2 | Matches the load tests, so their timings apply. ONNX Runtime by default starts one thread per physical core ([docs](https://onnxruntime.ai/docs/performance/tune-performance/threading.html)); the limit keeps one pod from taking a whole node. |
| CPU request | 1 | A busy pod uses about 2 CPUs and an idle one almost none. Reserving 1 CPU means "busy about half the time". |
| Memory request = limit | 1536Mi | Above the 1112 MiB peak measured at 8 concurrent requests. Memory cannot be throttled: a container above its limit is killed. With request equal to limit, the node reserves everything the pod may use. Under node memory pressure the kubelet evicts pods that use more than they requested first, and this pod never does. |
| HPA | 2 to 4 replicas, CPU target 70% | See below |
| PodDisruptionBudget | `maxUnavailable: 1` | A drain or node upgrade takes at most one pod at a time |
| Topology spread | one pod per node preferred (`ScheduleAnyway`) | A single node failure should not take every replica. `ScheduleAnyway` still schedules when spreading is impossible (as on one kind node). |
| `replicas` in the Deployment | not set | The HPA owns the replica count. If the field were set, every `helm upgrade` would reset it. |

### Autoscaling numbers

The HPA measures CPU as a percentage of the request (1 CPU), so a busy pod reaches about 200%. It adds pods when the average is above 70%:

```text
desired replicas = ceil(current replicas × current CPU% / 70)
```

For example, with 2 pods at 130%, `ceil(2 × 130 / 70) = 4`. This matches the scale-up in [evidence 07](../evidence/phase-2/07-hpa-scale.txt).

- **At least 2 replicas**, so the PodDisruptionBudget can let one pod go while the other keeps serving.
- **At most 4** fits a single 8-core kind node (4 pods × 2 CPUs). On EKS, the value is set to fit the node size.
- **Scale-down** uses the Kubernetes default: replicas drop 5 minutes after CPU falls, so a short pause in traffic does not remove pods.

`maxUnavailable` is used rather than `minAvailable`, because it keeps the same meaning ("one at a time") while the autoscaler changes the replica count.

## Consequences

- **Proven on kind:** the HPA scaled 2 → 4 → 2, and the PodDisruptionBudget kept one pod running during a drain ([findings](../findings.md#autoscaling-on-one-node), [voluntary disruption](../findings.md#voluntary-disruption)).
- **Not shown on one node:** more pods did not add throughput, because they share the same cores. Added capacity has to be shown on EKS with more nodes.
- **To redo on Graviton:** the numbers were measured on x86 and must be measured again on Graviton (arm64) before the EKS values are set.
- **Overload is not rejected.** The app has no concurrency limit, so under overload requests wait instead of failing fast. That is an application change, left for later.
