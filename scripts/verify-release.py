"""Release gate for all six direct-download packages, run on the GitHub runner."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
import zipfile

ANDROID_SIGNER = "9ca797b1ddf906d8c9213cf00e7f289898e995b7e656ee641ea7f3cd9aa63ea1"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def packages(version):
    require(re.fullmatch(r"\d+\.\d+\.\d+", version), "Invalid version")
    app = "DwoAgent-" + re.escape(version)
    return {
        "windows-x64": r"DwoAgent-setup-x64-\d{8}-\d+\.exe",
        "windows-arm64": r"DwoAgent-setup-arm64-\d{8}-\d+\.exe",
        "linux-x64": app + r"-linux-x64\.deb",
        "linux-arm64": app + r"-linux-arm64\.deb",
        "macos-arm64": app + r"-macos-arm64-\d+-\d+\.dmg",
        "android-arm64": app + r"-android-arm64\.apk",
    }


def inventory(release, version):
    require(release["draft"] and not release["prerelease"] and
            release["tag_name"] == "v" + version, "Not the requested stable draft")
    assets = {a["name"]: a for a in release["assets"]}
    expected = packages(version)
    require(len(assets) == len(release["assets"]) == 2 * len(expected),
            "Expected exactly six installers and six checksum files")
    names = {}
    for key, pattern in expected.items():
        matches = [name for name in assets if re.fullmatch(pattern, name)]
        require(len(matches) == 1 and matches[0] + ".sha256" in assets, f"Missing pair for {key}")
        name = names[key] = matches[0]
        require(assets[name]["size"] > 0 and 0 < assets[name + ".sha256"]["size"] <= 512,
                f"Unexpected size for {key}")
    for a in assets.values():
        require(a["state"] == "uploaded" and isinstance(a["id"], int) and
                re.fullmatch(r"sha256:[a-f0-9]{64}", a.get("digest") or ""),
                "An asset is not fully uploaded or has no GitHub SHA-256 digest")
    return names, assets


def get_asset(base, item, folder):
    dest = folder / item["name"]
    for attempt in range(3):
        with dest.open("wb") as out:
            result = subprocess.run(["gh", "api", "-H", "Accept: application/octet-stream",
                                     f"{base}/assets/{item['id']}"], stdout=out)
        if result.returncode == 0 and dest.stat().st_size == item["size"]:
            break
        if attempt == 2:
            raise RuntimeError(f"Download failed for {dest.name}")
        time.sleep(2 ** attempt)
    with dest.open("rb") as src:
        digest = hashlib.file_digest(src, "sha256").hexdigest()
    require("sha256:" + digest == item["digest"], f"GitHub digest mismatch for {dest.name}")
    return dest, digest


def check_sidecar(name, digest, text):
    require(re.fullmatch(re.escape(digest) + r" [ *]" + re.escape(name) + r"\r?\n?", text),
            f"Invalid checksum file for {name}")


def check_apk(path, version, build):
    tools = Path(os.environ["ANDROID_HOME"]) / "build-tools" / "36.0.0"
    info = subprocess.check_output([tools / "aapt", "dump", "badging", path], text=True)
    require(f"package: name='com.dwoagent.mobile' versionCode='{2000 + build}' "
            f"versionName='{version}'" in info, "Unexpected Android ID or version")
    require("application-debuggable" not in info and
            "uses-permission: name='android.permission.REQUEST_INSTALL_PACKAGES'" in info and
            "native-code: 'arm64-v8a'" in info.splitlines(), "Unexpected Android build or ABI")
    cert = subprocess.check_output([tools / "apksigner", "verify", "--print-certs", path], text=True)
    require(re.findall(r"Signer #\d+ certificate SHA-256 digest: (\w+)", cert) == [ANDROID_SIGNER],
            "Wrong Android signing certificate")
    with zipfile.ZipFile(path) as z:
        native = {n for n in z.namelist() if n.startswith("lib/") and n.endswith(".so")}
        require({n.split("/")[1] for n in native} == {"arm64-v8a"} and
                {"lib/arm64-v8a/libdwo_connect.so", "lib/arm64-v8a/libapp.so",
                 "lib/arm64-v8a/libflutter.so"} <= native and z.testzip() is None,
                "Invalid APK contents")
    print(f"Android verified: {version} ({2000 + build}), ARM64, production signer")


def verify(release_id, version):
    require(release_id.isdigit(), "Invalid release id")
    base = "repos/" + os.environ["GITHUB_REPOSITORY"] + "/releases"
    build_line = re.search(r"(?m)^version: (\d+\.\d+\.\d+)\+(\d+)$",
                           Path("desktop/pubspec.yaml").read_text(encoding="utf-8"))
    require(build_line and build_line[1] == version, "Mismatched public release version")

    def read_draft():
        data = json.loads(subprocess.check_output(["gh", "api", f"{base}/{release_id}"]))
        return inventory(data, version)

    names, assets = read_draft()
    with tempfile.TemporaryDirectory() as directory:
        for key, name in names.items():
            installer, digest = get_asset(base, assets[name], Path(directory))
            checksum, _ = get_asset(base, assets[name + ".sha256"], Path(directory))
            check_sidecar(name, digest, checksum.read_bytes().decode("ascii"))
            if key == "android-arm64":
                check_apk(installer, version, int(build_line[2]))
            elif key.startswith("linux-"):
                arch = "amd64" if key == "linux-x64" else "arm64"
                def field(name):
                    return subprocess.check_output(["dpkg-deb", "-f", installer, name], text=True).strip()
                require(field("Architecture") == arch and field("Package") == "dwoagent" and
                        field("Version").startswith(version + "+"), "Wrong Debian package")
            print(f"{digest}  {name}", flush=True)
            installer.unlink()
    _, after = read_draft()
    require({k: (v["id"], v["digest"]) for k, v in after.items()} ==
            {k: (v["id"], v["digest"]) for k, v in assets.items()}, "Draft changed during verification")


if __name__ == "__main__":
    verify(*sys.argv[1:])
