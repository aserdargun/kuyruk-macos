import hashlib
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

script = Path(__file__).resolve().parents[2] / "Resources/update.py"
spec = importlib.util.spec_from_file_location("kuyruk_update", script)
updates = importlib.util.module_from_spec(spec)
spec.loader.exec_module(updates)


class UpdateTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.cache = Path(tmp.name) / "cache"
        self.cache.mkdir()
        self.repo = Path(tmp.name) / "publisher"
        self.repo.mkdir()
        self.git("init", "-q", "-b", "updates")
        self.data = b"xar!local installer fixture"
        self.record = dict(schema=1, bundle=updates.BUNDLE_ID, version="1.3.0", build=4,
                           bytes=len(self.data), sha256=hashlib.sha256(self.data).hexdigest())
        self.record_release()
        # Keep all network traffic local while exercising the production Git fetch and object reads.
        self.environment = patch.dict(os.environ, {
            "GIT_CONFIG_COUNT": "1",
            "GIT_CONFIG_KEY_0": "url." + self.repo.as_uri() + ".insteadOf",
            "GIT_CONFIG_VALUE_0": "https://github.com/aserdargun/kuyruk-macos.git",
            "GIT_ALLOW_PROTOCOL": "file",
        })
        self.environment.start()
        self.addCleanup(self.environment.stop)

    def git(self, *args):
        return subprocess.run(["/usr/bin/git", "-C", str(self.repo), "-c", "user.name=Kuyruk Test",
                               "-c", "user.email=kuyruk@example.invalid", "-c", "commit.gpgsign=false",
                               *args], check=True, capture_output=True)

    def record_release(self):
        (self.repo / "latest.json").write_text(json.dumps(self.record))
        (self.repo / "Kuyruk.pkg").write_bytes(self.data)
        self.git("add", "--", "latest.json", "Kuyruk.pkg")
        self.git("commit", "-qm", "publish fixture")

    def test_newer_build_is_pulled_and_rechecked_before_opening(self):
        with patch.object(updates, "inspect_package") as inspect:
            result = updates.check(self.cache, 3)
            self.assertEqual(result["status"], "ready")
            self.assertEqual(Path(result["path"]).read_bytes(), self.data)
            self.assertEqual(updates.cached(self.cache, 3, verify=True), result)
            self.assertEqual(inspect.call_count, 2)
            self.assertEqual(updates.check(self.cache, 3), result)
        self.assertEqual(updates.cached(self.cache, 4), {"status": "idle"})
        self.assertFalse(Path(result["path"]).exists())

    def test_same_and_older_releases_do_not_stage_an_installer(self):
        self.assertEqual(updates.check(self.cache, 4)["status"], "current")
        self.assertEqual(updates.check(self.cache, 5)["status"], "current")
        self.assertFalse((self.cache / "pending.json").exists())

    def test_bad_remote_digest_never_becomes_ready(self):
        self.record["sha256"] = "e" * 64
        self.record_release()
        with self.assertRaisesRegex(updates.UpdateError, "SHA-256"):
            updates.check(self.cache, 3)
        self.assertFalse((self.cache / "pending.json").exists())
        self.assertFalse(list(self.cache.glob("*.pkg")))

    def test_changed_cache_rejected_and_recovered(self):
        with patch.object(updates, "inspect_package"):
            result = updates.check(self.cache, 3)
            Path(result["path"]).write_bytes(b"x" * len(self.data))
            with self.assertRaises(updates.UpdateError):
                updates.cached(self.cache, 3, verify=True)
            self.assertEqual(updates.check(self.cache, 3), result)
            self.assertEqual(Path(result["path"]).read_bytes(), self.data)

    def test_offline_client_keeps_its_verified_download(self):
        with patch.object(updates, "inspect_package"):
            result = updates.check(self.cache, 3)

        def offline(repo):
            raise updates.UpdateError("offline")

        with self.assertRaisesRegex(updates.UpdateError, "offline"):
            updates.check(self.cache, 3, offline)
        self.assertEqual(updates.cached(self.cache, 3), result)

    def test_unexpected_payload_fails_before_becoming_installable(self):
        with patch.object(updates, "inspect_package", side_effect=updates.UpdateError("yanlış kimlik")):
            with self.assertRaises(updates.UpdateError):
                updates.check(self.cache, 3)
        self.assertFalse((self.cache / "pending.json").exists())
        self.assertFalse(list(self.cache.glob("*.pkg")))

    def test_rejects_invalid_bundle_and_unsuitable_names(self):
        for key, val in [("bundle", "example.other"), ("version", "../1"), ("build", True),
                         ("sha256", "short"), ("bytes", updates.MAX_BYTES + 1)]:
            with self.subTest(field=key), self.assertRaises(updates.UpdateError):
                updates.manifest(json.dumps(dict(self.record, **{key: val})).encode())


if __name__ == "__main__":
    unittest.main()
