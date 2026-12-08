# ADR 0001: Validate the chart on kind before EKS

**Status:** Accepted

## Context

EKS is billed per hour. Most of the chart (startup, probes, security settings, autoscaling, disruption handling) can be tested without AWS.

## Decision

Build and test the chart on a local single-node [kind](https://kind.sigs.k8s.io/) cluster first; use EKS only for what kind cannot show.

- **Pinned tools:** kind 0.33.0, kubectl 1.37.3, Helm 4.3.2 in [`mise.toml`](../../../mise.toml), checksums in `mise.lock`. kind node image (Kubernetes 1.37.0) pinned by digest in [`deploy/kind/cluster.yaml`](../../../deploy/kind/cluster.yaml).
- **One entry point:** `make app` applies the namespace, then installs or upgrades the chart, always with an explicit kube context (kind by default).
- **Local-only settings in [`deploy/kind/`](../../../deploy/kind/)**, shared defaults in the chart:
  - Image pull policy `Never`: the image is loaded with `kind load docker-image`, tagged with the full commit SHA. A missing image fails at once with `ErrImageNeverPull`.
  - metrics-server skips kubelet certificate checks: kind kubelet certificates cannot be verified ([issues met](../findings.md#issues-met-while-building)).

## Consequences

- **No cost, repeatable:** the cluster is recreated from files in the repo.
- **One node shows mechanisms, not capacity:** HPA scaled 2 → 4 pods, throughput stayed about 2 requests/s, all pods on one laptop ([findings](../findings.md#autoscaling-on-one-node)). Spreading over nodes not visible.
- **Tested on EKS instead:** ALB, Graviton (arm64) numbers, behaviour across two nodes ([findings](../findings.md#eks-on-graviton)).
