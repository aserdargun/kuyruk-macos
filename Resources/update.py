"""Fetch Kuyruk's macOS installer from the private first-party Git update channel."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile

PROJECT = "aserdargun/kuyruk-macos"
CHANNEL = "refs/heads/updates"
TRACKING = "refs/kuyruk/published"
BUNDLE_ID = "com.aserdargun.Sira"
PACKAGE = "Kuyruk.pkg"
MAX_BYTES = 100 * 1024 * 1024


class UpdateError(Exception):
    pass


def manifest(raw):
    if len(raw) > 8192:
        raise UpdateError("Güncelleme kaydı fazla büyük.")
    value = json.loads(raw)
    if not isinstance(value, dict) or value.get("schema") != 1 or value.get("bundle") != BUNDLE_ID:
        raise UpdateError("Güncelleme kaydı Kuyruk ile eşleşmedi.")
    if not isinstance(value.get("version"), str) or not re.fullmatch(r"[0-9]{1,5}(?:\.[0-9]{1,5}){1,2}", value["version"]):
        raise UpdateError("Sürüm numarası geçersiz.")
    if type(value.get("build")) is not int or value["build"] <= 0:
        raise UpdateError("Derleme numarası geçersiz.")
    if type(value.get("bytes")) is not int or not 0 < value["bytes"] <= MAX_BYTES:
        raise UpdateError("Paket boyutu geçersiz.")
    if not isinstance(value.get("sha256"), str) or not re.fullmatch(r"[0-9a-f]{64}", value["sha256"]):
        raise UpdateError("Paketin SHA-256 özeti geçersiz.")
    return value


def digest(path):
    result = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(256 * 1024), b""):
            result.update(block)
    return result.hexdigest()


def package_path(cache, release):
    return cache / f"Kuyruk-{release['version']}-{release['build']}.pkg"


def intact(path, release):
    return (not path.is_symlink() and path.is_file() and path.stat().st_size == release["bytes"]
            and digest(path) == release["sha256"])


def inspect_package(path, release):
    with tempfile.TemporaryDirectory(prefix="kuyruk-paket-") as temp:
        expanded = Path(temp) / "expanded"
        subprocess.run(["/usr/sbin/pkgutil", "--expand-full", str(path), str(expanded)],
                       check=True, capture_output=True, timeout=75)
        components = list(expanded.glob("*.pkg"))
        if len(components) != 1 or components[0].name != "KuyrukComponent.pkg":
            raise UpdateError("Beklenen Kuyruk kurulum bileşeni bulunamadı.")
        app = components[0] / "Payload/Kuyruk.app"
        with (app / "Contents/Info.plist").open("rb") as stream:
            info = plistlib.load(stream)
        if (info.get("CFBundleIdentifier") != BUNDLE_ID or info.get("CFBundleVersion") != str(release["build"])
                or info.get("CFBundleShortVersionString") != release["version"]):
            raise UpdateError("Paketin uygulama kimliği veya sürümü yayın kaydıyla eşleşmedi.")
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(app)],
                       check=True, capture_output=True, timeout=30)


def git(cache, *args, output=subprocess.PIPE, config=()):
    env = dict(os.environ, GIT_TERMINAL_PROMPT="0", GH_PROMPT_DISABLED="1",
               GH_NO_UPDATE_NOTIFIER="1", GCM_INTERACTIVE="Never",
               GIT_SSH_COMMAND="/usr/bin/ssh -o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=8")
    return subprocess.run(["/usr/bin/git", "-c", "core.hooksPath=/dev/null", "-c", "gc.auto=0",
                           *config, "-C", str(cache), *args], stdin=subprocess.DEVNULL,
                          stdout=output, stderr=subprocess.PIPE, env=env, check=True, timeout=85).stdout


def refresh_channel(repo):
    repo.mkdir(mode=0o700, exist_ok=True)
    if not (repo / "HEAD").exists():
        git(repo, "init", "--bare", "--quiet")
    config = []
    for executable in ("/opt/homebrew/bin/gh", "/usr/local/bin/gh"):
        if os.access(executable, os.X_OK):
            config = ["-c", "credential.https://github.com.helper=!" + executable + " auth git-credential"]
            break
    for url in ("https://github.com/" + PROJECT + ".git", "git@github.com:" + PROJECT + ".git"):
        try:
            git(repo, "fetch", "--quiet", "--no-tags", "--depth=1", url, "+" + CHANNEL + ":" + TRACKING,
                config=["-c", "fetch.fsckObjects=true", *config])
            return git(repo, "rev-parse", "--verify", TRACKING + "^{commit}").decode().strip()
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
            continue
    raise UpdateError("Özel güncelleme deposuna ulaşılamadı. İnternet bağlantısını ve GitHub erişimini kontrol et. Bu Mac’te gh auth login veya GitHub SSH erişimi kullanılabilir.")


def ready(release, path):
    return {"status": "ready", "version": release["version"], "build": release["build"], "path": str(path)}


def previous_package(cache):
    record = cache / "pending.json"
    if record.is_file():
        try:
            return package_path(cache, manifest(record.read_bytes()))
        except (ValueError, UpdateError):
            return None
    return None


def cached(cache, installed, verify=False):
    record = cache / "pending.json"
    if not record.exists():
        return {"status": "idle"}
    release = manifest(record.read_bytes())
    path = package_path(cache, release)
    if release["build"] <= installed:
        path.unlink(missing_ok=True)
        record.unlink(missing_ok=True)
        return {"status": "idle"}
    if not intact(path, release):
        raise UpdateError("İndirilen paket değişmiş veya eksik. Güncellemeleri yeniden denetle.")
    if verify:
        inspect_package(path, release)
    return ready(release, path)


def check(cache, installed, fetch=refresh_channel):
    repo = cache / "channel.git"
    commit = fetch(repo)
    if not re.fullmatch(r"[0-9a-f]{40,64}", commit):
        raise UpdateError("Güncelleme yayını doğrulanamadı.")
    entry = commit + ":latest.json"
    if int(git(repo, "cat-file", "-s", entry)) > 8192:
        raise UpdateError("Güncelleme kaydı fazla büyük.")
    release = manifest(git(repo, "cat-file", "blob", entry))
    previous = previous_package(cache)
    pointer = cache / "pending.json"
    if release["build"] <= installed:
        if previous:
            previous.unlink(missing_ok=True)
        pointer.unlink(missing_ok=True)
        return {"status": "current", "version": release["version"], "build": release["build"]}
    target = package_path(cache, release)
    blob = commit + ":" + PACKAGE
    if int(git(repo, "cat-file", "-s", blob)) != release["bytes"]:
        raise UpdateError("Yayımlanmış paket boyutu kayıtla eşleşmedi.")
    if not intact(target, release):
        with tempfile.TemporaryDirectory(dir=cache, prefix=".indir-") as temp:
            partial = Path(temp) / PACKAGE
            with partial.open("xb") as output:
                git(repo, "cat-file", "blob", blob, output=output)
            if not intact(partial, release):
                raise UpdateError("Paketin SHA-256 özeti eşleşmedi. İndirme kabul edilmedi.")
            inspect_package(partial, release)
            partial.replace(target)
    with tempfile.NamedTemporaryFile(dir=cache, delete=False) as output:
        new_record = Path(output.name)
        try:
            output.write(json.dumps(release).encode())
            output.flush()
            os.fsync(output.fileno())
            os.replace(new_record, pointer)
        finally:
            new_record.unlink(missing_ok=True)
    if previous and previous != target:
        previous.unlink(missing_ok=True)
    return ready(release, target)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["cached", "check", "verify"])
    parser.add_argument("cache", type=Path)
    parser.add_argument("build", type=int)
    args = parser.parse_args()
    try:
        if args.build <= 0:
            raise UpdateError("Kurulu Kuyruk sürümü okunamadı.")
        args.cache.mkdir(mode=0o700, parents=True, exist_ok=True)
        with (args.cache / "update.lock").open("a+b") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            result = check(args.cache, args.build) if args.mode == "check" else cached(args.cache, args.build, args.mode == "verify")
    except UpdateError as exc:
        result = {"status": "error", "message": str(exc)}
    except (OSError, ValueError, plistlib.InvalidFileException, subprocess.SubprocessError):
        result = {"status": "error", "message": "Güncelleme paketi okunamadı veya doğrulanamadı. Yeniden denetle."}
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main()
