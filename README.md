# Historical QA Retrieval

Sistem **retrieval QA** berbasis **dense retrieval** untuk domain Sejarah Indonesia (Wikipedia Bahasa Indonesia). Output utama adalah **paragraf paling relevan** (bukan ekstraksi jawaban). Menggunakan bi-encoder Indo-specific dengan embedding pre-computed dan inference ONNX.

![Demo pencarian QA Sejarah Indonesia](screenshots/demo.png)

> **Catatan:** Proyek ini fokus pada pembelajaran: dense retrieval, hard negative mining, dan contrastive fine-tuning. **Bukan** sistem produksi. Deployment berjalan **dense-only** (tanpa reranker). Lihat [DECISIONS.md](documentations/DECISIONS.md).


---

## Problem Statement

Dalam konteks QA berbasis dokumen untuk domain sejarah Indonesia, pengguna perlu menemukan **paragraf relevan** dari corpus Wikipedia berdasarkan pertanyaan. Dense retrieval berbasis bi-encoder menangkap kesamaan semantik antara query dan dokumen. Pipeline two-stage (retrieve → rerank) dirancang di Colab; deployment MVP hanya menjalankan tahap dense retrieval untuk efisiensi.


---

## Features

- **Dense retrieval:** Bi-encoder Indo-specific (E5) dengan cosine similarity exact search
- **Bahasa Indonesia:** Model LazarusNLP/all-indo-e5-small-v4 dengan prefix `query:` / `passage:`
- **ONNX inference:** Deployment ringan via onnxruntime, tanpa PyTorch di runtime
- **Web UI:** Pencarian dengan HTMX, highlight kata kunci, link ke Wikipedia
- **Corpus tetap:** Pre-compute embeddings di Colab; deployment hanya load `.npy`
- **Lazy loading:** Artifacts di-load saat request pertama ke `/search`; startup cepat untuk HF Spaces

---

## Limitations

- **Dense-only deployment:** Reranker tidak dimuat di runtime (ukuran model ~2 GB); kualitas sedikit turun dibanding evaluasi Colab
- **Corpus fixed:** Tidak ada upload dokumen baru; corpus dari Wikipedia snapshot
- **Skala kecil:** Dirancang untuk proof-of-concept; exact cosine search O(N) per query
- **Tidak ada fact-checking:** Hanya mengembalikan paragraf relevan; tidak menilai benar/salah
- **Template QA berbasis judul:** Berpotensi lexical bias; metrik retrieval cenderung optimistik

---

## Models Lifecycle

1. **Eksperimen (Colab):** Notebook 00–07: environment setup, data acquisition, QA generation, baseline, hard negative mining, fine-tuning, post-evaluasi, export artifacts
2. **Parameter final:** Disimpan di `artifacts/config.json` (bi_encoder_model, embedding_dim, top_k_retrieve, dll.). Config dihasilkan oleh notebook 07.
3. **Deployment:** Aplikasi memuat artifacts (embeddings, metadata, config, model ONNX); algoritma retrieval identik dengan notebook 07 (prefix E5, mean pooling, L2 norm, cosine via dot product). Artifacts diunduh dari Hugging Face saat build Docker. Tokenizer di-pre-download saat build; runtime tidak perlu unduh.

---

## Persiapan

