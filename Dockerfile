# Base image pinned by readable tag and by multi-arch index digest (immutable).
ARG PYTHON_IMAGE=python:3.14.10-slim-trixie@sha256:f57c4c23b985d95deea5bc5249e2f9c8a512b4cc9d5d3fd31900cbd2f5f0a604

# deps: Python packages from the hash-locked requirements, in a venv without pip
# (the base image's pip installs into it through --python)
FROM ${PYTHON_IMAGE} AS deps
ENV PIP_DISABLE_PIP_VERSION_CHECK=1
COPY requirements.lock /tmp/requirements.lock
RUN python -m venv --without-pip /opt/venv \
 && python -m pip --python /opt/venv/bin/python install --no-cache-dir --require-hashes -r /tmp/requirements.lock

# download: model artifacts and tokenizer (the only stage that needs the Hub)
FROM deps AS download
ENV PATH=/opt/venv/bin:$PATH \
    HF_HOME=/opt/hf
WORKDIR /build
COPY scripts/download_models.py .
RUN python download_models.py

# runtime: read-only app files, non-root user, no pip, no outbound calls
# (Hub offline, ONNX Runtime telemetry off)
FROM ${PYTHON_IMAGE}
ENV PATH=/opt/venv/bin:$PATH \
    HF_HOME=/opt/hf \
    HF_HUB_OFFLINE=1 \
    ORT_DISABLE_TELEMETRY=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1
# pip is not needed at runtime. Uninstalling it hides it from the final
# filesystem; its bytes stay in the base image layer.
# UID/GID above 10000, so they do not map to a real user on the host
RUN python -m pip uninstall --yes pip \
 && groupadd --gid 10001 app \
 && useradd --uid 10001 --gid app --no-create-home --home-dir /nonexistent \
      --shell /usr/sbin/nologin app
WORKDIR /app
COPY --from=deps /opt/venv /opt/venv
COPY --from=download /opt/hf /opt/hf
COPY --from=download /build/artifacts ./artifacts
COPY app/ ./app/
USER 10001:10001
EXPOSE 7860
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "7860"]
