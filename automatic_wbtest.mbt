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
  assert_true(
    report.first_fifth.tested_before_anchor_s is Some(distance) &&
    distance >= 0.0 &&
    distance < 96.0,
  )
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
