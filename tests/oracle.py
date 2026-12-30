"""Independent pure-Python numerical oracle for MoonClockSync.

Verifies OLS affine calibration, epoch-scale numerical stability, local MAD
outlier screening, piecewise knot interpolation & local endpoint rates,
four-fold holdouts, fixed-model checks (including exact nearest-rank P95),
event bounds, model differences and edge matching against the compiled MoonBit CLI without third-party packages.
"""

from __future__ import annotations

import csv
from fractions import Fraction
from itertools import combinations
import json
import math
from pathlib import Path
import subprocess
import tempfile

if not __debug__:
    raise RuntimeError("Tests require Python assertions. Remove -O and PYTHONOPTIMIZE.")


ROOT = Path(__file__).resolve().parents[1]


def run_cli(*args: object, status: int = 0) -> str:
    result = subprocess.run(
        ["moon", "run", "--target", "js", "cmd/main", "--", *map(str, args)],
        cwd=ROOT,
        capture_output=True,
        encoding="utf-8",
        timeout=90,
        check=False,
    )
    if result.returncode != status:
        raise AssertionError(f"CLI failed ({result.returncode}): {result.stderr}")
    return result.stdout


def binary_field(value: int | float) -> Fraction:
    """Recover the represented binary64 for a numeric JSON measurement, never an index."""
    # Shortest round-trip text may parse as an integer different
    # from its stored value. Reject booleans and strings, even if float() accepts them.
    assert type(value) in (int, float)
    return Fraction(float(value))


def assert_close(actual: float, expected: float, tol: float, label: str) -> None:
    diff = abs(actual - expected)
    if not math.isfinite(diff) or diff > tol:
        raise AssertionError(f"{label}: actual={actual!r} expected={expected!r} diff={diff:.3e} > {tol:.3e}")


def median_exact(values: list[Fraction]) -> Fraction:
    ordered = sorted(values)
    mid = len(ordered) // 2
    if len(ordered) % 2 == 0:
        return (ordered[mid - 1] + ordered[mid]) / 2
    return ordered[mid]


def exact_ols(pairs: list[tuple[str, Fraction, Fraction]]) -> tuple[Fraction, Fraction, Fraction]:
    """Exact rational OLS fit returning (device_origin, reference_origin, rate)."""
    n = len(pairs)
    assert n >= 3
    x_mean = sum(d for _, d, _ in pairs) / n
    y_mean = sum(r for _, _, r in pairs) / n
    xx = sum((d - x_mean) ** 2 for _, d, _ in pairs)
    xy = sum((d - x_mean) * (r - y_mean) for _, d, r in pairs)
    rate = xy / xx
    return x_mean, y_mean, rate


