# ADR 0005: Public access through Gateway API, an ALB and pod IP targets

**Status:** Accepted

## Context

One public HTTP entry point on EKS. The [AWS Load Balancer Controller](https://kubernetes-sigs.github.io/aws-load-balancer-controller/) (LBC) creates AWS load balancers from:

- Service type `LoadBalancer` → Network Load Balancer
- Ingress → Application Load Balancer (ALB)
- Gateway API Gateway → ALB or Network Load Balancer

## Decision

[Gateway API](https://gateway-api.sigs.k8s.io/) with LBC v3.7.1: an internet-facing ALB sending traffic straight to pod IPs.

**Why Gateway API:** Kubernetes recommends Gateway over Ingress, and the Ingress API is frozen ([Ingress](https://kubernetes.io/docs/concepts/services-networking/ingress/)). Gateway (load balancer owner) and HTTPRoute (route owner) are separate objects.

**Templates in the chart,** off by default (`gateway.enabled: false`) because they need EKS and the controller. [`deploy/eks/app-values.yaml`](../../../deploy/eks/app-values.yaml) turns them on; GatewayClass `alb` is installed with the controller by `make addons`.

| Object | Setting | Why |
|---|---|---|
| Gateway | HTTP listener, port 80 | No domain, so no TLS certificate |
| LoadBalancerConfiguration | `scheme: internet-facing` | Controller default is an internal ALB |
| HTTPRoute | path prefix `/` to the Service | Single service; the app links to absolute paths such as `/search` |
| TargetGroupConfiguration | `targetType: ip`, health check `/health` | Pod IP targets (below); health check values in [ADR 0010](0010-graceful-rollout-behind-the-alb.md) |

**Why pod IP targets:** the ALB sends straight to pod IPs (EKS pods get VPC IPs from the VPC CNI) and the Service stays `ClusterIP`. The controller default, `instance`, goes through a NodePort on each node: one hop more.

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

- **kind: shape only.** The four objects pass a server-side dry run against the Gateway API v1.6.0 and LBC CRDs; an invalid target type is rejected by the schema ([evidence 09](../evidence/phase-2/09-gateway-dry-run.txt#L41-L54)). CI repeats this on every pull request ([ADR 0006](0006-ci-pipeline.md)).
- **EKS:** the controller created a public ALB from the Gateway; `make verify` got HTTP 200 from `/health` and search results through it ([evidence](../evidence/phase-5/04-verify.txt#L28-L30)). Target group: pod IPs, `/health` check ([findings](../findings.md#load-balancer-settings)). Draining and the readiness gate: [ADR 0010](0010-graceful-rollout-behind-the-alb.md).
- **HTTP only:** no domain, no TLS certificate, traffic to the ALB is unencrypted.
