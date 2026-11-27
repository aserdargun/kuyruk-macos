"""Runs on the selected lab computer. All HTTP traffic stays on its loopback interface."""
import concurrent.futures
import contextlib
import fcntl
import hashlib
import importlib.util
import json
import os
import platform
import re
import secrets
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

DISKS = {"cachyos": "kingston-data", "mac-lab": "kioxia-data"}
SKIP = {".git", "node_modules", ".venv", "venv", "__pycache__", ".Trashes", ".Trash", ".Spotlight-V100",
        ".fseventsd", ".DocumentRevisions-V100", ".snapshots", "lost+found", "blobs", "objects", ".build"}
NON_CHAT = re.compile(r"(?:^|[/_. -])(?:mmproj|embed(?:ding|dings)?|rerank(?:er)?|whisper|clip|vocoder|tts|asr)(?:[/_. -]|$)", re.I)
SHARD = re.compile(r"-(\d{5})-of-(\d{5})\.gguf$", re.I)


class LabError(Exception):
    def __init__(self, message, transient=False):
        super().__init__(message)
        self.transient = transient


def inside(path, root):
    try:
        return os.path.commonpath([str(Path(path).resolve()), str(root)]) == str(root)
    except (OSError, RuntimeError, ValueError):
        return False


def mounted_root(site, override):
    label = DISKS[site]
    if override:
        choices = [Path(override)]
    elif platform.system() == "Darwin":
        choices = [Path("/Volumes") / label]
    else:
        choices = []
        if shutil.which("findmnt"):
            detected = subprocess.run(["findmnt", "-nr", "-S", "LABEL=" + label, "-o", "TARGET"],
                                      capture_output=True, text=True, timeout=4)
            for line in detected.stdout.splitlines():
                # findmnt escapes whitespace in raw output.
                choices.append(Path(re.sub(r"\\x([a-fA-F0-9]{2})", lambda m: chr(int(m[1], 16)), line)))
        choices += [Path("/mnt") / label, Path("/media") / label]
        for base in [Path("/run/media"), Path("/media")]:
            if base.is_dir():
                choices.extend(base.glob("*/" + label))
    for candidate in choices:
        if candidate.is_absolute() and candidate.resolve() != Path("/") and os.path.ismount(candidate):
            return candidate.resolve()
    raise LabError(label + " bağlı bir disk olarak bulunamadı. Bağlama noktasını kontrol et.", True)


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def http(port, path, payload=None, timeout=2, token=None):
    if type(port) is not int or not 1 <= port <= 65535:
        raise LabError("Geçersiz model sunucusu portu.")
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = "Bearer " + token
    data = json.dumps(payload).encode() if payload is not None else None
    request = urllib.request.Request("http://127.0.0.1:" + str(port) + path, data=data, headers=headers)
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
    with opener.open(request, timeout=timeout) as response:
        raw = response.read(4_000_001)
    if len(raw) > 4_000_000:
        raise LabError("Model sunucusunun yanıtı çok büyük.")
    return json.loads(raw)


def local_runtimes(cfg):
    result = {"ollama": {}, "openai": {}, "warnings": []}
    def probe(pair):
        family, port = pair
        try:
            value = http(port, "/api/tags" if family == "ollama" else "/v1/models")
            entries = value["models" if family == "ollama" else "data"]
            return family, port, entries if isinstance(entries, list) else []
        except (OSError, ValueError, KeyError, TypeError):
            return family, port, []
    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
        for family, port, rows in pool.map(probe, [("ollama", cfg["ollamaPort"])] + [("openai", p) for p in cfg["ports"]]):
            for row in rows:
                if not isinstance(row, dict):
                    continue
                if family == "ollama":
                    name = row.get("name", "")
                    if name and not cloud_tag(name) and not row.get("remote_model") and not row.get("remote_host"):
                        digest = str(row.get("digest", "")).split(":")[-1]
                        result["ollama"][digest] = (port, name)
                else:
                    meta = row.get("meta") if isinstance(row.get("meta"), dict) else {}
                    for path in (row.get("root"), row.get("id"), meta.get("path"), row.get("model_path")):
                        if isinstance(path, str) and path.startswith("/") and isinstance(row.get("id"), str):
                            result["openai"][os.path.realpath(path)] = (port, row["id"])
    paths = [Path(sys.executable).parent, Path.home() / ".local/bin", Path("/opt/homebrew/bin"), Path("/usr/local/bin")]
    lookup = os.pathsep.join(map(str, paths)) + os.pathsep + os.environ.get("PATH", "")
    custom = cfg.get("llamaServer", "")
    result["llama"] = (custom if os.path.isfile(custom) and os.access(custom, os.X_OK) else None) if custom else shutil.which("llama-server", path=lookup)
    result["vllm"] = shutil.which("vllm", path=lookup)
    result["mlx"] = platform.system() == "Darwin" and platform.machine() == "arm64" and importlib.util.find_spec("mlx_lm") is not None
    return result


