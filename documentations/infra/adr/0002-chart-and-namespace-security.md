# ADR 0002: Chart and namespace security

**Status:** Accepted. User and group ID changed from 1000 to 10001 in the security pass ([ADR 0011](0011-security-gates.md)).

## Context

Stateless web server: no Kubernetes API calls, no root needed. In a Docker test it served all three endpoints, model loaded, without adding, changing or deleting a file ([evidence 04](../evidence/phase-2/04-read-only-root-fs.txt#L1-L12)). Goal: the cluster enforces this, so a change that breaks it is rejected.

## Decision

**Namespace with Pod Security `restricted`** ([`deploy/namespace.yaml`](../../../deploy/namespace.yaml), [Pod Security Standards](https://kubernetes.io/docs/concepts/security/pod-security-standards/)), all three modes, pinned to v1.37:

- `enforce`: rejects violating pods
- `warn`: shows violations at install time
- `audit`: records them in the audit log

`make app` and `make app-eks` apply this file before the chart. Not Helm's `--create-namespace`: it sets only a `name` label, no Pod Security labels.

**Chart written from scratch** ([`deploy/helm/historical-qa-retrieval/`](../../../deploy/helm/historical-qa-retrieval/)), every line known and needed. Security settings in [`deployment.yaml`](../../../deploy/helm/historical-qa-retrieval/templates/deployment.yaml):

| Setting | Why |
|---|---|
| `runAsNonRoot: true`, user and group 10001 | Image runs as non-root; pod refuses to start as root |
| `seccompProfile: RuntimeDefault` | Runtime's default syscall filter |
| `allowPrivilegeEscalation: false`, all capabilities dropped | No extra privileges needed |
| `readOnlyRootFilesystem: true`, no writable volume | App writes nothing at runtime; no `emptyDir` |
| `automountServiceAccountToken: false` | App never calls the Kubernetes API |
| Image tag required, no default | Render fails without `image.tag`; `make` targets pass the full commit SHA |

## Consequences

- **Enforced by the cluster:** a plain pod was rejected with the list of missing settings ([evidence 02](../evidence/phase-2/02-psa-negative-test.txt#L12-L13)); CI repeats the check on every pull request ([ADR 0006](0006-ci-pipeline.md)).
- **Read-only and non-root in the cluster:** on kind, read-only root filesystem, a write failed ([evidence 04](../evidence/phase-2/04-read-only-root-fs.txt#L17-L26), then as user 1000). After the security pass: user 10001 ([security evidence 04](../evidence/security/04-kind-deploy.txt#L30-L39)).
- **A writable path needs a chart change:** an explicit `emptyDir`, visible in review.
