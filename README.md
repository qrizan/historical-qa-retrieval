# Historical QA Retrieval

Semantic search over Indonesian Wikipedia history articles. A question returns the most relevant paragraphs (no answer extraction). Fine-tuned bi-encoder, pre-computed embeddings, ONNX Runtime, FastAPI.

Around the app: a Docker image, a Helm chart, GitHub Actions CI, and EKS on AWS built with Terraform.

> **Learning project.** The AWS setup follows production practice, but it is a demo: the cluster was created for each work session and destroyed afterwards. Nothing is running and there is no public URL. What ran is recorded in [findings](documentations/infra/findings.md) and [evidence](documentations/infra/evidence/).

![Search demo](screenshots/demo.png)

## App vs infrastructure

The app existed first (model trained in Colab, deployed to a Hugging Face Space). The infrastructure treats it as a black box: retrieval code, model, corpus and model files are unchanged.

**First build failed.** The unchanged app built, but `GET /` returned 500: dependencies were unpinned, and the error matches a call form removed in Starlette 1.0 ([incident](documentations/infra/incidents.md)). Fixed in the build: dependencies hash-locked at the versions available on the app's last commit; base image pinned by digest; model files and tokenizer pinned by revision.

**App code changes.** Four, none in the search logic:

- comments translated to English
- license footer on the page
- `TemplateResponse(request, ...)`, required by Starlette 1.x
- HTMX loaded with an SRI hash

