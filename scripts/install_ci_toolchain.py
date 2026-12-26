"""Install the exact x64 SDK on an ephemeral CI runner, without remote scripts."""

import hashlib
import os
from pathlib import Path
import platform
import subprocess
import tempfile
import zipfile

VERSION = "1.0.0-rc1+3c0520448"
BASE = "https://cli.moonbitlang.com"
# Review all four artifacts together when updating .moonbit-version.
# Entries are SHA-256 of the SDK archive and of the matching core archive.
PINS = {
    "linux": (
        "113527a9037fe12e463e6ac1e7698116bf703730243096328e4ac7e2774307c0",
        "a3f7d82f1195e28ad9aad7b9b8b4cbca490cbf8146b306a376ea3beba4173751",
    ),
    "windows": (
        "6f2d0b32a2327decbcee14b39bd037c831ab055b6faf5bb9d1afe5db28fda0ab",
        "77e1b9c73a9aba7bfa7a5c06687ba7ab2335305c8328e168bdc25d9f6237a08c",
    ),
}


def download(url, path, expected):
    subprocess.run([
        "curl", "--disable", "--fail", "--silent", "--show-error", "--location",
        "--proto", "=https", "--proto-redir", "=https", "--max-time", "300",
        "--retry", "2", "--max-filesize", str(256 * 1024 * 1024),
        "--output", str(path), url,
    ], check=True)
    digest = hashlib.sha256()
    with path.open("rb") as src:
        for chunk in iter(lambda: src.read(1024 * 1024), b""):
            digest.update(chunk)
    if digest.hexdigest() != expected:
        raise ValueError(f"MoonBit SHA-256 mismatch: {url}")


def unpack(path, target):
    target.mkdir(exist_ok=True)
    if path.suffix == ".zip":
        with zipfile.ZipFile(path) as archive:
            archive.extractall(target)
    else:
        subprocess.run(["tar", "-xzf", path, "-C", target], check=True)


def install(home, system, version):
    if version != VERSION or system not in PINS:
        raise ValueError(f"No reviewed MoonBit hashes for {system} {version}")
    version = version.replace("+", "%2B")
    sdk_hash, core_hash = PINS[system]
    suffix = "zip" if system == "windows" else "tar.gz"
    with tempfile.TemporaryDirectory(dir=home) as tmp:
        sdk = Path(tmp) / f"moonbit-{system}-x86_64.{suffix}"
        core = Path(tmp) / f"core-{version}.{suffix}"
        download(f"{BASE}/binaries/{version}/{sdk.name}", sdk, sdk_hash)
        download(f"{BASE}/cores/{core.name}", core, core_hash)
        # Nothing is extracted or executed until both artifacts pass.
        unpack(sdk, home)
        unpack(core, home / "lib")

    tools = home / "bin"
    moon = tools / ("moon.exe" if system == "windows" else "moon")
    if system == "linux":
        for tool in [*tools.iterdir(), tools / "internal" / "tcc"]:
            if tool.is_file():
                tool.chmod(tool.stat().st_mode | 0o111)
    env = dict(os.environ, MOON_HOME=str(home), PATH=str(tools) + os.pathsep + os.environ["PATH"])
    for args in [["--all"], ["--target", "wasm-gc", "--quiet"]]:
        subprocess.run([moon, "bundle", "--warn-list", "-a", *args],
                       cwd=home / "lib/core", env=env, check=True)


def main():
    if platform.machine().lower() not in ("amd64", "x86_64"):
        raise ValueError("CI archives are pinned for x86_64 only")
    version = (Path(__file__).resolve().parents[1] / ".moonbit-version").read_text().strip()
    home = Path(tempfile.mkdtemp(prefix="mcs-sdk-", dir=os.environ["RUNNER_TEMP"]))
    install(home, platform.system().lower(), version)
    with open(os.environ["GITHUB_ENV"], "a", encoding="utf-8") as env:
        print(f"MOON_HOME={home}", file=env)
    with open(os.environ["GITHUB_PATH"], "a", encoding="utf-8") as paths:
        print(home / "bin", file=paths)


if __name__ == "__main__":
    main()
