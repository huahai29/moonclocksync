///|
fn audit_logs(
  count : Int32,
  reference_time : (Int32) -> Double,
  device_time : (Int32) -> Double,
  device_rows~ : String = "",
) -> (Array[Event], Array[Event]) raise ClockError {
  let reference = StringBuilder()
  let device = StringBuilder()
  reference.write_string("pulse_id,device_time_s,event\n")
  device.write_string("pulse_id,device_time_s,event\n")
  for i in 0..<count {
    reference.write_string("\{i},\{reference_time(i)},\n")
    device.write_string("\{i},\{device_time(i)},\n")
  }
  device.write_string(device_rows)
  (read_log(reference.to_string()), read_log(device.to_string()))
}

///|
test "extreme midpoint does not contaminate healthy residuals" {
  for extreme in [1.0e18, 1.0e308] {
    let (reference, device) = audit_logs(
      120,
      i => 100.0 + i.to_double() * 2.0,
      i => {
        if i == 60 {
          extreme
        } else if i == 12 {
          12.01
        } else {
          i.to_double()
        }
      },
    )
    let fitted = calibrate(reference, device)
    assert_eq(fitted.rejected_ids.length(), 2)
    assert_true(fitted.rejected_ids.contains("12"))
    assert_true(fitted.rejected_ids.contains("60"))
    assert_true((fitted.model.rate - 2.0).abs() < 0.0000000001)
  }
}

///|
test "ordinary OLS overflow preserves screened folds and auto validation" {
  let (reference, device) = audit_logs(120, i => 100.0 + i.to_double() * 2.0, i => {
    if i == 110 {
      1.0e155
    } else {
      i.to_double()
    }
  })
  let report = verify(reference, device)
  assert_true(report.interleaved.offset_and_drift is None)
  assert_true(report.interleaved.offset_and_drift_unavailable is Some(_))
  assert_true(report.interleaved.screened_linear is Some(_))
  assert_true(report.interleaved.piecewise is Some(_))
  let result = calibrate_auto(reference, device)
  guard result.auto_selection is Some(selection) else {
    fail("missing automatic selection")
  }
  assert_true(selection.validation is Some(_))
  assert_eq(result.rejected_ids, ["110"])
  assert_eq(result.coverage.device_rows_after, 1)
  assert_eq(result.coverage.max_event_after_s, 0.0)
}

///|
test "an overflowing baseline score only removes that score" {
  let (reference, device) = audit_logs(120, i => i.to_double() * 1.0e-100, i => {
    if i == 2 {
      1.0e307
    } else {
      i.to_double()
    }
  })
  let report = verify(reference, device)
  assert_true(report.interleaved.offset_only is None)
  assert_true(report.interleaved.offset_only_unavailable is Some(_))
  assert_true(report.interleaved.screened_linear is Some(_))
  assert_true(report.interleaved.piecewise is Some(_))
  assert_eq(report.final_fifth.test_count, 24)
}

///|
fn curved_reference(i : Int32) -> Double {
  let t = i.to_double()
  18.0 + t * 1.00004 + t * t * 0.00000025
}

///|
test "unpaired and rejected pulses remain visible without forcing event extrapolation" {
  let (reference, device) = audit_logs(
    480,
    curved_reference,
    i => if i == 479 { 2000.0 } else { i.to_double() },
    device_rows="unpaired,2500,\n",
  )
  let fitted = calibrate_auto(reference, device)
  let support = fitted.coverage
  assert_eq(fitted.rejected_ids, ["479"])
  assert_eq(support.device_rows_after, 2)
  assert_eq(support.max_after_s, 2022.0)
  assert_eq(support.max_event_after_s, 0.0)
  assert_true(
    fitted.auto_selection is Some(selection) &&
    selection.selected_model == "piecewise",
  )
}

///|
test "bad held-out timestamps cannot enlarge the tested horizon" {
  let (reference, device) = audit_logs(
    480,
    curved_reference,
    i => if i == 479 { 2000.0 } else { i.to_double() },
    device_rows=",1990,late event\n",
  )
  let report = verify(reference, device).final_fifth
  assert_eq(report.test_count, 96)
  assert_true(
    report.tested_after_anchor_s is Some(distance) && distance <= 96.0,
  )
  assert_true(
    report.screened_linear is Some(errors) && errors.max_ms > 1_000_000.0,
  )
  let fitted = calibrate_auto(reference, device)
  assert_eq(fitted.coverage.max_event_after_s, 1512.0)
  assert_true(
    fitted.auto_selection is Some(selection) &&
    selection.selected_model == "linear",
  )
}

///|
test "smooth local drift is retained as signal instead of screened as an outlier" {
  let (reference, device) = audit_logs(
    1000,
    i => {
      let drift = (i - 799).max(0).to_double()
      125.0 + i.to_double() + 0.000001 * drift * drift
    },
    i => i.to_double(),
  )
  let linear = calibrate(reference, device)
  let fitted = calibrate_piecewise(reference, device)
  assert_true(fitted.rejected_ids.is_empty())
  assert_eq(fitted.coverage.usable_pulses, 1000)
  let t = 925.0
  let expected = 125.0 + t + 0.000001 * 126.0 * 126.0
  assert_true(
    (fitted.model.apply(t) - expected).abs() <
    (linear.model.apply(t) - expected).abs(),
  )
}

