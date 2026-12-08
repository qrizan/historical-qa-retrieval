# Incidents

Problems that changed what was built. Smaller issues: [findings](findings.md#issues-met-while-building).

## The app failed with HTTP 500 on its first build

**What happened:** before any infrastructure work, the image was built from the app as it was (commit `95b95cc`). Build passed, server started, but `GET /` returned HTTP 500: `TypeError: unhashable type: 'dict'` from `templates.TemplateResponse(...)`. Not recorded.

**Impact:** the app did not run as it was; dependencies had to be locked before the Dockerfile rework.

**Cause:**

- `requirements.txt` has no versions: every build installed the newest releases ([`requirements.txt`](../../requirements.txt)).
- The app called `TemplateResponse(name, context)`. Starlette removed that form in 1.0.0rc1 ("Remove deprecated `TemplateResponse(name, context)` signature", [release notes](https://starlette.dev/release-notes/)); 1.0.0 was released 22 Mar 2026, two weeks after the app's last commit (8 Mar 2026). Installed versions of the failing build not recorded; the error matches this removal.
- Other floating inputs: base image tag `python:3.11-slim`; model files from the Hugging Face default branch, no revision.

**Fix:**

- Dependencies hash-locked, `uv pip compile --exclude-newer` at the app's last commit (`2026-03-08T16:36:11Z`): Starlette 0.52.1, FastAPI 0.135.1; `GET /` returned 200 ([security/01 L17-L33](evidence/security/01-baseline-search.txt#L17-L33)).
- Base image pinned by digest ([`Dockerfile`](../../Dockerfile)); downloads pinned by Hugging Face revision ([`scripts/download_models.py`](../../scripts/download_models.py)).
- Every CI build smoke-tests `/health`, `/` and `/search` without network ([ADR 0006](adr/0006-ci-pipeline.md)).
- Later, the security pass: Python 3.14, Starlette 1.10.0, call changed to `TemplateResponse(request, name, ...)`; same search results ([security/02 L23-L44](evidence/security/02-upgrade-search.txt#L23-L44)).

**Lesson:**

- A successful build is not a working app. A request to a page that renders a template caught what the build did not.
- Unchanged code still broke because its inputs were not pinned. Packages, base image and downloaded files all need fixed versions.

## A network change cut access to the cluster

**What happened:** 7 Dec 2026, rebuild from zero. After `make platform` the laptop moved to a different network. `make addons`, `make app-eks`, `make verify` failed: `kubectl` timed out reaching the cluster API. `terraform plan` still showed no changes. Failed output not in the evidence. The operator's IP had also changed between the phase 6 and phase 7 clones ([phase-7/02 L77-L83](evidence/phase-7/02-fresh-clone.txt#L77-L83)).

**Impact:** three steps failed; the cluster was billed per hour while the cause was found and fixed.

**Cause:** the public API endpoint accepts only the operator's IP as a `/32` ([ADR 0009](adr/0009-eks-platform-layer.md)), so `kubectl` and Helm work only from that network. Terraform talks to the AWS APIs, not the cluster endpoint, so `terraform plan` still worked.

**Fix**, in code, not the console ([phase-7/05](evidence/phase-7/05-endpoint-ip-change.txt)):

1. New IP not in `terraform.tfvars` ([L2-L3](evidence/phase-7/05-endpoint-ip-change.txt#L2-L3)); written to the file without printing it ([L5-L8](evidence/phase-7/05-endpoint-ip-change.txt#L5-L8)); format check passed ([L10-L11](evidence/phase-7/05-endpoint-ip-change.txt#L10-L11)).
2. `make platform`: only `public_access_cidrs` changed, in place: 0 to add, 1 to change, 0 to destroy ([L232-L242](evidence/phase-7/05-endpoint-ip-change.txt#L232-L242)). Cluster update 1m30s ([L258](evidence/phase-7/05-endpoint-ip-change.txt#L258)), whole run 2m35s ([L288](evidence/phase-7/05-endpoint-ip-change.txt#L288)).
3. `make addons`, `make app-eks`, `make verify` passed ([phase-7/06 L76-L78](evidence/phase-7/06-addons.txt#L76-L78), [07 L21-L26](evidence/phase-7/07-app-eks.txt#L21-L26), [08 L29-L32](evidence/phase-7/08-verify.txt#L29-L32)).

**Lesson:**

- `kubectl` timing out while `terraform plan` works means no access to the cluster endpoint, not a broken cluster. First check: current IP vs the allow list.
- A single-IP allow list keeps the API closed to everyone else, but ties every `kubectl` and Helm step to one network for the whole session.
