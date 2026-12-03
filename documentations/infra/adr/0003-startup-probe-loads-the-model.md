# ADR 0003: The startup probe loads the model

**Status:** Accepted

## Context

The app loads its model on the first non-empty `/search`, not at startup. `/health` answers before the model is loaded. Requests that arrive while the model is loading can fail with HTTP 500, and two requests that arrive together can load the model twice, which needs far more memory ([findings](../findings.md#without-protection-errors-and-double-loading)).

In this project the application code is left unchanged; the infrastructure has to work around this behaviour.

## Decision

The startup probe sends one real query, so the kubelet loads the model before any user can reach the pod:

| Probe | Request | Timing | Purpose |
|---|---|---|---|
| Startup | `GET /search?q=Sumpah+Pemuda` | every 10 s, timeout 30 s, up to 30 tries (300 s) | Loads the model; nothing else runs until it succeeds |
| Readiness | `GET /health` | every 10 s, 3 failures | Removes the pod from the Service after about 30 s of failures |
| Liveness | `GET /health` | every 10 s, 6 failures | Restarts the container only after about 60 s, so a busy pod leaves the Service before it is ever restarted |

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

Alternatives considered:

- **Readiness on `/search`.** This would run a full inference every 10 s on every pod, for the pod's whole life.
- **Loading the model at startup, or a lock around loading.** This is the real fix, but it is an application change. It is left for later.

## Consequences

- **Users only reach loaded pods.** The Service only sends traffic to Ready pods, so users never reach a pod that is still loading. The first `/search` in a new pod comes from the kubelet ([evidence 03](../evidence/phase-2/03-install.txt)).
- **A slower start.** A pod is Ready about 12 s after creation on an idle node, and about 27 s when the node is busy ([findings](../findings.md#with-the-startup-probe)).
- **The race is still in the app.** Running the image outside Kubernetes (for example `docker run`) has no probe, so the race can still happen there.
