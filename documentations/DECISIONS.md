# Log Keputusan

Dokumen ini mencatat keputusan desain utama dalam proyek Historical QA Retrieval.

## Dense-only Deployment

**Keputusan:** Deployment MVP hanya menjalankan tahap dense retrieval, tanpa reranker.

**Alasan:**
- Reranker (BAAI/bge-reranker-v2-m3) berukuran ~2 GB; menambah beban startup dan memori
- Proyek fokus pada pembelajaran, bukan sistem produksi
- Pipeline lengkap (dense + rerank) tetap tersedia di Colab untuk evaluasi

## ONNX Inference

**Keputusan:** Menggunakan ONNX Runtime untuk inference bi-encoder di deployment.

**Alasan:**
- Ringan dibanding PyTorch di runtime
- Model diekspor dari notebook 07 ke format ONNX
- Tokenizer tetap dari Hugging Face Transformers; diunduh saat build dan ikut di dalam image, sehingga runtime tidak menghubungi Hugging Face

## Prefix E5

**Keputusan:** Query memakai prefix `query:`, passage memakai `passage:` (saat pre-compute embeddings).

**Alasan:**
- Model LazarusNLP/all-indo-e5-small-v4 mengikuti format E5
- Algoritma retrieval identik dengan notebook 07
