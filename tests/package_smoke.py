"""Build the actual distribution and consume it offline from a fresh module."""
import json
from pathlib import Path, PurePosixPath
import re
import shutil
import subprocess
import tempfile
from zipfile import ZipFile


ROOT = Path(__file__).resolve().parents[1]


def main():
    module = (ROOT / "moon.mod").read_text(encoding="utf8")
    version = re.search(r'version\s*=\s*"([^"]+)"', module)[1]
    archive = ROOT / "_build" / "publish" / f"huahai29-moonclocksync-{version}.zip"
    subprocess.run(["moon", "package", "--frozen"], cwd=ROOT, timeout=180, check=True)
    with tempfile.TemporaryDirectory(prefix="mcs-consumer-") as temp:
        workspace = Path(temp)
        library = workspace / "library"
        consumer = workspace / "consumer"
        with ZipFile(archive) as package:
            names = package.namelist()
            assert len(set(names)) == len(names) and package.testzip() is None
            for name in names:
                parts = PurePosixPath(name).parts
                assert parts and not name.startswith("/") and "\\" not in name and ":" not in name
                assert ".." not in parts and parts[0] not in {"_build", ".git", "tests", "scripts", "artifacts"}
                assert package.read(name) == (ROOT / name).read_bytes(), name
            assert {"moon.mod", "moon.pkg", "README.md", "LICENSE", "pkg.generated.mbti"} <= set(names)
            assert {"planning.mbt", "drift.mbt", "cmd/main/plan.mbt", "examples/audit/main.mbt"} <= set(names)
            package.extractall(library)
        consumer.mkdir()
        for filename in ("main.mbt", "moon.pkg"):
            shutil.copyfile(library / "examples" / "audit" / filename, consumer / filename)
        (workspace / "moon.work").write_text('members = ["library", "consumer"]\n', encoding="utf8")
        (consumer / "moon.mod").write_text(
            'name = "example/consumer"\nversion = "0.1.0"\n'
            f'import {{ "huahai29/moonclocksync@{version}" }}\n', encoding="utf8")
        for target in ("wasm-gc", "js"):
            completed = subprocess.run(["moon", "run", ".", "--target", target, "--frozen"],
                                       cwd=consumer, capture_output=True, text=True, encoding="utf8", timeout=180)
            if completed.returncode:
                raise RuntimeError(completed.stderr)
            data = json.loads(completed.stdout)
            assert data["version"] == version and data["near"] == "passed"
            assert data["markers"] == 191 and data["guidance"]["max_distance_s"] == 20
            assert data["gap"] == data["overall"] == "insufficient"
            assert abs(data["worst_ms"] - 2.45) < 1e-12, data
            print(f"Fresh {target} consumer of {archive.name} passed ({len(names)} entries)")


if __name__ == "__main__":
    main()