def cloud_tag(tag):
    name, _, suffix = tag.lower().partition(":")
    return name.endswith("-cloud") or suffix == "cloud" or suffix.endswith("-cloud")


def small_json(path, root, limit=2_000_000):
    if not inside(path, root) or not path.is_file() or path.stat().st_size > limit:
        return None
    value = json.loads(path.read_bytes())
    return value if isinstance(value, dict) else None


def record(root, path, kind, name, size, engine=None, route=None, reason=None):
    rel = str(path.relative_to(root))
    return {"id": kind + ":" + rel, "name": name, "format": kind, "path": rel, "bytes": size,
            "engine": engine, "reason": reason if not engine else None, "_route": route, "_path": str(path)}


def gguf(root, path, runtime):
    if not inside(path, root) or not path.is_file():
        return None
    shard = SHARD.search(path.name)
    if shard and int(shard[1]) != 1:
        return None
    size = path.stat().st_size
    missing = False
    if shard:
        count = int(shard[2])
        if count < 1 or count > 512:
            return None
        for i in range(2, count + 1):
            peer = path.with_name(path.name[:shard.start()] + "-%05d-of-%05d.gguf" % (i, count))
            if not inside(peer, root) or not peer.is_file():
                missing = True
                break
            size += peer.stat().st_size
    model = record(root, path, "GGUF", path.name, size, reason="llama-server veya bu dosyayı sunan bir hizmet gerekiyor.")
    if NON_CHAT.search(path.name) or missing:
        model["reason"] = "Metin sohbet modeli değil." if not missing else "GGUF parçaları eksik."
    elif str(path.resolve()) in runtime["openai"]:
        model.update(engine="OpenAI uyumlu servis", _route=("openai", *runtime["openai"][str(path.resolve())]))
    elif runtime["llama"]:
        model.update(engine="llama.cpp", _route=("llama", runtime["llama"]))
    return model


def hf_folder(root, folder, files, runtime):
    if "config.json" not in files and "adapter_config.json" not in files:
        return None
    weights = [folder / n for n in files if n.endswith(".safetensors") or (n.startswith("pytorch_model") and n.endswith(".bin")) or n == "adapter_model.bin"]
    if not weights or not all(inside(p, root) and p.is_file() for p in weights):
        return None
    adapter = "adapter_config.json" in files and not any(not p.name.startswith("adapter_model") for p in weights)
    conf = small_json(folder / ("adapter_config.json" if adapter else "config.json"), root) or {}
    name = next((p.name[8:].replace("--", "/") for p in [folder] + list(folder.parents) if p.name.startswith("models--")), folder.name)
    arches = " ".join(str(a) for a in (conf.get("architectures") or []))
    text_arch = "CausalLM" in arches or "ConditionalGeneration" in arches
    if not arches and conf.get("model_type") in {"llama", "qwen2", "qwen3", "mistral", "gemma", "gemma2", "phi3"}:
        text_arch = "tokenizer_config.json" in files
    supported = not adapter and not NON_CHAT.search(name) and text_arch
    model = record(root, folder, "LoRA" if adapter else "HF", name, sum(p.stat().st_size for p in weights),
                   reason="Temel model ile birleştirilmesi gereken adaptör." if adapter else "Uyumlu bir metin çıkarım motoru gerekiyor.")
    for index in (n for n in files if n.endswith((".safetensors.index.json", ".bin.index.json"))):
        mapping = (small_json(folder / index, root, 8_000_000) or {}).get("weight_map", {})
        if not mapping or any(not isinstance(n, str) or Path(n).name != n or not inside(folder / n, root) or not (folder / n).is_file()
                              for n in set(mapping.values())):
            model["reason"] = "Ağırlık dizinindeki parçalar eksik veya okunamadı."
            return model
    if not supported:
        return model
    if str(folder.resolve()) in runtime["openai"]:
        model.update(engine="OpenAI uyumlu servis", _route=("openai", *runtime["openai"][str(folder.resolve())]))
    elif runtime["mlx"] and (conf.get("quantization_config") or {}).get("quant_method") not in ("awq", "gptq", "bitsandbytes"):
        model.update(engine="MLX LM", _route=("mlx",))
    elif runtime["vllm"]:
        model.update(engine="vLLM", _route=("vllm", runtime["vllm"]))
    return model


