///|
fn changing_clock_logs(
  noisy~ : Bool = false,
  extra_event~ : String = "",
) -> (Array[Event], Array[Event]) raise ClockError {
  let reference = StringBuilder()
  let device = StringBuilder()
  reference.write_string("pulse_id,device_time_s,event\n")
  device.write_string("pulse_id,device_time_s,event\n")
  for i in 0..<480 {
    let t = i.to_double()
    let noise = if noisy && (i == 1 || i == 2) { 0.3 } else { 0.0 }
    reference.write_string("\{i},\{18.0 + t * 1.00004 + t * t * 0.00000025},\n")
    device.write_string("\{i},\{t + noise},\n")
  }
  device.write_string(extra_event)
  (read_log(reference.to_string()), read_log(device.to_string()))
}

///|
test "auto accepts better interior fit and falls back outside validated range" {
  let (reference, device) = changing_clock_logs()
  let interior = calibrate_auto(reference, device)
  guard interior.auto_selection is Some(interior_selection) else {
    fail("expected validation decision")
  }
  assert_eq(interior_selection.selected_model, "piecewise")
  assert_eq(interior.coverage.device_rows_before, 0)
  assert_eq(interior.coverage.device_rows_after, 0)
  assert_true(
    interior.coverage.device_rows_in_knotted_region is Some(count) &&
    count > 400,
  )

  let (_, beyond) = changing_clock_logs(
    extra_event=",1000,future measurement\n",
  )
  let extrapolated = calibrate_auto(reference, beyond)
  guard extrapolated.auto_selection is Some(outside_selection) else {
    fail("expected fallback decision")
  }
  assert_eq(outside_selection.selected_model, "linear")
  assert_true(outside_selection.reason.contains("past the tested final"))
  assert_eq(extrapolated.coverage.device_rows_after, 1)
  assert_eq(extrapolated.coverage.max_after_s, 521.0)
}

///|
test "both operational holdout scores use screened training but retain bad test points" {
  let (reference, device) = changing_clock_logs(noisy=true)
  let report = verify(reference, device)
  let fold = report.interleaved
  assert_eq(fold.training_count, 384)
  assert_eq(fold.screened_training_pulses, Some(383))
  guard (fold.screened_linear, fold.piecewise)
    is (Some(linear), Some(piecewise)) else {
    fail("expected both operational scores")
  }
  assert_true(linear.max_ms > 250.0)
  assert_true(piecewise.max_ms > 250.0)
  assert_true(piecewise.p95_ms < linear.p95_ms)
  assert_eq(report.first_fifth.test_count, 96)
  // Only pulses 1 and 2 are damaged. Pulse 0 is a valid exterior endpoint.
  assert_eq(calibrate(reference, device).rejected_ids, ["1", "2"])
  assert_eq(report.first_fifth.tested_before_anchor_s, Some(96.0))
  assert_true(report.first_fifth.piecewise.unwrap().max_ms > 250.0)
}

///|
test "sparse automatic fit reports why it used the linear model" {
  let log = read_log("pulse_id,device_time_s\na,1\nb,2\nc,3\n")
  let result = calibrate_auto(log, log)
  guard result.auto_selection is Some(selection) else {
    fail("expected linear fallback")
  }
  assert_eq(selection.selected_model, "linear")
  assert_true(selection.validation is None)
  assert_true(selection.reason.contains("at least 8"))
}

///|
test "calibration coverage distinguishes boundaries, gaps, and extrapolation" {
  let log = read_log(
    (
      #|pulse_id,device_time_s,event
      #|a,0,
      #|b,1,
      #|c,2,
      #|d,10,
      #|e,11,
      #|f,12,
      #|,15,after
      #|,5,in gap
      #|,2,left boundary
      #|,10,right boundary
      #|,-2,before
    ),
  )
  let quality = calibrate(log, log).coverage
  assert_eq(quality.usable_pulses, 6)
  assert_eq(quality.median_anchor_spacing_s, 1.0)
  assert_eq(quality.long_gap_threshold_s, Some(5.0))
  assert_eq(quality.long_gaps, 1)
  assert_eq(quality.largest_anchor_gap.start_device_s, 2.0)
  assert_eq(quality.largest_anchor_gap.end_device_s, 10.0)
  assert_eq(quality.largest_anchor_gap.duration_s, 8.0)
  assert_eq(quality.device_rows_in_long_gaps, 1)
  assert_eq(quality.device_rows_before, 1)
  assert_eq(quality.device_rows_after, 1)
  assert_eq(quality.max_before_s, 2.0)
  assert_eq(quality.max_after_s, 3.0)
}

