from huggingface_hub import snapshot_download
import shutil
import os

REPO = "qrizan/indonesian-historical-qa-artifacts"
TOKEN = os.environ.get("HF_TOKEN")

path = snapshot_download(
    repo_id=REPO,
    token=TOKEN if TOKEN else None
)

os.makedirs("artifacts", exist_ok=True)

files = [
    "model.onnx",
    "model.onnx.data",
    "embeddings.npy",
    "metadata.json",
    "config.json",
]

for f in files:
    src = os.path.join(path, f)
    dst = os.path.join("artifacts", f)
    shutil.copy(src, dst)
    print(f"Copied {f}", flush=True)

# ONNX Runtime expects model.onnx_data, repo has model.onnx.data
if os.path.exists("artifacts/model.onnx.data") and not os.path.exists("artifacts/model.onnx_data"):
    os.symlink("model.onnx.data", "artifacts/model.onnx_data")