def ollama_manifest(root, path, runtime):
    parts = path.relative_to(root).parts
    if "manifests" not in parts or not inside(path, root):
        return None
    idx = parts.index("manifests")
    names = parts[idx + 1:]
    if len(names) < 3 or not path.is_file() or path.stat().st_size > 1_000_000:
        return None
    data = path.read_bytes()
    manifest = json.loads(data)
    if not isinstance(manifest, dict) or not isinstance(manifest.get("layers"), list):
        return None
    store = root.joinpath(*parts[:idx])
    weights = [l for l in manifest["layers"] if isinstance(l, dict) and l.get("mediaType") == "application/vnd.ollama.image.model"]
    if not weights:
        return None
    size = 0
    for layer in weights:
        digest = layer.get("digest", "")
        if not re.fullmatch("sha256:[a-f0-9]{64}", digest):
            return None
        blob = store / "blobs" / digest.replace(":", "-")
        if not inside(blob, root) or not blob.is_file() or blob.stat().st_size != layer.get("size"):
            return None
        size += blob.stat().st_size
    tag = "/".join(names[2:-1] if names[0] == "registry.ollama.ai" and names[1] == "library" else names[:-1]) + ":" + names[-1]
    model = record(root, path, "Ollama", tag, size, reason="SSD’de kayıtlı. Yerel Ollama hizmetinde aynı manifest etkin olmalı.")
    route = runtime["ollama"].get(hashlib.sha256(data).hexdigest())
    if route and not NON_CHAT.search(tag) and not cloud_tag(tag):
        try:
            info = http(route[0], "/api/show", {"model": route[1]}, timeout=3)
            if "completion" in info.get("capabilities", []) and not info.get("remote_model") and not info.get("remote_host"):
                model.update(engine="Ollama", _route=("ollama", *route))
        except (OSError, ValueError):
            pass
    return model


def selected(root, model_id, runtime):
    if not isinstance(model_id, str) or ":" not in model_id:
        raise LabError("Geçersiz model kimliği.")
    kind, relative = model_id.split(":", 1)
    if not relative or Path(relative).is_absolute() or ".." in Path(relative).parts:
        raise LabError("Model yolu diskin dışında.")
    path = root / relative
    if not inside(path, root) or not path.exists():
        raise LabError("Seçilen model bu SSD’de bulunamadı.")
    if kind == "GGUF" and path.suffix.lower() == ".gguf":
        row = gguf(root, path, runtime)
    elif kind in ("HF", "LoRA") and path.is_dir():
        row = hf_folder(root, path, os.listdir(path), runtime)
    elif kind == "Ollama":
        row = ollama_manifest(root, path, runtime)
    else:
        row = None
    if not row or row["id"] != model_id:
        raise LabError("Model kimliği bu SSD’de doğrulanamadı.")
    return row


def scan(root, runtime):
    rows, unreadable = [], []
    partial = False
    started = time.monotonic()
    for index, (parent, dirs, files) in enumerate(os.walk(root, followlinks=False, onerror=lambda err: unreadable.append(str(err.errno)))):
        if index > 75000 or len(rows) >= 3000 or time.monotonic() - started > 25:
            partial = True
            break
        folder = Path(parent)
        dirs[:] = sorted(d for d in dirs if d not in SKIP and not d.startswith(".Trash-") and not (folder/d).is_symlink())
        # Process HF snapshot symlinks to weights only when their real targets remain on this disk.
        try:
            model = hf_folder(root, folder, files, runtime)
            if model:
                rows.append(model)
        except (ValueError, OSError, TypeError, RuntimeError):
            unreadable.append("model")
        manifests = "manifests" in folder.relative_to(root).parts
        for name in sorted(files):
            if not name.lower().endswith(".gguf") and not manifests:
                continue
            try:
                path = folder / name
                model = ollama_manifest(root, path, runtime) if manifests else gguf(root, path, runtime)
                if model:
                    rows.append(model)
            except (ValueError, OSError, TypeError, RuntimeError):
                unreadable.append("file")
    cleaned = [{k: v for k, v in r.items() if not k.startswith("_")} for r in rows]
    cleaned.sort(key=lambda r: (not bool(r["engine"]), r["name"].casefold(), r["path"]))
    return {"mount": str(root), "when": time.time(), "models": cleaned, "partial": partial or bool(unreadable)}


def answer(port, model, prompt, token=None):
    response = http(port, "/v1/chat/completions", {"model": model, "messages": [{"role": "user", "content": prompt}],
                    "max_tokens": 2048, "stream": False}, timeout=600, token=token)
    return response["choices"][0]["message"]["content"]


@contextlib.contextmanager
def model_lock():
    folder = Path(tempfile.gettempdir()) / ("kuyruk-ai-" + str(os.getuid()))
    folder.mkdir(mode=0o700, exist_ok=True)
    if folder.is_symlink() or folder.stat().st_uid != os.getuid() or folder.stat().st_mode & 0o077:
        raise LabError("Yerel model kilidi doğrulanamadı.")
    with (folder / "inference.lock").open("a+") as handle:
        try:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise LabError("Bu cihazda başka bir Kuyruk model görevi çalışıyor.", True)
        yield


