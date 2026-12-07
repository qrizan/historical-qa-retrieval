"""
Indonesian Historical QA - Deployment (dense-only).

Same retrieval algorithm as notebook 07:
- E5 prefixes: query: / passage: (passage: is used when pre-computing embeddings)
- Mean pooling + L2 norm for cosine similarity
- Exact dot product (normalized vectors) = cosine

Lazy loading: artifacts are loaded on the first /search request so that HF Spaces
can answer the health check quickly.
"""
from fastapi import FastAPI, Query, Request
from fastapi.templating import Jinja2Templates
from fastapi.responses import HTMLResponse
import numpy as np
import json
import re
import html
import onnxruntime as ort
from transformers import AutoTokenizer

import os

app = FastAPI()

# Configuration
ARTIFACT_DIR = os.environ.get("ARTIFACT_DIR", "artifacts")
templates = Jinja2Templates(directory="app/templates")

# top_k for display: 1 main result + 5 expandable
DISPLAY_TOP_K = 6

# Lazy-loaded artifacts (None until first /search request)
_embeddings = None
_metadata = None
_config = None
_encoder_session = None
_tokenizer = None


def _ensure_loaded():
    """Load artifacts on first access. Enables fast startup for HF health check."""
    global _embeddings, _metadata, _config, _encoder_session, _tokenizer
    if _embeddings is not None:
        return
    config = json.load(open(os.path.join(ARTIFACT_DIR, "config.json")))
    embeddings_raw = np.load(os.path.join(ARTIFACT_DIR, "embeddings.npy"))
    _embeddings = embeddings_raw / np.linalg.norm(embeddings_raw, axis=1, keepdims=True)
    _metadata = json.load(open(os.path.join(ARTIFACT_DIR, "metadata.json")))
    _config = config
    _encoder_session = ort.InferenceSession(
        os.path.join(ARTIFACT_DIR, config["bi_encoder_onnx"])
    )
    _tokenizer = AutoTokenizer.from_pretrained(config["bi_encoder_model"])


def encode_query(text):
    _ensure_loaded()
    text = "query: " + text

    tokens = _tokenizer(
        text,
        padding="max_length",
        truncation=True,
        max_length=512,
        return_tensors="np"
    )

    outputs = _encoder_session.run(
        None,
        {
            "input_ids": tokens["input_ids"],
            "attention_mask": tokens["attention_mask"]
        }
    )

    last_hidden = outputs[0]                 # (1, seq_len, 384)
    attention = tokens["attention_mask"]     # (1, seq_len)

    masked = last_hidden * attention[:, :, None]
    emb = masked.sum(axis=1) / attention.sum(axis=1)[:, None]

    emb = emb[0]
    emb = emb / np.linalg.norm(emb)

    return emb


# Indonesian stopwords: common words that are not highlighted, to avoid noise
STOPWORDS = frozenset([
    "yang", "itu", "ada", "dari", "dalam", "dengan", "untuk", "dapat",
    "apa", "siapa", "kapan", "bagaimana", "adalah", "atau", "tapi",
    "juga", "serta", "oleh", "pada", "akan", "sudah", "telah",
    "ini", "itu", "dia", "mereka", "kita", "kamu", "saya",
    "dan", "ke", "di", "sebagai", "dengan", "antara", "dari",
])

def highlight_query(text: str, query: str) -> str:
    """Wrap query words in <mark> tags. Ignores words <= 2 chars and stopwords. Strips punctuation."""
    if not query or not text:
        return html.escape(text) if text else ""
    escaped = html.escape(text)
    raw_words = re.split(r"\s+", query.strip())
    words = [
        re.sub(r"\W+", "", w) for w in raw_words
        if len(re.sub(r"\W+", "", w)) > 2 and re.sub(r"\W+", "", w).lower() not in STOPWORDS
    ]
    for w in words:
        if not w:
            continue
        pattern = re.escape(w)
        escaped = re.sub(f"({pattern})", r"<mark>\1</mark>", escaped, flags=re.I)
    return escaped


def cosine_search(query_vec, top_k=6):
    _ensure_loaded()
    scores = _embeddings @ query_vec
    idx = np.argsort(scores)[::-1][:top_k]

    results = []
    for i in idx:
        aid = _metadata[i]["article_id"]
        results.append({
            "score": float(scores[i]),
            "title": _metadata[i]["title"],
            "text": _metadata[i]["text"],
            "article_id": aid,
            "wiki_url": f"https://id.wikipedia.org/w/index.php?curid={aid}",
        })

    return results


@app.get("/health")
def health():
    """Health check endpoint - responds immediately without loading artifacts."""
    return {"status": "ok"}


@app.get("/", response_class=HTMLResponse)
def home(request: Request):
    return templates.TemplateResponse(
        request,
        "index.html",
        {"request": request, "query": None, "results": None}
    )


@app.get("/search", response_class=HTMLResponse)
def search(request: Request, q: str = Query("")):
    ctx = {"request": request, "query": q or "", "results": None}

    if q and q.strip():
        query_vec = encode_query(q.strip())
        results = cosine_search(query_vec, DISPLAY_TOP_K)
        for r in results:
            r["highlighted_text"] = highlight_query(r["text"], q)
        ctx["results"] = results

    is_htmx = request.headers.get("HX-Request") == "true"
    if is_htmx:
        return templates.TemplateResponse(request, "results_partial.html", ctx)
    return templates.TemplateResponse(request, "index.html", ctx)
