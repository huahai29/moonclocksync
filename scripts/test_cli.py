"""Exercise the public CLI in an isolated directory using the installed SDK."""

import csv
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

if not __debug__:
    raise RuntimeError("Tests require Python assertions. Remove -O and PYTHONOPTIMIZE.")


ROOT = Path(__file__).resolve().parents[1]
REFERENCE = ROOT / "examples" / "reference.csv"
DEVICE = ROOT / "examples" / "device.csv"


class CliTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="moonclocksync-cli-")
        self.addCleanup(temp.cleanup)
        self.work = Path(temp.name).resolve()  # Expand the temp root only, never the paths under test.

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

    def test_duplicate_header_diagnostics_are_bounded_and_single_line(self):
        out = self.work / "unpublished.csv"
        for name in ("x" * 524288, "two\nlines", "normal"):
            path = self.emit("duplicate.csv", ["device_time_s", "event", name, name], [[0, "ok", 1, 2]])
            result = self.run_cli("apply", ROOT / "examples" / "nominal-model.json", path, out, status=2)
            self.assertEqual(result.stdout, "")
            self.assertLess(len(result.stderr), 2048)
            self.assertIn("duplicate CSV header at column 4", result.stderr)
            if name == "normal":
                self.assertIn(name, result.stderr)
            self.assertNotIn("two\nlines", result.stderr)
            self.assertFalse(out.exists())

    def test_gate_failures_have_distinct_exit_codes_and_no_delivery(self):
        fixtures = ROOT / "examples"
        path = self.work / "blocked.csv"
        reference = fixtures / "audit-reference.csv"
        device = fixtures / "audit-device.csv"
        shifted = fixtures / "shifted-model.json"
        events = fixtures / "measurements.csv"
        limits = ["--max-error-ms", 1, "--max-rate-ppm", 100]
        checks = [reference, device, *limits, "--events", events]
        a = fixtures / "session-reference.csv"
        b = fixtures / "session-device.csv"
        for code, command in [
            (3, ["apply", shifted, events, path, "--strict", "--evidence", reference, device, *limits, "--receipt"]),
            (3, ["audit", shifted, *checks, "--independent"]),
            (3, ["explain", shifted, *checks, "--independent", "--event", 1]),
            (4, ["diff", shifted, fixtures / "nominal-model.json", *checks]),
            (4, ["align-sessions", a, b, path, "--strict", "--max-error-ms", 1, "--receipt"]),
            (2, ["align-sessions", DEVICE, b, path]),
            (2, ["verify-edges", fixtures / "edge-reference.csv", fixtures / "edge-device.csv",
                 fixtures / "edge-anchors.csv", 1]),
        ]:
            with self.subTest(command=command[0], code=code):
                output = self.run_cli(*command, status=code)
                if code == 2:
                    self.assertEqual(output.stdout, "")
                else:
                    self.assertNotIn("receipt", json.loads(output.stdout))
                self.assertFalse(path.exists())
                self.assertEqual(list(self.work.iterdir()), [])

    def test_explain_validates_the_number_before_loading_inputs(self):
        args = ["explain", "missing.json", "a.csv", "b.csv", "--max-error-ms", "1"]
        for invalid in ["0", "-5", "+1", "1_0", "1.5", "2147483648", "１", ""]:
            result = self.run_cli(*args, "--event", invalid, status=2)
            self.assertIn("--event: Expected a positive integer", result.stderr)
        self.assertIn("--event: Specify", self.run_cli(*args, status=2).stderr)
        markers = self.emit("marks.csv", ["device_time_s", "pulse_id"], [(i, i) for i in range(3)])
        no_events = self.run_cli("explain", ROOT / "examples" / "nominal-model.json", markers, markers,
                                 "--max-error-ms", 1, "--event", 1, status=2)
        self.assertIn("No ordinary events", no_events.stderr)

    def test_adjacent_phase_diagnostics_distinguish_measurement_noise(self):
        ref = self.emit("r.csv", ["device_time_s"], [(0,), (1,), (2,), (3.001,)])
        dev = self.emit("d.csv", ["device_time_s"], [(0,), (1,), (2,)])
        anchors = self.emit("a.csv", ["reference_pulse", "device_pulse"], [(1, 1), (2, 2), (3, 3)])
        args = [ref, dev, anchors, 1, "--max-rate-ppm", 10]
        report = self.json_cli("match-edges", *args)
        self.assertEqual(report["phase_alternatives"], [])
        extra, = report["additional_phase_alternatives"]
        self.assertEqual((extra["reference_shift"], extra["pairs"]), (1, 3))
        self.assertAlmostEqual(extra["max_residual_ms"], 0.5)
        matched = self.json_cli("align-edges", *args, self.work / "aligned.csv", "--portable-output")
        self.assertEqual(matched["matching"], {k: v for k, v in report.items() if k != "generator"})
        self.assertEqual(matched["matching"]["inferred_pairs"], 0)

    def test_design_loss_and_guidance(self):
        args = ["plan", "--anchor-error-ms", "0.05", "7200", "--max-rate-ppm", "50", "--max-error-ms", "1"]
        normal = self.json_cli(*args)
        self.assertEqual(normal["recommended"]["markers"], 191)
        candidate = self.json_cli(*args, "--markers", "191", "--max-consecutive-losses", "1", status=3)
        self.assertFalse(candidate["candidate"]["within_budget"])
        self.assertEqual(candidate["recommended"]["markers"], 380)
        blocked = self.json_cli(*args, "--model-margin-ms", "1", status=3)
        self.assertEqual(blocked["reason"], "fixed_error_exceeds_limit")
        self.assertIsNone(blocked.get("recommended"))
        for bad in (["--min-shared", "0"], ["--markers", "0.5"], ["--markers", "3.99999999999999999"], ["--markers", "100001"],
                    ["--max-rate-ppm", "25"], ["--independent"], ["--unknown", "1"],
                    ["--markers"], ["--max-consecutive-losses", "-1"]):
            self.run_cli(*args, *bad, status=2)
        self.run_cli("plan", "1", "--max-rate-ppm", "0", status=2)
        self.run_cli("plan", "1e12", "--max-rate-ppm", "1e-900", "--max-error-ms", "0", status=2)
        self.json_cli("plan", "1", "--max-rate-ppm", "0.0e-7", "--max-error-ms", "0", "--markers", "4")
        model = self.work / "model.json"
        model.write_text('{"device_origin_s":0,"reference_origin_s":0,"rate":1}', encoding="utf8")
        def explain(times, status):
            markers = self.emit("check.csv", ["pulse_id", "device_time_s"],
                                [(f"id{t}", t) for t in times])
            events = self.emit("events.csv", ["device_time_s", "event"], [(51, "gap")])
            return self.json_cli("explain", model, markers, markers, "--events", events, "--event", "1",
                                 "--independent", "--max-error-ms", "1", "--max-rate-ppm", "50", status=status)
        missing = explain([0, 1, 2, 100], 4)
        self.assertEqual(missing["guidance"]["action"], "seek_independent_marker")
        self.assertEqual(missing["guidance"]["max_distance_s"], 20)
        self.assertEqual(missing["audit"]["status"], "insufficient")
        fixed = explain([0, 1, 2, 31, 100], 0)
        self.assertEqual(fixed["guidance"]["action"], "event_within_limit")
        self.assertEqual(fixed["event"]["bounds"]["worst_error_ms"], 1)

    def test_strict_checks_distinguish_missing_support_and_measured_failure(self):
        model = self.work / "identity.json"
        model.write_text('{"device_origin_s":0,"reference_origin_s":0,"rate":1}', encoding="utf-8")
        cols = ["pulse_id", "device_time_s"]
        reference = self.emit("r.csv", cols, [(f"P{i}", i) for i in range(100)])
        device = self.emit("d.csv", cols, [(f"P{i}" if i == 0 else f"U{i}", i) for i in range(100)])
        args = ["check-model", model, reference, device, "--max-error-ms", "1"]
        self.assertTrue(self.json_cli(*args)["passed"])
        sparse = self.json_cli(*args, "--strict", "--independent", status=4)
        self.assertEqual(sparse["status"], "insufficient")
        self.assertEqual(sparse["support"]["reference_fraction"], .01)
        self.assertEqual(sparse["support"]["device_fraction"], .01)
        self.assertIn("too_few_shared", sparse["reasons"])
        self.emit("d.csv", cols, [(f"P{i}", i) for i in range(100)])
        self.assertIn("independence_unconfirmed", self.json_cli(*args, "--strict", status=4)["reasons"])
        self.assertEqual(self.json_cli(*args, "--strict", "--independent")["status"], "passed")
        self.emit("d.csv", cols, [("P0", 1.0)])
        fail = self.json_cli(*args, "--strict", "--independent", status=3)
        self.assertEqual(fail["status"], "exceeded")
        self.assertEqual(fail["check"]["errors"]["max_ms"], 1000)

    def test_strict_alignment_blocks_reboot_and_reused_markers_before_export(self):
        cols = ["pulse_id", "device_time_s", "event"]
        r = self.emit("ref.csv", cols, [(str(i), i, "") for i in range(120)])
        d = self.emit("dev.csv", cols, [(str(i), i % 118, "") for i in range(120)] + [("", 1.25, "measurement")])
        evidence = [(f"C{i}", i + .5, "") for i in range(6)]
        er = self.emit("er.csv", cols, evidence)
        ed = self.emit("ed.csv", cols, evidence)
        out = self.work / "gated.csv"
        args = ["align", r, d, out, "--strict", "--max-error-ms", "1"]
        failed = self.json_cli(*args, "--evidence", er, ed, status=4)
        self.assertEqual(failed["continuity"]["first_break"]["after_id"], "118")
        self.assertIn("training_discontinuity", failed["audit"]["reasons"])
        self.assertFalse(out.exists())
        self.emit("dev.csv", cols, [(str(i), i, "") for i in reversed(range(120))])
        self.assertIn("evidence_reused", self.json_cli(*args, "--evidence", r, d, status=4)["audit"]["reasons"])
        self.assertFalse(out.exists())
        self.assertEqual(self.json_cli(*args, status=4)["audit"]["status"], "insufficient")
        self.assertFalse(out.exists())
        self.assertEqual(self.json_cli(*args, "--evidence", er, ed)["audit"]["status"], "passed")
        self.assertTrue(out.is_file())

    def test_strict_edges_do_not_let_periodic_aliases_certify_themselves(self):
        r = self.emit("r.csv", ["device_time_s"], [(i,) for i in range(120)])
        d = self.emit("d.csv", ["device_time_s"], [(i + 1,) for i in range(120)])
        anchors = self.emit("a.csv", ["reference_pulse", "device_pulse"], [(1, 1), (120, 120)])
        checks = [(f"C{i}", i + .25) for i in (12, 60, 104)]
        er = self.emit("er.csv", ["pulse_id", "device_time_s"], checks)
        ed = self.emit("ed.csv", ["pulse_id", "device_time_s"], checks)
        out = self.work / "timeline.csv"
        args = ["align-edges", r, d, anchors, "1", out, "--strict", "--max-error-ms", "1",
                "--max-rate-ppm", "50", "--refine"]
        unknown = self.json_cli(*args, status=4)
        self.assertTrue(unknown["matching"]["phase_alternatives"])
        self.assertEqual(unknown["audit"]["status"], "insufficient")
        shifted = self.json_cli(*args, "--evidence", er, ed, status=3)
        self.assertEqual(shifted["audit"]["check"]["errors"]["max_ms"], 1000)
        self.assertFalse(out.exists())
        self.emit("a.csv", ["reference_pulse", "device_pulse"], [(2, 1), (120, 119)])
        good = self.json_cli(*args, "--evidence", er, ed)
        self.assertEqual(good["audit"]["status"], "passed")
        self.assertTrue(out.is_file())

    def test_strict_event_bounds_are_local_and_block_uncovered_exports(self):
        cols = ["pulse_id", "device_time_s", "event"]
        train = [(f"T{i}", i, "") for i in (5, 10, 95)]
        checks = [(f"M{i}", i, "") for i in (0, 1, 2, 100, 101, 102)]
        ref = self.emit("ref.csv", cols, train)
        dev = self.emit("dev.csv", cols, train + [("", 51, "middle")])
        er = self.emit("er.csv", cols, checks)
        ed = self.emit("ed.csv", cols, checks)
        output = self.work / "bounded.csv"
        args = ["align", ref, dev, output, "--portable-output", "--strict",
                "--max-error-ms", "1", "--evidence", er, ed]
        denied = self.json_cli(*args, "--max-rate-ppm", "50", status=4)["audit"]
        self.assertEqual(denied["events"]["insufficient"], 1)
        self.assertAlmostEqual(denied["events"]["worst"]["bounds"]["worst_error_ms"], 2.45)
        self.assertFalse(output.exists())
        missing = self.json_cli(*args, status=4)["audit"]
        self.assertIn("rate_bound_missing", missing["reasons"])
        self.emit("dev.csv", cols, train + [("", 3, "near"), ("", 22, "boundary")])
        passed = self.json_cli(*args, "--max-rate-ppm", "50")["audit"]
        self.assertEqual(passed["events"]["passed"], 2)
        self.assertEqual(passed["events"]["worst"]["bounds"]["worst_error_ms"], 1)
        self.assertTrue(output.exists())

    def test_session_scoped_alignment_reuses_ids_but_never_the_wrong_model(self):
        fields = ["session_id", "pulse_id", "device_time_s", "event"]
        ref, dev, check_r, check_d = [], [], [], []
        for s, start in [("before", 0), ("after,reset", 118)]:
            for i in (0, 1, 2):
                ref.append((s, i, start + i, ""))
                dev.append((s, i, i, ""))
                check_r.append((s, f"check-{i}", start + i + .5, ""))
                check_d.append((s, f"check-{i}", i + .5, ""))
            dev.append((s, "", 1.25, "same clock reading"))
        r = self.emit("sessions-r.csv", fields, ref)
        d = self.emit("sessions-d.csv", fields, reversed(dev))
        er = self.emit("sessions-er.csv", fields, check_r)
        ed = self.emit("sessions-ed.csv", fields, check_d)
        out = self.work / "timeline.csv"
        args = ["align-sessions", r, d, out, "--portable-output", "--strict",
                "--evidence", er, ed, "--max-rate-ppm", "50", "--max-error-ms", "1"]
        bad_row = check_d[-1]
        self.emit("sessions-ed.csv", fields, check_d[:-1] + [(bad_row[0], bad_row[1], 10, "")])
        self.assertEqual(self.json_cli(*args, status=3)["status"], "exceeded")
        self.assertFalse(out.exists())
        self.emit("sessions-ed.csv", fields, check_d)
        result = self.json_cli(*args, "--receipt")
        self.check_receipt(result, out, "hard_link")
        self.assertEqual(result["status"], "passed")
        self.assertEqual(len(result["sessions"]), 2)
        with out.open(encoding="utf8", newline="") as stream:
            events = [(row["session_id"], float(row["aligned_time_s"]))
                      for row in csv.DictReader(stream) if row["event"]]
        self.assertEqual(events, [("before", 1.25), ("after,reset", 119.25)])

    def test_probe_edges_reports_competing_complete_assignments_and_respects_known_ids(self):
        ref = self.emit("ref.csv", ["device_time_s"], [(i,) for i in range(4)])
        dev = self.emit("dev.csv", ["device_time_s"], [(i,) for i in range(1, 4)])
        opts = ["probe-edges", ref, dev, "--max-rate-ppm", "0", "--min-shared", "3"]
        result = self.json_cli(*opts)
        self.assertEqual(result["status"], "ambiguous")
        self.assertEqual(result["feasible_count"], 2)
        self.assertEqual(result["maximum_count"], 2)
        self.assertEqual([result[key][0]["reference_pulse"] for key in ("witness", "alternative")], [1, 2])
        known = self.emit("known.csv", ["reference_pulse", "device_pulse"], [(2, 1)])
        self.assertEqual(self.json_cli(*opts, known)["status"], "unique")
        self.emit("known.csv", ["reference_pulse", "device_pulse"], [(4, 1)])
        self.assertEqual(self.json_cli(*opts, known)["status"], "impossible")
        self.emit("ref.csv", ["device_time_s"], [(i,) for i in range(11)])
        self.run_cli(*opts, status=2)

    def test_audit_explain_and_diff_agree_on_event_order_and_gate_the_candidate(self):
        models = []
        for name, shift in [("old", 0), ("new", .00390625)]:
            model = self.work / f"{name}.json"
            model.write_text(json.dumps({"device_origin_s": 0, "reference_origin_s": shift, "rate": 1}))
            models.append(model)
        ref = self.emit("ref.csv", ["pulse_id", "device_time_s"], [(i, i) for i in range(3)])
        dev = self.emit("dev.csv", ["pulse_id", "device_time_s"], [(i, i) for i in range(3)])
        events = self.emit("events.csv", ["event", "device_time_s"], [("same", 1.5), ("same", .25)])
        opts = [ref, dev, "--independent", "--max-error-ms", "1", "--max-rate-ppm", "50", "--events", events]
        good = self.json_cli("audit", models[0], *opts)
        self.assertEqual(good["events"]["passed"], 2)
        point = self.json_cli("explain", models[0], *opts, "--event", "2")
        self.assertEqual(point["event"]["device_time_s"], .25)
        self.assertEqual(point["event"]["left"]["pulse_id"], "0")
        self.assertEqual(point["event"]["right"]["pulse_id"], "1")
        self.assertEqual(point["audit"]["status"], "passed")
        self.assertAlmostEqual(point["event"]["bounds"]["worst_error_ms"], .0125)
        change = self.json_cli("diff", *models, *opts, status=3)
        self.assertEqual(change["newly_exceeded"], 2)
        self.assertEqual(change["decisions_changed"], 2)
        self.assertEqual(change["changes"][1]["number"], 2)
        self.assertEqual(change["changes"][1]["shift_ms"], 3.90625)
        self.assertEqual(change["current"]["status"], "exceeded")
        self.assertEqual(self.json_cli("diff", *reversed(models), *opts)["newly_passed"], 2)
        self.run_cli("explain", models[0], *opts, "--event", "3", status=2)
        self.run_cli("audit", models[0], *opts, "--event", "1", status=2)
        self.run_cli("diff", *models, ref, dev, "--max-error-ms", "1", status=2)
        for bad in (["--min-coverage", "2"], ["--max-error-ms", "1"], ["--min-shared", "3.5"],
                    ["--anchor-error-ms", "-1"], ["--events", events]):
            self.run_cli("audit", models[0], *opts, *bad, status=2)

    def test_audit_preserves_training_breaks_and_selects_sessions_explicitly(self):
        model = {"device_origin_s": 0, "reference_origin_s": 0, "rate": 1}
        path = self.work / "report.json"
        path.write_text(json.dumps({"calibration": {"model": model, "continuity": {"breaks": 1}}}))
        ref = self.emit("ref.csv", ["pulse_id", "device_time_s"], [(i, i) for i in range(3)])
        dev = self.emit("dev.csv", ["pulse_id", "device_time_s"], [(i, i) for i in range(3)])
        flags = ["--independent", "--max-error-ms", "1", "--max-rate-ppm", "50"]
        blocked = self.json_cli("audit", path, ref, dev, *flags, status=4)
        self.assertIn("reported_training_discontinuity", blocked["reasons"])
        fixtures = ROOT / "examples"
        generated = self.run_cli("align-sessions", fixtures / "session-reference.csv",
                                 fixtures / "session-device.csv", self.work / "sessions.csv", "--portable-output")
        path.write_text(generated.stdout)
        cols = ["session_id", "pulse_id", "device_time_s", "event"]
        self.emit("ref.csv", cols, [(s, i, i + offset + .5, "") for s, offset in [("start", 0), ("restart", 118)] for i in range(3)])
        self.emit("dev.csv", cols, [(s, i, i + .5, "") for s in ("start", "restart") for i in range(3)] +
                  [("restart", "", 1.25, "restarted")])
        all_sessions = self.json_cli("audit", path, ref, dev, *flags)
        self.assertEqual(len(all_sessions["sessions"]), 2)
        self.assertEqual(all_sessions["status"], "passed")
        check = self.json_cli("check-model", path, ref, dev, *flags, "--session", "restart", "--strict")
        self.assertEqual((check["session_id"], check["status"]), ("restart", "passed"))
        for bad in [["--strict", *flags], ["--session", "start"], ["--session", "unknown", "--strict", *flags]]:
            self.run_cli("check-model", path, ref, dev, *bad, status=2)
        detail = self.json_cli("explain", path, ref, dev, *flags, "--session", "restart", "--event", "1")
        self.assertEqual(detail["event"]["aligned_time_s"], 119.25)
        self.run_cli("explain", path, ref, dev, *flags, "--event", "1", status=2)
        self.run_cli("explain", path, ref, dev, *flags, "--session", "missing", "--event", "1", status=2)

    def test_strict_blocks_jumps_even_when_the_audit_limit_is_more_permissive(self):
        cols = ["pulse_id", "device_time_s"]
        r = self.emit("r.csv", cols, [(f"T{i}", i) for i in range(20)])
        d = self.emit("d.csv", cols, [(f"T{i}", 5.005 if i == 5 else i) for i in range(20)])
        marks = self.emit("m.csv", cols, [(f"c{i}", i + .5) for i in range(3)])
        out = self.work / "timeline.csv"
        res = self.json_cli("align", r, d, out, "--strict", "--evidence", marks, marks,
                            "--max-error-ms", "10", "--portable-output", status=4)
        self.assertEqual(res["continuity"]["breaks"], 2)
        self.assertIn("reported_training_discontinuity", res["audit"]["reasons"])
        self.assertFalse(out.exists())
        saved = self.work / "reported.json"
        saved.write_text(json.dumps(res), encoding="utf-8")
        checked = self.json_cli("audit", saved, marks, marks, "--independent", "--max-error-ms", "10",
                                "--training", r, d, status=4)
        self.assertEqual(checked["reasons"], res["audit"]["reasons"])

    def test_selected_sessions_reject_unknown_rows_and_treat_missing_evidence_as_insufficient(self):
        model = {"device_origin_s": 0, "reference_origin_s": 0, "rate": 1}
        report = {"sessions": [{"session_id": s, "calibration": {"model": model}} for s in ("a", "b")]}
        path = self.work / "sessions.json"
        path.write_text(json.dumps(report), encoding="utf-8")
        cols = ["session_id", "pulse_id", "device_time_s"]
        rows = [("a", i, i) for i in range(3)]
        data = self.emit("m.csv", cols, rows)
        flags = ["audit", path, data, data, "--independent", "--max-error-ms", "1"]
        self.assertEqual(self.json_cli(*flags, "--session", "b", status=4)["support"]["shared"], 0)
        self.emit("m.csv", cols, rows + [("other", "o", 2)])
        self.run_cli(*flags, "--session", "a", status=2)
        self.run_cli(*flags, status=2)

    def test_audit_and_diff_at_the_full_csv_row_limit(self):
        n = 100_000
        rows = self.emit("markers.csv", ["pulse_id", "device_time_s"], ((f"p{i}", i) for i in range(n)))
        readings = self.emit("readings.csv", ["device_time_s", "event"], ((i + .25, "v") for i in range(n)))
        new = self.work / "new.json"
        old = self.work / "old.json"
        for path, offset in ((new, 0), (old, 1/256)):
            path.write_text(json.dumps({"device_origin_s": 0, "reference_origin_s": offset, "rate": 1}))
        args = [new, rows, rows, "--events", readings, "--max-error-ms", 1, "--independent",
                "--max-rate-ppm", 50, "--min-shared", n]
        detail = self.json_cli("explain", *args, "--event", n)
        self.assertEqual(detail["audit"]["events"]["passed"], n)
        self.assertEqual(detail["event"]["left"]["pulse_id"], "p99999")
        self.assertEqual(detail["event"]["position"], "after")
        self.assertAlmostEqual(detail["event"]["bounds"]["worst_error_ms"], .0125)
        change = self.json_cli("diff", old, *args)
        self.assertEqual(change["events_compared"], n)
        self.assertEqual(change["newly_passed"], n)
        self.assertEqual(change["max_abs_shift_ms"], 3.90625)
        self.assertEqual(len(change["changes"]), 100)
        self.assertTrue(change["truncated"])

    def test_saved_audit_can_recheck_training_against_the_requested_rate(self):
        model = self.work / "model.json"
        model.write_text('{"device_origin_s":0,"reference_origin_s":0,"rate":1}', encoding="ascii")
        cols = ["pulse_id", "device_time_s", "event"]
        shift = 1 / 4096
        er = self.emit("er.csv", cols, [(f"C{i}", i if i < 4 else i-shift, "") for i in (0, 1, 5, 6)])
        ed = self.emit("ed.csv", cols, [(f"C{i}", i, "") for i in (0, 1, 5, 6)] + [("", 1.5, "sample")])
        tr = self.emit("tr.csv", cols, [("p", 2, ""), ("q", 3, ""), ("r", 4-shift, "")])
        td = self.emit("td.csv", cols, [("p", 2, ""), ("q", 3, ""), ("r", 4, "")])
        args = ["audit", model, er, ed, "--independent", "--max-error-ms", "1",
                "--max-rate-ppm", "50", "--anchor-error-ms", ".05"]
        self.assertFalse(self.json_cli(*args)["training_checked"])
        flagged = self.json_cli(*args, "--training", tr, td, status=4)
        self.assertTrue(flagged["training_checked"])
        self.assertEqual(flagged["training_continuity"]["first_break"]["before_id"], "q")
        self.assertIn("training_discontinuity", flagged["reasons"])
        self.assertIn("evidence_reused", self.json_cli(*args, "--training", er, ed, status=4)["reasons"])

    def test_strict_apply_screens_every_row_including_labelled_sensor_samples(self):
        model = self.work / "clock.json"
        model.write_text('{"device_origin_s":0,"reference_origin_s":0,"rate":1}', encoding="ascii")
        header = ["pulse_id", "device_time_s", "event"]
        rows = [(str(i), i, "") for i in (0, 1, 2)]
        r = self.emit("r.csv", header, rows)
        d = self.emit("d.csv", header, rows)
        events = self.emit("events.csv", header, [("", 1.5, "temperature"), ("s42", 100, "")])
        out = self.work / "output.csv"
        cmd = ["apply", model, events, out, "--strict", "--portable-output",
               "--evidence", r, d, "--max-error-ms", "1", "--max-rate-ppm", "50"]
        denied = self.json_cli(*cmd, status=4)
        self.assertEqual(denied["applied_rows"], 0)
        self.assertEqual(denied["audit"]["events"]["worst"]["number"], 2)
        self.assertFalse(out.exists())
        self.emit("events.csv", header, [("", 1.5, "temperature"), ("s42", 1.8, "")])
        self.assertEqual(self.json_cli(*cmd)["applied_rows"], 2)
        self.assertTrue(out.exists())
        self.run_cli(*cmd, status=2)

    def test_mixed_reports_never_select_a_model_implicitly(self):
        model = {"rate": 1, "device_origin_s": 0, "reference_origin_s": 0}
        session = {"session_id": "A", "calibration": {
            "model": {**model, "reference_origin_s": 100}, "continuity": {"breaks": 1}}}
        report = self.work / "mixed.json"
        events = self.emit("target.csv", ["device_time_s", "event"], [(1.5, "sample")])
        pulses = [(v, str(v)) for v in range(1, 4)]
        checks = self.emit("checks.csv", ["device_time_s", "pulse_id"], pulses)
        sessions = self.emit("sessions.csv", ["device_time_s", "pulse_id", "session_id"],
                             [(*p, "A") for p in pulses])
        out = self.work / "blocked.csv"
        strict = ["--max-error-ms", 1, "--max-rate-ppm", 0]
        apply = ["apply", report, events, out, "--strict", "--evidence", checks, checks, *strict]
        for extra in ({"model": model}, {"calibration": {"model": model}}, model):
            report.write_text(json.dumps({**extra, "sessions": [session]}), encoding="utf8")
            self.run_cli(*apply, status=2)
            self.run_cli("apply", report, events, out, status=2)
            self.run_cli("audit", report, sessions, sessions, "--independent", *strict, status=2)
            self.run_cli("audit", report, sessions, sessions, "--session", "A",
                         "--independent", *strict, status=2)
        for mixed in ({"sessions": [session], "audit": {"reported_training_breaks": 1}},
                      {"sessions": [{**session, "audit": {"session_id": "B"}}]}):
            report.write_text(json.dumps(mixed), encoding="utf8")
            self.run_cli("audit", report, sessions, sessions, "--independent", *strict, status=2)
        report.write_text(json.dumps({"model": model, "reported_training_breaks": 1}), encoding="utf8")
        self.assertEqual(self.json_cli(*apply, status=4)["applied_rows"], 0)
        self.assertFalse(out.exists())

    def test_strict_history_ownership_and_replay(self):
        model = {"device_origin_s": 0, "reference_origin_s": 0, "rate": 1}
        report = self.work / "source.json"
        checks = self.emit("checks.csv", ["device_time_s", "pulse_id"], [(t,f"V{t}") for t in (1,3,5)])
        train = self.emit("train.csv", ["device_time_s", "pulse_id"], [(t,f"T{t}") for t in (0,2,4)])
        events = self.emit("rows.csv", ["device_time_s", "event"], [(3,"x")])
        out = self.work / "blocked.csv"
        limits = ["--max-error-ms",1,"--max-rate-ppm",0,"--training",train,train]
        args = [checks,checks,"--independent",*limits]
        cases = [
            ({"continuity":{"breaks":0,"first_break":{"kind":"jump"}}},2),
            ({"session_id":"s","audit":{"session_id":"t"}},2),
            ({"audit":{"reasons":["training_discontinuity"]}},4),
            ({"audit":{"reasons":["unknown_warning"]}},2),
            ({"rate":2},2),
        ]
        for history,code in cases:
            report.write_text(json.dumps({"model":model,**history}), encoding="utf8")
            for cmd in (["audit",report,*args],["check-model",report,"--strict",*args],
                        ["explain",report,*args,"--events",events,"--event",1],
                        ["diff",report,report,*args,"--events",events],
                        ["apply",report,events,out,"--strict","--evidence",checks,checks,*limits]):
                self.run_cli(*cmd,status=code)
                self.assertFalse(out.exists())
        named = self.emit("session.csv",["session_id","device_time_s","pulse_id"],[("s",t,f"V{t}") for t in (1,3,5)])
        report.write_text(json.dumps({"model":model,"session_id":"s","audit":{"session_id":"s"}}), encoding="utf8")
        self.run_cli("audit",report,named,named,"--session","s","--independent","--max-error-ms",1)
        self.run_cli("audit",report,checks,checks,"--independent","--max-error-ms",1,status=2)
        report.write_text("["*65+"]"*65,encoding="utf8")
        self.assertIn("budget",self.run_cli("apply",report,events,out,status=2).stderr)
        self.assertFalse(out.exists())

    def test_trace_sync(self):
        marks = self.emit("trace.csv", ["clock", "pulse_id", "device_time_s", "note"],
                          [("R", "p", 10, "first\nsecond"), (), ("D", "p", "-0", "")])
        args = ["trace-sync", "R", marks]
        limits = ["--max-rate-ppm", "50", "--max-error-ms", "0"]
        trace = self.json_cli(*args, "D", "0", *limits)
        self.assertEqual(trace["lower_path"], list(reversed(trace["upper_path"])))
        self.assertEqual([s.get("mark_line") for s in trace["lower_path"]], [5, None, 2])
        self.assertEqual(trace["report"]["events"][0]["aligned_time_s"], 10)
        far = self.json_cli(*args, "D", "-1", *limits, status=4)
        self.assertEqual(far["report"]["status"], "insufficient")
        self.assertEqual(far["lower_path"][0], {"clock": "D", "time_s": -1})
        blocked = self.json_cli("trace-sync", "PLC", ROOT / "examples/sync-demo-fault.csv",
                                "Camera", 55, *limits, status=4)
        self.assertEqual(blocked["report"]["reason"], "inconsistent_clocks")
        self.assertEqual(blocked["lower_path"], [])
        self.assertEqual(blocked["upper_path"], [])
        for bad in (["--receipt"], ["--summary"], ["--html"], ["--min-shared", "1"],
                    ["--max-rate-ppm", "10"], ["--portable-output"], ["out.csv"]):
            self.assertEqual(self.run_cli(*args, "D", 0, *limits, *bad, status=2).stdout, "")
        for bad in (["D", "NaN"], ["D", "1e-999"], ["D"], ["unknown", "1"]):
            self.run_cli(*args, *bad, *limits, status=2)
        self.run_cli(*args, "D", 0, "--max-rate-ppm", "10", status=2)
        self.run_cli(*args, "D", 0, "--max-error-ms", "1", status=2)

    def test_sync_diagnoses_only_supported_faults(self):
        events = self.emit("events.csv", ["id", "clock", "device_time_s"], [("a", "D", 1)])
        for marks, reason in [
            ({"R": [10, 0, 2], "D": [10, 11, 13]}, "clock_discontinuity"),
            ({"R": [0, 1], "D": [0, 2], "C": [0]}, "inconsistent_clocks"),
            ({"R": [1, 2], "D": [1, 1e308]}, "inconsistent_clocks"),
        ]:
            rows = [(c, "z" if c == "C" else str(i), t) for c, times in marks.items()
                    for i, t in enumerate(times)]
            src = self.emit("marks.csv", ["clock", "pulse_id", "device_time_s"], rows)
            out = self.work / "denied.csv"
            for flags in ([], ["--summary"]):
                data = self.json_cli("sync", "R", src, events, out, "--max-rate-ppm", 0,
                                     "--max-error-ms", 1, *flags, status=4)
                self.assertFalse(out.exists())
                self.assertEqual(data["reason"], reason)
                health = {d["clock"]: d for d in data["devices"]}
                if reason == "clock_discontinuity":
                    self.assertNotIn("correction_ppm", health["D"])
                    self.assertEqual([f["clock"] for f in data["faults"]], ["R"])
                elif "C" in marks:
                    self.assertEqual(health["C"]["diagnosis"], "disconnected")
                else:
                    self.assertTrue(data["conflict"])
                    self.assertNotIn("excess_ms", data["faults"][0])

    def test_network_html_preserves_threshold_crossings(self):
        src = self.emit("marks.csv", ["clock", "pulse_id", "device_time_s"],
                        [("A", "p", 0), ("B", "p", 0)])
        queries = self.emit("queries.csv", ["id", "from_clock", "from_s", "to_clock", "to_s",
                                            "min_ms", "max_ms"], [
            ("tiny", "A", 0, "B", 0.00100004, 0, 1),
            ("above", "A", 0, "B", 0.001, 0, 1),
            ("below", "A", 0, "B", -0.001, -1, 0),
        ])
        page = self.run_cli("network", src, queries, "--max-rate-ppm", 0, "--html", status=3).stdout
        self.assertIn("1.0000399999999998 – 1.00004 ms", page)
        self.assertIn("&gt; 1 ms", page)
        self.assertIn("&lt; -1 ms", page)
        self.assertNotIn(">1 – 1 ms", page)

    def test_summary_scale_and_receipt(self):
        # Set MCS_FULL_SCALE=1 to repeat the million-row acceptance case.
        full = os.environ.get("MCS_FULL_SCALE") == "1"
        count = 1_000_000 if full else 100_001
        marks = self.emit("many-marks.csv", ["clock", "pulse_id", "device_time_s"],
                          ((f"d{d}", f"p{i}", i * 16 + d) for d in range(32) for i in range(64)))
        events = self.emit("events.csv", ["id", "clock", "device_time_s"],
                           ((f"e{i}", f"d{i % 32}", i / 1024 + i % 32) for i in reversed(range(count))))
        target = self.work / "timeline.csv"
        args = ["sync", "d0", marks, events, "--max-rate-ppm", "125", "--anchor-error-ms", "0.125",
                "--max-error-ms", "1.25"]
        report = self.json_cli(*args, target, "--summary", "--receipt")
        self.assertEqual(report["aligned_count"], count)
        self.assertEqual(report["insufficient_count"], 0)
        self.assertNotIn("events", report)
        self.assertEqual(report["worst_event"]["id"], "e8191")
        self.assertEqual(report["receipt"]["sha256"], hashlib.sha256(target.read_bytes()).hexdigest())
        # Reference and device have integral offsets. Only the nearest
        # synchronous reading and its two readout errors limit each event.
        with target.open(encoding="utf8", newline="") as handle:
            rows = csv.reader(handle)
            next(rows)
            seen = 0
            for i, (eid, clock, t, aligned, lo, hi, worst) in enumerate(rows):
                expected = i / 1024
                width = 0.0 if i % 32 == 0 else 0.25 + min(i % 16384, 16384 - i % 16384) / 8192
                if not (eid == f"e{i}" and clock == f"d{i % 32}" and float(t) == expected + i % 32
                        and float(aligned) == expected and float(worst) == width
                        and float(lo) <= expected <= float(hi)):
                    self.fail(f"wrong timestamp or bound at {i}")
                seen += 1
            self.assertEqual(seen, count)
        # A complete directory must contain the very same rows we checked
        # individually, including their order, bounds and relative offsets.
        bundle = self.work / "batch"
        self.assertEqual(self.run_cli(*args, "--summary", "--bundle-out", bundle).stdout, "")
        receipt = bundle / "report.json"
        bundled = json.loads(receipt.read_text(encoding="utf8"))
        proof = bundled.pop("receipt")
        self.assertEqual(proof["method"], "directory_rename")
        self.assertEqual(proof["sha256"], report.pop("receipt")["sha256"])
        self.assertEqual(bundled, report)
        self.assertTrue(self.json_cli("verify-receipt", receipt, bundle / "timeline.csv")["passed"])
        if full:
            with events.open("a", encoding="ascii") as handle:
                handle.write("last,d0,12\n")
            blocked = self.work / "too-many.csv"
            for flags in ([], ["--bundle-out"]):
                with self.subTest(flags=flags):
                    result = self.run_cli(*args, "--summary", *flags, blocked, status=2)
                    self.assertIn("CSV exceeds 1000000 data rows", result.stderr)
                    self.assertFalse(blocked.exists())

    def test_summary_single_clock_repairs_at_capacity(self):
        names = [f"clock{k}" for k in range(32)]
        events = self.emit("events.csv", ["id", "clock", "device_time_s"], [("sample", names[1], 5)])
        for faults in ([], [7], [7, 26]):
            with self.subTest(faults=faults):
                # 32 clocks, 64 shared pulses. A single timestamp is off by
                # 0.25 s on each faulty clock, at a different pulse per clock.
                marks = self.emit("marks.csv", ["clock", "pulse_id", "device_time_s"], [
                    (name, p, p + (0.25 if k in faults and p == k else 0))
                    for k, name in enumerate(names) for p in range(64)
                ])
                report = self.json_cli("sync", names[0], marks, events, "--summary",
                                       "--max-rate-ppm", 50, "--anchor-error-ms", 0.05,
                                       "--max-error-ms", 1, status=4 if faults else 0)
                self.assertEqual(report["aligned_count"], int(not faults))
                if faults:
                    self.assertEqual(report["reason"], "inconsistent_clocks")
                    self.assertEqual(report["repair_candidates"], [names[7]] if len(faults) == 1 else [])

    def test_summary_refuses_partial_output_and_incompatible_flags(self):
        marks = ROOT / "examples/sync-marks.csv"
        events = ROOT / "examples/sync-events.csv"
        out = self.work / "blocked.csv"
        args = ["sync", "PLC", "--summary", "--max-rate-ppm", "50",
                "--anchor-error-ms", "0.05", "--max-error-ms", "0.5"]
        report = self.json_cli(*args, marks, events, out, "--receipt", status=4)
        self.assertEqual(report["worst_event"]["id"], "frame")
        self.assertEqual(report["insufficient_count"], 1)
        self.assertNotIn("receipt", report)
        conflict = self.json_cli(*args, ROOT / "examples/sync-faults.csv", events, out, status=4)
        self.assertEqual(conflict["aligned_count"], 0)
        self.assertIsNone(conflict["worst_event"])
        self.assertEqual(conflict["repair_candidates"], ["DAQ"])
        self.run_cli(*args, marks, events, "--html", status=2)
        self.run_cli(*args, marks, events, "--summary", status=2)
        self.run_cli("network", marks, events, "--summary", status=2)
        self.assertFalse(out.exists())

    def test_joint_export_and_gate(self):
        marks = ROOT / "examples/sync-marks.csv"
        events = ROOT / "examples/sync-events.csv"
        out = self.work / "timeline.csv"
        args = ["sync", "PLC", "--max-rate-ppm", "50", "--anchor-error-ms", "0.05"]
        for extra in ([], ["--max-error-ms", "1", "--receipt"], ["--max-error-ms", "1", out, "--html"],
                      ["--max-error-ms", "1", "--strict"], ["--max-error-ms", "1", "--min-shared", "3"]):
            self.run_cli(*args, marks, events, *extra, status=2)
        report = self.json_cli(*args, marks, events, out, "--max-error-ms", "0.54", "--receipt", status=4)
        self.assertEqual(report["reason"], "uncertainty_exceeds_budget")
        self.assertNotIn("receipt", report)
        self.assertFalse(out.exists())
        args.extend(["--max-error-ms", "1"])
        bad = self.json_cli(*args, ROOT / "examples/sync-faults.csv", events, out, status=4)
        self.assertEqual(bad["reason"], "inconsistent_clocks")
        self.assertEqual(bad["repair_candidates"], ["DAQ"])
        self.assertFalse(out.exists())
        report = self.json_cli(*args, marks, events, out, "--receipt")
        payload = out.read_bytes()
        self.assertEqual(report["receipt"]["sha256"], hashlib.sha256(payload).hexdigest())
        rows = list(csv.DictReader(payload.decode().splitlines()))
        self.assertEqual([r["id"] for r in rows], ["start", "sample", "frame", "stop"])
        self.assertEqual(float(rows[2]["aligned_time_s"]), 107)
        self.assertEqual(float(rows[2]["worst_error_ms"]), 0.55)
        self.run_cli(*args, marks, events, out, status=2)
        self.assertEqual(out.read_bytes(), payload)

    def test_joint_escaped_html_and_reset(self):
        marks = self.emit("marks.csv", ["clock", "pulse_id", "device_time_s"],
                          [("<R>", "x", 1), ("D", "x", 2)])
        events = self.emit("events.csv", ["clock", "id", "device_time_s"], [("D", "<script>", 3)])
        args = ["sync", "<R>", marks, events, "--max-error-ms", "0", "--max-rate-ppm", "0", "--html"]
        page = self.run_cli(*args).stdout
        self.assertIn("&lt;script&gt;", page)
        self.assertNotIn("<script>", page)
        self.assertIn("&lt;R&gt;", page)
        self.check_html_policy(page)
        self.emit("marks.csv", ["clock", "pulse_id", "device_time_s"],
                  [("<R>", "x", 1), ("D", "x", 2), ("D", "<script>", 0)])
        page = self.run_cli(*args, status=4).stdout
        self.assertIn("时间回退", page)
        self.assertNotIn("<script>", page)

    def test_network_delay_limits_and_offline_html(self):
        inputs = ROOT / "examples" / "network-marks.csv"
        requests = ROOT / "examples" / "network-queries.csv"
        opts = ["--max-rate-ppm", "50", "--anchor-error-ms", "0.05"]
        normal = self.json_cli("network", inputs, requests, *opts)
        self.assertEqual(normal["status"], "passed")
        self.assertEqual(normal["observations"], 8)
        self.assertAlmostEqual(normal["delays"][0]["lower_ms"], 5.6997, places=10)
        faults = ROOT / "examples" / "network-faults.csv"
        blocked = json.loads(self.run_cli("network", *opts, inputs, faults, status=3).stdout)
        self.assertEqual([d["status"] for d in blocked["delays"]],
                         ["passed", "insufficient", "exceeded", "passed"])
        page = self.run_cli("network", inputs, faults, *opts, "--html", status=3).stdout
        self.assertIn("证据不足", page)
        self.assertIn("超限", page)
        self.check_html_policy(page)
        self.assertEqual(page.count("<details "), 4)
        for args in [[], opts + ["--min-shared", "3"], opts + ["--html", "--html"],
                     opts + ["--extrapolate-s", "1"], opts + ["--receipt"]]:
            self.run_cli("network", inputs, requests, *args, status=2)
        self.run_cli("verify", REFERENCE, DEVICE, "--html", status=2)

    def test_network_disconnection_conflict_and_escaped_ids(self):
        header = ["clock", "pulse_id", "device_time_s"]
        qh = ["id", "from_clock", "from_s", "to_clock", "to_s", "min_ms", "max_ms"]
        markup = "</summary><script>alert(1)</script>"
        req = self.emit("requests.csv", qh, [[markup, "A", 0, "B", 0, -1, 1]])
        sub = ["network", "--max-rate-ppm", "0"]
        split = self.emit("split.csv", header, [["A", "a", 0], ["B", "b", 0]])
        result = json.loads(self.run_cli(*sub, split, req, status=4).stdout)
        self.assertEqual(result["delays"][0]["reason"], "disconnected")
        html = self.run_cli(*sub, split, req, "--html", status=4).stdout
        self.assertNotIn("<script>", html)
        self.assertIn("&lt;script&gt;", html)
        conflict = self.emit("conflict.csv", header, [
            ["A", "a", 0], ["B", "a", 0], ["A", "b", 1], ["B", "b", 2]])
        bad = json.loads(self.run_cli(*sub, conflict, req, status=4).stdout)
        self.assertEqual(bad["reason"], "inconsistent_clocks")
        self.assertEqual(bad["delays"], [])
        self.assertEqual(bad["conflict_cycle"][0], bad["conflict_cycle"][-1])
        self.assertIn("冲突回路", self.run_cli(*sub, conflict, req, "--html", status=4).stdout)

    def test_version_and_invalid_options(self):
        version = self.run_cli("--version").stdout.strip()
        module = (ROOT / "moon.mod").read_text(encoding="utf-8")
        expected_version = re.search(r'version\s*=\s*"([^"]+)"', module)[1]
        self.assertEqual(version, expected_version)
        version_mbt = (ROOT / "version.mbt").read_text(encoding="utf-8")
        expected_digest = re.search(r'"source_digest":\s*"(sha256:[a-f0-9]{64})"', version_mbt)[1]
        verified = self.json_cli("verify", REFERENCE, DEVICE)
        self.assertEqual(
            verified["generator"],
            {"name": "MoonClockSync", "version": expected_version, "source_digest": expected_digest},
        )
        self.run_cli("align", "--auto", REFERENCE, "--piecewise", DEVICE, self.work / "unused.csv", status=2)
        self.run_cli("verify", REFERENCE, "--config", status=2)
        self.assertFalse((self.work / "unused.csv").exists())

    def preload(self, source):
        script = self.work / "inject.cjs"
        script.write_text(source, encoding="utf-8")
        return {**os.environ, "NODE_OPTIONS": f'--require "{script.as_posix()}"'}

    def check_html_policy(self, page):
        self.assertIn('http-equiv="Content-Security-Policy"', page)
        for directive in ["default-src 'none'", "style-src 'unsafe-inline'",
                          "base-uri 'none'", "form-action 'none'"]:
            self.assertIn(directive, page)

    def check_receipt(self, report, path, strategy):
        payload = path.read_bytes()
        receipt = report["receipt"]
        self.assertEqual(receipt["bytes"], len(payload))
        self.assertEqual(receipt["sha256"], hashlib.sha256(payload).hexdigest())
        self.assertEqual(receipt["method"], strategy)
        self.assertTrue(receipt["file_synced"])
        self.assertTrue(receipt["staging_cleaned"])
        self.assertIn(receipt["directory_sync"], ["synced", "unsupported"])
        if os.name == "nt":
            self.assertEqual(receipt["directory_sync"], "unsupported")

    def test_verify_receipt_checks_exact_bytes_without_rewriting(self):
        out = self.work / "output.csv"
        saved = self.work / "receipt.json"
        original = self.json_cli("align", "--receipt", REFERENCE, DEVICE, out)
        saved.write_text(json.dumps(original), encoding="utf-8")
        payload = out.read_bytes()
        args = ["verify-receipt", saved, out]
        report = self.json_cli(*args)
        self.assertTrue(report["passed"] and report["bytes_match"] and report["sha256_match"])
        self.assertEqual(report["expected"], report["actual"])
        self.assertEqual(report["actual"]["sha256"], hashlib.sha256(payload).hexdigest())
        self.assertEqual(report["actual"]["bytes"], len(payload))
        for damaged in [b"!" + payload[1:], payload[:-1], b"", payload + b"\xff\x00"]:
            out.write_bytes(damaged)
            rejected = self.json_cli(*args, status=3)
            self.assertFalse(rejected["passed"])
            self.assertEqual(rejected["bytes_match"], len(damaged) == len(payload))
            self.assertFalse(rejected["sha256_match"])
            self.assertEqual(rejected["actual"]["sha256"], hashlib.sha256(damaged).hexdigest())
            self.assertEqual(out.read_bytes(), damaged)
        self.assertEqual(json.loads(saved.read_text(encoding="utf-8")), original)
        self.assertEqual(self.json_cli("inspect-staging", self.work)["entries"], [])

    def test_verify_receipt_validates_report_before_reading_timeline(self):
        out = self.work / "output.csv"
        saved = self.work / "report.json"
        receipt = self.json_cli("align", "--receipt", REFERENCE, DEVICE, out)["receipt"]
        invalid = ["{}", '{"receipt":{}}', '{"receipt":null}', '{"receipt":{},"receipt":{}}']
        for field, bad in [
            ("bytes", True), ("bytes", str(receipt["bytes"])), ("bytes", 0),
            ("bytes", -1), ("bytes", 1.1), ("bytes", 9007199254740993),
            ("sha256", "f" * 63), ("sha256", "g" * 64), ("sha256", None),
        ]:
            invalid.append(json.dumps({"receipt": {**receipt, field: bad}}))
        valid = json.dumps({"receipt": receipt})
        key = '"bytes": ' + str(receipt["bytes"])
        invalid.extend([valid.replace(key, key + ".000000000000001"), valid.replace(key, key + "," + key)])
        for text in invalid:
            saved.write_text(text, encoding="utf-8")
            rejected = self.run_cli("verify-receipt", saved, self.work / "missing.csv", status=2)
            self.assertEqual(rejected.stdout, "")
            self.assertNotIn("ENOENT", rejected.stderr)
        saved.write_text(valid, encoding="utf-8")
        self.run_cli("verify-receipt", saved, self.work / "absent.csv", status=2)
        self.run_cli("verify-receipt", saved, self.work, status=2)
        self.run_cli("verify-receipt", saved, out, "--receipt", status=2)

    def test_verify_receipt_large_file_and_changed_input(self):
        out = self.work / "large.csv"
        saved = self.work / "report.json"
        report = self.json_cli("align", REFERENCE, DEVICE, out, "--receipt")
        digest = hashlib.sha256()
        block = b"21,device,0,,x\n" * 4500
        with out.open("wb") as file:
            for _ in range(130):
                file.write(block)
                digest.update(block)
        self.assertGreater(out.stat().st_size, 8 * 1024 * 1024)
        report["receipt"].update(bytes=out.stat().st_size, sha256=digest.hexdigest().upper())
        saved.write_text(json.dumps(report), encoding="utf-8")
        env = self.preload("""
const fs = require('node:fs'), read = fs.readSync;
fs.readSync = (fd, buf, start, n, pos) => {
  if (n > 65536) throw Error('unbounded read');
  return read(fd, buf, start, Math.min(n, 10033), pos);
};
""")
        args = ["verify-receipt", saved, out]
        self.assertTrue(self.json_cli(*args, env=env)["passed"])
        env = self.preload("""
const fs = require('node:fs'), read = fs.readSync;
let changed = false;
fs.readSync = (fd, buf, start, n, pos) => {
  const count = read(fd, buf, start, n, pos);
  if (!changed && n === 65536 && count === 65536) {
    changed = true;
    fs.appendFileSync(process.env.CLOCK_TIMELINE, '!');
  }
  return count;
};
""")
        err = self.run_cli(*args, status=2, env={**env, "CLOCK_TIMELINE": str(out)})
        self.assertIn("changed", err.stderr)
        self.assertEqual(err.stdout, "")

    @unittest.skipUnless(os.name == "nt", "Windows short paths")
    def test_delivery_windows_short_directory_name(self):
        import ctypes
        directory = self.work / "Long directory for short name resolution"
        directory.mkdir()
        buf = ctypes.create_unicode_buffer(32768)
        n = ctypes.windll.kernel32.GetShortPathNameW(str(directory), buf, len(buf))
        if not 0 < n < len(buf) or Path(buf.value) == directory:
            self.skipTest("8.3 aliases unavailable on this volume")
        target = Path(buf.value) / "new.csv"
        self.assertEqual(self.json_cli("inspect-staging", target.parent)["entries"], [])
        report = self.json_cli("align", "--receipt", REFERENCE, DEVICE, target)
        self.check_receipt(report, directory / "new.csv", "hard_link")
        self.run_cli("align", REFERENCE, DEVICE, target, "--portable-output", status=2)

    @unittest.skipUnless(os.name == "nt", "Win32 filenames")
    def test_delivery_rejects_unsafe_windows_names_before_staging(self):
        # Only inject the unsafe argument after installing a no-write guard.
        env = self.preload("""
const fs = require('node:fs'), p = require('node:path');
fs.mkdtempSync = fs.linkSync = () => { throw Error('unexpected staging'); };
const open = fs.openSync;
fs.openSync = (path, flags, ...args) => {
  if (typeof flags === 'string' && /[wa+]/.test(flags)) throw Error('unexpected write');
  return open(path, flags, ...args);
};
process.argv[process.argv.length - 1] = p.join(__dirname, process.env.BAD_NAME);
""")
        existing = self.work / "exist.csv"
        existing.write_bytes(b"original")
        for name in ["exist.csv.", "out.csv ", "CoN", "prn", "Aux.log", "NUL.csv.gz",
                     "nul .csv", "com1", "LPT9.txt", "COM¹", "Lpt³.csv", "CONIN$", "conout$.csv",
                     'a"b', "a<b", "a>b", "a|b", "a*b", "a?b", "a:b", "a\x1fb"]:
            with self.subTest(name=name):
                result = self.run_cli("align", "--portable-output", "--receipt", REFERENCE, DEVICE,
                                      existing, status=2, env={**env, "BAD_NAME": name})
                self.assertIn("expected an output filename", result.stderr)
                self.assertEqual(result.stdout, "")
        self.assertEqual(existing.read_bytes(), b"original")
        self.assertEqual(set(self.work.iterdir()), {existing, self.work / "inject.cjs"})

    @unittest.skipUnless(os.name == "nt", "Win32 drive aliases")
    def test_delivery_tilde_does_not_authorize_a_different_drive(self):
        directory = self.work / "DATA~1"
        directory.mkdir()
        env = self.preload("""
const fs = require('node:fs'), p = require('node:path');
const dir = p.join(__dirname,'DATA~1'), real = fs.realpathSync.native, stat = fs.lstatSync;
// Model a substituted drive with matching directory identity but a different root.
const other = (dir[0].toUpperCase() === 'X' ? 'Y' : 'X') + dir.slice(1);
fs.realpathSync.native = path => path === dir ? other : real(path);
fs.lstatSync = (path, ...args) => stat(path === other ? dir : path, ...args);
fs.mkdtempSync = () => { throw Error('unexpected staging'); };
""")
        for args in [["align", REFERENCE, DEVICE, directory / "out.csv"], ["inspect-staging", directory]]:
            self.assertIn("expected a real", self.run_cli(*args, status=2, env=env).stderr)

    def test_delivery_rejects_nested_directory_links_even_before_dotdot(self):
        real = self.work / "real"
        sub = real / "nested"
        sub.mkdir(parents=True)
        link = self.work / "link"
        if os.name == "nt":
            subprocess.run(["node", "-e", "require('node:fs').symlinkSync(...process.argv.slice(1), 'junction')",
                            str(real), str(link)], check=True)
        else:
            link.symlink_to(real, target_is_directory=True)
        for path in [link / "nested" / "out.csv", link / ".." / "out.csv"]:
            self.run_cli("align", REFERENCE, DEVICE, path, "--portable-output", status=2)
            self.run_cli("inspect-staging", path.parent, status=2)
        self.assertFalse((sub / "out.csv").exists())
        self.assertFalse((self.work / "out.csv").exists())
        allowed = sub / ".." / "out.csv"
        self.run_cli("align", REFERENCE, DEVICE, allowed)
        self.assertTrue((real / "out.csv").is_file())

    def test_delivery_receipt_and_utf8_chunks(self):
        base = self.work / "timeline.csv"
        fit = self.json_cli("align", "--receipt", REFERENCE, DEVICE, base)
        self.check_receipt(fit, base, "hard_link")
        saved = self.work / "model.json"
        saved.write_text(json.dumps(fit), encoding="utf-8")
        header = b"device_time_s,event\r\n1,\""
        label = "x" * (65535 - len(header)) + "🔬温度\n\"sensor\""
        events = self.work / "events.csv"
        events.write_bytes(header + label.replace('"', '""').encode("utf-8") + b'"\r\n')
        new = self.work / "new.csv"
        report = self.json_cli("apply", saved, events, new, "--receipt")
        self.check_receipt(report, new, "hard_link")
        with new.open(encoding="utf-8", newline="") as handle:
            self.assertEqual(next(csv.DictReader(handle))["event"], label)
        invalid = self.work / "invalid.csv"
        invalid.write_bytes(b"device_time_s,event\n1,\xf0\x9f")
        refused = self.work / "refused.csv"
        self.run_cli("apply", saved, invalid, refused, status=2)
        self.assertFalse(refused.exists())
        self.run_cli("verify", REFERENCE, DEVICE, "--receipt", status=2)
        self.run_cli("apply", saved, events, refused, "--receipt", "--receipt", status=2)
        blocked = self.json_cli("apply", saved, events, refused, "--receipt",
                                "--strict", "--max-error-ms", "1", status=4)
        self.assertNotIn("receipt", blocked)
        self.assertFalse(refused.exists())

    def test_delivery_partial_writes_fsync_and_exclusive_race(self):
        expected = self.work / "normal.csv"
        report = self.json_cli("align", REFERENCE, DEVICE, expected)
        self.assertNotIn("receipt", report)
        env = self.preload("""
const fs = require('node:fs'), write = fs.writeSync;
fs.writeSync = (fd, data, start, count, ...tail) =>
  write(fd, data, start, fd > 2 && Buffer.isBuffer(data) ? Math.min(7, count) : count, ...tail);
""")
        short = self.work / "short.csv"
        self.check_receipt(self.json_cli("align", REFERENCE, DEVICE, short, "--receipt", env=env),
                           short, "hard_link")
        self.assertEqual(short.read_bytes(), expected.read_bytes())
        env = self.preload("require('node:fs').fsyncSync = () => {throw Error('forced fsync failure')};")
        failed = self.work / "failed.csv"
        err = self.run_cli("align", REFERENCE, DEVICE, failed, "--receipt", status=2, env=env)
        self.assertIn("forced fsync failure", err.stderr)
        self.assertFalse(failed.exists())
        self.assertEqual(err.stdout, "")
        env = self.preload("require('node:fs').fsyncSync = () => { throw Object.assign(Error(), {code:'EIO'}) }")
        err = self.run_cli("align", REFERENCE, DEVICE, failed, status=2, env=env)
        self.assertIn("EIO", err.stderr)
        self.assertFalse(failed.exists())
        env = self.preload("""
const fs = require('node:fs'), sync = fs.fsyncSync;
fs.fsyncSync = fd => {
  if (fs.fstatSync(fd).isFile()) fs.writeSync(fd, Buffer.from('!'), 0, 1, 0);
  sync(fd);
};
""")
        err = self.run_cli("align", REFERENCE, DEVICE, failed, "--receipt", status=2, env=env)
        self.assertIn("checksum mismatch", err.stderr)
        self.assertFalse(failed.exists())
        env = self.preload("""
const fs = require('node:fs'), link = fs.linkSync;
fs.linkSync = (src, dst) => {
  fs.writeFileSync(dst, 'winner', {flag:'wx'});
  link(src, dst);
};
""")
        self.run_cli("align", REFERENCE, DEVICE, failed, "--portable-output", status=2, env=env)
        self.assertEqual(failed.read_text(encoding="utf-8"), "winner")
        self.assertEqual(self.json_cli("inspect-staging", self.work)["entries"], [])

    def test_delivery_inspection_rechecks_directory_after_open(self):
        env = self.preload("""
const fs = require('node:fs'), open = fs.opendirSync, stat = fs.lstatSync;
fs.opendirSync = (...args) => {
  if (process.platform === 'linux' && fs.existsSync('/proc/self/fd') &&
      !args[0].startsWith('/proc/self/fd/')) throw Error('inspection did not use the verified fd');
  const dir = open(...args);
  fs.lstatSync = (...args) => {
    const info = stat(...args);
    info.ino += 1n;
    return info;
  };
  dir.readSync = () => { throw Error('unexpected enumeration'); };
  return dir;
};
""")
        result = self.run_cli("inspect-staging", self.work, status=2, env=env)
        self.assertIn("directory replaced", result.stderr)
        self.assertEqual(result.stdout, "")

    def test_delivery_staging_inspection_never_follows_or_deletes(self):
        existing = self.work / ".moonclocksync-active"
        existing.mkdir()
        protected = existing / "timeline.csv"
        protected.write_bytes(b"not ours")
        (self.work / ".moonclocksync-lookalike").write_bytes(b"not ours")
        (self.work / "unrelated").mkdir()
        result = self.json_cli("inspect-staging", self.work)
        self.assertFalse(result["truncated"])
        self.assertEqual(result["entries"], [
            {"name": existing.name, "kind": "directory"},
            {"name": ".moonclocksync-lookalike", "kind": "other"},
        ])
        self.assertEqual(protected.read_bytes(), b"not ours")
        self.run_cli("inspect-staging", protected, status=2)
        self.run_cli("inspect-staging", self.work, "--portable-output", status=2)
        env = self.preload("""
const fs = require('node:fs'), mk = fs.mkdtempSync, sync = fs.fsyncSync;
let source;
fs.mkdtempSync = (...args) => {
  const dir = mk(...args);
  source = require('node:path').join(dir, 'timeline.csv');
  return dir;
};
fs.fsyncSync = fd => {
  sync(fd);
  fs.renameSync(source,source + '.original');
  fs.writeFileSync(source,'foreign');
};
""")
        out = self.work / "replaced.csv"
        rejected = self.run_cli("align", REFERENCE, DEVICE, out, status=2, env=env)
        self.assertIn("replaced", rejected.stderr)
        self.assertFalse(out.exists())
        report = self.json_cli("inspect-staging", self.work)
        self.assertEqual(len(report["entries"]), 3)
        replaced = next(row for row in report["entries"] if row not in result["entries"])
        self.assertEqual((self.work / replaced["name"] / "timeline.csv").read_bytes(), b"foreign")

    def test_delivery_symlinks_are_rejected(self):
        root = self.work / "real"
        root.mkdir()
        dangling = self.work / "missing"
        link = self.work / ".moonclocksync-link"
        alias = self.work / "input-link"
        output = self.work / "timeline.csv"
        try:
            link.symlink_to(root, target_is_directory=True)
            alias.symlink_to(REFERENCE)
            output.symlink_to(dangling)
        except (OSError, NotImplementedError):
            if os.name != "nt":
                self.skipTest("symlink creation unavailable")
            if not link.is_symlink():
                subprocess.run(["node", "-e", "require('node:fs').symlinkSync(...process.argv.slice(1), 'junction')",
                                str(root), str(link)], check=True)
            self.run_cli("inspect-staging", link, status=2)
            self.run_cli("align", REFERENCE, DEVICE, link / "output.csv", status=2)
            self.assertEqual(list(root.iterdir()), [])
            self.skipTest("Directory junction checked, file symlinks unavailable")
        self.run_cli("inspect-staging", link, status=2)
        self.assertEqual(self.json_cli("inspect-staging", self.work)["entries"],
                         [{"name": link.name, "kind": "symlink"}])
        self.run_cli("verify", alias, DEVICE, status=2)
        self.run_cli("align", REFERENCE, DEVICE, link / "output.csv", status=2)
        self.run_cli("align", REFERENCE, DEVICE, output, "--portable-output", status=2)
        self.assertTrue(output.is_symlink())
        self.assertFalse(dangling.exists())
        self.assertEqual(list(root.iterdir()), [])

    def test_delivery_stdout_waits_for_drain_and_reports_broken_pipe(self):
        identifier = "🔬测" * 24000
        ref = self.emit("ref.csv", ["pulse_id", "device_time_s"], [(identifier, 1)])
        dev = self.emit("dev.csv", ["pulse_id", "device_time_s"], [(identifier, 2)])
        model = self.work / "id.json"
        model.write_text('{"device_origin_s":0,"reference_origin_s":0,"rate":1}', encoding="utf-8")
        args = ["check-model", model, ref, dev, "--max-error-ms", "0"]
        env = self.preload("""
const real = process.stdout;
const out = new (require('node:events').EventEmitter)();
let waiting = false;
out.write = text => {
  if (waiting || text.length > 16384) throw Error('unbounded stdout write');
  waiting = true;
  real.write(text, () => { waiting = false; out.emit('drain'); });
  return false;
};
Object.defineProperty(process, 'stdout', {value:out});
""")
        report = self.json_cli(*args, status=3, env=env)
        self.assertEqual(report["worst_pulse"]["pulse_id"], identifier)
        env = self.preload("""
const out = process.stdout;
out.write = () => {
  setImmediate(() => out.emit('error',Object.assign(Error('pipe closed'), {code:'EPIPE'})));
  return false;
};
""")
        broken = self.run_cli(*args, status=2, env=env)
        self.assertIn("EPIPE", broken.stderr)
        self.assertNotIn("Unhandled", broken.stderr)
        self.assertEqual(broken.stdout, "")
        self.assertNotIn("already published", broken.stderr)
        out = self.work / "delivered.csv"
        err = self.run_cli("align", REFERENCE, DEVICE, out, "--receipt", status=2, env=env)
        self.assertIn("CSV already published", err.stderr)
        self.assertTrue(out.is_file())

    def test_delivery_stdout_final_chunk_closes_before_drain(self):
        env = self.preload("""
const out = new (require('node:events').EventEmitter)();
out.write = () => {
  setImmediate(() => out.emit('close'));
  return false;
};
Object.defineProperty(process, 'stdout', {value:out});
""")
        out = self.work / "published.csv"
        closed = self.run_cli("align", REFERENCE, DEVICE, out, status=2, env=env)
        self.assertIn("stream closed", closed.stderr)
        self.assertIn("CSV already published", closed.stderr)
        self.assertEqual(closed.stdout, "")
        self.assertTrue(out.is_file())
        closed = self.run_cli("plan", "10", "--max-rate-ppm", "20", "--max-error-ms", "0",
                              status=2, env=env)
        self.assertIn("report delivery failed", closed.stderr)
        self.assertNotIn("already published", closed.stderr)
        # A real Writable can accept the final write without backpressure
        # and still be destroyed before its asynchronous write completes.
        for high_water_mark in (1, 102400):
            for early in (True, False):
                env = self.preload("""
const { Writable } = require('node:stream');
const real = process.stdout;
const out = new Writable({
  highWaterMark: %d,
  write(chunk, _encoding, done) {
    setImmediate(() => {
      if (%s) this.destroy();
      else real.write(chunk, () => { done(); this.destroy(); });
    });
  }
});
Object.defineProperty(process, 'stdout', {value:out});
""" % (high_water_mark, json.dumps(early)))
                result = self.run_cli("--version", status=2 if early else 0, env=env)
                if early:
                    self.assertIn("stream closed", result.stderr)
                    self.assertEqual(result.stdout, "")
                else:
                    self.assertTrue(result.stdout.strip())
                    self.assertEqual(result.stderr, "")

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
        copy = self.json_cli("align", REFERENCE, "--portable-output", DEVICE, output, "--receipt", env=env)
        self.check_receipt(copy, output, "exclusive_copy")
        data = output.read_bytes()
        self.run_cli("align", REFERENCE, DEVICE, output, "--portable-output", status=2, env=env)
        self.assertEqual(output.read_bytes(), data)

    def test_check_model_scores_new_pulses_and_distinguishes_failure_from_invalid_input(self):
        saved = self.work / "model.json"
        trained = self.run_cli("align", REFERENCE, DEVICE, self.work / "training.csv")
        saved.write_text(trained.stdout, encoding="utf-8")
        args = ("check-model", saved, ROOT / "examples/check-reference.csv", ROOT / "examples/check-device.csv")
        summary = self.json_cli(*args)
        self.assertEqual(summary["generator"], json.loads(trained.stdout)["generator"])
        self.assertEqual(summary["matched_pulses"], 5)
        for field in ("passed", "exceeded_pulses", "max_error_ms"):
            self.assertNotIn(field, summary)
        failed = self.json_cli(*args, "--max-error-ms", "1", status=3)
        self.assertEqual(failed["errors"], summary["errors"])
        self.assertEqual(failed["worst_pulse"]["pulse_id"], "v4")
        self.assertAlmostEqual(failed["worst_pulse"]["signed_error_ms"], -3)
        self.assertFalse(failed["passed"])
        self.assertEqual(failed["exceeded_pulses"], 1)
        ok = self.json_cli("check-model", "--max-error-ms", "3", *args[1:])
        self.assertTrue(ok["passed"])
        self.assertEqual(ok["exceeded_pulses"], 0)
        for flags in (("--max-error-ms",), ("--max-error-ms", "-1"), ("--max-error-ms", "NaN"),
                      ("--max-error-ms", "1", "--max-error-ms", "2"), ("--auto",)):
            with self.subTest(flags=flags):
                self.run_cli(*args, *flags, status=2)
        self.run_cli("verify", REFERENCE, DEVICE, "--max-error-ms", 1, status=2)
        self.run_cli("check-model", saved, REFERENCE, args[-1], status=2)

    def test_failed_check_flushes_large_json_to_a_pipe(self):
        saved = self.work / "nested.json"
        model = {"device_origin_s": 0, "reference_origin_s": 0, "rate": 1}
        saved.write_text(json.dumps({"calibration": {"model": model}}), encoding="utf-8")
        long_id = "脉冲" * 24000
        ref = self.emit("ref.csv", ["pulse_id", "device_time_s"], [(long_id, 1)])
        dev = self.emit("dev.csv", ["pulse_id", "device_time_s"], [(long_id, 2)])
        report = self.json_cli("check-model", saved, ref, dev, "--max-error-ms", "0", status=3)
        self.assertEqual(report["worst_pulse"]["pulse_id"], long_id)
        self.assertEqual(report["worst_pulse"]["signed_error_ms"], 1000)

    def test_reject_lossy_input_before_export(self):
        model = self.work / "model.json"
        out = self.work / "blocked.csv"
        identity = '{"device_origin_s":0,"reference_origin_s":0,"rate":1}'
        for invalid in [
            identity.replace('"reference_origin_s":0', '"reference_origin_s":1e-900'),
            '{"model":' + identity + ',"calibration":{"model":' + identity + '}}',
            '{"model":' + identity + ',"calibration":null}',
        ]:
            model.write_text(invalid, encoding="utf-8")
            self.run_cli("apply", model, DEVICE, out, status=2)
        model.write_text(identity, encoding="utf-8")
        data = self.emit("tiny.csv", ["device_time_s", "event"], [("-1e-900", "sample")])
        self.run_cli("apply", model, data, out, status=2)
        args = ["audit", model, REFERENCE, REFERENCE, "--independent", "--max-error-ms", 0]
        self.run_cli(*args, "--min-shared", "3.000000000000000001", status=2)
        config = self.work / "config.json"
        config.write_text('{"window_count":3.000000000000000001}', encoding="utf-8")
        self.run_cli("align", REFERENCE, DEVICE, out, "--config", config, status=2)
        self.assertFalse(out.exists())

    def test_saved_training_warnings_survive_repeated_checks(self):
        path = self.work / "history.json"
        rows = self.emit("evidence.csv", ["pulse_id", "device_time_s"], [(i, i) for i in range(3)])
        model = {"device_origin_s": 0, "reference_origin_s": 0, "rate": 1}
        saved = {"model": model, "audit": {"reported_training_breaks": 2}}
        for _ in range(3):
            path.write_text(json.dumps(saved), encoding="utf-8")
            report = self.json_cli("audit", path, rows, rows, "--independent", "--max-error-ms", 0, status=4)
            self.assertEqual(report["reported_training_breaks"], 2)
            self.assertIn("reported_training_discontinuity", report["reasons"])
            saved = {"calibration": {"model": model, "audit": report}}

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

    def test_apply_accepts_large_align_edges_report_over_8_mib(self):
        report_path = self.work / "large-report.json"
        interval = '{"first":{"reference_pulse":1,"device_pulse":1},"last":{"reference_pulse":2,"device_pulse":2},"reference_span_s":1,"device_span_s":1,"rate_ppm":0}'
        intervals = ",".join([interval] * 65000)
        payload = (
            '{"matching":{"intervals":['
            + intervals
            + ']},"calibration":{"model":{"device_origin_s":0,"reference_origin_s":10,"rate":1,"correction_knots":[]}}}'
        )
        self.assertGreater(len(payload.encode("utf-8")), 8 * 1024 * 1024)
        report_path.write_text(payload, encoding="utf-8")
        events = self.emit("large-apply-device.csv", ["device_time_s", "event"], [(5.0, "mark")])
        out = self.work / "large-applied.csv"
        applied = self.json_cli("apply", report_path, events, out)
        self.assertEqual(applied["applied_rows"], 1)
        with out.open(encoding="utf-8", newline="") as handle:
            rows = list(csv.DictReader(handle))
        self.assertEqual(len(rows), 1)
        self.assertEqual(float(rows[0]["aligned_time_s"]), 15.0)

    def test_help_option_terminator_duplicate_json_keys_and_empty_output(self):
        help_out = self.run_cli("--help").stdout
        self.assertIn("MoonClockSync", help_out)
        self.assertIn("align-edges", help_out)
        self.assertIn("check-model", help_out)

        # Paths starting with "--" work after the "--" option terminator.
        dashed_dev = self.work / "--device.csv"
        dashed_dev.write_bytes(DEVICE.read_bytes())
        dashed_out = self.work / "--timeline.csv"
        aligned = self.json_cli("align", "--", REFERENCE, dashed_dev, dashed_out)
        self.assertEqual(aligned["matched_pulses"], 10)
        self.assertTrue(dashed_out.is_file())

        # Duplicate JSON keys are rejected in both --config and apply model JSON.
        dup_cfg = self.work / "dup-config.json"
        dup_cfg.write_text('{"mad_multiplier":5,"mad_multiplier":6}', encoding="utf-8")
        self.run_cli("verify", "--config", dup_cfg, REFERENCE, DEVICE, status=2)
        dup_model = self.work / "dup-model.json"
        dup_model.write_text(
            '{"device_origin_s":0,"reference_origin_s":0,"rate":1,"rate":2}',
            encoding="utf-8",
        )
        self.run_cli("apply", dup_model, DEVICE, self.work / "dup-out.csv", status=2)
        self.assertFalse((self.work / "dup-out.csv").exists())

        # Empty output path fails cleanly without leaving staging directories.
        before_temp = set(ROOT.glob(".moonclocksync-*"))
        empty_err = self.run_cli("align", REFERENCE, DEVICE, "", status=2).stderr
        self.assertIn("empty", empty_err.lower())
        after_temp = set(ROOT.glob(".moonclocksync-*"))
        self.assertEqual(before_temp, after_temp)


if __name__ == "__main__":
    unittest.main()