- **Tahap 1 (Colab):** Google Colab, GPU opsional. Lihat [notebook 00](https://colab.research.google.com/drive/1g74ieQoI9Lh3NWfWdvH2SMljMCHCmMUL) untuk setup; dependencies Colab ada di dalam notebook. Model: `LazarusNLP/all-indo-e5-small-v4` (bi-encoder), `BAAI/bge-reranker-v2-m3` (reranker, evaluasi saja).
- **Tahap 2 (Deployment):** Python 3.9+ (Docker: 3.11), `.env` dengan `HF_TOKEN`, artifacts dari [notebook 07](https://colab.research.google.com/drive/1F2JSKsgkSF1H9fFhLOK8l9KVKDMA6vjb) atau [Hugging Face](https://huggingface.co/qrizan/indonesian-historical-qa-artifacts). Mode dense-only: deployment tidak memuat reranker.

Lihat [.env.example](.env.example) untuk variabel lingkungan.

---

## Quick Start

### Manual Setup

```bash
# Clone dan masuk ke direktori projek (ganti USERNAME dengan username GitHub)
git clone https://github.com/USERNAME/historical-qa-retrieval.git
cd historical-qa-retrieval

# Buat virtual environment
python -m venv venv
source venv/bin/activate  # Linux/macOS
# atau: venv\Scripts\activate  # Windows

# Install dependencies
pip install -r requirements.txt

# Siapkan artifacts (embeddings.npy, metadata.json, config.json, model.onnx, model.onnx.data)
# Salin dari output notebook 07 (Colab) atau download dari Hugging Face
# Catatan: model.onnx_data (symlink ke model.onnx.data) dibuat otomatis oleh download_models.py untuk ONNX Runtime

# Alternatif: download artifacts dari Hugging Face
# Untuk repo private: cp .env.example .env lalu isi HF_TOKEN
python scripts/download_models.py

# Jalankan server (port 7860 default)
uvicorn app.main:app --reload --host 0.0.0.0 --port 7860
```

Buka `http://localhost:7860` di browser.

### Docker

```bash
# 1. Siapkan .env (HF_TOKEN wajib untuk repo private)
cp .env.example .env
# Edit .env, isi HF_TOKEN

# 2. Build image (--secret untuk repo private)
source .env && docker build -t historical-qa-retrieval --secret id=HF_TOKEN,env=HF_TOKEN .

# 3. Jalankan
docker run -p 7860:7860 historical-qa-retrieval
```

Buka `http://localhost:7860`. Artifacts diunduh dari Hugging Face saat build.

---

## Usage

### Web UI

- **Search:** Masukkan pertanyaan di kolom pencarian, hasil menampilkan paragraf paling relevan dengan skor cosine similarity
- **Suggested links:** Klik contoh pertanyaan untuk mencoba query siap pakai
- **Highlight:** Kata kunci query di-highlight pada teks hasil
- **Wikipedia link:** Setiap hasil memiliki link ke artikel sumber

### API

| Endpoint | Method | Keterangan |
|----------|--------|------------|
| `/` | GET | Halaman utama |
| `/health` | GET | Health check (merespons tanpa load artifacts) |
| `/search` | GET | Pencarian dengan query `?q=...`; mengembalikan HTML |

**Contoh search (local):**
```bash
curl "http://localhost:7860/search?q=Apa%20itu%20Perjanjian%20Renville%3F"
```
*Catatan: `/search` mengembalikan HTML (bukan JSON). Untuk integrasi programatik, parse HTML atau gunakan Web UI.*

---

## Project Structure

```
├── app/                    # Aplikasi FastAPI (deployment)
│   ├── main.py             # FastAPI, lazy loading, encode query ONNX, cosine search
│   └── templates/          # Jinja2 + HTMX (index.html, results_partial.html)
├── scripts/
│   └── download_models.py  # Download artifacts dari Hugging Face
├── artifacts/              # Bundle deployment (dari notebook 07 atau Hugging Face)
│   ├── embeddings.npy
│   ├── metadata.json
│   ├── config.json
│   ├── model.onnx
│   ├── model.onnx.data     # external weights (ONNX)
│   └── model.onnx_data     # symlink ke model.onnx.data, dibuat otomatis oleh download_models.py
├── data/                   # (output Colab, tidak dikomit) corpus, qa_dataset, splits
├── embeddings/             # (output Colab, tidak dikomit) baseline & finetuned embeddings
├── models/                 # (output Colab, tidak dikomit) bi-encoder finetuned
├── results/                # (output Colab, tidak dikomit) metrik evaluasi
├── Dockerfile
├── requirements.txt
└── .env.example
```

---

## Technologies

- [FastAPI](https://fastapi.tiangolo.com/) - Web framework
- [HTMX](https://htmx.org/) - Dynamic HTML tanpa JavaScript berat
- [Jinja2](https://jinja.palletsprojects.com/) - Template engine
- [ONNX Runtime](https://onnxruntime.ai/) - Inference model ONNX
- [Hugging Face Transformers](https://huggingface.co/docs/transformers) - Tokenizer
- [sentence-transformers](https://www.sbert.net/) - Training & baseline (Colab)
- [Docker](https://www.docker.com/) - Containerization

**Model:**
- [LazarusNLP/all-indo-e5-small-v4](https://huggingface.co/LazarusNLP/all-indo-e5-small-v4) - Bi-encoder untuk semantic search (format E5: prefix `query:` / `passage:`)

---

## Environment Variables

| Variable | Keterangan |
|----------|------------|
| `HF_TOKEN` | Hugging Face token untuk download model/artifacts dari repo private |
| `ARTIFACT_DIR` | Path folder artifacts. Default: `artifacts` |

Lihat [.env.example](.env.example) untuk template.

---

## Resources

### Dokumentasi (folder `documentations/`)

| Dokumen | Isi |
|---------|-----|
| [DATA_CONTRACT.md](documentations/DATA_CONTRACT.md) | Struktur data, artifacts, format config |
| [DECISIONS.md](documentations/DECISIONS.md) | Log keputusan (dense-only, ONNX, dll.) |

### Notebooks (Google Colab)

| # | Notebook | Tujuan |
|---|----------|--------|
| 00 | [Environment & Reconnaissance](https://colab.research.google.com/drive/1g74ieQoI9Lh3NWfWdvH2SMljMCHCmMUL) | Setup env, verifikasi corpus & model |
| 01 | [Data Acquisition](https://colab.research.google.com/drive/1EVc2F4L0dmhw5X7WSxfc0mcLNrDGEO7y) | Crawl Wikipedia, build corpus |
| 02 | [QA Generation & Data Split](https://colab.research.google.com/drive/1tGFbw4CQBvw8vvRopNqBZiyQBp9lPr35) | Generate QA, split article-level |
| 03 | [Baseline Dense Retrieval](https://colab.research.google.com/drive/15P9lUDPtmhn8X9JmkEWZrrwzgsiQ0t8g) | Dense retrieval, evaluasi |
| 04 | [Static Hard Negative Mining](https://colab.research.google.com/drive/18JUli5PzaXShnhyB7AXhsw1agpi9F2WU) | Static mining untuk fine-tuning |
| 05 | [Bi-Encoder Fine-Tuning (MNRL)](https://colab.research.google.com/drive/1XH9R-0zNgyiNpyKfBiiEparKWmC5OTlN) | MNRL, contrastive learning |
| 06 | [Post Fine-Tuning Evaluation](https://colab.research.google.com/drive/1gTtdpnPt3Eg7-n3qb01Ce7mssUbGvbmf) | Evaluasi, perbandingan baseline vs finetuned |
| 07 | [Export Artifacts for Deployment](https://colab.research.google.com/drive/1F2JSKsgkSF1H9fFhLOK8l9KVKDMA6vjb) | Bundle untuk deployment (ONNX) |

---

## Notes

⚠️ **Aplikasi ini adalah DEMO** untuk pembelajaran dense retrieval, fine-tuning dan reranking. Hasil pencarian tidak dijamin akurat.

- **Artifacts:** Aplikasi membutuhkan `artifacts/` berisi `embeddings.npy`, `metadata.json`, `config.json`, `model.onnx`, `model.onnx.data`. Generate dari [notebook 07](https://colab.research.google.com/drive/1F2JSKsgkSF1H9fFhLOK8l9KVKDMA6vjb) atau download dari [qrizan/indonesian-historical-qa-artifacts](https://huggingface.co/qrizan/indonesian-historical-qa-artifacts). File `model.onnx_data` (symlink ke `model.onnx.data`) dibuat otomatis oleh `download_models.py` untuk ONNX Runtime, tidak perlu disiapkan manual.
- **Dense-only:** Reranker tidak dimuat di deployment (lihat [DECISIONS.md](documentations/DECISIONS.md)); pipeline lengkap (dense + rerank) di Colab untuk evaluasi.

