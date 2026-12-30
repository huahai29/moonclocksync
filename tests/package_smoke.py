"""Build the actual distribution and consume it offline from a fresh module."""
import json
import posixpath
from pathlib import Path, PurePosixPath
import re
import shutil
import subprocess
import tempfile
from urllib.parse import unquote, urlsplit
from zipfile import ZipFile

if not __debug__:
    raise RuntimeError("Tests require Python assertions. Remove -O and PYTHONOPTIMIZE.")


ROOT = Path(__file__).resolve().parents[1]


def check_document_links(package, names):
    """Resolve local Markdown paths against the ZIP, not the source checkout."""
    files = set(names)
    folders = {parent.as_posix() for name in files for parent in PurePosixPath(name).parents}
    checked = 0
    for name in sorted(files):
        if not name.endswith(".md"):
            continue
        markdown = package.read(name).decode("utf8")
        for target in re.findall(r"\]\(([^)]+)\)", markdown):
            link = urlsplit(target.strip())
            if link.scheme or link.netloc:
                continue
            path = posixpath.normpath(posixpath.join(posixpath.dirname(name), unquote(link.path)))
            if not link.path:
                path = name
            if link.fragment and path.endswith(".md") and path in files:
                headings = {re.sub(r"[^\w -]", "", item.lower()).replace(" ", "-")
                            for item in re.findall(r"^#{1,6} +(.+)$", package.read(path).decode("utf8"), re.M)}
                if unquote(link.fragment) not in headings:
                    raise ValueError(f"Broken package anchor in {name}: {target}")
            if path not in files and path not in folders:
                raise ValueError(f"Broken package link in {name}: {target}")
            checked += 1
    print(f"Verified {checked} local Markdown links in the package")


