# ADR 0011: Security gates in CI and a hardened image

**Status:** Accepted. Changes [ADR 0002](0002-chart-and-namespace-security.md) (UID 10001), [ADR 0006](0006-ci-pipeline.md) (scans fail the build), [ADR 0009](0009-eks-platform-layer.md) (VPC CNI gets its own role).

## Context

Scans only reported ([ADR 0006](0006-ci-pipeline.md)) and had open findings, including 2 critical CVEs in Python packages ([evidence](../evidence/phase-3/03-image-job.txt#L1766-L1783)). Before going public, a finding should fail a check, not wait for someone to read the log. Not covered by any scan:

- **Secrets in git history:** GitHub secret scanning is free on public repositories; for a personal-account repository it is otherwise only on GitHub Enterprise Cloud with managed users.
- **The tools:** `mise.lock` checksums prove a download did not change since locking, not who made it. mise verifies publisher signatures for some tools when locking (cosign, Trivy, Ruff, uv, TFLint), not for Terraform, Helm, trufflehog, kubectl, AWS CLI.
- **Runtime egress:** the app needs no network besides its clients, but its libraries may connect out.

## Decision

**Scans fail the build:**

| Check | Fails on | Job |
|---|---|---|
| Trivy config scan (Dockerfile, chart, Terraform) | Any misconfiguration not in `.trivyignore` | `checks`, pull requests |
| Trivy image scan (Debian and Python packages, secrets) | High or critical vulnerability with a fix, or a secret | `image`: pull requests, `main` before the push, weekly |
| trufflehog | Any secret candidate in the commits a pull request adds | `secrets`, pull requests |
| Publisher signatures | Signature fails, signer not the pinned one, or checksum differs from `mise.lock` | `tool-signatures`, when a pull request changes `mise.lock` |

- **Exceptions written down:** every ID in [`.trivyignore`](../../../.trivyignore) has a reason. A CVE fixed by Debian but not yet in the pinned base image gets an end date (`exp:`); after it the scan fails again. Vulnerabilities without a fix do not fail (`--ignore-unfixed`): the build cannot remove them.
- **Weekly run:** every Monday, rebuild `main` and scan again, no push, to catch vulnerabilities published after the merge.
- **trufflehog, no verification:** on a pull request only its own commits. `--no-verification`: candidates are not sent to their service. Full history scanned on the laptop: 0 findings; a test token committed then deleted was still found ([evidence 05](../evidence/security/05-secret-scan.txt#L16-L52)).
- **Signed tools:** [`scripts/verify-tool-signatures.sh`](../../../scripts/verify-tool-signatures.sh) checks Terraform, Helm, trufflehog, kubectl, AWS CLI for both runner platforms: publisher signature, then signed checksum or file vs `mise.lock`. PGP only from a pinned key fingerprint (public keys in [`scripts/keys/`](../../../scripts/keys/)); keyless cosign only from a pinned signer identity and issuer. Runs only when `mise.lock` changes: it downloads about 280 MB (kubectl binaries, AWS CLI installers; only checksum and signature files for the other three).

**Smaller runtime image:**

- **No pip:** venv created without pip, filled by the base image's pip; the runtime stage uninstalls the base image's pip. pip runs only at build time, and its vendored packages had their own CVEs.
- **UID and GID 10001,** above the range of regular host users.
- **No telemetry:** ONNX Runtime 1.32 connected to Microsoft's telemetry endpoint by default. Image sets `ORT_DISABLE_TELEMETRY=1`; with `HF_HUB_OFFLINE=1`, a 90 s capture showed only 2 ARP packets ([findings](../findings.md#security-pass)).
- **Python 3.14, current dependencies:** lock resolved with `--exclude-newer 2026-11-29`, over a week before commit, so a broken or malicious release had time to be noticed and pulled.

**Subresource Integrity for HTMX:** loaded from unpkg with an `integrity` hash; the browser refuses a changed file.

**VPC CNI gets its own role** via EKS Pod Identity, like the Load Balancer Controller; CNI policy removed from the node role. Only the CNI's service account can manage network interfaces.

**No Dependabot:** for pip it updates `.txt` requirement files and `pyproject.toml`, not the hash-locked `requirements.lock`; the only `.txt` here, `requirements.txt`, has no versions. The image scan covers what is shipped.

## Consequences

- **CI:** the first gated run failed on an OpenSSL CVE in the base image and CVEs inside pip; CVE listed with an end date, pip removed, run passed ([findings](../findings.md#security-pass)).
- **EKS (phase 6):** VPC CNI permissions via Pod Identity, no CNI policy on the node role, app as UID 10001 without pip ([evidence](../evidence/phase-6/04-security-in-cluster.txt#L2-L43)).
- **A failing check does not block a merge by itself:** no branch protection ([ADR 0006](0006-ci-pipeline.md)).
- **A new vulnerability fails the weekly run with no code change:** the signal to update the base image or lock. First scheduled run due 14 Dec 2026.
- **Exceptions expire:** on 2026-12-21 the image scan fails unless the base image digest is updated.
- **Signature pins need manual care:** a release can be signed by another maintainer or a new key; the pinned AWS CLI key ([`aws-cli.asc`](../../../scripts/keys/aws-cli.asc)) expires 1 Jul 2027. cosign 3.1.6 (pinned in [`mise.toml`](../../../mise.toml)) already marks the script's `--signature` and `--certificate` options deprecated ([evidence 06](../evidence/security/06-tool-signatures.txt#L59-L60)).
- **pip's files stay in the base image layer:** uninstalling removes it from the filesystem, not the layers; full removal needs a base image without pip.
- **Weekly run uses CI minutes** while private: one arm64 job a week.
- **GitHub secret scanning** becomes free once the repository is public.
