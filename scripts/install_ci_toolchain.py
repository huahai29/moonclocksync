"""Install the exact x64 SDK on an ephemeral CI runner, without remote scripts."""

import hashlib
import os
from pathlib import Path
import platform
import subprocess
import tempfile
import zipfile
import tarfile
import stat
from pathlib import PurePosixPath, PureWindowsPath

VERSION = "1.0.0-rc3+59b6157b9"
BASE = "https://cli.moonbitlang.com"
# Review all four artifacts together when updating .moonbit-version.
# Entries are SHA-256 of the SDK archive and of the matching core archive.
PINS = {
    "linux": (
        "578dae6dfa7abb5d2a3e7c5072457daeacfeb0ae025623a987a576d43cc10e74",
        "29b5deb23d0deee17dfac59f71a68e74df41d5c6fc3a94a8029a50404c88c5e8",
    ),
    "windows": (
        "185e2d51d0e8f64fbd08b78927f5f3ef10c88b7207adcb3771ecd3222edae1b2",
        "c296c4cc51ad9f683c655687c7675af5aee628d781f499fe08b64330d9dc01ff",
    ),
}


def download(url, path, expected):
    subprocess.run([
        "curl", "--disable", "--fail", "--silent", "--show-error", "--location",
        "--proto", "=https", "--proto-redir", "=https", "--max-time", "300",
        "--retry", "2", "--max-redirs", "4", "--retry-max-time", "300", "--max-filesize", str(256 * 1024 * 1024),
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
            for member in archive.infolist():
                name = member.filename
                posix, windows = PurePosixPath(name), PureWindowsPath(name)
                if (windows.drive or windows.root or ".." in windows.parts or ".." in posix.parts
                        or ":" in name or stat.S_ISLNK(member.external_attr >> 16)):
                    raise ValueError("Unsafe toolchain ZIP member")
            archive.extractall(target)
    else:
        with tarfile.open(path, "r:gz") as archive:
            # Python's data filter also validates link destinations at extraction.
            if not hasattr(tarfile, "data_filter"):
                raise RuntimeError("Toolchain installation needs Python tarfile.data_filter")
            archive.extractall(target, filter="data")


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
