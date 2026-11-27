#!/usr/bin/env python3
"""Single local transport for the Kuyruk app and its desktop MCP server."""
import json
import os
import re
import shlex
import subprocess
import sys
import time
import uuid
from pathlib import Path

HERE = Path(__file__).resolve().parent
SUPPORT = Path.home() / "Library" / "Application Support" / "Sira"
SETTINGS = SUPPORT / "lab-settings.json"
JOBS = SUPPORT / "lab-jobs"
SITES = ("cachyos", "mac-lab")
VERSIONS = ("2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05")


class Problem(Exception):
    def __init__(self, message, transient=False):
        super().__init__(message)
        self.transient = transient


def config(site, location=SETTINGS):
    if site not in SITES:
        raise Problem("CachyOS veya mac-lab kaynağını seç.")
    settings = json.loads(location.read_text()) if location.exists() else {}
    value = dict(host=site, mount="", python="python3", llamaServer="", ollamaPort=11434, ports=[8000, 8080, 1234])
    value.update(settings.get(site, {}))
    if not re.fullmatch(r"(?:[a-zA-Z0-9_][\w.-]*@)?[a-zA-Z0-9][a-zA-Z0-9_.-]{0,252}", value["host"], re.ASCII):
        raise Problem("SSH adı geçersiz. SSH yapılandırma adını veya kullanıcı@cihaz adresini gir.")
    for field in ("mount", "llamaServer", "python"):
        val = value[field]
        if not isinstance(val, str) or "\0" in val or "\n" in val or (val and not val.startswith("/") and not (field == "python" and val == "python3")):
            raise Problem("Klasör ve çalıştırılabilir dosya yolları mutlak olmalı.")
    if not value["python"]:
        raise Problem("Uzak Python yorumlayıcısını seç.")
    ports = value["ports"]
    if not isinstance(ports, list) or len(ports) > 10 or any(type(p) is not int or not 1 <= p <= 65535 for p in [value["ollamaPort"]] + ports):
        raise Problem("Portlar 1–65535 arasında olmalı.")
    return value


def valid_run(request):
    if not isinstance(request.get("model"), str) or len(request["model"]) > 4096 or not request["model"]:
        raise Problem("Envanterden bir model kimliği seç.")
    if not isinstance(request.get("prompt"), str) or not 0 < len(request["prompt"].strip()) <= 120000:
        raise Problem("Görev metni 1–120000 karakter olmalı.")


def connect(request, location=SETTINGS):
    site, op = request.get("site"), request.get("op")
    if op not in ("list", "run"):
        raise Problem("Geçersiz işlem.")
    cfg = config(site, location)
    if op == "run":
        valid_run(request)
    remote = {"site": site, "op": op, "config": cfg}
    if op == "run":
        remote.update(model=request["model"], prompt=request["prompt"])
    # ssh receives a constant bootstrap; model names, settings and prompts travel in JSON on stdin.
    bootstrap = "import sys,json; p=json.load(sys.stdin); g={}; exec(compile(p[0],'<kuyruk-worker>','exec'),g); g['wire'](p[1])"
    cmd = ["/usr/bin/ssh", "-T", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes", "-o", "UpdateHostKeys=no",
           "-o", "ConnectTimeout=7", "-o", "ServerAliveInterval=12", "-o", "ServerAliveCountMax=3",
           "-o", "ClearAllForwardings=yes", "--", cfg["host"], "exec " + shlex.quote(cfg["python"]) + " -c " + shlex.quote(bootstrap)]
    try:
        done = subprocess.run(cmd, input=json.dumps([(HERE / "worker.py").read_text(), remote]).encode(), capture_output=True,
                              timeout=65 if op == "list" else 900)
    except subprocess.TimeoutExpired:
        raise Problem("Cihaz veya model yanıtını zamanında tamamlamadı.", True)
    if done.returncode:
        diag = done.stderr.decode(errors="replace").strip().splitlines()
        note = (diag[-1][:240] if diag else "Çıkış " + str(done.returncode))
        raise Problem(site + " SSH bağlantısı: " + note, done.returncode == 255 and not any(x in note.lower() for x in ("permission denied", "host key verification failed")))
    try:
        result = json.loads(done.stdout)
    except (ValueError, UnicodeError):
        raise Problem("Cihazdan geçerli model yanıtı alınamadı. Uzak Python ve SSH başlangıç ayarlarını kontrol et.")
    if not isinstance(result, dict):
        raise Problem("Cihazın yanıt biçimi geçersiz.")
    if "error" in result:
        raise Problem(result["error"], result.get("transient", False))
    return result


def save_job(job, value):
    JOBS.mkdir(mode=0o700, parents=True, exist_ok=True)
    path = JOBS / (job + ".json")
    temp = JOBS / (job + "." + uuid.uuid4().hex + ".tmp")
    with temp.open("x", encoding="utf-8") as stream:
        json.dump(value, stream, ensure_ascii=False)
    os.replace(temp, path)


def get_job(job):
    if not isinstance(job, str) or not re.fullmatch("[0-9a-f]{32}", job):
        raise Problem("Geçersiz iş kimliği.")
    path = JOBS / (job + ".json")
    if not path.is_file():
        raise Problem("Yerel model işi bulunamadı.")
    value = json.loads(path.read_text())
    if value.get("status") == "running" and time.time() - value["started"] > 930:
        raise Problem("Yerel işlem kesildi. Model görevini yeniden başlatabilirsin.")
    return value


