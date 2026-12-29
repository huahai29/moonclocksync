///|
fn drift_curve(t : Double) -> Double {
  let half = (t / 120.0).floor()
  let u = t / 120.0 - half
  let wave = (u * u * (3.0 - 2.0 * u) - 0.5) *
    (if half.to_int() % 2 == 0 { 1.0 } else { -1.0 })
  18.0 + t * 1.00004 + t * t * 0.00000005 + 0.006 * wave
}

///|
fn drift_logs(
  skew~ : (Int32) -> Double = _ => 0.0,
) -> (Array[Event], Array[Event]) raise ClockError {
  audit_logs(1200, i => drift_curve(i.to_double()) + skew(i), i => i.to_double())
}

///|
fn drift_errors(model : ClockModel) -> ErrorSummary raise ClockError {
  // The 1199 half-second instants never participate in training or selection.
  summarize_errors(
    Array::makei(1199, i => {
      let t = i.to_double() + 0.5
      (drift_curve(t) - model.apply(t)).abs() * 1000.0
    }),
  )
}

///|
test "cyclic rate drift over a quadratic trend improves unseen half seconds" {
  let (reference, device) = drift_logs()
  let old_opts = { ..CalibrationOptions::default(), window_count: Some(12), }
  let base = calibrate_configured(reference, device, Piecewise, old_opts)
  let adaptive = calibrate_auto(reference, device)
  let selected = adaptive.auto_selection.unwrap()
  assert_eq(selected.selected_model, "piecewise")
  assert_eq(base.model.correction_knots.length(), 12)
  assert_eq(adaptive.model.correction_knots.length(), 96)
  assert_eq(adaptive.continuity.breaks, 0)
  assert_true(adaptive.rejected_ids.is_empty())
  let before = drift_errors(base.model)
  let after = drift_errors(read_clock_model(Json(adaptive)))
  assert_true((before.p95_ms - 1.989284).abs() < 0.00001)
  assert_true((after.p95_ms - 0.041050).abs() < 0.00001)
  assert_true(after.median_ms < 0.015 && after.max_ms < 0.29)
  let validation = selected.validation.unwrap()
  let fixed = verify_configured(reference, device, old_opts)
  assert_true(fixed.interleaved.piecewise.unwrap().p95_ms > 1.96)
  assert_true(validation.interleaved.piecewise.unwrap().p95_ms < 0.05)
  // The middle fold removes complete bins. Refinement there would make
  // unsupported assumptions about unobserved clock behaviour in the gap.
  assert_eq(Json(validation.middle_fifth), Json(fixed.middle_fifth))
  assert_true(validation.middle_fifth.piecewise.unwrap().p95_ms > 3.0)
  let mut last = adaptive.model.apply(-1.0)
  for i in 0..<2400 {
    let stamp = i.to_double() * 0.5
    let forward = adaptive.model.apply(stamp)
    assert_true(forward > last)
    assert_true((adaptive.model.invert(forward) - stamp).abs() < 1.0e-9)
    last = forward
  }
}

///|
test "outliers and jumps remain visible after drift refinement" {
  let (reference, device) = drift_logs(skew=i => {
    (if i == 834 { 0.050 } else { 0.0 }) +
    (i * 37 % 17 - 8).to_double() * 0.000003
  })
  let cal = calibrate_piecewise(reference, device)
  assert_eq(cal.rejected_ids, ["834"])
  assert_true(cal.continuity.breaks > 0)
  assert_true(drift_errors(cal.model).p95_ms < 0.25)
  let (stepped, clean) = drift_logs(skew=i => if i >= 600 { 0.009 } else { 0.0 })
  let jumped = calibrate_piecewise(stepped, clean)
  assert_eq(jumped.model.correction_knots.length(), 12)
  assert_true(jumped.continuity.breaks > 0)
  let outside = clean.copy()
  outside.push(Event::new(1450.0, label="future"))
  let auto = calibrate_auto(reference, outside).auto_selection.unwrap()
  assert_eq(auto.selected_model, "linear")
}

