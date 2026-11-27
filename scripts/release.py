#!/usr/bin/env python3
"""Build a native installer and stage or publish the macOS update channel."""
import argparse
import hashlib
import json
from pathlib import Path
import platform
import plistlib
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CHANNEL = "refs/heads/updates"
IDENTIFIER = "com.aserdargun.kuyruk.pkg"


def git(*args, data=None):
    return subprocess.check_output(["git", "-C", str(ROOT), *args], input=data).decode().strip()


def ref(name):
    result = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "--verify", "--quiet", name],
                            capture_output=True, text=True)
    return result.stdout.strip() if result.returncode == 0 else None


def channel_parent():
    local, remote = ref(CHANNEL), ref("refs/remotes/origin/updates")
    if local and remote and local != remote:
        if subprocess.run(["git", "-C", str(ROOT), "merge-base", "--is-ancestor", remote, local]).returncode == 0:
            return local
        if subprocess.run(["git", "-C", str(ROOT), "merge-base", "--is-ancestor", local, remote]).returncode:
            raise SystemExit("Yerel ve uzak updates geçmişi ayrışmış. Yayımdan önce dalları kontrol et.")
        return remote
    return local or remote


def make_package(app, output):
    with tempfile.TemporaryDirectory(prefix="kuyruk-release-") as dirname:
        stage = Path(dirname)
        root = stage / "root"
        root.mkdir()
        subprocess.run(["ditto", "--norsrc", "--noextattr", str(app), str(root / "Kuyruk.app")], check=True)
        subprocess.run(["codesign", "--verify", "--strict", str(root / "Kuyruk.app")], check=True)
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        version = info["CFBundleShortVersionString"]
        if info["CFBundleIdentifier"] != "com.aserdargun.Sira" or not re.fullmatch(r"[0-9]{1,5}(?:\.[0-9]{1,5}){1,2}", version):
            raise SystemExit("Paket kimliği veya sürümü geçersiz.")
        architectures = subprocess.check_output(["/usr/bin/lipo", "-archs", str(app / "Contents/MacOS/Kuyruk")], text=True).split()
        if "arm64" not in architectures:
            raise SystemExit("Uygulamada Apple Silicon çalıştırılabilir dosyası bulunamadı.")
        props = stage / "components.plist"
        subprocess.run(["pkgbuild", "--analyze", "--root", str(root), str(props)], check=True)
        components = plistlib.loads(props.read_bytes())
        for component in components:
            component["BundleIsRelocatable"] = False
        props.write_bytes(plistlib.dumps(components))
        subprocess.run(["pkgbuild", "--root", str(root), "--component-plist", str(props),
                        "--install-location", "/Applications", "--identifier", IDENTIFIER, "--version", version,
                        str(stage / "KuyrukComponent.pkg")], check=True)
        distribution = stage / "Distribution.xml"
        distribution.write_text(f"""<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
  <title>Kuyruk {version}</title>
  <domains enable_anywhere="false" enable_currentUserHome="true" enable_localSystem="true"/>
  <options customize="never" require-scripts="false" hostArchitectures="arm64"/>
  <choices-outline><line choice="kuyruk"/></choices-outline>
  <choice id="kuyruk" visible="false"><pkg-ref id="{IDENTIFIER}"/></choice>
  <pkg-ref id="{IDENTIFIER}" version="{version}">KuyrukComponent.pkg</pkg-ref>
  <pkg-ref id="{IDENTIFIER}"><must-close><app id="{info['CFBundleIdentifier']}"/></must-close></pkg-ref>
</installer-gui-script>
""")
        subprocess.run(["productbuild", "--distribution", str(distribution), "--package-path", str(stage), str(output)], check=True)
    return info


def write_channel(package, record, parent):
    encoded = (json.dumps(record, indent=2, ensure_ascii=False) + "\n").encode()
    (package.parent / "latest.json").write_bytes(encoded)
    archive = git("hash-object", "-w", str(package))
    pointer = git("hash-object", "-w", "--stdin", data=encoded)
    tree = git("mktree", data=f"100644 blob {archive}\tKuyruk.pkg\n100644 blob {pointer}\tlatest.json\n".encode())
    args = ["commit-tree", tree]
    if parent:
        args += ["-p", parent]
    commit = git(*args, "-m", "Kuyruk " + record["version"] + " macOS güncellemesi")
    git("update-ref", CHANNEL, commit, ref(CHANNEL) or "0" * 40)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="Kuyruk.pkg ve latest.json için çıktı dizini")
    parser.add_argument("--push", action="store_true", help="main ve updates dallarını özel GitHub deposuna yayımla")
    args = parser.parse_args()
    if git("branch", "--show-current") != "main" or git("status", "--porcelain"):
        raise SystemExit("Önce main dalındaki kaynak değişikliklerini commit et.")
    if args.push:
        remote = git("remote", "get-url", "--push", "origin").removesuffix(".git")
        if remote not in ("https://github.com/aserdargun/kuyruk-macos", "git@github.com:aserdargun/kuyruk-macos",
                          "ssh://git@github.com/aserdargun/kuyruk-macos"):
            raise SystemExit("origin aserdargun/kuyruk-macos deposunu göstermeli.")
        if git("ls-remote", "--heads", "origin", CHANNEL):
            git("fetch", "--no-tags", "origin", CHANNEL + ":refs/remotes/origin/updates")
    destination = args.directory.expanduser().resolve()
    destination.mkdir(parents=True, exist_ok=True)
    package = destination / "Kuyruk.pkg"
    source = git("rev-parse", "HEAD")
    parent = channel_parent()
    previous = json.loads(git("show", parent + ":latest.json")) if parent else {}
    build = int(plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())["CFBundleVersion"])
    if previous.get("source") == source:
        with package.open("wb") as stream:
            subprocess.run(["git", "-C", str(ROOT), "cat-file", "blob", parent + ":Kuyruk.pkg"], stdout=stream, check=True)
        (destination / "latest.json").write_text(git("show", parent + ":latest.json") + "\n")
        git("update-ref", CHANNEL, parent, ref(CHANNEL) or "0" * 40)
    else:
        if build <= previous.get("build", 0):
            raise SystemExit("Yeni sürüm için CFBundleVersion değerini artır.")
        if platform.system() != "Darwin" or platform.machine() != "arm64":
            raise SystemExit("Kuyruk dağıtım paketini bir Apple Silicon Mac’te derle.")
        with tempfile.TemporaryDirectory(prefix="kuyruk-build-") as built:
            subprocess.run([str(ROOT / "scripts/build-app.sh"), built], check=True)
            info = make_package(Path(built) / "Kuyruk.app", package)
        record = dict(schema=1, bundle=info["CFBundleIdentifier"], version=info["CFBundleShortVersionString"],
                      build=build, bytes=package.stat().st_size, sha256=hashlib.sha256(package.read_bytes()).hexdigest(), source=source)
        write_channel(package, record, parent)
    if args.push:
        git("push", "--atomic", "origin", "refs/heads/main:refs/heads/main", CHANNEL + ":" + CHANNEL)
    print(package)


if __name__ == "__main__":
    main()
