# ADR 0005: Public access through Gateway API, an ALB and pod IP targets

**Status:** Accepted (templates validated; not yet run on EKS)

## Context

On EKS the app needs one public HTTP entry point. The [AWS Load Balancer Controller](https://kubernetes-sigs.github.io/aws-load-balancer-controller/) (LBC) can create AWS load balancers from three kinds of Kubernetes objects:

- a Service of type `LoadBalancer`, which creates a Network Load Balancer;
- an Ingress, which creates an Application Load Balancer (ALB);
- a Gateway API Gateway, which can also create an ALB.

## Decision

Use the [Gateway API](https://gateway-api.sigs.k8s.io/) with the LBC (v3.7.1) to create an internet-facing ALB that sends traffic straight to pod IPs.

**Why the Gateway API.** The Kubernetes project [recommends Gateway instead of Ingress](https://kubernetes.io/docs/concepts/services-networking/ingress/), and the Ingress API is frozen. Gateway API objects also separate who owns the load balancer (Gateway) from who owns the routes (HTTPRoute).

**Templates in the chart.** The objects are off by default (`gateway.enabled: false`), because they only work on EKS with the controller installed. The EKS values turn them on.

| Object | Setting | Why |
|---|---|---|
| Gateway | listener HTTP on port 80 | There is no domain, so no TLS certificate |
| LoadBalancerConfiguration | `scheme: internet-facing` | The controller default is an internal ALB |
| HTTPRoute | path prefix `/` to the Service | The app is a single service |
| TargetGroupConfiguration | `targetType: ip`, health check `/health` | See below |

**Why pod IP targets.** With `ip` targets, the ALB sends traffic straight to pod IPs, which EKS pods have through the VPC CNI. The Service stays `ClusterIP`. With `instance` targets, traffic would go through a NodePort on every node, adding a hop.

```mermaid
flowchart LR
    user[User] -->|HTTP :80| alb[ALB, internet-facing]
    alb -->|pod IP :7860| pod1[Pod]
    alb -->|pod IP :7860| pod2[Pod]
    subgraph EKS cluster
        lbc[AWS Load Balancer Controller] -. watches .-> gw[Gateway + HTTPRoute + configs]
        pod1
        pod2
    end
    lbc -. creates and updates .-> alb
```

## Consequences

- **On kind, only the shape is checked.** The four objects pass a server-side dry run against the Gateway API v1.6.0 and LBC CRDs, and the schema rejects an invalid target type ([evidence 09](../evidence/phase-2/09-gateway-dry-run.txt)).
- **To prove on EKS:**
  - the ALB is created from the Gateway;
  - pods are registered by IP;
  - the health check uses `/health`;
  - pods are drained cleanly during a rollout.
- **Open question: pod readiness gates.** The LBC documents [pod readiness gates](https://kubernetes-sigs.github.io/aws-load-balancer-controller/latest/deploy/pod_readiness_gate/) for Ingress and Service backends; the page does not mention the Gateway API. Whether a rollout waits for the ALB to see new pods is checked on EKS.
