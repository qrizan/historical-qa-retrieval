"""
Indonesian Historical QA - Deployment (dense-only).

Algoritma retrieval identik dengan notebook 07:
- Prefix E5: query: / passage: (passage dipakai saat pre-compute embeddings)
- Mean pooling + L2 norm untuk cosine similarity
- Exact dot product (vektor ternormalisasi) = cosine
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

# Load artifacts
embeddings = np.load(os.path.join(ARTIFACT_DIR, "embeddings.npy"))
metadata = json.load(open(os.path.join(ARTIFACT_DIR, "metadata.json")))
config = json.load(open(os.path.join(ARTIFACT_DIR, "config.json")))

# top_k for display: 1 utama + 5 expandable
DISPLAY_TOP_K = 6

# normalize embeddings
embeddings = embeddings / np.linalg.norm(embeddings, axis=1, keepdims=True)

# load encoder and tokenizer (once at startup)
encoder_session = ort.InferenceSession(os.path.join(ARTIFACT_DIR, config["bi_encoder_onnx"]))
tokenizer = AutoTokenizer.from_pretrained(config["bi_encoder_model"])


def encode_query(text):
    text = "query: " + text

    tokens = tokenizer(
        text,
        padding="max_length",
        truncation=True,
        max_length=512,
        return_tensors="np"
    )

    outputs = encoder_session.run(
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


# Stopword Indonesia: kata umum yang tidak di-highlight agar tidak mengganggu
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
    scores = embeddings @ query_vec
    idx = np.argsort(scores)[::-1][:top_k]

    results = []
    for i in idx:
        aid = metadata[i]["article_id"]
        results.append({
            "score": float(scores[i]),
            "title": metadata[i]["title"],
            "text": metadata[i]["text"],
            "article_id": aid,
            "wiki_url": f"https://id.wikipedia.org/w/index.php?curid={aid}",
        })

    return results

@app.get("/", response_class=HTMLResponse)
def home(request: Request):
    return templates.TemplateResponse(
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
        return templates.TemplateResponse("results_partial.html", ctx)
    return templates.TemplateResponse("index.html", ctx)