Search results stayed identical through the Python 3.14 upgrade and the image without pip ([before](documentations/infra/evidence/security/01-baseline-search.txt#L20-L30), [after](documentations/infra/evidence/security/02-upgrade-search.txt#L26-L36), [no-pip image](documentations/infra/evidence/security/09-image-without-pip.txt#L45-L46)).

**Handled in the infrastructure instead of the app:**

- The model loads on the first search; requests during loading can fail with 500. A startup probe runs a real search before the pod gets traffic ([ADR 0003](documentations/infra/adr/0003-startup-probe-loads-the-model.md)). Plain `docker run` still has this race.
- CPU and memory limits come from load tests; max pods from node capacity ([ADR 0004](documentations/infra/adr/0004-resources-and-autoscaling.md)).
- ONNX Runtime telemetry is on by default; the image sets `ORT_DISABLE_TELEMETRY=1` ([packet capture](documentations/infra/evidence/security/03-runtime-egress.txt#L39-L116)).
- No state besides the loaded model, so pods scale freely.

## The app

- Bi-encoder fine-tuned from [LazarusNLP/all-indo-e5-small-v4](https://huggingface.co/LazarusNLP/all-indo-e5-small-v4), E5 prefixes `query:` / `passage:`, exact cosine search.
- No reranker at runtime (BAAI/bge-reranker-v2-m3, about 2 GB, evaluation only; [DECISIONS.md](documentations/DECISIONS.md)).
- UI: Jinja2 + HTMX. Top paragraph plus 5 more, each with a score, highlighted query words and a Wikipedia link.
- Model files and tokenizer are baked into the image at build time. Runtime needs no secrets and no Hugging Face access.

| Endpoint | Returns |
|---|---|
| `GET /` | Search page |
| `GET /health` | `{"status": "ok"}`, without loading the model |
| `GET /search?q=...` | HTML; results only when `HX-Request: true` |

`ARTIFACT_DIR` sets the model file folder (default `artifacts`). Data format: [DATA_CONTRACT.md](documentations/DATA_CONTRACT.md).

## Run with Docker

```bash
docker build -t historical-qa-retrieval .
docker run -p 7860:7860 historical-qa-retrieval
```

Open `http://localhost:7860`. The build needs network access to Hugging Face.

## Infrastructure

| Part | What |
|---|---|
| Image | Multi-stage, pinned base image and dependencies, non-root, no pip, telemetry off |
| Kubernetes | Helm chart: startup probe, HPA 2–4 pods, PodDisruptionBudget, restricted Pod Security. Tested on kind, then EKS |
| AWS | Terraform, two layers. Bootstrap (state bucket, ECR, GitHub OIDC role): kept. Platform (VPC, EKS on 2 Graviton Spot nodes, ALB via Gateway API): created and destroyed per session |
| CI | Pull requests: lint, kind checks, arm64 build, image and secret scans, no AWS access. `main`: push to ECR with OIDC |

- [Infrastructure overview](documentations/infra/README.md): diagrams, files, commands
- [Findings](documentations/infra/findings.md): measurements, with links to recorded output
- [Incidents](documentations/infra/incidents.md)
- [Decision records](documentations/infra/adr/), [evidence](documentations/infra/evidence/)

## Repository layout

Important files only. Full list per area: [infrastructure overview](documentations/infra/README.md#files).

**App**

```
app/
├── main.py                    FastAPI: lazy model loading, ONNX query encoding, cosine search
└── templates/
    ├── index.html             search page (HTMX with an SRI hash, license footer)
    └── results_partial.html   results fragment for HTMX requests
scripts/download_models.py     build time: model files and tokenizer at pinned revisions
requirements.txt               direct dependencies, unpinned
requirements.lock              hash-locked, installed by the image
Dockerfile                     multi-stage: dependencies, model download, runtime (non-root, no pip)
documentations/
├── DECISIONS.md               app design decisions
└── DATA_CONTRACT.md           data and model file format
DATA_LICENSE.md                license of the Wikipedia-derived data
```

**Infrastructure**

```
.github/workflows/ci.yml       CI workflow
infra/terraform/
├── bootstrap/                 bootstrap layer (kept)
└── platform/                  platform layer (per session)
deploy/
├── helm/historical-qa-retrieval/   app chart
├── namespace.yaml             namespace with Pod Security restricted
├── kind/                      local cluster config and values
└── eks/                       app and controller values, GatewayClass
scripts/
├── destroy.sh                 safe teardown order (app and ALB first, then terraform destroy)
└── verify-tool-signatures.sh  publisher signatures vs mise.lock
Makefile, versions.mk          lifecycle targets (bootstrap … destroy); CRD and chart versions
mise.toml, mise.lock           pinned tool versions
.trivyignore                   accepted scanner findings, with reasons
documentations/infra/          overview, findings, incidents, decision records, evidence
```

## Model lifecycle

Trained and evaluated in Google Colab. Notebook 07 exports the files the app loads, published at [qrizan/indonesian-historical-qa-artifacts](https://huggingface.co/qrizan/indonesian-historical-qa-artifacts).

| # | Notebook | Purpose |
|---|---|---|
| 00 | [Environment & Reconnaissance](https://colab.research.google.com/drive/1g74ieQoI9Lh3NWfWdvH2SMljMCHCmMUL) | Environment, corpus and model checks |
| 01 | [Data Acquisition](https://colab.research.google.com/drive/1EVc2F4L0dmhw5X7WSxfc0mcLNrDGEO7y) | Crawl Wikipedia, build corpus |
| 02 | [QA Generation & Data Split](https://colab.research.google.com/drive/1tGFbw4CQBvw8vvRopNqBZiyQBp9lPr35) | QA pairs, split by article |
| 03 | [Baseline Dense Retrieval](https://colab.research.google.com/drive/15P9lUDPtmhn8X9JmkEWZrrwzgsiQ0t8g) | Baseline and evaluation |
| 04 | [Static Hard Negative Mining](https://colab.research.google.com/drive/18JUli5PzaXShnhyB7AXhsw1agpi9F2WU) | Hard negatives |
| 05 | [Bi-Encoder Fine-Tuning (MNRL)](https://colab.research.google.com/drive/1XH9R-0zNgyiNpyKfBiiEparKWmC5OTlN) | Contrastive fine-tuning |
| 06 | [Post Fine-Tuning Evaluation](https://colab.research.google.com/drive/1gTtdpnPt3Eg7-n3qb01Ce7mssUbGvbmf) | Baseline vs fine-tuned |
| 07 | [Export Artifacts for Deployment](https://colab.research.google.com/drive/1F2JSKsgkSF1H9fFhLOK8l9KVKDMA6vjb) | ONNX export |

## Limitations

- No reranker: quality somewhat below the Colab evaluation.
- Fixed corpus (Wikipedia snapshot).
- Exact cosine search, O(N) per query.
- Returns paragraphs; does not check facts.
- Title-based QA templates can add lexical bias, so retrieval metrics are likely optimistic.

## License

Wikipedia text (`metadata.json`) and derived embeddings (`embeddings.npy`): CC BY-SA 4.0. No license is claimed for the model weights (fine-tuned from LazarusNLP/all-indo-e5-small-v4). The code is not under CC BY-SA and has no open source license yet. Details: [DATA_LICENSE.md](DATA_LICENSE.md).