///|
test "80 evenly spaced pulses supply enough piecewise windows" {
  let (reference, device) = audit_logs(80, i => i.to_double(), i => {
    i.to_double()
  })
  let fitted = calibrate_piecewise(reference, device)
  assert_eq(fitted.model.correction_knots.length(), 10)
  assert_eq(fitted.model.apply(25.5), 25.5)
  assert_true(verify(reference, device).interleaved.piecewise is Some(_))
}

///|
test "screening failure has its own diagnostic and keeps ordinary baselines" {
  let (reference, device) = audit_logs(8, i => i.to_double() * 0.0001, i => {
    (if i == 4 { 3 } else { i }).to_double() * 0.0001
  })
  let fold = verify(reference, device).interleaved
  assert_true(fold.offset_and_drift is Some(_))
  assert_true(fold.screened_linear is None)
  assert_true(
    fold.screened_unavailable is Some(reason) && reason.contains("Pulse order"),
  )
  assert_true(fold.piecewise_unavailable is None)
}

///|
test "boundary gaps do not amplify local residual jitter into false rejections" {
  let jitter = (i : Int32) => if i % 2 == 0 { 0.00005 } else { -0.00005 }
  let (lead_ref, lead_dev) = audit_logs(
    81,
    i => (if i == 0 { 0.0 } else { 999.0 + i.to_double() }) + jitter(i),
    i => if i == 0 { 0.0 } else { 999.0 + i.to_double() },
  )
  assert_true(calibrate(lead_ref, lead_dev).rejected_ids.is_empty())

  let (trail_ref, trail_dev) = audit_logs(
    81,
    i => (if i == 80 { 1079.0 } else { i.to_double() }) + jitter(i),
    i => if i == 80 { 1079.0 } else { i.to_double() },
  )
  assert_true(calibrate(trail_ref, trail_dev).rejected_ids.is_empty())

  let (bad_ref, bad_dev) = audit_logs(
    81,
    i => {
      let base = if i == 0 { 0.0 } else { 999.0 + i.to_double() }
      base + (if i == 0 { 0.05 } else { jitter(i) })
    },
    i => if i == 0 { 0.0 } else { 999.0 + i.to_double() },
  )
  assert_eq(calibrate(bad_ref, bad_dev).rejected_ids, ["0"])
}

///|
test "tested distances preserve smooth nonlinear drift horizons" {
  let (curved_ref, curved_dev) = audit_logs(480, curved_reference, i => {
    i.to_double()
  })
  let curved_report = verify(curved_ref, curved_dev)
  assert_eq(curved_report.first_fifth.tested_before_anchor_s, Some(96.0))
  assert_eq(curved_report.final_fifth.tested_after_anchor_s, Some(96.0))

  let (drift_ref, drift_dev) = audit_logs(
    1000,
    i => {
      let drift = (i - 799).max(0).to_double()
      125.0 + i.to_double() + 0.000001 * drift * drift
    },
    i => i.to_double(),
  )
  let drift_report = verify(drift_ref, drift_dev)
  assert_true(
    drift_report.final_fifth.tested_after_anchor_s is Some(distance) &&
    distance >= 195.0,
  )
}

///|
test "coherent step jump after a gap does not count as tested extrapolation" {
  let gap_time = (i : Int32) => {
    (if i >= 384 { 200.0 } else { 0.0 }) + i.to_double()
  }
  for jump_s in [0.5, 0.005] {
    let (ref_jumped, dev_jumped) = audit_logs(
      480,
      i => curved_reference(i) + (if i >= 384 { jump_s } else { 0.0 }),
      gap_time,
      device_rows=",733,event after jump\n",
    )
    let report = verify(ref_jumped, dev_jumped)
    assert_eq(report.final_fifth.tested_after_anchor_s, Some(0.0))
    let auto = calibrate_auto(ref_jumped, dev_jumped)
    assert_true(
      auto.auto_selection is Some(sel) && sel.selected_model == "linear",
    )
  }

  let (ref_clean, dev_clean) = audit_logs(
    480,
    i => {
      let t = gap_time(i)
      18.0 + t * 1.00004 + t * t * 0.00000025
    },
    gap_time,
  )
  let clean_report = verify(ref_clean, dev_clean)
  assert_true(
    clean_report.final_fifth.tested_after_anchor_s is Some(distance) &&
    distance >= 290.0,
  )
}

///|
test "frequency change across a long gap still catches jumps and preserves smooth curves" {
  let curve = (t : Double) => 18.0 + t * 1.00004 + t * t * 0.00000025
  let jump_time = (i : Int32) => {
    if i < 384 {
      i.to_double()
    } else {
      584.0 + (i - 384).to_double() * 5.0
    }
  }
  let (ref_jump, dev_jump) = audit_logs(
    480,
    i => curve(jump_time(i)) + (if i >= 384 { 0.005 } else { 0.0 }),
    jump_time,
    device_rows=",1209,late event\n",
  )
  assert_eq(
    verify(ref_jump, dev_jump).final_fifth.tested_after_anchor_s,
    Some(0.0),
  )
  let auto = calibrate_auto(ref_jump, dev_jump)
  assert_true(
    auto.auto_selection is Some(sel) && sel.selected_model == "linear",
  )

  let fast_time = (i : Int32) => {
    if i < 384 {
      i.to_double()
    } else {
      584.0 + (i - 384).to_double() * 0.5
    }
  }
  let (ref_smooth, dev_smooth) = audit_logs(
    480,
    i => curve(fast_time(i)),
    fast_time,
  )
  let smooth_report = verify(ref_smooth, dev_smooth)
  assert_true(
    smooth_report.final_fifth.tested_after_anchor_s is Some(distance) &&
    distance >= 245.0,
  )
}