def exact_summary(errors_ms: list[Fraction]) -> tuple[float, float, float]:
    ordered = sorted(errors_ms)
    n = len(ordered)
    med = float(median_exact(ordered))
    p95 = float(ordered[n - n // 20 - 1])
    mx = float(ordered[-1])
    return med, p95, mx


def write_csv(path: Path, header: list[str], rows: list[tuple[object, ...]]) -> Path:
    with path.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.writer(handle, lineterminator="\n")
        writer.writerow(header)
        writer.writerows(rows)
    return path


def verify_examples_and_epoch(work: Path) -> None:
    # 1. Shipped examples/reference.csv and examples/device.csv
    ref_rows = list(csv.DictReader((ROOT / "examples" / "reference.csv").open(encoding="utf-8")))
    dev_rows = list(csv.DictReader((ROOT / "examples" / "device.csv").open(encoding="utf-8")))
    ref_map = {r["pulse_id"]: Fraction(r["device_time_s"]) for r in ref_rows if r["pulse_id"]}
    pairs = sorted(
        [(r["pulse_id"], Fraction(r["device_time_s"]), ref_map[r["pulse_id"]]) for r in dev_rows if r["pulse_id"] in ref_map],
        key=lambda item: item[2],
    )
    x0, y0, rate = exact_ols(pairs)
    out_csv = work / "examples-timeline.csv"
    report = json.loads(run_cli("align", ROOT / "examples" / "reference.csv", ROOT / "examples" / "device.csv", out_csv))
    assert_close(report["model"]["rate"], float(rate), 1e-13, "examples rate")
    assert_close(report["drift_ppm"], float((rate - 1) * 1_000_000), 1e-7, "examples drift_ppm")
    assert report["rejected_ids"] == []
    with out_csv.open(encoding="utf-8", newline="") as handle:
        exported = list(csv.DictReader(handle))
    event_row = next(r for r in exported if r["event"] == "current rose, phase A")
    expected_event_t = float(y0 + (Fraction("31.07") - x0) * rate)
    assert_close(float(event_row["aligned_time_s"]), expected_event_t, 1e-12, "examples aligned event")

    # Use the training CSVs' rational OLS above, independently of the serialized model.
    model_file = work / "example-report.json"
    model_file.write_text(json.dumps(report), encoding="utf-8")
    ref_check = ROOT / "examples" / "check-reference.csv"
    dev_check = ROOT / "examples" / "check-device.csv"
    with ref_check.open(encoding="utf-8") as handle:
        actual_times = {r["pulse_id"]: Fraction(r["device_time_s"]) for r in csv.DictReader(handle)}
    with dev_check.open(encoding="utf-8") as handle:
        signed = {
            r["pulse_id"]: (y0 + (Fraction(r["device_time_s"]) - x0) * rate - actual_times[r["pulse_id"]]) * 1000
            for r in csv.DictReader(handle)
        }
    worst = max(signed, key=lambda pid: abs(signed[pid]))
    summary = exact_summary([abs(v) for v in signed.values()])
    checked = json.loads(run_cli("check-model", model_file, ref_check, dev_check, "--max-error-ms", "3"))
    assert checked["matched_pulses"] == len(signed)
    assert checked["passed"] and checked["exceeded_pulses"] == 0
    for field, value in zip(("median_ms", "p95_ms", "max_ms"), summary, strict=True):
        assert_close(checked["errors"][field], value, 1e-10, f"check-model {field}")
    assert checked["worst_pulse"]["pulse_id"] == worst
    assert_close(checked["worst_pulse"]["signed_error_ms"], float(signed[worst]), 1e-10, "check-model signed error")

    # 2. Epoch-scale timestamps (1.7e9 s) testing catastrophic cancellation resistance
    ref_epoch = []
    dev_epoch = []
    epoch_pairs = []
    base = Fraction(1_700_000_000)
    true_rate = Fraction("1.0000375")
    for i in range(40):
        d = base + Fraction(i * 10)
        r = base + Fraction("2.5") + Fraction(i * 10) * true_rate
        pid = f"p{i}"
        ref_epoch.append((pid, f"{float(r):.9f}", ""))
        dev_epoch.append((pid, f"{float(d):.9f}", ""))
        epoch_pairs.append((pid, Fraction(f"{float(d):.9f}"), Fraction(f"{float(r):.9f}")))
    ref_path = write_csv(work / "epoch-ref.csv", ["pulse_id", "device_time_s", "event"], ref_epoch)
    dev_path = write_csv(work / "epoch-dev.csv", ["pulse_id", "device_time_s", "event"], dev_epoch)
    ex_x0, ex_y0, ex_rate = exact_ols(epoch_pairs)
    epoch_out = work / "epoch-timeline.csv"
    epoch_report = json.loads(run_cli("align", ref_path, dev_path, epoch_out))
    assert_close(epoch_report["model"]["rate"], float(ex_rate), 1e-12, "epoch rate")
    assert_close(epoch_report["drift_ppm"], float((ex_rate - 1) * 1_000_000), 1e-6, "epoch drift_ppm")
    assert_close(
        epoch_report["model"]["reference_origin_s"]
        + (float(epoch_pairs[20][1]) - epoch_report["model"]["device_origin_s"]) * epoch_report["model"]["rate"],
        float(ex_y0 + (epoch_pairs[20][1] - ex_x0) * ex_rate),
        1e-9,
        "epoch midpoint mapping",
    )


def verify_outlier_screening(work: Path) -> None:
    ref_rows = []
    dev_rows = []
    clean_pairs = []
    for i in range(60):
        d = Fraction(i * 5)
        r = Fraction("120.5") + d * Fraction("1.000075")
        if i == 17 or 25 <= i < 32:
            d_obs = d + Fraction("0.015")
        elif i == 43:
            d_obs = d - Fraction("0.022")
        else:
            d_obs = d
            clean_pairs.append((f"p{i}", d_obs, r))
        ref_rows.append((f"p{i}", str(float(r)), ""))
        dev_rows.append((f"p{i}", str(float(d_obs)), ""))
    ref_path = write_csv(work / "screen-ref.csv", ["pulse_id", "device_time_s", "event"], ref_rows)
    dev_path = write_csv(work / "screen-dev.csv", ["pulse_id", "device_time_s", "event"], dev_rows)
    out_csv = work / "screen-timeline.csv"
    report = json.loads(run_cli("align", ref_path, dev_path, out_csv))
    expected_rejected = ["p17", *(f"p{i}" for i in range(25, 32)), "p43"]
    assert report["rejected_ids"] == expected_rejected, report["rejected_ids"]
    assert_close(report["outlier_cutoff_ms"], 1.0, 1e-12, "screening floor cutoff_ms")
    _, _, clean_rate = exact_ols(clean_pairs)
    assert_close(report["model"]["rate"], float(clean_rate), 1e-13, "screened OLS rate")
    assert_close(report["drift_ppm"], 75.0, 1e-9, "screened drift_ppm")


def verify_piecewise_and_holdouts(work: Path) -> None:
    # Curved drift clock: ref = 18 + 1.00004*t + 2.5e-7*t^2 over 240 pulses
    ref_rows = []
    dev_rows = []
    pairs: list[tuple[str, Fraction, Fraction]] = []
    for i in range(240):
        t = Fraction(i)
        r = Fraction(18) + t * Fraction("1.00004") + t * t * Fraction("0.00000025")
        ref_rows.append((str(i), f"{float(r):.12f}", ""))
        dev_rows.append((str(i), str(i), ""))
        pairs.append((str(i), t, Fraction(f"{float(r):.12f}")))
    ref_path = write_csv(work / "curve-ref.csv", ["pulse_id", "device_time_s", "event"], ref_rows)
    dev_path = write_csv(work / "curve-dev.csv", ["pulse_id", "device_time_s", "event"], dev_rows)
    cfg_path = work / "curve-cfg.json"
    cfg_path.write_text(json.dumps({"window_count": 6, "local_end_rates": True}), encoding="utf-8")

    # An input just below a mathematical boundary can multiply to an
    # exact integer in binary64. Use rational bins, including this case.
    xs = [i / 60 for i in range(61)]
    assert Fraction(xs[10]) * 6 < 1 == xs[10] * 6
    path = write_csv(work / "grid.csv", ["pulse_id", "device_time_s"], list(enumerate(xs)))
    bins = [[] for _ in range(6)]
    for x in xs:
        bins[min(5, Fraction(x) * 6 // 1)].append(Fraction(x))
    grid = json.loads(run_cli("align", path, path, work / "grid-out.csv", "--piecewise", "--config", cfg_path))
    assert [k["device_time_s"] for k in grid["model"]["correction_knots"]] == [
        float(median_exact(row)) for row in bins
    ]

    # Independent piecewise knot calculation
    x0, y0, base_rate = exact_ols(pairs)
    first_t = pairs[0][1]
    span = pairs[-1][1] - first_t
    windows: list[tuple[list[Fraction], list[Fraction]]] = [([], []) for _ in range(6)]
    for _, d, r in pairs:
        idx = min(5, (d - first_t) * 6 // span)
        res = r - (y0 + (d - x0) * base_rate)
        windows[idx][0].append(d)
        windows[idx][1].append(res)
    expected_knots = [(median_exact(ds), median_exact(cs)) for ds, cs in windows]

    out_csv = work / "curve-timeline.csv"
    pw_report = json.loads(run_cli("align", "--config", cfg_path, ref_path, dev_path, out_csv, "--piecewise"))
    got_knots = pw_report["model"]["correction_knots"]
    assert len(got_knots) == len(expected_knots) == 6
    for idx, (got, (exp_d, exp_c)) in enumerate(zip(got_knots, expected_knots, strict=True)):
        assert_close(got["device_time_s"], float(exp_d), 1e-12, f"knot[{idx}].device_time_s")
        assert_close(got["correction_s"], float(exp_c), 1e-11, f"knot[{idx}].correction_s")

    # Verify local endpoint rates & apply on exterior + interior events
    def knot_img(k: tuple[Fraction, Fraction]) -> Fraction:
        return y0 + (k[0] - x0) * base_rate + k[1]

    start_rate = (knot_img(expected_knots[1]) - knot_img(expected_knots[0])) / (expected_knots[1][0] - expected_knots[0][0])
    end_rate = (knot_img(expected_knots[-1]) - knot_img(expected_knots[-2])) / (expected_knots[-1][0] - expected_knots[-2][0])
    assert_close(pw_report["model"]["start_rate"], float(start_rate), 1e-12, "start_rate")
    assert_close(pw_report["model"]["end_rate"], float(end_rate), 1e-12, "end_rate")

    report_json = work / "pw-report.json"
    report_json.write_text(json.dumps(pw_report), encoding="utf-8")
    frames = [(i / 50, f"frame-{i}") for i in range(975, 10975)]
    probe_events = write_csv(
        work / "probe-events.csv",
        ["device_time_s", "event"],
        [(-20.0, "before"), (120.5, "middle"), (270.0, "after"), *frames],
    )
    applied_csv = work / "probe-applied.csv"
    run_cli("apply", report_json, probe_events, applied_csv)
    with applied_csv.open(encoding="utf-8", newline="") as handle:
        records = list(csv.DictReader(handle))
    expected_rows = [(-20.0, "before"), (120.5, "middle"), (270.0, "after"), *frames]
    if [(float(r["device_time_s"]), r["event"]) for r in records] != sorted(expected_rows, key=lambda row: row[0]):
        raise AssertionError("apply changed row count, device times, labels or order")
    applied_rows = {r["event"]: float(r["aligned_time_s"]) for r in records}
    if len(applied_rows) != len(expected_rows):
        raise AssertionError("duplicate event label")

    exp_before = float(knot_img(expected_knots[0]) + (Fraction(-20) - expected_knots[0][0]) * start_rate)
    exp_after = float(knot_img(expected_knots[-1]) + (Fraction(270) - expected_knots[-1][0]) * end_rate)
    # 120.5 lies between knot 2 and knot 3
    k_lo, k_hi = expected_knots[2], expected_knots[3]
    assert k_lo[0] <= Fraction("120.5") <= k_hi[0]
    frac = (Fraction("120.5") - k_lo[0]) / (k_hi[0] - k_lo[0])
    exp_mid = float(y0 + (Fraction("120.5") - x0) * base_rate + (1 - frac) * k_lo[1] + frac * k_hi[1])
    assert_close(applied_rows["before"], exp_before, 1e-10, "apply local start_rate")
    assert_close(applied_rows["middle"], exp_mid, 1e-10, "apply piecewise interior")
    assert_close(applied_rows["after"], exp_after, 1e-10, "apply local end_rate")

    # Reconstruct the stored binary64 endpoints independently, then round
    # once per 50 Hz frame. This catches even a one-ULP interpolation error.
    model = pw_report["model"]
    x, y, rate = (binary_field(model[k]) for k in ("device_origin_s", "reference_origin_s", "rate"))
    nodes = []
    for k in got_knots:
        d = binary_field(k["device_time_s"])
        image = y + (d - x) * rate + binary_field(k["correction_s"])
        nodes.append((d, Fraction(float(image))))
    segment = 0
    for t, label in frames:
        d = Fraction(t)
        while nodes[segment + 1][0] < d:
            segment += 1
        (a, u), (b, v) = nodes[segment:segment + 2]
        expected = float(u + (d - a) * (v - u) / (b - a))
        assert applied_rows[label] == expected, (label, applied_rows[label], expected)

    # Independent four-fold holdout verification
    ver = json.loads(run_cli("verify", ref_path, dev_path))
    n = len(pairs)
    splits = {
        "interleaved": (
            [p for i, p in enumerate(pairs) if i % 5 != 2],
            [p for i, p in enumerate(pairs) if i % 5 == 2],
        ),
        "first_fifth": (pairs[n // 5 :], pairs[: n // 5]),
        "middle_fifth": (
            pairs[: (n * 2) // 5] + pairs[(n * 3) // 5 :],
            pairs[(n * 2) // 5 : (n * 3) // 5],
        ),
        "final_fifth": (pairs[: (n * 4) // 5], pairs[(n * 4) // 5 :]),
    }
    for name, (train, test) in splits.items():
        fold = ver[name]
        assert fold["training_count"] == len(train)
        assert fold["test_count"] == len(test)
        # Offset-only baseline
        offset = median_exact([r - d for _, d, r in train])
        off_med, off_p95, off_max = exact_summary([abs(d - r + offset) * 1000 for _, d, r in test])
        assert_close(fold["offset_only"]["median_ms"], off_med, 1e-9, f"{name}.offset_only.median_ms")
        assert_close(fold["offset_only"]["p95_ms"], off_p95, 1e-9, f"{name}.offset_only.p95_ms")
        assert_close(fold["offset_only"]["max_ms"], off_max, 1e-9, f"{name}.offset_only.max_ms")
        # OLS offset+drift baseline
        tx0, ty0, trate = exact_ols(train)
        lin_med, lin_p95, lin_max = exact_summary([abs((ty0 + (d - tx0) * trate) - r) * 1000 for _, d, r in test])
        assert_close(fold["offset_and_drift"]["median_ms"], lin_med, 1e-9, f"{name}.offset_and_drift.median_ms")
        assert_close(fold["offset_and_drift"]["p95_ms"], lin_p95, 1e-9, f"{name}.offset_and_drift.p95_ms")
        assert_close(fold["offset_and_drift"]["max_ms"], lin_max, 1e-9, f"{name}.offset_and_drift.max_ms")


def verify_drift(work: Path) -> None:
    # Smooth cyclic drift over a quadratic trend. Only integer seconds train
    # the model. The 1199 event timestamps below have independent exact truth.
    def clock(t: Fraction) -> Fraction:
        h = t // 120
        u = t / 120 - h
        wave = (-1) ** h * (u * u * (3 - 2 * u) - Fraction(1, 2))
        return 18 + t * Fraction("1.00004") + t * t / 20_000_000 + wave * Fraction("0.006")

    probes = [Fraction(2 * i + 1, 2) for i in range(1199)]
    pairs = [(str(i), Fraction(i), Fraction(str(float(clock(Fraction(i)))))) for i in range(1200)]
    ref = write_csv(work / "drift-r.csv", ["pulse_id", "device_time_s"],
                    [(pid, float(r)) for pid, _, r in pairs])
    dev = write_csv(work / "drift-d.csv", ["pulse_id", "device_time_s", "event"],
                    [(pid, int(t), "") for pid, t, _ in pairs] +
                    [("", float(t), "probe") for t in probes])
    cfg = work / "drift-fixed.json"
    cfg.write_text('{"window_count":12}', encoding="ascii")
    x0, y0, rate = exact_ols(pairs)
    p95 = []
    gap_scores = []
    for count, flags in [(12, ["--config", cfg]), (96, [])]:
        out = work / f"drift-{count}.csv"
        report = json.loads(run_cli("align", ref, dev, out, "--auto", *flags))
        selection = report["auto_selection"]
        assert selection["selected_model"] == "piecewise" and not report["rejected_ids"]
        gap_scores.append(selection["validation"]["middle_fifth"]["piecewise"])

        # Reconstruct every knot from the raw pulses, independently of CLI output.
        bins: list[list[tuple[Fraction, Fraction]]] = [[] for _ in range(count)]
        for _, t, r in pairs:
            idx = min(count - 1, t * count // 1199)
            bins[idx].append((t, r - y0 - (t - x0) * rate))
        knots = report["model"]["correction_knots"]
        for i, (bucket, knot) in enumerate(zip(bins, knots, strict=True)):
            assert len(bucket) >= 8
            t = median_exact([t for t, _ in bucket])
            c = median_exact([c for _, c in bucket])
            assert_close(knot["device_time_s"], float(t), 1e-12, f"drift knot {i} time")
            assert_close(knot["correction_s"], float(c), 1e-10, f"drift knot {i} residual")

        with out.open(encoding="utf-8", newline="") as handle:
            events = [row for row in csv.DictReader(handle) if row["event"] == "probe"]
        errors = []
        for t, row in zip(probes, events, strict=True):
            assert Fraction(row["device_time_s"]) == t
            errors.append(abs(Fraction(row["aligned_time_s"]) - clock(t)) * 1000)
        p95.append(exact_summary(errors)[1])
    assert p95[0] > 1.9 and p95[1] < 0.05, p95
    # The gap leaves entire fine bins unsupported. Keep the original fold.
    assert gap_scores[0] == gap_scores[1] and gap_scores[0]["p95_ms"] > 3.0


def verify_uneven_windows(work: Path) -> None:
    # The 6-bin upper bound yields [7, 7, 7, 7, 7, 13]. Five bins can all
    # participate. Compute membership from exact rational timestamps.
    times = [Fraction(10 * i) for i in range(35)] + [350 + Fraction(68 * j, 13) for j in range(1, 14)]
    bins: list[list[Fraction]] = [[] for _ in range(5)]
    for t in times:
        bins[min(4, int(5 * t / times[-1]))].append(t)
    expected = [median_exact(bucket) for bucket in bins]
    pulse_file = write_csv(
        work / "uneven.csv",
        ["pulse_id", "device_time_s"],
        [(i, str(float(t))) for i, t in enumerate(times)],
    )
    report = json.loads(run_cli("align", pulse_file, pulse_file, work / "uneven-out.csv", "--piecewise"))
    knots = report["model"]["correction_knots"]
    for i, (knot, time) in enumerate(zip(knots, expected, strict=True)):
        assert_close(knot["device_time_s"], float(time), 1e-12, f"uneven bin {i}")
        assert_close(knot["correction_s"], 0.0, 1e-12, f"uneven identity {i}")


def verify_edge_matching(work: Path) -> None:
    report = json.loads(
        run_cli(
            "match-edges",
            ROOT / "examples" / "edge-reference.csv",
            ROOT / "examples" / "edge-device.csv",
            ROOT / "examples" / "edge-anchors.csv",
            "5",
        )
    )
    assert report["trusted_pairs"] == 2
    assert report["inferred_pairs"] == 2
    assert report["reference"]["no_candidate"] == 1
    assert report["device"]["no_candidate"] == 1
    assert report["reference"]["ambiguous"] == 0
    assert report["device"]["ambiguous"] == 0
    assert_close(report["intervals"][0]["reference_span_s"], 4.0, 1e-12, "edge reference_span_s")
    assert_close(report["intervals"][0]["device_span_s"], 4.0, 1e-12, "edge device_span_s")
    assert_close(report["intervals"][0]["rate_ppm"], 0.0, 1e-12, "edge rate_ppm")

    # 0.999 and 1.001 are both exactly 1 ms away in decimal input.
    dev = write_csv(work / "edge-dev.csv", ["device_time_s"], [(0,), (1,), (10,)])
    anchors = write_csv(work / "anchors.csv", ["reference_pulse", "device_pulse"], [(1, 1), (4, 3)])
    for t in ["0.999", "1.001", "1.001001"]:
        times = sorted(["0", "1", t, "10"], key=Fraction)
        ref = write_csv(work / "edge-ref.csv", ["device_time_s"], [(s,) for s in times])
        expected = sum(abs(Fraction(s) - 1) <= Fraction(1, 1000) for s in times)
        result = json.loads(run_cli("match-edges", ref, dev, anchors, "1"))
        assert result["inferred_pairs"] == int(expected == 1)
        assert result["device"]["ambiguous"] == int(expected > 1)


def verify_strict_support(work: Path) -> None:
    model = work / "strict.json"
    model.write_text('{"device_origin_s":0,"reference_origin_s":0,"rate":1}', encoding="ascii")
    # Derive denominators independently from CSV IDs. Ignore ordinary events.
    cols = ["pulse_id", "device_time_s"]
    ref = {"a": 0, "b": 2, "c": 7, "d": 9, "x": 14}
    dev = {"c": 7, "d": 9, "a": 0, "b": 2}
    paths = [write_csv(work / f"support-{i}.csv", cols, list(data.items()))
             for i, data in enumerate((ref, dev))]
    audit = json.loads(run_cli("check-model", model, *paths, "--strict", "--independent",
                               "--max-error-ms", "0", "--max-gap-s", "5", "--min-span-s", "9"))
    common = set(ref) & set(dev)
    times = sorted(ref[key] for key in common)
    assert audit["status"] == "passed"
    assert audit["support"] == {
        "shared": len(common), "reference_fraction": float(Fraction(len(common), len(ref))),
        "device_fraction": float(Fraction(len(common), len(dev))),
        "device_span_s": max(times)-min(times), "reference_span_s": max(times)-min(times),
        "largest_gap_s": max(b-a for a, b in zip(times, times[1:])),
    }


def verify_exact_event_bounds(work: Path) -> None:
    # No sweep: intersect constraints from *all* markers at the requested
    # timestamp using exact rationals for the binary64 values supplied.
    identity = work / "identity.json"
    identity.write_text('{"device_origin_s":0,"reference_origin_s":0,"rate":1}', encoding="ascii")
    for epoch in (0, 1_700_000_000, -1_700_000_000):
        d = [epoch + x for x in (0, 2, 20, 40, 101)]
        r = [t + delta / 65536 for t, delta in zip(d, (1, -2, 3, 4, 0))]
        x = epoch + 3.25
        cols = ["pulse_id", "device_time_s", "event"]
        ref = write_csv(work / "bound-r.csv", cols, [(i, t, "") for i, t in enumerate(r)])
        dev = write_csv(work / "bound-d.csv", cols, [(i, t, "") for i, t in enumerate(d)] + [("", x, "q")])
        result = json.loads(run_cli("check-model", identity, ref, dev, "--strict", "--independent",
                                    "--max-error-ms", "1", "--max-rate-ppm", "50", "--anchor-error-ms", ".125"))
        bound = result["events"]["worst"]["bounds"]
        offsets = [Fraction(t) - s for t, s in zip(r, d)]
        widths = [abs(Fraction(x) - s) * Fraction(50, 1_000_000) + Fraction(1, 8000) for s in d]
        low = max(o-w for o, w in zip(offsets, widths))
        high = min(o+w for o, w in zip(offsets, widths))
        exact_values = [
            ("earliest_s", Fraction(x) + low, False),
            ("latest_s", Fraction(x) + high, True),
            ("worst_error_ms", 1000*max(-low, high), True),
            ("best_error_ms", 1000*max(low, -high, 0), False),
            ("minimax_error_ms", 500*(high - low), True),
        ]
        for field, exact, up in exact_values:
            actual = float(bound[field])
            gap = (Fraction(actual)-exact) * (1 if up else -1)
            neighbor = math.nextafter(actual, -math.inf if up else math.inf)
            assert 0 <= gap < abs(Fraction(actual)-neighbor), (field, actual, exact)


def verify_saved_comparison(work: Path) -> None:
    # Dyadic inputs make the time difference exact even at large epochs.
    cols = ["pulse_id", "device_time_s", "event"]
    epoch = 1_700_000_000
    markers = [(str(i), epoch + i, "") for i in (0, 4, 8)]
    ref = write_csv(work / "saved-r.csv", cols, markers)
    events = [("", epoch + t, "reading") for t in (6, 2, 3)]
    dev = write_csv(work / "saved-d.csv", cols, markers + events)
    offset = Fraction(1, 256)
    models = []
    for name, delta in (("old", offset), ("new", 0)):
        path = work / f"{name}.json"
        path.write_text(json.dumps({"device_origin_s": epoch, "reference_origin_s": float(epoch + delta),
                                    "rate": 1}), encoding="ascii")
        models.append(path)
    checks = [ref, dev, "--independent", "--max-rate-ppm", "50", "--max-error-ms", "1"]
    point = json.loads(run_cli("explain", models[1], *checks, "--event", 2))["event"]
    assert point["device_time_s"] == events[1][1] and point["left"]["pulse_id"] == "0"
    diff = json.loads(run_cli("diff", *models, *checks))
    assert diff["previous"]["status"] == "exceeded" and diff["current"]["status"] == "passed"
    assert diff["newly_passed"] == diff["moved"] == diff["decisions_changed"] == len(events)
    assert binary_field(diff["max_abs_shift_ms"]) == offset * 1000
    assert len(diff["changes"]) == len(events) and not diff["truncated"]
    for i, change in enumerate(diff["changes"]):
        assert change["number"] == i + 1 and change["device_time_s"] == events[i][1]
        assert binary_field(change["shift_ms"]) == -offset * 1000
        assert binary_field(change["current_s"]) == events[i][1]


def verify_phase_and_search(work: Path) -> None:
    # A train of equally spaced edges admits offset alternatives. Enumerate
    # every subset on each side; at 0 ppm all observed offsets must coincide.
    values = list(range(6))
    ref = write_csv(work / "phase-r.csv", ["device_time_s"], [(x + 12,) for x in values])
    dev = write_csv(work / "phase-d.csv", ["device_time_s"], [(x,) for x in values])
    anchors = write_csv(work / "phase-a.csv", ["reference_pulse", "device_pulse"], [(1, 1), (6, 6)])
    matched = json.loads(run_cli("match-edges", ref, dev, anchors, "1"))
    assert matched["trusted_pairs"] == 2 and matched["inferred_pairs"] == 4
    candidates = matched["phase_alternatives"]
    assert [p["reference_shift"] for p in candidates] == [-1, 1]
    for phase in candidates:
        shift = phase["reference_shift"]
        mapped = [(x + shift, x) for x in values if x + shift in values]
        assert phase["pairs"] == len(mapped) and phase["max_residual_ms"] == 0
        for key, (a, b) in (("first", mapped[0]), ("last", mapped[-1])):
            assert phase[key] == {"reference_pulse": a + 1, "device_pulse": b + 1}
    for force in (False, True):
        solutions = []
        for n in range(3, len(values) + 1):
            for a in combinations(values, n):
                for b in combinations(values, n):
                    path = tuple(zip(a, b))
                    if force and not {(0, 0), (5, 5)}.issubset(path):
                        continue
                    if len({x + 12 - y for x, y in path}) == 1:
                        solutions.append(path)
        opts = [anchors] if force else []
        result = json.loads(run_cli("probe-edges", ref, dev, *opts, "--max-rate-ppm", "0"))
        highest = max(map(len, solutions))
        assert result["feasible_count"] == len(solutions) and result["maximum_pairs"] == highest
        assert result["maximum_count"] == sum(len(p) == highest for p in solutions)
        assert result["status"] == "ambiguous" and result["witness"] != result["alternative"]
        for key in ("witness", "alternative"):
            assert tuple((p["reference_pulse"]-1, p["device_pulse"]-1) for p in result[key]) in solutions


def verify_sessions_and_continuity(work: Path) -> None:
    out = work / "sessions.csv"
    report = json.loads(run_cli("align-sessions", ROOT / "examples/session-reference.csv",
                                ROOT / "examples/session-device.csv", out))
    assert {s["session_id"] for s in report["sessions"]} == {"start", "restart"}
    with out.open(encoding="utf-8", newline="") as stream:
        rows = list(csv.DictReader(stream))
    assert len(rows) == 14
    offsets = {"start": 0, "restart": 118}
    for row in rows:
        shift = offsets[row["session_id"]] if row["source"] == "device" else 0
        assert Fraction(row["aligned_time_s"]) == Fraction(row["device_time_s"]) + shift
    assert [Fraction(row["aligned_time_s"]) for row in rows] == sorted(
        Fraction(row["aligned_time_s"]) for row in rows)
    cols = ["pulse_id", "device_time_s"]
    training = [(f"T{i}", i) for i in range(3)]
    r = [("a", .5), ("b", 1.0001), ("c", 1.5)]
    d = [("a", .5), ("b", .9999), ("c", 1.5)]
    order = sorted(zip(training + r, training + d), key=lambda z: z[0][1])
    assert sum(a[1][1] >= b[1][1] for a, b in zip(order, order[1:])) == 1
    train = write_csv(work / "train.csv", cols, training)
    er = write_csv(work / "check-r.csv", cols, r)
    ed = write_csv(work / "check-d.csv", cols, d)
    target = work / "rejected.csv"
    report = json.loads(run_cli("align", train, train, target, "--strict", "--max-error-ms", "1",
                                "--evidence", er, ed, status=4))
    gate = report["audit"]
    saved = work / "conflict.json"
    saved.write_text(json.dumps(report), encoding="utf8")
    repeated = json.loads(run_cli("audit", saved, er, ed, "--independent", "--max-error-ms", "1", status=4))
    assert "training_recheck_required" in repeated["reasons"]
    assert not target.exists() and "inconsistent_training_and_evidence" in gate["reasons"]
    model = work / "strict.json"
    model.write_text('{"device_origin_s":0,"reference_origin_s":0,"rate":1}', encoding="ascii")
    for sign, option, limit in [(-1, "--max-gap-s", 1), (1, "--min-span-s", 2)]:
        t0 = Fraction(sign, 2**55)
        assert (1 - t0 > limit) if sign == -1 else (2 - t0 < limit)
        evidence = write_csv(work / "duration.csv", cols, [("a", float(t0)), ("b", 1), ("c", 2)])
        result = json.loads(run_cli("audit", model, evidence, evidence, "--independent",
                                    "--max-error-ms", "1", option, limit, status=4))
        assert result["reasons"] == (["long_gap"] if sign < 0 else ["short_span"])


def verify_plan() -> None:
    def tight(value, exact, up):
        value = float(value)
        neighbor = math.nextafter(value, -math.inf if up else math.inf)
        gap = (Fraction(value) - exact) * (1 if up else -1)
        assert 0 <= gap < abs(Fraction(value) - neighbor), (value, exact)

    # Enumerate grid sizes independently of the closed-form implementation.
    for seconds, rate, jitter, margin, limit, losses, retained in [
        (7200, 50, .05, 0, 1, 0, 3), (7200, 50, .05, 0, 1, 1, 3),
        (100, 0, .25, .25, .5, 3, 8), (10, 600, 0, 0, 1, 0, 2),
        (80, 50, 0, 0, 1, 0, 2), (math.nextafter(80., math.inf), 50, 0, 0, 1, 0, 2),
        (12.53, 324.125, .0721, .1, .23, 2, 3),
    ]:
        result = json.loads(run_cli("plan", seconds, "--max-rate-ppm", rate,
                                    "--max-error-ms", limit, "--min-shared", retained,
                                    "--max-consecutive-losses", losses,
                                    "--anchor-error-ms", jitter, "--model-margin-ms", margin))
        req = Fraction(jitter) + Fraction(margin)
        available = Fraction(limit) - req
        cap = min(Fraction(seconds), 2000*available/Fraction(rate)) if rate else Fraction(seconds)
        tight(result["max_gap_s"], cap, False)
        for n in range(1, 100000):
            period = Fraction(seconds)/n
            gap = period*min(n, losses+1)
            minimum = 1 + math.ceil(Fraction(n, losses+1))
            error = req + gap*Fraction(rate)/2000
            if minimum >= retained and error <= Fraction(limit):
                break
        else:
            raise AssertionError("fixture outside supported grid")
        grid = result["recommended"]
        assert grid["markers"] == n+1 and grid["min_retained"] == minimum
        tight(grid["period_floor_s"], period, False)
        tight(grid["period_upper_s"], period, True)
        tight(grid["worst_gap_upper_s"], gap, True)
        tight(grid["worst_error_ms"], error, True)


def verify_numeric_boundaries(work: Path) -> None:
    """Compute from the actual binary64 inputs, without a decimal tolerance."""
    model = work / "numeric-model.json"
    header = ["pulse_id", "device_time_s"]
    identity = {"device_origin_s": 0, "reference_origin_s": 0, "rate": 1}
    model.write_text(json.dumps(identity), encoding="utf-8")

    # Compare against a closed limit before the conversion to ms can round.
    for t in [math.nextafter(0.001, 0), 0.001, 1024.0010000000007, 1024.125]:
        base = math.floor(t)
        limit = 125 if t == 1024.125 else 1
        ref = write_csv(work / "num-r.csv", header, list(enumerate([base, base + 1, base + 2])))
        dev = write_csv(work / "num-d.csv", header, list(enumerate([t, base + 1, base + 2])))
        error = abs(Fraction(t) - base) * 1000
        exceeded = error > limit
        result = json.loads(run_cli("audit", model, ref, dev, "--independent", "--max-error-ms", limit,
                                    status=3 if exceeded else 0))
        assert result["check"]["exceeded_pulses"] == int(exceeded)
        displayed = result["check"]["errors"]["max_ms"]
        assert Fraction(math.nextafter(displayed, 0)) < error <= Fraction(displayed)

    # A one-ULP translation must survive fitting and export even when the
    # independently rounded means of the two clocks differ by two ULPs.
    for sign in [-1, 1]:
        origin = sign * 1_700_000_000.0
        step = math.ulp(origin)
        xs = [origin + i * (1 + step) for i in range(4)]
        ys = [x + step for x in xs]
        ref = write_csv(work / "num-r.csv", header, list(enumerate(ys)))
        dev = write_csv(work / "num-d.csv", header, list(enumerate(xs)))
        x0, y0, rate = exact_ols([(str(i), Fraction(x), Fraction(y))
                                  for i, (x, y) in enumerate(zip(xs, ys, strict=True))])
        report = json.loads(run_cli("align", ref, dev, work / f"fit-{sign}.csv"))
        fitted = report["model"]
        assert fitted["rate"] == rate
        assert binary_field(fitted["reference_origin_s"]) - binary_field(fitted["device_origin_s"]) == y0 - x0
        model.write_text(json.dumps(report), encoding="utf-8")
        res = json.loads(run_cli("check-model", model, ref, dev, "--max-error-ms", 0))
        assert res["errors"]["max_ms"] == 0

    # Force cancellation in affine and piecewise maps at both small and
    # negative arguments. The expected mapping is exactly y = rate * x.
    xs = [-1, -1e-8, 0, 1e-8, 1]
    events = write_csv(work / "num-events.csv", ["device_time_s", "event"], [(x, "sample") for x in xs])
    for i, (origin, rate, knots) in enumerate([(1e18, 1, []), (1.7e9, 0.5, []), (0, 0.5, [-1e18, 1e18])]):
        mapping = {"device_origin_s": origin, "reference_origin_s": rate * origin, "rate": rate,
                   "correction_knots": [{"device_time_s": x, "correction_s": 0} for x in knots]}
        model.write_text(json.dumps(mapping), encoding="utf-8")
        out = work / f"mapped-{i}.csv"
        run_cli("apply", model, events, out)
        with out.open(encoding="utf-8", newline="") as rows:
            actual = [float(row["aligned_time_s"]) for row in csv.DictReader(rows)]
        assert actual == [float(Fraction(x) * rate) for x in xs]


def verify_edge_boundaries(work: Path) -> None:
    header = ["device_time_s"]
    for rs, ds, ms in [
        ([-86400, 0.0000010000001, 1], [-86400, 0, 1], 0.001),
        ([-1e18, 10, 1024], [-1e18, 11, 1024], 1),
        ([0, 7000.7500199, 7000.75002, 10000.5], [0, 7000.4, 10000], 0.0001),
    ]:
        ref = write_csv(work / "boundary-r.csv", header, [(r,) for r in rs])
        dev = write_csv(work / "boundary-d.csv", header, [(d,) for d in ds])
        anchors = write_csv(work / "boundary-a.csv", ["reference_pulse", "device_pulse"],
                            [(1, 1), (len(rs), len(ds))])
        d0, d1, d2 = map(Fraction, ds)
        projected = Fraction(rs[0]) + (d1 - d0) * (Fraction(rs[-1]) - Fraction(rs[0])) / (d2 - d0)
        count = sum(abs(Fraction(r) - projected) * 1000 <= Fraction(ms) for r in rs[1:-1])
        report = json.loads(run_cli("match-edges", ref, dev, anchors, ms))
        assert report["inferred_pairs"] == int(count == 1)
        assert report["device"]["ambiguous"] == int(count > 1)
        assert report["device"]["no_candidate"] == int(count == 0)

    # Compare the guard pulse against an exact rational cone. The elapsed
    # device time cannot be represented as a finite binary64 difference.
    for sign in [1, -1]:
        rs = sorted(sign * x for x in [1e307, 9e307, 1.7e308])
        ds = sorted([*rs, sign * -1e308])
        ref = write_csv(work / "guard-r.csv", header, [(r,) for r in rs])
        dev = write_csv(work / "guard-d.csv", header, [(d,) for d in ds])
        anchors = write_csv(work / "guard-a.csv", ["reference_pulse", "device_pulse"],
                            [(2, 3), (3, 4)] if sign == 1 else [(1, 1), (2, 2)])
        dr = Fraction(sign * 1e307) - Fraction(sign * 9e307)
        dd = Fraction(sign * -1e308) - Fraction(sign * 9e307)
        for ppm in (500000, 600000):
            overlap = abs(dr - dd) <= abs(dd) * Fraction(ppm, 1_000_000) + Fraction(1, 1000)
            report = json.loads(run_cli("match-edges", ref, dev, anchors, 1,
                                        "--max-rate-ppm", ppm, "--extrapolate-s", 8.1e307))
            assert report["extrapolated_pairs"] == int(not overlap)
            for side in ("reference", "device"):
                assert report[side]["ambiguous"] == int(overlap)

    # Adjacent intervals can each spend the same middle marker's jitter
    # budget in opposite directions, making the joint constraint impossible.
    anchors = write_csv(work / "joint-a.csv", ["reference_pulse", "device_pulse"], [(1, 1), (2, 2), (3, 3)])
    dev = write_csv(work / "joint-d.csv", header, [(0,), (1,), (2,)])
    for step in [1.0015, 1.00105]:
        ref = write_csv(work / "joint-r.csv", header, [(0,), (step,), (step * 2,)])
        excess = (Fraction(step) - 1) * 2 - Fraction(50 * 2, 1_000_000)
        status = 2 if excess > Fraction(2, 1000) else 0
        run_cli("match-edges", ref, dev, anchors, 1, "--max-rate-ppm", 50, status=status)

    anchors = write_csv(work / "far-a.csv", ["reference_pulse", "device_pulse"], [(1, 1), (2, 2)])
    ref = write_csv(work / "far-r.csv", header, [(-1e18,), (1,)])
    dev = write_csv(work / "far-d.csv", header, [(-1e18,), (0,)])
    report = json.loads(run_cli("match-edges", ref, dev, anchors, 1))
    assert report["intervals"][0]["rate_ppm"] == float(Fraction(1_000_000, 10**18))
    run_cli("match-edges", ref, dev, anchors, 1, "--max-rate-ppm", 1e-15, status=2)


def verify_screening_boundaries(work: Path) -> None:
    # Construct known inliers independently, including two observations on
    # the far side of a long gap and a short burst that biases local trends.
    header = ["pulse_id", "device_time_s"]
    for k, (gap, jump) in enumerate([(0, 0.02), (300, 0), (300, -0.02)]):
        xs = [i - gap if i < 2 else i for i in range(10)]
        ys = [18 + x * 1.00004 + (x * x * 0.00000025 if gap else 0)
              + (jump if i < 2 else 0) for i, x in enumerate(xs)]
        ref = write_csv(work / "curve-r.csv", header, list(enumerate(ys)))
        dev = write_csv(work / "curve-d.csv", header, list(enumerate(xs)))
        result = json.loads(run_cli("align", ref, dev, work / f"curve-out-{k}.csv"))
        assert result["rejected_ids"] == (["0", "1"] if jump else [])
        keep = range(2 if jump else 0, len(xs))
        _, _, rate = exact_ols([(str(i), Fraction(xs[i]), Fraction(ys[i])) for i in keep])
        assert_close(result["model"]["rate"], float(rate), 1e-14, "screened rate")
        if jump:
            assert result["continuity"]["breaks"] > 0


def verify_offset_precision(work: Path) -> None:
    """Rank exact binary64 offsets before rounding the residual to milliseconds."""
    header = ["pulse_id", "device_time_s"]
    for epoch, step, noise in [(1.7e9, 1, 1e-8), (1e18, 256, 1), (-1e18, 256, 1)]:
        near = [i * step + (noise if i % 5 == 2 else 0) for i in range(10)]
        far = [epoch + i * step for i in range(10)]
        for xs, ys in [(near, far), (far, near)]:
            ref = write_csv(work / "offset-r.csv", header, list(enumerate(ys)))
            dev = write_csv(work / "offset-d.csv", header, list(enumerate(xs)))
            result = json.loads(run_cli("verify", ref, dev))
            offsets = [Fraction(y) - Fraction(x) for x, y in zip(xs, ys, strict=True)]
            for fold, indices in [("first_fifth", {0, 1}), ("interleaved", {2, 7}),
                                  ("middle_fifth", {4, 5}), ("final_fifth", {8, 9})]:
                offset = median_exact([v for i, v in enumerate(offsets) if i not in indices])
                errors = [abs(offsets[i] - offset) * 1000 for i in indices]
                actual = result[fold]["offset_only"]
                assert actual["max_ms"] == actual["p95_ms"] == float(max(errors))
                assert actual["median_ms"] == float(median_exact(errors))
            if step == 256:
                assert result["interleaved"]["offset_only"]["max_ms"] == 1000


def verify_extreme_fits_and_relay(work: Path) -> None:
    """Recompute a fitted centroid and unique relay paths using exact binary64 inputs."""
    header = ["pulse_id", "device_time_s"]
    for i, (xs, ys) in enumerate([
        ([-1e18, 0, 1e18], [-1e18, 1, 1e18]),
        ([0, 1e170, 2e170], [0, 1e170, 2e170]),
        ([0, 1e-180, 2e-180], [0, 1e-180, 2e-180]),
    ]):
        d = write_csv(work / "wide-d.csv", header, list(enumerate(xs)))
        r = write_csv(work / "wide-r.csv", header, list(enumerate(ys)))
        m = json.loads(run_cli("align", r, d, work / f"wide-{i}.csv"))["model"]
        x0, y0, slope = exact_ols([(str(k), Fraction(x), Fraction(y))
                                   for k, (x, y) in enumerate(zip(xs, ys, strict=True))])
        assert m["device_origin_s"] == float(x0)
        assert m["reference_origin_s"] == float(y0)
        assert m["rate"] == float(slope)

    # The unique A -> C -> B path encounters four independent timestamp errors.
    marks = write_csv(work / "marks.csv", ["clock", "pulse_id", "device_time_s"],
                      [("A", "x", 1e18), ("C", "x", 9), ("C", "y", 10), ("B", "y", -1e18)])
    requests = []
    cases = []
    for i in range(-32, 33):
        a, b = 1e18 + 128 * i, -1e18 - 128 * i
        requests.append((str(i), "A", a, "B", b, -1e9, 1e9))
        legs = [Fraction(1e18) - Fraction(a), Fraction(1), Fraction(b) - Fraction(-1e18)]
        width = sum(map(abs, legs)) * Fraction(36.125) / 1000 + 4 * Fraction(0.05)
        cases.append((1000 * sum(legs) - width, 1000 * sum(legs) + width))
    queries = write_csv(work / "queries.csv", ["id", "from_clock", "from_s", "to_clock",
                                               "to_s", "min_ms", "max_ms"], requests)
    answer = json.loads(run_cli("network", marks, queries, "--max-rate-ppm", "36.125",
                                "--anchor-error-ms", "0.05"))
    for (lo, hi), delay in zip(cases, answer["delays"], strict=True):
        low, high = delay["lower_ms"], delay["upper_ms"]
        assert Fraction(low) <= lo < Fraction(math.nextafter(low, math.inf))
        assert Fraction(math.nextafter(high, -math.inf)) < hi <= Fraction(high)


def verify_alignment_delivery(work: Path) -> None:
    # The event lies four seconds from its closest independent check.
    # 0.2 ms is not representable: test the adjacent binary64 budgets.
    keys = ["pulse_id", "device_time_s"]
    ref = write_csv(work / "log-r.csv", keys, [("a", 12), ("b", 22), ("c", 32)])
    dev = write_csv(work / "log-d.csv", keys + ["event"],
                    [("a", 0, ""), ("", 5, "frame"), ("b", 10, ""), ("c", 20, "")])
    r = write_csv(work / "log-check-r.csv", keys, [("u", 13), ("v", 21), ("w", 31)])
    d = write_csv(work / "log-check-d.csv", keys, [("u", 1), ("v", 9), ("w", 19)])
    bound = Fraction(4 * 50, 1000)
    for i, budget in enumerate([float(bound), math.nextafter(float(bound), 0)]):
        accepted = Fraction(budget) >= bound
        out = work / f"strict-{i}.csv"
        path = work / f"strict-{i}.json"
        args = ["align", ref, dev, out, "--strict", "--evidence", r, d, "--max-rate-ppm", 50,
                "--max-error-ms", budget, "--receipt", "--report-out", path]
        assert run_cli(*args, status=0 if accepted else 4) == ""
        report = json.loads(path.read_text(encoding="utf-8"))
        assert (report["audit"]["status"] == "passed") == accepted
        assert out.exists() == ("receipt" in report) == accepted
        if accepted:
            assert "17,device,5,,frame" in out.read_text(encoding="utf-8")
            assert json.loads(run_cli("verify-receipt", path, out))["passed"]

        bundle = work / f"strict-bundle-{i}"
        result = run_cli("align", ref, dev, "--strict", "--evidence", r, d, "--max-rate-ppm", 50,
                         "--max-error-ms", budget, "--bundle-out", bundle, status=0 if accepted else 4)
        assert bundle.exists() == accepted
        if accepted:
            assert result == ""
            assert (bundle / "timeline.csv").read_bytes() == out.read_bytes()
            paired = json.loads((bundle / "report.json").read_text(encoding="utf-8"))
            assert paired["audit"] == report["audit"]
            assert paired["receipt"]["sha256"] == report["receipt"]["sha256"]
        else:
            assert json.loads(result) == report


def verify_smooth_gap(work: Path) -> None:
    # A quadratic clock has a linearly varying rate. The secant across
    # the gap must equal the interpolated rate at its midpoint.
    for direction in [1, -1]:
        xs = sorted(Fraction(direction * x) for x in [0, 10, 20, 30, 40, 50, 60, 70, 140, 150])
        ys = [x + x * x / 10_000_000 for x in xs]
        start = 6 if direction == 1 else 0
        slopes = [(ys[i+1] - ys[i]) / (xs[i+1] - xs[i]) for i in range(start, start + 3)]
        assert 2 * slopes[1] == slopes[0] + slopes[2]
        header = ["pulse_id", "device_time_s"]
        dev = write_csv(work / "gap-dev.csv", header, [(i, float(x)) for i, x in enumerate(xs)])
        for jump in [0, -1, 1]:
            edge = 9 if direction == 1 else 0
            ref = write_csv(work / "gap-ref.csv", header,
                            [(i, float(y + Fraction(jump if i == edge else 0, 100))) for i, y in enumerate(ys)])
            fit = json.loads(run_cli("align", ref, dev, work / f"gap-{direction}-{jump}.csv"))
            if jump:
                assert str(edge) in fit["rejected_ids"]
            else:
                assert not fit["rejected_ids"] and fit["coverage"]["long_gaps"] == 1


def verify_sync_traces(work: Path) -> None:
    # Derive each endpoint solely from public CSV rows + reported path.
    # Fraction(float(...)) models the actual binary64 inputs, including 5e-324.
    rate = Fraction(33.333) / 1_000_000
    jitter = Fraction(0.013) / 1000
    # Even an integer-looking time in the JSON is a shortest-roundtrip
    # binary64 representation. Keep indices as ints but parse times as floats.
    for origin, x, t, budget in [(-1.000000000000002e18, 0.2, 0.2, 5000),
                                  (1e18, 0.2, -2.125, 5000), (-1e18, 0.2, 0.2, 0),
                                  (-0.1, 0.2, math.nextafter(0.2, 0), 1),
                                  (0, 0, 5e-324, 0), (0.2, 0.2, 7.1, 0)]:
        rows = [("R", "p", origin), ("C", "p", -0.7), ("C", "q", 0.1), ("B", "q", x)]
        marks = write_csv(work / "proof.csv", ["clock", "pulse_id", "device_time_s"], rows)
        trace = json.loads(run_cli("trace-sync", "R", marks, "B", t, "--max-rate-ppm", "33.333",
                                   "--anchor-error-ms", "0.013", "--max-error-ms", budget,
                                   status=0 if budget else 4))

        def endpoint(path: list, lower: bool) -> Fraction:
            ref, query = (path[-1], path[0]) if lower else (path[0], path[-1])
            assert ref["clock"] == "R" and query["clock"] == "B" and float(query["time_s"]) == t
            for node in path:
                if "mark_line" in node:
                    line = node["mark_line"]
                    assert type(line) is int and 2 <= line <= len(rows) + 1
                    assert rows[line - 2] == (node["clock"], node["observed_pulse"], float(node["time_s"]))
                elif "clock" in node:
                    assert node is query
            weight = Fraction(0)
            for a, b in zip(path, path[1:]):
                if "pulse_id" in a or "pulse_id" in b:
                    mark, pulse = (a, b) if "pulse_id" in b else (b, a)
                    assert mark["observed_pulse"] == pulse["pulse_id"]
                    weight += jitter
                else:
                    assert a["clock"] == b["clock"]
                    delta = binary_field(b["time_s"]) - binary_field(a["time_s"])
                    weight += delta + (0 if a["clock"] == "R" else abs(delta) * rate)
            return binary_field(ref["time_s"]) + (-weight if lower else weight)

        lo = endpoint(trace["lower_path"], True)
        hi = endpoint(trace["upper_path"], False)
        mid = Fraction(origin) + Fraction(0.1) - Fraction(-0.7) + Fraction(t) - Fraction(x)
        radius = 4 * jitter + rate * (Fraction(0.1) - Fraction(-0.7) + abs(Fraction(t) - Fraction(x)))
        assert (lo, hi) == (mid - radius, mid + radius)
        event, = trace["report"]["events"]
        a, b = float(event["earliest_s"]), float(event["latest_s"])
        assert Fraction(a) <= lo < Fraction(math.nextafter(a, math.inf))
        assert Fraction(math.nextafter(b, -math.inf)) < hi <= Fraction(b)
        assert float(event["aligned_time_s"]) == float(mid)
        exact = (abs(Fraction(float(mid)) - mid) + radius) * 1000
        worst = float(event["worst_error_ms"])
        assert Fraction(math.nextafter(worst, -math.inf)) < exact <= Fraction(worst)
        assert (event["status"] == "passed") == (exact <= budget)


def verify_joint_rounding(work: Path) -> None:
    # Only one relay path. Four independent mark errors, two rate terms.
    times = [(i * 0.03125 + 0.1) for i in range(-40, 41)]
    events = write_csv(work / "sync-events.csv", ["id", "clock", "device_time_s"],
                       [(str(i), "B", t) for i, t in enumerate(times)])
    for ref in (1e18, -1e18, -1.000000000000002e18, 0.1, -0.1):
        marks = write_csv(work / "sync.csv", ["clock", "pulse_id", "device_time_s"],
                          [("R", "x", ref), ("C", "x", -0.7), ("C", "y", 0.1), ("B", "y", 0.2)])
        report = json.loads(run_cli("sync", "R", marks, events, "--max-rate-ppm", "36.125",
                                    "--anchor-error-ms", "0.05", "--max-error-ms", "5000"))
        assert len(report["events"]) == len(times)
        timeline = work / f"relay-{ref}.csv"
        summary = json.loads(run_cli("sync", "R", marks, events, timeline, "--summary",
                                     "--max-rate-ppm", "36.125", "--anchor-error-ms", "0.05",
                                     "--max-error-ms", "5000"))
        assert summary["aligned_count"] == len(times)
        assert summary["worst_event"] == max(report["events"], key=lambda e: e["worst_error_ms"])
        with timeline.open(newline="", encoding="utf8") as handle:
            rows = list(csv.DictReader(handle))
        for raw, row in zip(rows, report["events"], strict=True):
            assert raw["id"] == row["id"]
            for field in ("device_time_s", "aligned_time_s", "earliest_s", "latest_s", "worst_error_ms"):
                assert float(raw[field]) == float(row[field])
            a = Fraction(0.1) - Fraction(-0.7)
            b = Fraction(times[int(row["id"])]) - Fraction(0.2)
            mid = Fraction(ref) + a + b
            radius = (a + abs(b)) * Fraction(36.125) / 1000000 + 4 * Fraction(0.05) / 1000
            low, high = float(row["earliest_s"]), float(row["latest_s"])
            assert Fraction(low) <= mid - radius < Fraction(math.nextafter(low, math.inf))
            assert Fraction(math.nextafter(high, -math.inf)) < mid + radius <= Fraction(high)
            assert float(row["aligned_time_s"]) == float(mid)
            exact = (abs(mid - Fraction(float(mid))) + radius) * 1000
            worst = float(row["worst_error_ms"])
            assert Fraction(math.nextafter(worst, -math.inf)) < exact <= Fraction(worst)


def verify_rounding_and_inferred_edges(work: Path) -> None:
    # Use exact fractions of the parsed inputs, including timestamps far from the fitted epoch.
    model = work / "remote.json"
    rate = 1 + 2.0**-14
    for power in (31, 60):
        x0 = 2.0**power
        y0 = x0 * rate
        model.write_text(json.dumps(dict(rate=rate, device_origin_s=x0, reference_origin_s=y0)),
                         encoding="utf8")
        times = [x0 / 32 + i * math.ulp(x0 / 32) for i in range(-40, 41)]
        src = write_csv(work / "remote.csv", ["device_time_s", "event"], [(t, "hit") for t in times])
        out = work / f"mapped-{power}.csv"
        run_cli("apply", model, src, out, "--portable-output")
        with out.open(encoding="utf8", newline="") as handle:
            for row, t in zip(csv.DictReader(handle), times, strict=True):
                expected = Fraction(y0) + (Fraction(t) - Fraction(x0)) * Fraction(rate)
                assert float(row["aligned_time_s"]) == float(expected)

    ref_times = [0, 1.002, 2.0009, 2.0029, 3.002, 4]
    ref = write_csv(work / "global-r.csv", ["device_time_s"], [(t,) for t in ref_times])
    dev = write_csv(work / "global-d.csv", ["device_time_s"], [(t,) for t in range(5)])
    anchors = write_csv(work / "global-a.csv", ["reference_pulse", "device_pulse"],
                        [(1, 1), (2, 2), (5, 4), (6, 5)])
    # The fourth reference pulse is closer to the local prediction but impossible globally.
    assert abs(Fraction(ref_times[3]) - 2) > Fraction(2, 1000) + Fraction(2, 1000000)
    probe = json.loads(run_cli("probe-edges", ref, dev, anchors, "--max-rate-ppm", 1,
                               "--anchor-error-ms", 1, "--min-shared", 5))
    assert probe["status"] == "unique" and probe["witness"][2]["reference_pulse"] == 3
    for refine in ([], ["--refine"]):
        out = work / f"global-{len(refine)}.csv"
        match = json.loads(run_cli("align-edges", ref, dev, anchors, 1, out,
                                   "--max-rate-ppm", 1, *refine, "--portable-output"))["matching"]
        assert match["trusted_pairs"] == 4 and match["inferred_pairs"] == 0
        assert match["device"]["no_candidate"] == 1 and match["reference"]["no_candidate"] == 2
        with out.open(encoding="utf8", newline="") as handle:
            device = {float(r["device_time_s"]): r["pulse_id"] for r in csv.DictReader(handle)
                      if r["source"] == "device"}
        assert device[2] == "device-edge-3"


def verify_translation_and_edge_reports(work: Path) -> None:
    """Exercise exact translations and keep matching slack out of diagnostics."""
    header = ["pulse_id", "device_time_s"]

    def pulse_file(name: str, points: list[int], step: Fraction, shift: int) -> Path:
        pairs = [(f"p{i}", i * step + shift) for i in points]
        assert all(Fraction(float(x)) == x for _, x in pairs)
        return write_csv(work / name, header, [(p, float(x)) for p, x in pairs])

    step = Fraction(1) + Fraction(1, 2**22)
    train, independent = [0, 1, 2, 3], [5, 7, 9]
    for n, shift in enumerate((10, 1_700_000_000, -1_700_000_000)):
        report = json.loads(run_cli(
            "align", pulse_file("r.csv", train, step, shift), pulse_file("d.csv", train, step, 0),
            work / f"translated-{n}.csv", "--portable-output", "--strict", "--evidence",
            pulse_file("rr.csv", independent, step, shift), pulse_file("dd.csv", independent, step, 0),
            "--max-rate-ppm", 0, "--max-error-ms", 0,
        ))
        model = report["model"]
        assert model["rate"] == 1
        assert binary_field(model["reference_origin_s"]) - binary_field(model["device_origin_s"]) == shift
        assert report["audit"]["check"]["errors"]["max_ms"] == 0

    # Unlike the translation case, even-window midpoints may have
    # unrepresentable reference images while every observed time is exact.
    period = Fraction(1, 256)
    for n, (points, options) in enumerate([(train, []), (list(range(97)), ["--piecewise"])]):
        epoch = 1_700_000_000
        slope = Fraction(16385, 16384)
        reference = pulse_file("r.csv", points, period * slope, epoch)
        device = pulse_file("d.csv", points, period, 0)
        report = json.loads(run_cli(
            "align", reference, device, work / f"affine-{n}.csv", "--portable-output", *options,
        ))
        model = report["model"]
        assert binary_field(model["rate"]) == slope
        assert binary_field(model["reference_origin_s"]) - slope * binary_field(model["device_origin_s"]) == epoch
        assert bool(model["correction_knots"]) == bool(options)
        replay = work / "affine.json"
        replay.write_text(json.dumps(report), encoding="utf-8")
        # Check both measured and unseen times, including both endpoints.
        ids = list(range(-3, 106))
        check = json.loads(run_cli(
            "check-model", replay, pulse_file("rr.csv", ids, period * slope, epoch),
            pulse_file("dd.csv", ids, period, 0), "--max-error-ms", 0,
        ))
        assert check["errors"]["max_ms"] == 0

    for scale in (1, 2**26):
        path = work / "translation.json"
        path.write_text(json.dumps({
            "rate": 1, "device_origin_s": 0, "reference_origin_s": scale,
            "correction_knots": [{"device_time_s": i * scale, "correction_s": 0} for i in (0, 22)],
        }), encoding="utf-8")
        check = json.loads(run_cli(
            "check-model", path, pulse_file("r.csv", [0, 15, 22], Fraction(scale), scale),
            pulse_file("d.csv", [0, 15, 22], Fraction(scale), 0),
            "--independent", "--strict", "--max-rate-ppm", 0, "--max-error-ms", 0,
        ))
        assert check["check"]["errors"]["max_ms"] == 0

    anchors = write_csv(work / "boundary.csv", ["reference_pulse", "device_pulse"], [(1, 1), (3, 3)])
    t = 1.0010000000005
    measured = float((Fraction(t) - 1) * 1000)
    dev = write_csv(work / "d.csv", ["device_time_s"], [(0,), (1,), (100000,)])
    ref = write_csv(work / "r.csv", ["device_time_s"], [(0,), (t,), (100000,)])
    edges = json.loads(run_cli("match-edges", ref, dev, anchors, 1))
    assert edges["inferred_pairs"] == 1
    assert edges["max_inferred_residual_ms"] == measured > edges["tolerance_ms"]
    run_cli("match-edges", ref, dev, anchors, "2.5e-321", status=2)


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="moonclocksync-oracle-") as temp_dir:
        work = Path(temp_dir).resolve()  # Expand Windows 8.3 aliases before invoking the CLI.
        verify_translation_and_edge_reports(work)
        verify_rounding_and_inferred_edges(work)
        verify_alignment_delivery(work)
        verify_smooth_gap(work)
        verify_sync_traces(work)
        verify_joint_rounding(work)
        verify_extreme_fits_and_relay(work)
        verify_offset_precision(work)
        verify_numeric_boundaries(work)
        verify_edge_boundaries(work)
        verify_screening_boundaries(work)
        verify_examples_and_epoch(work)
        verify_outlier_screening(work)
        verify_piecewise_and_holdouts(work)
        verify_drift(work)
        verify_uneven_windows(work)
        verify_edge_matching(work)
        verify_strict_support(work)
        verify_exact_event_bounds(work)
        verify_plan()
        verify_saved_comparison(work)
        verify_phase_and_search(work)
        verify_sessions_and_continuity(work)
    print("Oracle checks passed: 10000 ordinary frames, exact translations and 256 Hz drift, untrimmed residuals, 162 remote conversions, global edge constraints, 405 joint rounding cases, 12 exact path endpoints, 6 boundary gap fits, 2 adjacent delivery budgets, extreme OLS, 65 exact relay intervals, exact offset ranking, binary64 limits, cancellation, edge boundaries, examples, fixed model, epoch OLS, MAD screening, piecewise & local rates, 4-fold holdouts, edges, support, rational event bounds, marker grids, cyclic drift, saved-model differences, phase search, sessions and continuity.")


if __name__ == "__main__":
    main()
