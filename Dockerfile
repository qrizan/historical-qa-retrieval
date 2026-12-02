# Base image pinned by readable tag and by multi-arch index digest (immutable).
ARG PYTHON_IMAGE=python:3.11.18-slim-trixie@sha256:7032841967d07aa3353905945dc186901c89b6b319c61425f4439f677a4a8a34

# deps: Python packages from the hash-locked requirements
FROM ${PYTHON_IMAGE} AS deps
ENV PIP_DISABLE_PIP_VERSION_CHECK=1
COPY requirements.lock /tmp/requirements.lock
RUN python -m venv /opt/venv \
 && /opt/venv/bin/pip install --no-cache-dir --require-hashes -r /tmp/requirements.lock

# download: model artifacts and tokenizer (the only stage that needs the Hub)
FROM deps AS download
ENV PATH=/opt/venv/bin:$PATH \
    HF_HOME=/opt/hf
WORKDIR /build
COPY scripts/download_models.py .
RUN python download_models.py

# runtime: read-only app files, non-root user, no Hub access
FROM ${PYTHON_IMAGE}
ENV PATH=/opt/venv/bin:$PATH \
    HF_HOME=/opt/hf \
    HF_HUB_OFFLINE=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1
RUN groupadd --gid 1000 app \
 && useradd --uid 1000 --gid app --no-create-home --home-dir /nonexistent \
      --shell /usr/sbin/nologin app
WORKDIR /app
COPY --from=deps /opt/venv /opt/venv
COPY --from=download /opt/hf /opt/hf
COPY --from=download /build/artifacts ./artifacts
COPY app/ ./app/
USER 1000:1000
EXPOSE 7860
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "7860"]