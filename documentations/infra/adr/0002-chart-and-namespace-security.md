# ADR 0002: Chart and namespace security

**Status:** Accepted. Amended by [ADR 0011](0011-security-gates.md): the app runs as UID and GID 10001.

## Context

The app is a stateless web server. It does not call the Kubernetes API, does not need root, and writes nothing to disk. The cluster should enforce this, so that a future change that breaks it is rejected instead of silently accepted.

## Decision

**A namespace with Pod Security `restricted`.** [`deploy/namespace.yaml`](../../../deploy/namespace.yaml) applies the `restricted` [Pod Security Standard](https://kubernetes.io/docs/concepts/security/pod-security-standards/) in all three modes:

- `enforce` rejects pods that break the rules;
- `warn` shows the violations at install time;
- `audit` records them in the audit log.

The profile version is pinned to v1.37. The namespace is created outside the chart. Helm's `--create-namespace` cannot set these labels, and uninstalling the release should not delete the namespace and its rules.

**A chart written from scratch** in [`deploy/helm/historical-qa-retrieval/`](../../../deploy/helm/historical-qa-retrieval/), so that every line is known and needed. Its security settings:

| Setting | Why |
|---|---|
| Run as user 10001, `runAsNonRoot: true` | The image already runs as a non-root user; the pod refuses to start as root |
| `seccompProfile: RuntimeDefault` | Blocks system calls the app never makes |
| `allowPrivilegeEscalation: false`, drop all capabilities | The app needs no extra privileges |
| `readOnlyRootFilesystem: true`, no writable volume | The app writes nothing at runtime, so no `emptyDir` is mounted |
| `automountServiceAccountToken: false` | The app never calls the Kubernetes API |
| Image tag required, full git commit SHA | Every running pod maps to one commit; there is no `latest` default |

## Consequences

- **The cluster enforces the rules.** A pod without these settings is rejected by the API server ([evidence 02](../evidence/phase-2/02-psa-negative-test.txt)). The app runs as a non-root user and cannot write to its filesystem ([evidence 04](../evidence/phase-2/04-read-only-root-fs.txt)).
- **Writable paths need a chart change.** If the app ever needs a writable path, it needs an explicit `emptyDir` in the chart, and that shows up in review.
