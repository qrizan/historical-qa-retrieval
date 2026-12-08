# Decision Log

Main design decisions of the Historical QA Retrieval app. Infrastructure decisions: [decision records](infra/adr/).

## Dense-only deployment

**Decision:** the deployed MVP runs only the dense retrieval stage, without a reranker.

**Reasons:**
- The reranker (BAAI/bge-reranker-v2-m3) is about 2 GB; it adds startup time and memory
- The project is for learning, not a production system
- The full pipeline (dense + rerank) remains available in Colab for evaluation

## ONNX inference

**Decision:** ONNX Runtime runs the bi-encoder in deployment.

**Reasons:**
- Lighter than PyTorch at runtime
- The model is exported to ONNX in notebook 07
- The tokenizer still comes from Hugging Face Transformers; it is downloaded at build time and included in the image, so the runtime does not contact Hugging Face

## E5 prefix

**Decision:** queries use the prefix `query:`, passages use `passage:` (when pre-computing embeddings).

**Reasons:**
- LazarusNLP/all-indo-e5-small-v4 follows the E5 format
- Same retrieval algorithm as notebook 07
