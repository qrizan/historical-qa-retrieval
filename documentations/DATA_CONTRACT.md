# Struktur Data & Artifacts

Dokumen ini mendefinisikan format data dan artifacts untuk deployment.

## Artifacts (folder `artifacts/`)

| File | Deskripsi |
|------|-----------|
| `embeddings.npy` | Pre-computed embeddings corpus, shape (N, 384), L2-normalized |
| `metadata.json` | Array objek: `article_id`, `title`, `text` per paragraf |
| `config.json` | Konfigurasi: `bi_encoder_model`, `bi_encoder_onnx`, `embedding_dim`, dll. |
| `model.onnx` | Bi-encoder ONNX (input: input_ids, attention_mask) |
| `model.onnx.data` | External weights ONNX |
| `model.onnx_data` | Symlink ke `model.onnx.data` (untuk ONNX Runtime) |

## Config (`config.json`)

```json
{
  "bi_encoder_model": "LazarusNLP/all-indo-e5-small-v4",
  "bi_encoder_onnx": "model.onnx",
  "embedding_dim": 384,
  "top_k_retrieve": 50
}
```

## Metadata (`metadata.json`)

Setiap elemen array:
```json
{
  "article_id": 12345,
  "title": "Judul Artikel",
  "text": "Teks paragraf..."
}
```

## Sumber

Artifacts dihasilkan oleh [notebook 07](https://colab.research.google.com/drive/1F2JSKsgkSF1H9fFhLOK8l9KVKDMA6vjb) atau diunduh dari [qrizan/indonesian-historical-qa-artifacts](https://huggingface.co/qrizan/indonesian-historical-qa-artifacts).
