# ADR 0011: Security gates in CI and a hardened image

**Status:** Accepted. Amends [ADR 0002](0002-chart-and-namespace-security.md) (UID 10001), [ADR 0006](0006-ci-pipeline.md) (the scans fail the build) and [ADR 0009](0009-eks-platform-layer.md) (the VPC CNI gets its own role).

## Context

Until now the scans only reported ([ADR 0006](0006-ci-pipeline.md)), and they had open findings: critical CVEs in two Python packages, and low findings in the Dockerfile and chart ([findings](../findings.md#ci-github-actions)). Before the repository is made public, a finding should fail a check instead of waiting for someone to read the log. Three risks were not covered by any scan:

- **Secrets in the git history.** GitHub secret scanning is not available for a private repository owned by a user account. It is free once the repository is public.
- **The tools themselves.** `mise.lock` pins a checksum for each tool, which proves that a download has not changed since it was locked, not who made it. mise checks the publisher's signature for some tools when it locks them (cosign, Trivy, Ruff, uv, TFLint), but not for Terraform, Helm, trufflehog, kubectl and the AWS CLI.
- **Outbound traffic at runtime.** The app should need no network apart from its clients, but the libraries it loads may decide otherwise.

What was measured: [findings](../findings.md#security-pass).

## Decision

**The scans fail the build.**

| Check | Fails on | Job |
|---|---|---|
| Trivy config scan of the Dockerfile, chart and Terraform | Any misconfiguration not listed in `.trivyignore` | `checks`, on every pull request |
| Trivy image scan of the Debian and Python packages, and of secrets | A high or critical vulnerability that has a fix, or a secret | `image`: on pull requests, on `main` before the push, and weekly |
| trufflehog | Any secret candidate in the commits a pull request adds | `secrets`, on every pull request |
| Publisher signatures | A signature that does not verify, a signer other than the pinned one, or a checksum different from `mise.lock` | `tool-signatures`, when a pull request changes `mise.lock` |

**Exceptions are written down.** Every ID in [`.trivyignore`](../../../.trivyignore) has a comment with the reason. A CVE that Debian has fixed, but that is not yet in the pinned base image, gets an end date (`exp:`). After that date the scan fails again, and the base image digest must be updated. Vulnerabilities without a fix do not fail the scan (`--ignore-unfixed`): nothing can be done about them in the build.

**A weekly run.** Every Monday, the image is rebuilt from `main` and scanned again, without a push. This catches vulnerabilities published after the merge.

**Secrets: trufflehog, without verification.** On a pull request it scans only the commits that the pull request adds. `--no-verification` keeps a candidate from being sent to the service it belongs to. Before the repository is made public, the whole history is scanned too, and GitHub secret scanning and push protection are turned on once it is public.

**Signed tools.** [`scripts/verify-tool-signatures.sh`](../../../scripts/verify-tool-signatures.sh) downloads Terraform, Helm, trufflehog, kubectl and the AWS CLI for both runner platforms. It verifies each publisher's signature and compares the checksum with `mise.lock`. PGP signatures are accepted only from a pinned key fingerprint, and the public keys are kept in [`scripts/keys/`](../../../scripts/keys/). Keyless cosign signatures are accepted only from a pinned signer identity and issuer. The job runs only when `mise.lock` changes, because the downloads take about 250 MB.

**A smaller runtime image.**

- **No pip.** The venv is created without pip and filled by the base image's pip; the runtime stage then uninstalls the base image's pip. pip only runs at build time, and the packages vendored inside it had their own CVEs.
- **UID and GID 10001,** above the range of regular users on a host.
- **No telemetry.** The image sets `ORT_DISABLE_TELEMETRY=1`, because ONNX Runtime 1.32 sends telemetry by default. Together with `HF_HUB_OFFLINE=1`, the app made no outbound connection in the test.
- **Python 3.14 and current dependencies.** The lock takes only releases that are at least a week old, so a broken or malicious release has time to be noticed and pulled.

**Subresource Integrity for HTMX.** The page loads HTMX from unpkg with an `integrity` hash, so the browser refuses a file that has changed.

**The VPC CNI gets its own role** through EKS Pod Identity, like the Load Balancer Controller. Only the CNI's service account then holds the permission to manage network interfaces, not the node role.

**No Dependabot.** It reads `requirements.txt`, which has no versions, and not the hash-locked `requirements.lock`. The image scan covers the packages that are actually shipped.

## Consequences

- **A finding fails the check, but does not block a merge by itself.** No branch protection requires the jobs to pass yet ([ADR 0006](0006-ci-pipeline.md)).
- **A new vulnerability fails the weekly run with no code change.** That run is the signal to update the base image or the lock.
- **The exceptions run out.** On 2026-12-21 the image scan fails, unless the base image digest has been updated. This is intended: an exception cannot be forgotten.
- **The signature pins need manual care.** A release can be signed by another maintainer or with a new key, and the AWS CLI key expires in 2027. cosign 3.1.6 already marks the options the script uses for kubectl and trufflehog as deprecated, so a newer cosign may need a change to the script.
- **pip's files stay in the base image layer.** Uninstalling it in a later stage removes it from the filesystem, not from the layers. Removing it completely needs a base image without pip.
- **The weekly run uses CI minutes** while the repository is private: one arm64 job a week.
- **The VPC CNI change has not been applied yet** ([findings](../findings.md#not-proven-yet)).
