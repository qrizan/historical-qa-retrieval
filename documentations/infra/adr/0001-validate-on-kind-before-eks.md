# ADR 0001: Validate the chart on kind before EKS

**Status:** Accepted

## Context

The app will run on Amazon EKS, which costs money for every hour the cluster exists. Most of what the Helm chart does can be tested without AWS: startup, probes, security settings, autoscaling, and disruption handling.

## Decision

Build and test the chart on a local, single-node [kind](https://kind.sigs.k8s.io/) cluster first. EKS is used only for the parts that kind cannot show.

**Pinned tools.** Tool versions are pinned in [`mise.toml`](../../../mise.toml), with checksums in `mise.lock`: kind 0.33.0, kubectl 1.37.3, and Helm 4.3.2. The kind node image (Kubernetes 1.37.0) is pinned by digest in [`deploy/kind/cluster.yaml`](../../../deploy/kind/cluster.yaml).

**One entry point.** `make app` applies the namespace, then installs or upgrades the chart. It always names the kube context, so it cannot deploy to the wrong cluster by accident.

**Local-only settings stay in [`deploy/kind/`](../../../deploy/kind/).** Shared defaults live in the chart.

- **Image pull policy `Never`.** The image reaches the node through `kind load docker-image`, tagged with the full git commit SHA. A missing image therefore fails at once instead of trying a registry.
- **metrics-server skips kubelet certificate checks.** kind kubelets serve certificates that metrics-server cannot verify (see [findings](../findings.md#issues-met-while-building)).

## Consequences

- **Free and repeatable.** The whole cluster can be deleted and created again from files in the repo.
- **One node shows the mechanisms, not the capacity.** Autoscaling works, but more pods on the same 8 cores add no throughput ([findings](../findings.md#autoscaling-on-one-node)). Spreading replicas over nodes cannot be seen either.
- **Some parts are left for EKS.** The ALB, Graviton (arm64) numbers, and multi-node behaviour are listed in [Not proven on kind](../findings.md#not-proven-on-kind).
