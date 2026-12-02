"""Download build-time model files from the Hugging Face Hub.

Runs once during the image build. Both repos are public, so no token is used.
At runtime the app reads these files from disk with HF_HUB_OFFLINE=1.
"""
import json
import os
import shutil

from huggingface_hub import constants, snapshot_download
from transformers import AutoTokenizer

ARTIFACTS_REPO = "qrizan/indonesian-historical-qa-artifacts"
ARTIFACTS_REVISION = "b8b999f1bcb1be10da4fc39cf756e06f61f7e071"
ARTIFACT_FILES = [
    "model.onnx",
    "model.onnx.data",
    "embeddings.npy",
    "metadata.json",
    "config.json",
]

# Expected commit of the tokenizer named in config.json ("bi_encoder_model")
TOKENIZER_REVISION = "ac1d8e6328f8167079ea3b2ba078583f77a2e40a"

ARTIFACT_DIR = os.environ.get("ARTIFACT_DIR", "artifacts")


def download_artifacts():
    snapshot_download(
        repo_id=ARTIFACTS_REPO,
        revision=ARTIFACTS_REVISION,
        allow_patterns=ARTIFACT_FILES,
        local_dir=ARTIFACT_DIR,
    )
    # Download metadata only, not needed in the image
    shutil.rmtree(os.path.join(ARTIFACT_DIR, ".cache"), ignore_errors=True)

    # ONNX Runtime expects model.onnx_data, repo has model.onnx.data
    link = os.path.join(ARTIFACT_DIR, "model.onnx_data")
    if not os.path.lexists(link):
        os.symlink("model.onnx.data", link)
    print(f"Artifacts {ARTIFACTS_REPO} at {ARTIFACTS_REVISION}", flush=True)


def download_tokenizer():
    with open(os.path.join(ARTIFACT_DIR, "config.json")) as f:
        name = json.load(f)["bi_encoder_model"]

    # The app loads the tokenizer by name (branch "main"), so offline mode
    # needs refs/main in the cache. Download via main, then check the commit.
    AutoTokenizer.from_pretrained(name)

    ref = os.path.join(
        constants.HF_HUB_CACHE,
        "models--" + name.replace("/", "--"),
        "refs",
        "main",
    )
    with open(ref) as f:
        commit = f.read().strip()
    if commit != TOKENIZER_REVISION:
        raise SystemExit(f"{name}: main is at {commit}, expected {TOKENIZER_REVISION}")
    print(f"Tokenizer {name} at {commit}", flush=True)


if __name__ == "__main__":
    download_artifacts()
    download_tokenizer()