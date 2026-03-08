FROM python:3.11-slim

WORKDIR /app

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY scripts/download_models.py .
# HF Spaces: secret from Settings. Local: docker build --secret id=HF_TOKEN,env=HF_TOKEN .
RUN --mount=type=secret,id=HF_TOKEN,mode=0444,required=true \
    HF_TOKEN=$(cat /run/secrets/HF_TOKEN) python download_models.py

# Pre-download tokenizer agar tidak download saat runtime (cepat startup)
RUN python -c "from transformers import AutoTokenizer; AutoTokenizer.from_pretrained('LazarusNLP/all-indo-e5-small-v4')"

COPY app/ app/

CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "7860"]