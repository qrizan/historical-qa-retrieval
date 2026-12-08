# ADR 0003: The startup probe loads the model

**Status:** Accepted

## Context

- The model loads on the first non-empty `/search`, not at startup; `/health` answers before it is loaded.
- Docker test without probes: requests during loading failed with HTTP 500; two simultaneous requests loaded the model twice, higher memory peak ([findings](../findings.md#without-protection-errors-and-double-loading)).
- The app's loading code is not changed in this project, so the infrastructure works around it.

## Decision

The startup probe sends a real query: the kubelet loads the model before the pod gets traffic. Probes in [`values.yaml`](../../../deploy/helm/historical-qa-retrieval/values.yaml):

| Probe | Request | Timing | Purpose |
|---|---|---|---|
| Startup | `GET /search?q=Sumpah+Pemuda` | every 10 s, timeout 30 s, up to 30 failures (300 s) | Loads the model; readiness and liveness start only after it succeeds |
| Readiness | `GET /health` | every 10 s, timeout 3 s, 3 failures | Out of the Service after about 30 s of failures |
| Liveness | `GET /health` | every 10 s, timeout 5 s, 6 failures | Restart only after about 60 s of failures: a busy pod leaves the Service before it is restarted |

```mermaid
sequenceDiagram
    participant K as kubelet
    participant P as Pod
    participant S as Service
    participant U as User
    Note over P: Container starts, model not loaded
    K->>P: Startup probe: GET /search?q=Sumpah+Pemuda
    Note over P: Loads the model, then answers
    P-->>K: 200
    Note over P,S: Pod becomes Ready and joins the Service endpoints
    U->>S: GET /search
    S->>P: Forwarded to a Ready pod only
    P-->>U: 200
    loop Every 10 s
        K->>P: Readiness and liveness: GET /health
    end
```

Not chosen:

- **Readiness on `/search`:** a full search every 10 s on every pod, for its whole life.
- **Load at startup, or a lock around loading:** fixes the cause, but changes the app.

## Consequences

- **Users reach only loaded pods:** the Service routes only to Ready pods; the first `/search` in the pod log came from the kubelet ([findings](../findings.md#with-the-startup-probe)).
- **Slower start:** Ready 12 s after creation on kind, 21–22 s on EKS incl. image pull ([findings](../findings.md#with-the-startup-probe)), 29 s for HPA-added pods under load on EKS ([findings](../findings.md#autoscaling-through-the-alb)).
- **Race still in the app:** plain `docker run` has no probe.
