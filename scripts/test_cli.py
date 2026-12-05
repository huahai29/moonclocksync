"""Exercise the public CLI in an isolated directory using the installed SDK."""

import csv
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
REFERENCE = ROOT / "examples" / "reference.csv"
DEVICE = ROOT / "examples" / "device.csv"


class CliTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="moonclocksync-cli-")
        self.addCleanup(temp.cleanup)
        self.work = Path(temp.name)

    def run_cli(self, *args, status=0, env=None):
        result = subprocess.run(
            ["moon", "run", "--target", "js", "cmd/main", "--", *map(str, args)],
            cwd=ROOT, capture_output=True, encoding="utf-8", env=env, timeout=90,
        )
        self.assertEqual(result.returncode, status, result.stderr)
        return result

    def json_cli(self, *args, **kwargs):
        return json.loads(self.run_cli(*args, **kwargs).stdout)

    def emit(self, name, header, rows):
        path = self.work / name
        with path.open("w", encoding="utf-8", newline="") as handle:
            writer = csv.writer(handle)
            writer.writerow(header)
            writer.writerows(rows)
        return path

    def test_version_and_invalid_options(self):
        version = self.run_cli("--version").stdout.strip()
        module = (ROOT / "moon.mod").read_text(encoding="utf-8")
        self.assertEqual(version, re.search(r'version\s*=\s*"([^"]+)"', module)[1])
        self.run_cli("align", "--auto", REFERENCE, "--piecewise", DEVICE, self.work / "unused.csv", status=2)
        self.run_cli("verify", REFERENCE, "--config", status=2)
        self.assertFalse((self.work / "unused.csv").exists())

    def test_alignment_protects_output_and_can_reuse_report(self):
        output = self.work / "timeline.csv"
        alignment = self.run_cli("align", REFERENCE, DEVICE, output)
        original = output.read_bytes()
        self.run_cli("align", REFERENCE, DEVICE, output, status=2)
        self.assertEqual(output.read_bytes(), original)
        report_path = self.work / "alignment.json"
        report_path.write_text(alignment.stdout, encoding="utf-8")
        reused = self.work / "applied.csv"
        applied = self.json_cli("apply", report_path, DEVICE, reused)
        with reused.open(encoding="utf-8", newline="") as handle:
            rows = list(csv.DictReader(handle))
        with output.open(encoding="utf-8", newline="") as handle:
            original_device_rows = [r for r in csv.DictReader(handle) if r["source"] == "device"]
        self.assertEqual(applied["applied_rows"], len(rows))
        self.assertEqual(rows, original_device_rows)
        event_only = self.emit("events.csv", ["device_time_s", "event"], [(25.01, "phase A")])
        event_out = self.work / "events-applied.csv"
        event_applied = self.json_cli("apply", report_path, event_only, event_out)
        self.assertEqual(event_applied["applied_rows"], 1)
        with event_out.open(encoding="utf-8", newline="") as handle:
            event_rows = list(csv.DictReader(handle))
        self.assertEqual(len(event_rows), 1)
        self.assertEqual(event_rows[0]["pulse_id"], "")
        self.assertEqual(event_rows[0]["event"], "phase A")

    def test_explicit_portable_output_still_refuses_overwrite(self):
        preload = self.work / "no-links.cjs"
        preload.write_text(
            "require('node:fs').linkSync = () => { const e = Error(); "
            "e.code = 'ENOTSUP'; throw e; };",
            encoding="utf-8",
        )
        env = {**os.environ, "NODE_OPTIONS": f'--require "{preload.as_posix()}"'}
        output = self.work / "portable.csv"
        result = self.run_cli("align", REFERENCE, DEVICE, output, status=2, env=env)
        self.assertIn("--portable-output", result.stderr)
        self.assertFalse(output.exists())
        self.json_cli("align", REFERENCE, "--portable-output", DEVICE, output, env=env)
        data = output.read_bytes()
        self.run_cli("align", REFERENCE, DEVICE, output, "--portable-output", status=2, env=env)
        self.assertEqual(output.read_bytes(), data)

    def test_malformed_csv_config_and_model(self):
        invalid = self.work / "invalid.csv"
        invalid.write_bytes(b"pulse_id,device_time_s\nx,\xff\n")
        self.run_cli("verify", REFERENCE, invalid, status=2)
        oversized = self.work / "oversized.csv"
        with oversized.open("wb") as handle:
            handle.truncate(8 * 1024 * 1024 + 1)
        self.assertIn("8 MiB", self.run_cli("verify", REFERENCE, oversized, status=2).stderr)
        model = self.work / "model.json"
        model.write_text('{"rate":0,"device_origin_s":0,"reference_origin_s":0}', encoding="utf-8")
        self.run_cli("apply", model, DEVICE, self.work / "no.csv", status=2)
        self.assertFalse((self.work / "no.csv").exists())
        options = self.work / "typo.json"
        options.write_text('{"window_counts":8}', encoding="utf-8")
        self.assertIn("Unknown option", self.run_cli("verify", "--config", options, REFERENCE, DEVICE, status=2).stderr)

    def test_edge_reports_and_insufficient_pairs(self):
        reference = self.emit("reference.csv", ["device_time_s"], ((i,) for i in range(30)))
        device = self.emit("device.csv", ["device_time_s"], ((i + 5,) for i in range(30)))
        anchors = self.emit("anchors.csv", ["reference_pulse", "device_pulse"], [(1, 1), (30, 30)])
        result = self.json_cli("verify-edges", reference, "--refine", device, anchors,
                               "--max-rate-ppm", 100000, 5)
        self.assertEqual(result["matching"]["inferred_pairs"], 28)
        self.assertEqual(result["verification"]["matched_pulses"], 30)
        self.assertEqual(result["matching"]["intervals"][0]["rate_ppm"], 0)
        skipped = self.work / "skipped.csv"
        bad = self.run_cli("align-edges", reference, device, anchors, 100000, skipped, status=2)
        self.assertIn("at least three pairs", bad.stderr)
        self.assertFalse(skipped.exists())


if __name__ == "__main__":
    unittest.main()
