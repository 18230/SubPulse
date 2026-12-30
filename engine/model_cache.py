"""SubPulse cache management. Only the download subprocess needs Hub network access."""
from pathlib import Path
import json
import os
import subprocess
import sys

# Keep every Hub payload, temporary file and reference inside the per-user store.
STORE = Path.home() / "Library/Application Support/SubPulse/Models"
os.environ.update(HF_HOME=str(STORE), HF_HUB_CACHE=str(STORE / "hub"),
                  HF_XET_CACHE=str(STORE / "xet"), HF_HUB_DISABLE_TELEMETRY="1",
                  HF_HUB_DISABLE_XET="1", HF_HUB_DISABLE_IMPLICIT_TOKEN="1", HF_HUB_DOWNLOAD_TIMEOUT="60")
from huggingface_hub import scan_cache_dir, snapshot_download
from huggingface_hub.constants import HF_HUB_CACHE

MODELS = tuple(f"mlx-community/Qwen3-ASR-{size}-{bits}bit"
               for size in ("0.6B", "1.7B") for bits in (4, 8)) + (
    "mlx-community/Hy-MT2-1.8B-4bit", "mlx-community/Hy-MT2-1.8B-8bit",
    "mlx-community/HY-MT1.5-7B-4bit",
)


def complete(path):
    try:
        if not (path / "config.json").is_file() or not (path / "tokenizer_config.json").is_file():
            return False
        if not ((path / "tokenizer.json").is_file() or (path / "tokenizer.model").is_file()
                or all((path / name).is_file() for name in ("vocab.json", "merges.txt"))):
            return False
        index = path / "model.safetensors.index.json"
        weights = set(json.loads(index.read_text())["weight_map"].values()) if index.exists() else {"model.safetensors"}
        return bool(weights) and all(Path(name).name == name and (path / name).stat().st_size > 0 for name in weights)
    except (OSError, KeyError, ValueError, TypeError, AttributeError):
        return False


def cached(model):
    if Path(model).is_dir():
        return Path(model).resolve()
    repo = Path(HF_HUB_CACHE) / ("models--" + model.replace("/", "--"))
    snapshots = repo / "snapshots"
    if not snapshots.is_dir():
        return None
    ref = repo / "refs/main"
    main = ref.read_text().strip() if ref.is_file() else ""
    candidates = sorted(snapshots.iterdir(), key=lambda p: (p.name == main, p.stat().st_mtime), reverse=True)
    return next((p for p in candidates if complete(p)), None)


def resolve(model, notify, offline):
    path = cached(model)
    name = model.split("/")[-1]
    if path is None:
        if offline:
            raise RuntimeError(f"离线模式下未找到完整模型 {name}")
        notify(f"正在下载模型 {name}…")
        env = dict(os.environ, HF_HUB_OFFLINE="0", TRANSFORMERS_OFFLINE="0")
        subprocess.run([sys.executable, __file__, model], env=env, stdout=sys.stderr, check=True)
        path = cached(model)
        if path is None:
            raise RuntimeError(f"模型 {name} 下载不完整")
    notify(f"正在加载本地模型 {name}…")
    return str(path)


def inventory():
    root = Path(HF_HUB_CACHE).resolve()
    sizes = {}
    if root.is_dir():
        sizes = {r.repo_id: r.size_on_disk for r in scan_cache_dir(root).repos if r.repo_type == "model"}
    return [{"id": model, "bytes": sizes.get(model, 0), "ready": cached(model) is not None}
            for model in MODELS]


def remove(model, protected):
    if model not in MODELS or model in protected:
        raise ValueError("仅能删除闲置的 SubPulse 模型")
    root = Path(HF_HUB_CACHE).resolve()
    info = scan_cache_dir(root)
    repo = next((r for r in info.repos if r.repo_type == "model" and r.repo_id == model), None)
    if not repo:
        raise ValueError("没有找到可删除的缓存")
    plan = info.delete_revisions(*(r.commit_hash for r in repo.revisions))
    target = root / ("models--" + model.replace("/", "--"))
    if target.is_symlink() or plan.repos != {target} or plan.snapshots or plan.blobs or plan.refs:
        raise ValueError("缓存路径异常，已取消删除")
    plan.execute()
    if target.exists():
        raise OSError("未能完全删除模型缓存")


def download(model):
    if model not in MODELS:
        raise ValueError("未知模型")
    if cached(model):
        return
    from tqdm import tqdm

    class Progress(tqdm):
        def display(self, *args, **kwargs):
            if self.desc.startswith("Reconstructing") and self.total and self.n:
                print(json.dumps({"bytes": int(self.n), "total": int(self.total)}), flush=True)

    snapshot_download(model, token=False, max_workers=4, tqdm_class=Progress,
                      allow_patterns=["*.json", "*.safetensors", "*.txt", "*.model", "*.jinja", "*.tiktoken"])
    if not cached(model):
        raise RuntimeError("模型文件不完整，请重试")


if __name__ == "__main__":
    try:
        download(sys.argv[1])
        print(json.dumps({"done": True}), flush=True)
    except Exception as exc:
        print(json.dumps({"error": type(exc).__name__}), flush=True)
        print(str(exc)[:400], file=sys.stderr)
        sys.exit(1)
