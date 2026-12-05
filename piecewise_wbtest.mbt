///|
test "piecewise improves interpolation for a clock with changing drift" {
  let reference_text = StringBuilder()
  let device_text = StringBuilder()
  reference_text.write_string("pulse_id,device_time_s\n")
  device_text.write_string("pulse_id,device_time_s\n")
  for i in 0..<480 {
    let t = i.to_double()
    reference_text.write_string(
      "\{i},\{18.0 + t * 1.00004 + t * t * 0.00000025}\n",
    )
    device_text.write_string("\{i},\{t}\n")
  }
  let reference = read_log(reference_text.to_string())
  let device = read_log(device_text.to_string())
  let affine = calibrate(reference, device)
  let piecewise = calibrate_piecewise(reference, device)
  assert_true(affine.model.correction_knots.is_empty())
  assert_eq(piecewise.model.correction_knots.length(), 12)
  let mut previous = piecewise.model.apply(-1.0)
  for i in 0..<481 {
    let current = piecewise.model.apply(i.to_double())
    assert_true(current > previous)
    previous = current
  }
  let model = piecewise.model
  for outside in [-100.0, 600.0] {
    let rate = (model.apply(outside + 10.0) - model.apply(outside)) / 10.0
    assert_true((rate - affine.model.rate).abs() < 0.000000001)
  }
  let report = verify(reference, device)
  assert_eq(report.middle_fifth.test_count, 96)
  guard report.interleaved.piecewise is Some(with_correction) else {
    fail("expected an interleaved piecewise result")
  }
  assert_true(
    with_correction.median_ms <
    report.interleaved.offset_and_drift.unwrap().median_ms * 0.5,
  )
}

///|
test "sparse logs retain affine verification and explain unavailable piecewise fit" {
  let text =
    #|pulse_id,device_time_s
    #|1,0
    #|2,1
    #|3,2
    #|4,3
    #|5,4
    #|6,5
    #|7,6
    #|8,7
  let log = read_log(text)
  let report = verify(log, log)
  assert_eq(report.interleaved.offset_and_drift.unwrap().max_ms, 0.0)
  assert_true(report.interleaved.piecewise is None)
  guard report.interleaved.piecewise_unavailable is Some(reason) else {
    fail("expected an explanation for missing calibration windows")
  }
  assert_true(reason.contains("three windows"))
  let refused = try {
    ignore(calibrate_piecewise(log, log))
    false
  } catch {
    CalibrationError(_) => true
    _ => false
  }
  assert_true(refused)
}