def check_distribution(names):
    """A loose ignore rule must not ship a user's CSV, report or local bundle."""
    required = {
        ".moonbit-version", "LICENSE", "moon.mod", "moon.pkg", "README.md", "pkg.generated.mbti",
        "CHANGELOG.md", "CONTRIBUTING.md", "ROADMAP.md", "THIRD_PARTY_NOTICES.md",
        "cmd/main/moon.pkg", "cmd/main/pkg.generated.mbti",
    }
    for pattern in ("*.mbt", "cmd/main/*.mbt", "docs/*.md"):
        required.update(path.relative_to(ROOT).as_posix() for path in ROOT.glob(pattern) if path.is_file() and not re.search(r"_(?:bb|wb)?test\.mbt$", path.name))
    # Example data and entry points are individually opted in. A new fixture
    # should be reviewed, never inferred from all CSV files in a directory.
    for line in (ROOT / ".moonignore").read_text(encoding="utf8").splitlines():
        if line.startswith("!/examples/") and not line.endswith("/"):
            required.add(line[2:])
    actual = set(names)
    if actual != required:
        raise ValueError(f"Unexpected distribution contents: extra={sorted(actual - required)}, "
                         f"missing={sorted(required - actual)}")
    print(f"Verified {len(actual)} distribution entries")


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
            check_distribution(names)
            assert len(set(names)) == len(names) and package.testzip() is None
            for name in names:
                parts = PurePosixPath(name).parts
                assert parts and not name.startswith("/") and "\\" not in name and ":" not in name
                assert ".." not in parts and parts[0] not in {"_build", ".git", ".github", ".moon", ".mooncakes", "tests", "scripts", "artifacts"}
                assert package.read(name) == (ROOT / name).read_bytes(), name
            assert {"moon.mod", "moon.pkg", "README.md", "LICENSE", "pkg.generated.mbti"} <= set(names)
            assert {"planning.mbt", "drift.mbt", "cmd/main/plan.mbt", "examples/audit/main.mbt"} <= set(names)
            assert {"conversion.mbt", "timeline.mbt", "examples/stream/main.mbt",
                    "examples/stream/moon.pkg", "THIRD_PARTY_NOTICES.md"} <= set(names)
            assert {"network.mbt", "network_graph.mbt", "network_csv.mbt", "examples/network/main.mbt",
                    "examples/network-marks.csv", "examples/network-queries.csv", "cmd/main/receipt.mbt",
                    "cmd/main/network_report.mbt", "cmd/main/report_style.mbt"} <= set(names)
            assert {"joint.mbt", "joint_batch.mbt", "cmd/main/sync_summary.mbt", "joint_bounds.mbt", "joint_csv.mbt", "joint_diagnostics.mbt",
                    "examples/sync/main.mbt", "examples/sync-marks.csv", "examples/sync-events.csv",
                    "examples/sync-faults.csv", "cmd/main/joint_report.mbt"} <= set(names)
            assert {"joint_snapshot.mbt", "joint_evidence.mbt", "cmd/main/trace_sync.mbt",
                    "examples/snapshot/main.mbt", "examples/snapshot/moon.pkg",
                    "cmd/main/demo.mbt", "examples/sync-demo-fault.csv"} <= set(names)
            assert {"alignment.mbt", "examples/align/main.mbt", "examples/align/moon.pkg",
                    "cmd/main/help.mbt", "cmd/main/help_commands.mbt", "cmd/main/report_output.mbt",
                    "cmd/main/bundle.mbt", "cmd/main/bundle_fs.mbt",
                    "cmd/main/staging_inspect.mbt", "cmd/main/staging_owner.mbt"} <= set(names)
            check_document_links(package, names)
            package.extractall(library)
        consumer.mkdir()
        (workspace / "moon.work").write_text('members = ["library", "consumer"]\n', encoding="utf8")
        (consumer / "moon.mod").write_text(
            'name = "example/consumer"\nversion = "0.1.0"\n'
            f'import {{ "huahai29/moonclocksync@{version}" }}\n', encoding="utf8")
        for example in ("library", "audit", "stream", "network", "sync", "snapshot", "align"):
            for filename in ("main.mbt", "moon.pkg"):
                shutil.copyfile(library / "examples" / example / filename, consumer / filename)
            targets = ("wasm-gc", "js") if example == "audit" else ("wasm-gc", "js", "wasm", "native")
            for target in targets:
                completed = subprocess.run(["moon", "run", ".", "--target", target, "--frozen"],
                                           cwd=consumer, capture_output=True, text=True, encoding="utf8", timeout=180)
                if completed.returncode:
                    raise RuntimeError(completed.stderr)
                if example == "library":
                    lines = completed.stdout.splitlines()
                    if (not lines or lines[0] != "MoonClockSync " + version
                            or not any(line.startswith("worst_pulse=v4 ") for line in lines)):
                        raise ValueError("Incomplete library demo")
                    print(f"Fresh {target} library example passed")
                    continue
                data = json.loads(completed.stdout)
                assert data["version"] == version
                if example == "audit":
                    assert data["near"] == "passed"
                    assert data["markers"] == 191 and data["guidance"]["max_distance_s"] == 20
                    assert data["gap"] == data["overall"] == "insufficient"
                    assert abs(data["worst_ms"] - 2.45) < 1e-12, data
                elif example == "align":
                    assert data["status"] == "passed" and data["aligned_s"] == 17
                    assert data["worst_error_ms"] == 0.2
                    assert data["tighter_status"] == "insufficient" and data["tighter_blocked"] is True
                elif example == "snapshot":
                    assert data["near"]["status"] == "passed"
                    assert data["near"]["aligned_time_s"] == 107
                    assert data["near"]["worst_error_ms"] == 0.55
                    assert data["far"]["status"] == "insufficient"
                    assert data["far"]["worst_error_ms"] == 1.55
                    assert data["lower_path"][0]["clock"] == data["upper_path"][-1]["clock"] == "Camera"
                    assert data["lower_path"][-1]["clock"] == data["upper_path"][0]["clock"] == "PLC"
                elif example == "sync":
                    assert data["sync"]["status"] == "passed"
                    assert data["sync"]["events"][1]["aligned_time_s"] == 107
                    assert data["sync"]["events"][1]["worst_error_ms"] == 0.55
                elif example == "network":
                    assert data["delay"]["status"] == "passed"
                    assert abs(data["delay"]["lower_ms"] - 4.69975) < 1e-12
                    assert abs(data["delay"]["upper_ms"] - 5.30025) < 1e-12
                else:
                    assert data["aligned_s"] == [17, 13, 17] and data["original_s"] == [5, 1, 5]
                    assert data["csv_code_units"] > 0
                print(f"Fresh {target} {example} consumer of {archive.name} passed ({len(names)} entries)")

        # Compile the exact README fragment with the packaged example's inputs.
        readme = (library / "README.md").read_text(encoding="utf8")
        snippet, = re.findall(r"^\x60{3}moonbit\n(.*?)^\x60{3}$", readme, re.M | re.S)
        example = (library / "examples/align/main.mbt").read_text(encoding="utf8")
        prefix, rest = example.split("  let result = @clock.align_logs(", 1)
        entry = rest[rest.index("fn main {"):]
        (consumer / "main.mbt").write_text(
            prefix + "  let output = StringBuilder()\n" + snippet +
            '  assert_true(output.to_string().contains("17,device,5,,frame\\n"))\n'
            '  Json(true)\n}\n\n///|\n' + entry, encoding="utf8")
        proof = subprocess.run(["moon", "run", ".", "--target", "wasm-gc", "--frozen"],
                               cwd=consumer, capture_output=True, text=True, encoding="utf8", timeout=180)
        if proof.returncode:
            raise RuntimeError(proof.stderr)
        assert json.loads(proof.stdout) is True
        print("README alignment fragment passed in a fresh consumer")


if __name__ == "__main__":
    main()