///|
test "nearest-rank P95 handles exact percentile boundaries" {
  let errors = Array::makei(20, i => i.to_double())
  let summary = summarize_errors(errors)
  assert_eq(summary.median_ms, 9.5)
  assert_eq(summary.p95_ms, 18.0)
  assert_eq(summary.max_ms, 19.0)
}

///|
test "a five-period gap remains at the threshold after changing the epoch" {
  for origin in [0.0, 10.0, 100.0, 1700000000.0] {
    for extra in [0.0, 0.00001] {
      let log = Array::makei(14, i => {
        let tick = if i < 5 { i } else { i + 4 }
        let t = origin + tick.to_double() / 10.0
        Event::new(
          t + (if i < 5 { 0.0 } else { extra }),
          pulse_id=i.to_string(),
        )
      })
      let events = log + [Event::new(origin + 0.6, label="inside")]
      let info = calibrate(log, events).coverage
      let expected = if extra == 0.0 { 0 } else { 1 }
      assert_eq(info.long_gaps, expected)
      assert_eq(info.device_rows_in_long_gaps, expected)
    }
  }
}

///|
test "exactly one millisecond of bridge error is inside the closed limit" {
  for origin in [0.0, 1.0, 10.0, 100.0, 1000.0] {
    for shift in [0.001, 0.001001] {
      let t = (i : Int32) => origin + i.to_double() / 10.0
      let (reference, device) = audit_logs(
        120,
        i => t(i) + (if i >= 96 { shift } else { 0.0 }),
        t,
      )
      let fold = verify(reference, device).final_fifth
      let distance = fold.tested_after_anchor_s.unwrap()
      let expected = if shift == 0.001 { 2.4 } else { 0.0 }
      assert_true((distance - expected).abs() < 1.0e-9)
    }
  }
}

///|
test "a shorter extrapolation still requires non-regression on the relevant fold" {
  let (reference, device) = audit_logs(
    480,
    i => {
      let tail = (i - 384).max(0).to_double()
      curved_reference(i) - 0.000003 * tail * tail
    },
    i => i.to_double(),
    device_rows=",481,late\n",
  )
  let choice = calibrate_auto(reference, device).auto_selection.unwrap()
  let fold = choice.validation.unwrap().final_fifth
  assert_eq(fold.tested_after_anchor_s, Some(96.0))
  let piecewise = fold.piecewise.unwrap()
  let linear = fold.screened_linear.unwrap()
  assert_true(piecewise.median_ms < linear.median_ms)
  assert_true(piecewise.p95_ms > linear.p95_ms)
  assert_eq(choice.selected_model, "linear")
  assert_true(choice.reason.contains("final holdout"))
  assert_false(
    material_improvement(
      { ..fold, piecewise: None, },
      CalibrationOptions::default(),
    ),
  )
}

///|
test "boundary rate falls back to a line or the known rate for degenerate samples" {
  let sample = (x : Double, y : Double) => {
    id: x.to_string(),
    device_s: x,
    reference_s: y,
  }
  let short = Array::makei(5, i => sample(i.to_double(), i.to_double() * 2.0))
  assert_eq(boundary_tangent(short[:], true, 1.0), 2.0)
  let flat = Array::make(6, sample(0.0, 10.0))
  assert_eq(boundary_tangent(flat[:], false, 1.25), 1.25)
  // Near-coincident times make the quadratic system singular, even though
  // the endpoints pin down a useful line.
  let clustered = Array::makei(6, i => {
    let x = if i == 5 { 1.0 } else { i.to_double() * 1.0e-11 }
    sample(x, x * 2.0)
  })
  assert_eq(boundary_tangent(clustered[:], true, 1.0), 2.0)
  let convex = Array::makei(6, i => {
    let x = i.to_double()
    sample(x, x * x * x)
  })
  // A quadratic at the start of this increasing curve has negative slope.
  assert_eq(boundary_tangent(convex[:], true, 1.0), linear_fit(convex).rate)
  let extreme = Array::makei(6, i => {
    sample(i.to_double(), if i == 0 { -1.0e308 } else { 1.0e308 })
  })
  assert_eq(boundary_tangent(extreme[:], true, 1.25), 1.25)
  extreme[0] = sample(0.0, 0.0)
  assert_eq(boundary_tangent(extreme[:], true, 1.25), 1.25)
}

