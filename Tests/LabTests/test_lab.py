import hashlib
import io
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import MagicMock, Mock, patch

LAB = Path(__file__).resolve().parents[2] / "Resources/KuyrukPlugins/plugins/kuyruk-yerel"
sys.path.insert(0, str(LAB))
import bridge
import worker


class LabTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve() / "disk"
        self.root.mkdir()
        temp_location = patch.object(worker.tempfile, "gettempdir", return_value=self.temp.name)
        temp_location.start()
        self.addCleanup(temp_location.stop)
        self.runtime = dict(ollama={}, openai={}, llama=None, mlx=False, vllm=None)

    def write(self, name, data=b"weights"):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data if isinstance(data, bytes) else json.dumps(data).encode())
        return path

    def manifest(self):
        raw = b"GGUF-mock-weight"
        digest = hashlib.sha256(raw).hexdigest()
        self.write("ollama/models/blobs/sha256-" + digest, raw)
        path = self.write("ollama/models/manifests/registry.ollama.ai/library/lab/latest", {
            "schemaVersion": 2, "layers": [{"mediaType": "application/vnd.ollama.image.model", "size": len(raw), "digest": "sha256:" + digest}]})
        return path, hashlib.sha256(path.read_bytes()).hexdigest()

    def test_two_mounts_and_unmounted_directory(self):
        with patch.object(worker.os.path, "ismount", side_effect=lambda p: p == self.root):
            for site in bridge.SITES:
                self.assertEqual(worker.mounted_root(site, str(self.root)), self.root)
            with self.assertRaises(worker.LabError): worker.mounted_root("cachyos", "/")
            with self.assertRaises(worker.LabError): worker.mounted_root("mac-lab", str(self.root / "missing"))

    def test_inventory_formats_real_paths_and_sharded_weights(self):
        self.write("GGUF/lab-00001-of-00002.gguf")
        self.write("GGUF/lab-00002-of-00002.gguf")
        self.write("GGUF/other-00001-of-00003.gguf")
        self.write("GGUF/lab-embedding.gguf")
        hf = "hub/models--org--Model/snapshots/one"
        self.write(hf + "/config.json", {"architectures": ["Qwen2ForCausalLM"]})
        blob = self.write("hub/models--org--Model/blobs/example", b"0000")
        (self.root / hf / "model.safetensors").symlink_to(blob)
        self.write("adapter/adapter_config.json", {})
        self.write("adapter/adapter_model.safetensors")
        outside = self.root.parent / "outside.gguf"
        outside.write_bytes(b"outside")
        (self.root / "GGUF" / "outside.gguf").symlink_to(outside)
        catalog = worker.scan(self.root, dict(self.runtime, llama="/llama-server", vllm="/vllm"))
        rows = {r["name"]: r for r in catalog["models"]}
        self.assertEqual(set(rows), {"lab-00001-of-00002.gguf", "other-00001-of-00003.gguf", "lab-embedding.gguf", "org/Model", "adapter"})
        self.assertEqual(rows["lab-00001-of-00002.gguf"]["bytes"], 14)
        self.assertEqual(rows["lab-00001-of-00002.gguf"]["engine"], "llama.cpp")
        self.assertEqual(rows["org/Model"]["engine"], "vLLM")
        self.assertIsNone(rows["other-00001-of-00003.gguf"]["engine"])
        self.assertIsNone(rows["lab-embedding.gguf"]["engine"])
        self.assertIsNone(rows["adapter"]["engine"])
        self.assertNotIn("_route", rows["org/Model"])

    def test_incomplete_hf_index_and_same_filename_on_other_drive(self):
        self.write("hf/config.json", {"architectures": ["LlamaForCausalLM"]})
        self.write("hf/model.safetensors")
        self.write("hf/model.safetensors.index.json", {"weight_map": {"b": "missing.safetensors"}})
        self.write("model.gguf")
        runtime = dict(self.runtime, vllm="/vllm", openai={"/another/model.gguf": (8000, "alias")})
        rows = worker.scan(self.root, runtime)["models"]
        self.assertTrue(all(r["engine"] is None for r in rows))
        with self.assertRaises(worker.LabError): worker.selected(self.root, "GGUF:../outside.gguf", runtime)

    def test_openai_compatible_service_uses_disk_identity_and_produces_text(self):
        target = self.write("model.gguf")
        def http(port, path, payload=None, **other):
            if path == "/api/tags": return {"models": []}
            if path == "/v1/models": return {"data": [{"id": "served", "meta": {"path": str(target)}}]}
            self.assertEqual((port, path, payload["model"]), (8000, "/v1/chat/completions", "served"))
            self.assertEqual(payload["messages"], [{"role": "user", "content": "Görevi yap"}])
            return {"choices": [{"message": {"content": "Yerel yanıt"}}]}
        with patch.object(worker, "http", side_effect=http), patch.object(worker, "mounted_root", return_value=self.root):
            cfg = {"mount": "", "ollamaPort": 11434, "ports": [8000]}
            for site in bridge.SITES:
                common = {"site": site, "config": cfg}
                listed = worker.dispatch(dict(common, op="list"))["models"]
                self.assertEqual(listed[0]["engine"], "OpenAI uyumlu servis")
                result = worker.dispatch(dict(common, op="run", model=listed[0]["id"], prompt="Görevi yap"))
                self.assertEqual(result["answer"], "Yerel yanıt")

    def test_ollama_requires_disk_blobs_same_digest_and_local_completion_capability(self):
        path, digest = self.manifest()
        rt = dict(self.runtime, ollama={digest: (11434, "lab:latest")})
        with patch.object(worker, "http", side_effect=[{"capabilities": ["completion"]}, {"message": {"content": "OK"}}]):
            row = worker.ollama_manifest(self.root, path, rt)
            self.assertEqual(row["name"], "lab:latest")
            self.assertEqual(worker.generate(row, "test"), "OK")
        for info in [{"capabilities": ["embedding"]}, {"capabilities": ["completion"], "remote_host": "remote"}]:
            with patch.object(worker, "http", return_value=info):
                self.assertIsNone(worker.ollama_manifest(self.root, path, rt)["engine"])
        self.assertIsNone(worker.ollama_manifest(self.root, path, self.runtime)["engine"])
        next((self.root / "ollama/models/blobs").iterdir()).write_bytes(b"truncated")
        self.assertIsNone(worker.ollama_manifest(self.root, path, rt))
        self.assertTrue(worker.cloud_tag("llm-cloud:latest"))
        self.assertTrue(worker.cloud_tag("llm:cloud"))

    def test_mlx_uses_offline_folder_and_preserves_mixed_precision_constraints(self):
        cfg = self.write("model/config.json", {"architectures": ["Qwen2ForCausalLM"]})
        self.write("model/model.safetensors")
        runtime = dict(self.runtime, mlx=True)
        row = worker.selected(self.root, "HF:model", runtime)
        self.assertEqual(row["engine"], "MLX LM")
        module = Mock()
        tokenizer = Mock()
        tokenizer.chat_template = "template"
        tokenizer.apply_chat_template.return_value = "rendered prompt"
        module.load.return_value = ("lm", tokenizer)
        module.generate.return_value = "mlx answer"
        with patch.dict(sys.modules, mlx_lm=module), patch.dict(os.environ):
            self.assertEqual(worker.generate(row, "Görev"), "mlx answer")
            self.assertEqual(os.environ["HF_HUB_OFFLINE"], "1")
            module.load.assert_called_once_with(str(cfg.parent), tokenizer_config={"trust_remote_code": False})
        cfg.write_text(json.dumps({"architectures": ["Qwen2ForCausalLM"], "quantization_config": {"quant_method": "awq"}}))
        self.assertIsNone(worker.selected(self.root, "HF:model", runtime)["engine"])

    def test_ssh_passes_prompt_only_on_stdin(self):
        settings = self.root / "settings.json"
        settings.write_text(json.dumps({"mac-lab": {"host": "user@mac-lab", "mount": "/Volumes/kioxia-data"}}))
        user_input = "Türkçe\n$HOME ' \" ; " + chr(96) + "example" + chr(96)
        subprocess_run = subprocess.run
        def ssh(cmd, input, **kwargs):
            program, request = json.loads(input)
            self.assertNotIn(user_input, " ".join(cmd))
            self.assertEqual(cmd[-2], "user@mac-lab")
            self.assertIn("StrictHostKeyChecking=yes", cmd)
            self.assertEqual(request["prompt"], user_input)
            self.assertEqual(request["config"]["mount"], "/Volumes/kioxia-data")
            fixture = program + "\ndef dispatch(request):\n return {'answer':request['prompt'], 'name':'fixture', 'engine':'fixture'}\n"
            return subprocess_run(cmd[-1], shell=True, input=json.dumps([fixture, request]).encode(), capture_output=True)
        with patch.object(bridge.subprocess, "run", side_effect=ssh):
            self.assertEqual(bridge.connect(dict(site="mac-lab", op="run", model="GGUF:a", prompt=user_input), settings)["answer"], user_input)
        for bad in ["-oProxyCommand=x", "mac-lab;command", "mac-lab\nother"]:
            settings.write_text(json.dumps({"mac-lab": {"host": bad}}))
            with self.assertRaises(bridge.Problem): bridge.config("mac-lab", settings)

    def test_offline_and_failed_request_preserve_failure(self):
        with patch.object(bridge.subprocess, "run", return_value=Mock(returncode=255, stderr=b"ssh: No route to host")):
            with self.assertRaises(bridge.Problem) as caught:
                bridge.connect({"op": "list", "site": "cachyos"}, self.root / "absent.json")
            self.assertTrue(caught.exception.transient)
        with patch.object(bridge.subprocess, "run", return_value=Mock(returncode=0, stdout=b'{"error":"missing disk","transient":true}')):
            with self.assertRaises(bridge.Problem):
                bridge.connect(dict(site="mac-lab", op="run", model="GGUF:a", prompt="x"), self.root / "absent.json")

    def test_mcp_protocol_catalogue_and_scoped_results(self):
        init = bridge.rpc({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}})
        self.assertEqual(init["result"]["protocolVersion"], "2025-06-18")
        self.assertIsNone(bridge.rpc({"jsonrpc":"2.0","method":"notifications/initialized"}))
        sample = {"models": [{"name": "lab" + str(n), "path": "gguf", "engine": "llama.cpp"} for n in range(52)], "mount": "/mnt/kingston-data", "partial": False}
        with patch.object(bridge, "connect", return_value=sample):
            listed = bridge.call_tool("list_models", {"site": "cachyos"})
            self.assertEqual(listed["next_offset"], 50)
            self.assertEqual(len(bridge.call_tool("list_models", {"site": "cachyos", "offset": 50})["models"]), 2)
        request = {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name":"run_model", "arguments":{"host":"wrong"}}}
        self.assertTrue(bridge.rpc(request)["result"]["isError"])
        with self.assertRaises(bridge.Problem): bridge.get_job("../../private")
        with patch.object(bridge, "JOBS", self.root / "jobs"), patch.object(bridge, "connect", return_value={"answer":"sonuç","engine":"Ollama","name":"lab"}), patch.object(sys,"stdin", io.StringIO("{}")):
            job = "b"*32
            bridge.job_main(job)
            result = bridge.call_tool("get_model_result", {"job_id":job})
            self.assertEqual((result["answer"], result["status"]), ("sonuç", "finished"))

    def test_exclusive_model_lock_and_no_redirect(self):
        with worker.model_lock():
            with self.assertRaises(worker.LabError) as err:
                with worker.model_lock(): pass
            self.assertTrue(err.exception.transient)
        self.assertIsNone(worker.NoRedirect().redirect_request(None, None, 302, "", {}, "https://example.org"))

    def test_ephemeral_server_stops_after_one_generation_even_on_error(self):
        probe = MagicMock()
        probe.__enter__.return_value.getsockname.return_value = ("127.0.0.1", 12345)
        proc = Mock(pid=123)
        proc.poll.return_value = None
        for kind in ("llama", "vllm"):
            model = {"_route": (kind, "/bin/test"), "_path": str(self.root), "engine": kind}
            with patch.object(worker.socket, "socket", return_value=probe), patch.object(worker.secrets, "token_hex", return_value="fixture"), \
                 patch.object(worker.subprocess, "Popen", return_value=proc) as start, patch.object(worker.os, "killpg") as stop, \
                 patch.object(worker, "http", return_value={"data": [{"id": "kuyruk-fixture"}]}), \
                 patch.object(worker, "answer", side_effect=OSError("generation failed")) as generate:
                with self.assertRaises(OSError): worker.ephemeral(model, "the task")
                self.assertIn("127.0.0.1", start.call_args[0][0])
                self.assertEqual(start.call_args[1]["env"]["HF_HUB_OFFLINE"], "1")
                generate.assert_called_once()
                stop.assert_called_once_with(123, worker.signal.SIGTERM)

    def test_real_detached_mcp_jobs_on_both_simulated_hosts(self):
        harness = self.root.parent / "bridge.py"
        harness.write_text("""
import importlib.util, json, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("kuyruk_bridge", %r)
api = importlib.util.module_from_spec(spec)
spec.loader.exec_module(api)
api.HERE = Path(__file__).parent
api.JOBS = api.HERE / "jobs"
old_config = api.config
api.config = lambda site: old_config(site, api.HERE / "fixture-settings.json")
def infer(request):
    return {"answer": request["site"] + "/" + request["prompt"], "engine": "fixture", "name": request["model"]}
api.connect = infer
api.main()
""" % str(LAB / "bridge.py"))
        def call(name, arguments):
            message = {"jsonrpc":"2.0", "id":1, "method":"tools/call", "params":{"name":name, "arguments":arguments}}
            p = subprocess.run([sys.executable, str(harness)], input=json.dumps(message)+"\n", text=True,
                               capture_output=True, timeout=5, check=True)
            response = json.loads(p.stdout)["result"]
            self.assertFalse(response["isError"], response)
            return json.loads(response["content"][0]["text"])
        for site in bridge.SITES:
            pending = call("run_model", {"site":site, "model":"GGUF:fixture", "prompt":"Özet"})
            self.assertEqual(pending["status"], "running")
            for _ in range(25):
                result = call("get_model_result", {"job_id":pending["job_id"]})
                if result["status"] == "finished": break
                time.sleep(.04)
            self.assertEqual(result["answer"], site+"/Özet")
            self.assertEqual((harness.parent/"jobs"/(pending["job_id"]+".json")).stat().st_mode & 0o077, 0)


if __name__ == "__main__":
    unittest.main()
