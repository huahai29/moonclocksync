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

    # Independent piecewise knot calculation
    x0, y0, base_rate = exact_ols(pairs)
    first_t = pairs[0][1]
    span = pairs[-1][1] - first_t
    windows: list[tuple[list[Fraction], list[Fraction]]] = [([], []) for _ in range(6)]
    for _, d, r in pairs:
        idx = min(5, int(float((d - first_t) / span) * 6.0))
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
    probe_events = write_csv(
        work / "probe-events.csv",
        ["device_time_s", "event"],
        [(-20.0, "before"), (120.5, "middle"), (270.0, "after")],
    )
    applied_csv = work / "probe-applied.csv"
    run_cli("apply", report_json, probe_events, applied_csv)
    with applied_csv.open(encoding="utf-8", newline="") as handle:
        applied_rows = {r["event"]: float(r["aligned_time_s"]) for r in csv.DictReader(handle)}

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
    assert Fraction(diff["max_abs_shift_ms"]) == offset * 1000
    assert len(diff["changes"]) == len(events) and not diff["truncated"]
    for i, change in enumerate(diff["changes"]):
        assert change["number"] == i + 1 and change["device_time_s"] == events[i][1]
        assert Fraction(change["shift_ms"]) == -offset * 1000
        assert Fraction(change["current_s"]) == events[i][1]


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


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="moonclocksync-oracle-") as temp_dir:
        work = Path(temp_dir)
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
    print("Oracle checks passed: examples, fixed model, epoch OLS, MAD screening, piecewise & local rates, 4-fold holdouts, edges, support, rational event bounds, marker grids, cyclic drift, saved-model differences, phase search, sessions and continuity.")


if __name__ == "__main__":
    main()