///|
test "invalid holdout order cannot extend the tested distance" {
  let training = Array::makei(3, i => {
    id: i.to_string(),
    device_s: i.to_double(),
    reference_s: i.to_double(),
  })
  let opts = CalibrationOptions::default()
  let fit = fit_screened(training, opts)
  let repeated = [
    { id: "a", device_s: 3.0, reference_s: 3.0, },
    { id: "b", device_s: 3.0, reference_s: 3.0001, },
  ]
  assert_eq(
    tested_distances(fit, None, repeated, training + repeated, opts),
    (0.0, 1.0),
  )
  let scrambled = Array::makei(3, i => {
    id: "test-\{i}",
    device_s: -10.0 + i.to_double(),
    reference_s: 3.0 + i.to_double(),
  })
  assert_eq(
    tested_distances(fit, None, scrambled, training + scrambled, opts),
    (0.0, 0.0),
  )
}

///|
test "three rejected observations across either split stop extrapolation" {
  for before in [true, false] {
    let event = if before { ",-97,early\n" } else { ",576,late\n" }
    let split = if before { 96 } else { 384 }
    for start in (split - 3)..<(split + 1) {
      let (reference, device) = changing_clock_logs(extra_event=event)
      for i in start..<(start + 3) {
        reference[i] = { ..reference[i], time_s: reference[i].time_s + 0.005, }
      }
      let report = verify(reference, device)
      let distance = if before {
        report.first_fifth.tested_before_anchor_s
      } else {
        report.final_fifth.tested_after_anchor_s
      }
      assert_eq(distance, Some(0.0))
      let result = calibrate_auto(reference, device)
      assert_eq(result.auto_selection.unwrap().selected_model, "linear")
    }
  }
}

///|
test "healthy endpoints and isolated failures still count as tested" {
  for damaged in [0, 1, 2] {
    let (reference, device) = changing_clock_logs()
    for i in 0..<damaged {
      for j in [94 + i, 384 + i] {
        reference[j] = { ..reference[j], time_s: reference[j].time_s + 0.005, }
      }
    }
    let report = verify(reference, device)
    assert_eq(report.first_fifth.tested_before_anchor_s, Some(96.0))
    assert_eq(report.final_fifth.tested_after_anchor_s, Some(96.0))
  }
}

///|
test "the supported exterior gap uses a relative rate threshold on slow and fast clocks" {
  for scale in [0.1, 1.0, 10.0] {
    for jump in [0.0002, 0.002] {
      let (reference, device) = audit_logs(
        100,
        i => {
          let t = i.to_double()
          scale * (t + (t - 79.5).max(0.0) * jump)
        },
        i => i.to_double(),
      )
      let report = verify(reference, device).final_fifth
      let distance = report.tested_after_anchor_s.unwrap()
      if jump == 0.0002 {
        assert_eq(distance, 20.0)
      } else {
        assert_true(distance <= 1.0)
      }
    }
  }
}

///|
test "a small sustained change needs independent evidence on both sides" {
  for direction in [-1.0, 1.0] {
    let pairs = Array::makei(16, i => {
      let t = i.to_double()
      Pair::{
        id: i.to_string(),
        device_s: t,
        reference_s: 10.0 * (t + (t - 7.5).max(0.0) * direction * 0.0002),
      }
    })
    assert_true(supported_rate_join(pairs, 7, 8, 0.001))
    for i in [3, 11] {
      let broken = pairs.copy()
      broken[i] = { ..broken[i], reference_s: broken[i].reference_s + 0.005, }
      assert_false(supported_rate_join(broken, 7, 8, 0.001))
    }
    let stepped = pairs.copy()
    for i in 8..<16 {
      stepped[i] = {
        ..stepped[i],
        reference_s: stepped[i].reference_s + 0.002,
      }
    }
    assert_false(supported_rate_join(stepped, 7, 8, 0.001))
    pairs[8] = { ..pairs[8], device_s: pairs[7].device_s, }
    assert_false(supported_rate_join(pairs, 7, 8, 0.001))
  }
}