def ephemeral(model, prompt):
    kind, binary = model["_route"]
    with socket.socket() as port_probe:
        port_probe.bind(("127.0.0.1", 0))
        port = port_probe.getsockname()[1]
    alias = "kuyruk-" + secrets.token_hex(12)
    token = secrets.token_urlsafe(24)
    path = model["_path"]
    if kind == "llama":
        cmd = [binary, "--model", path, "--alias", alias, "--host", "127.0.0.1", "--port", str(port), "--api-key", token, "--ctx-size", "4096"]
    else:
        conf = small_json(Path(path) / "config.json", Path(path).resolve()) or {}
        context = conf.get("max_position_embeddings", 4096)
        cmd = [binary, "serve", path, "--served-model-name", alias, "--host", "127.0.0.1", "--port", str(port),
               "--api-key", token, "--max-model-len", str(min(4096, context) if isinstance(context, int) and context > 0 else 4096)]
    env = dict(os.environ, HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1", VLLM_NO_USAGE_STATS="1")
    with tempfile.TemporaryFile() as log:
        proc = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=log, stderr=log, env=env, start_new_session=True)
        try:
            deadline = time.monotonic() + 240
            while time.monotonic() < deadline:
                if proc.poll() is not None:
                    raise LabError(model["engine"] + " modeli yükleyemedi. Biçim, bellek ve motor sürümünü kontrol et.")
                try:
                    models = http(port, "/v1/models", timeout=2, token=token)
                except (OSError, ValueError):
                    models = {}
                if any(r.get("id") == alias for r in models.get("data", [])):
                    return answer(port, alias, prompt, token)
                time.sleep(0.4)
            raise LabError("Model yükleme süresi doldu.", True)
        finally:
            with contextlib.suppress(ProcessLookupError):
                os.killpg(proc.pid, signal.SIGTERM)
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                with contextlib.suppress(ProcessLookupError):
                    os.killpg(proc.pid, signal.SIGKILL)
                proc.wait()


def generate(model, prompt):
    route = model.get("_route")
    if not route:
        raise LabError(model.get("reason") or "Bu model metin üretimine hazır değil.")
    with model_lock():
        if route[0] == "ollama":
            response = http(route[1], "/api/chat", {"model": route[2], "messages": [{"role": "user", "content": prompt}],
                            "stream": False, "options": {"num_predict": 2048}}, timeout=600)
            result = response["message"]["content"]
        elif route[0] == "openai":
            result = answer(route[1], route[2], prompt)
        elif route[0] == "mlx":
            os.environ.update(HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1")
            from mlx_lm import generate as mlx_generate, load
            lm, tokenizer = load(model["_path"], tokenizer_config={"trust_remote_code": False})
            text = tokenizer.apply_chat_template([{"role": "user", "content": prompt}], tokenize=False,
                                                 add_generation_prompt=True) if tokenizer.chat_template else prompt
            result = mlx_generate(lm, tokenizer, prompt=text, max_tokens=2048, verbose=False)
        else:
            result = ephemeral(model, prompt)
    if not isinstance(result, str) or not result.strip():
        raise LabError("Model boş bir yanıt döndürdü.")
    return result


def dispatch(request):
    site, cfg = request["site"], request["config"]
    root = mounted_root(site, cfg["mount"])
    runtime = local_runtimes(cfg)
    if request["op"] == "list":
        return scan(root, runtime)
    if request["op"] == "run" and isinstance(request.get("prompt"), str) and 0 < len(request["prompt"].strip()) <= 120000:
        row = selected(root, request["model"], runtime)
        return {"answer": generate(row, request["prompt"]), "engine": row["engine"], "name": row["name"]}
    raise LabError("Geçersiz görev veya metin uzunluğu.")


def wire(request):
    # A disconnected SSH session should also tear down its temporary model server.
    def interrupted(*_):
        raise SystemExit(129)
    signal.signal(signal.SIGHUP, interrupted)
    signal.signal(signal.SIGTERM, interrupted)
    try:
        # Some inference libraries print startup logs to stdout. Preserve the single reply channel.
        with contextlib.redirect_stdout(sys.stderr):
            value = dispatch(request)
        print(json.dumps(value, ensure_ascii=False), flush=True)
    except Exception as exc:
        if isinstance(exc, urllib.error.HTTPError):
            message = "Yerel model hizmeti HTTP " + str(exc.code) + " döndürdü."
        else:
            message = str(exc)[:420]
        print(json.dumps({"error": message, "transient": getattr(exc, "transient", isinstance(exc, (TimeoutError, ConnectionError)))}), flush=True)