///|
test "an explicit window count and an unresolved noise floor prevent refinement" {
  let (reference, device) = drift_logs()
  let fixed = calibrate_configured(reference, device, Piecewise, {
    ..CalibrationOptions::default(),
    window_count: Some(24),
  })
  assert_eq(fixed.model.correction_knots.length(), 24)
  let floor = calibrate_configured(reference, device, Piecewise, {
    ..CalibrationOptions::default(),
    outlier_floor_ms: 2.0,
  })
  assert_eq(floor.model.correction_knots.length(), 12)
  let mutating = Array::makei(reference.length(), i => {
    if i % 5 == 2 {
      Event::new(reference[i].time_s + 0.040, pulse_id=i.to_string())
    } else {
      reference[i]
    }
  })
  let regular = verify(reference, device).interleaved
  let bad_test = verify(mutating, device).interleaved
  assert_eq(regular.screened_training_pulses, bad_test.screened_training_pulses)
  assert_true(bad_test.piecewise.unwrap().p95_ms > 39.0)
}

///|
test "a barely supported middle cluster survives an unavailable inner fit" {
  let stamp = (i : Int32) => {
    if i < 101 {
      i.to_double()
    } else if i < 109 {
      600.0 + (i - 101).to_double()
    } else {
      1100.0 + (i - 109).to_double()
    }
  }
  let (reference, device) = audit_logs(
    210,
    i => {
      let j = if i < 101 { i } else if i < 109 { 0 } else { 209 - i }
      let w = (j % 20 - 5).abs()
      let shift = if w <= 10 { 5 - w } else { w - 15 }
      stamp(i) + shift.to_double() * 0.0005
    },
    stamp,
  )
  let result = calibrate_piecewise(reference, device)
  assert_eq(result.coverage.long_gaps, 2)
  assert_eq(result.model.correction_knots.length(), 3)
}

///|
test "doubling the grid without resolving a periodic clock keeps the coarse grid" {
  let (reference, device) = audit_logs(
    1200,
    i => {
      let k = (i % 50).to_double()
      i.to_double() + 0.002 - (k - 25.0).abs() * 0.00016
    },
    i => i.to_double(),
  )
  let result = calibrate_piecewise(reference, device)
  assert_eq(result.model.correction_knots.length(), 12)
}

///|
test "full training maximum vetoes an otherwise smoother model" {
  // A single sub-threshold -0.8 ms jitter pulse sits outside the rotating
  // validation subset. More knots improve P95 but worsen the worst error.
  let (reference, device) = drift_logs(skew=i => {
    if i == 12 {
      -0.0008
    } else {
      0.0
    }
  })
  let calibrated = calibrate_piecewise(reference, device)
  assert_true(calibrated.rejected_ids.is_empty())
  assert_eq(calibrated.model.correction_knots.length(), 24)
  let denser = calibrate_configured(reference, device, Piecewise, {
    ..CalibrationOptions::default(),
    window_count: Some(48),
  })
  let pairs = pair_logs(reference, device).pairs
  let kept = model_errors(calibrated.model, pairs)
  let rejected = model_errors(denser.model, pairs)
  assert_true(rejected.p95_ms < kept.p95_ms)
  assert_true(kept.max_ms < 0.73 && rejected.max_ms > 0.76)
}

///|
test "failed finer trial retains the last independently validated density" {
  let pairs = Array::makei(1200, i => Pair::{
    id: i.to_string(),
    device_s: i.to_double(),
    reference_s: drift_curve(i.to_double()),
  })
  let options = CalibrationOptions::default()
  let line = linear_fit(pairs)
  let base = fit_grid(pairs, line, 12, options)
  for fail_at in [24, 48, 96] {
    for full in [true, false] {
      let mut failed = false
      let result = refine_drift(pairs, line, base, 12, options, grid=(
        data,
        m,
        n,
        opts,
      ) => {
        if n == fail_at && (data.length() == pairs.length()) == full {
          failed = true
          raise CalibrationError("injected trial failure")
        }
        fit_grid(data, m, n, opts)
      })
      assert_true(failed)
      assert_eq(result.correction_knots.length(), fail_at / 2)
      assert_eq(Json(result), Json(fit_grid(pairs, line, fail_at / 2, options)))
    }
  }
}