def start_job(args):
    site = args.get("site")
    config(site)
    valid_run(args)
    job = uuid.uuid4().hex
    stamp = time.time()
    pending = {"job_id": job, "status": "running", "started": stamp}
    save_job(job, pending)
    for old in JOBS.glob("*.json"):
        try:
            if re.fullmatch("[0-9a-f]{32}", old.stem) and old.stat().st_mtime < stamp - 7 * 86400:
                old.unlink()
        except FileNotFoundError:
            pass
    try:
        child = subprocess.Popen([sys.executable, str(HERE / "bridge.py"), "--job", job], stdin=subprocess.PIPE,
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        child.stdin.write(json.dumps(dict(op="run", site=site, model=args["model"], prompt=args["prompt"])).encode())
        child.stdin.close()
    except OSError:
        save_job(job, dict(job_id=job, status="failed", error="Yerel model işlemi başlatılamadı."))
        raise
    return pending


def job_main(job):
    try:
        answer = connect(json.load(sys.stdin))
        value = dict(job_id=job, status="finished", **answer)
    except Exception as exc:
        value = dict(job_id=job, status="failed", error=str(exc))
    save_job(job, value)


SITE_SCHEMA = {"type": "string", "enum": list(SITES)}
def tool(name, desc, props, required, read_only):
    return {"name": name, "description": desc, "inputSchema": {"type": "object", "properties": props, "required": required, "additionalProperties": False},
            "annotations": {"readOnlyHint": read_only, "destructiveHint": False, "openWorldHint": False}}

TOOLS = [
    tool("list_models", "List models on one Tailscale lab SSD. Only rows with an engine can run text tasks. Use offsets for additional pages.",
         {"site": SITE_SCHEMA, "search": {"type": "string"}, "offset": {"type": "integer", "minimum": 0}}, ["site"], True),
    tool("run_model", "Run a text prompt on the specified stored model on its lab computer. Returns a job_id. Call get_model_result for the answer. Send only the context needed by the model.",
         {"site": SITE_SCHEMA, "model": {"type": "string", "description": "Exact id returned by list_models"}, "prompt": {"type": "string"}},
         ["site", "model", "prompt"], False),
    tool("get_model_result", "Read the local inference result. If running, wait a few seconds and check again using the same job_id.",
         {"job_id": {"type": "string"}}, ["job_id"], True),
]


def call_tool(name, args):
    if not isinstance(args, dict):
        raise Problem("Araç parametreleri geçersiz.")
    definition = next((t for t in TOOLS if t["name"] == name), None)
    if not definition:
        raise Problem("Bilinmeyen araç.")
    schema = definition["inputSchema"]
    if set(args) - set(schema["properties"]) or set(schema["required"]) - set(args):
        raise Problem("Araç parametreleri geçersiz.")
    if name == "list_models":
        snap = connect({"op": "list", "site": args["site"]})
        offset, query = args.get("offset", 0), args.get("search", "")
        if type(offset) is not int or offset < 0 or not isinstance(query, str):
            raise Problem("Arama veya başlangıç sırası geçersiz.")
        rows = [r for r in snap["models"] if query.casefold() in (r["name"] + " " + r["path"]).casefold()]
        end = offset + 50
        return dict(site=args["site"], mount=snap["mount"], partial=snap["partial"], models=rows[offset:end], next_offset=end if end < len(rows) else None)
    if name == "run_model":
        return start_job(args)
    return get_job(args["job_id"])


def rpc(message):
    if not isinstance(message, dict):
        return {"jsonrpc": "2.0", "id": None, "error": {"code": -32600, "message": "Invalid request"}}
    if "id" not in message:
        return None
    out = {"jsonrpc": "2.0", "id": message["id"]}
    method, params = message.get("method"), message.get("params", {})
    if not isinstance(params, dict) or message.get("jsonrpc") != "2.0":
        return dict(out, error={"code": -32600, "message": "Invalid request"})
    if method == "initialize":
        version = params.get("protocolVersion")
        result = {"protocolVersion": version if version in VERSIONS else VERSIONS[0], "capabilities": {"tools": {}},
                  "serverInfo": {"name": "kuyruk-yerel", "version": "1.2.0"}}
    elif method == "ping":
        result = {}
    elif method == "tools/list":
        result = {"tools": TOOLS}
    elif method == "tools/call":
        try:
            value = call_tool(params.get("name"), params.get("arguments", {}))
            result = {"content": [{"type": "text", "text": json.dumps(value, ensure_ascii=False)}], "isError": value.get("status") == "failed"}
        except Exception as exc:
            result = {"content": [{"type": "text", "text": str(exc)}], "isError": True}
    else:
        return dict(out, error={"code": -32601, "message": "Method not found"})
    return dict(out, result=result)


def main():
    os.umask(0o077)
    if len(sys.argv) == 3 and sys.argv[1] == "--job" and re.fullmatch("[0-9a-f]{32}", sys.argv[2]):
        job_main(sys.argv[2])
    elif sys.argv[1:2] == ["--request"]:
        try:
            settings = Path(sys.argv[2]) if len(sys.argv) == 3 else SETTINGS
            value = connect(json.load(sys.stdin), settings)
        except Exception as exc:
            value = {"error": str(exc), "transient": getattr(exc, "transient", False)}
        print(json.dumps(value, ensure_ascii=False))
    else:
        for line in sys.stdin:
            try:
                value = rpc(json.loads(line))
            except ValueError:
                value = {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "Parse error"}}
            if value is not None:
                print(json.dumps(value, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
