# Data and Artifacts

Format of the data and artifacts used by the deployed app.

## Artifacts (`artifacts/` folder)

| File | Description |
|------|-------------|
| `embeddings.npy` | Pre-computed corpus embeddings, shape (N, 384), L2-normalized |
| `metadata.json` | Array of objects: `article_id`, `title`, `text` per paragraph |
| `config.json` | Settings: `bi_encoder_model`, `bi_encoder_onnx`, `embedding_dim`, etc. |
| `model.onnx` | ONNX bi-encoder (inputs: input_ids, attention_mask) |
| `model.onnx.data` | ONNX external weights |
| `model.onnx_data` | Symlink to `model.onnx.data` (for ONNX Runtime) |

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

Each array element:
```json
{
  "article_id": 12345,
  "title": "Article title",
  "text": "Paragraph text..."
}
```

## Source

Artifacts are produced by [notebook 07](https://colab.research.google.com/drive/1F2JSKsgkSF1H9fFhLOK8l9KVKDMA6vjb) or downloaded from [qrizan/indonesian-historical-qa-artifacts](https://huggingface.co/qrizan/indonesian-historical-qa-artifacts).
