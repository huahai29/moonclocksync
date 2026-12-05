///|
test "realistic offset and drift with a lost pulse and one mismatched timestamp" {
  let reference_text =
    #|pulse_id,device_time_s,event
    #|a,100,
    #|b,110.0005,
    #|c,120.001,
    #|d,130.0015,
    #|e,140.002,
    #|f,150.0025,
    #|g,160.003,
    #|h,170.0035,
    #|reference-only,180,
    #|,125,controller start
  let device_text =
    #|pulse_id,device_time_s,event
    #|h,70,
    #|g,60,
    #|f,50,
    #|e,42,
    #|d,30,
    #|c,20,
    #|b,10,
    #|a,0,
    #|device-only,81,
    #|,25.01,"current rose, phase A"
  let reference = read_log(reference_text)
  let device = read_log(device_text)
  let result = calibrate(reference, device)
  assert_eq(result.matched_pulses, 8)
  assert_eq(result.reference_only_pulses, 1)
  assert_eq(result.device_only_pulses, 1)
  assert_eq(result.rejected_ids, ["e"])
  assert_true((result.drift_ppm - 50.0).abs() < 0.00001)
  assert_true((result.model.apply(50.0) - 150.0025).abs() < 0.00000001)
  let timeline = timeline_csv(reference, device, result.model)
  let rows = parse_csv(timeline, "output")
  assert_eq(rows.length(), 21)
  for i in 2..<rows.length() {
    assert_true(
      @string.parse_double(rows[i - 1].fields[0][:]) <=
      @string.parse_double(rows[i].fields[0][:]),
    )
  }
  assert_true(timeline.contains("\"current rose, phase A\""))
}

///|
test "centered fit supports epoch timestamps" {
  let reference = read_log(
    "pulse_id,device_time_s\na,1700000002.5\nb,1700001002.55\nc,1700002002.6\n",
  )
  let device = read_log(
    "pulse_id,device_time_s\na,1700000000\nb,1700001000\nc,1700002000\n",
  )
  let result = calibrate(reference, device)
  assert_true((result.drift_ppm - 50.0).abs() < 0.001)
  assert_true(
    (result.model.apply(1700001000.0) - 1700001002.55).abs() < 0.000001,
  )
}

///|
test "insufficient and reversed anchors fail" {
  let reference = read_log("pulse_id,device_time_s\na,1\nb,2\nc,3\n")
  let short = read_log("pulse_id,device_time_s\na,10\nb,20\n")
  let reversed = read_log("pulse_id,device_time_s\na,30\nb,20\nc,10\n")
  for device in [short, reversed] {
    let failed = try {
      ignore(calibrate(reference, device))
      false
    } catch {
      CalibrationError(_) => true
      _ => false
    }
    assert_true(failed)
  }
}

///|
test "held-out data stays out of the fit" {
  let reference_text = StringBuilder()
  let device_text = StringBuilder()
  for builder in [reference_text, device_text] {
    builder.write_string("pulse_id,device_time_s\n")
  }
  for i in 0..<10 {
    let seconds = i.to_double()
    let anomaly = if i == 2 || i == 7 { 0.25 } else { 0.0 }
    reference_text.write_string("\{i},\{10.0 + seconds * 1.001 + anomaly}\n")
    device_text.write_string("\{i},\{seconds}\n")
  }
  let result = verify(
    read_log(reference_text.to_string()),
    read_log(device_text.to_string()),
  )
  assert_eq(result.interleaved.training_count, 8)
  assert_eq(result.interleaved.test_count, 2)
  assert_true(
    (result.interleaved.offset_and_drift.unwrap().median_ms - 250.0).abs() <
    0.000001,
  )
  assert_eq(result.final_fifth.test_count, 2)
}

///|
test "submillisecond residuals are retained by the default cutoff" {
  let reference = read_log(
    "pulse_id,device_time_s\na,0\nb,1\nc,2\nd,3\ne,4\nf,5\ng,6\nh,7\n",
  )
  let device = read_log(
    "pulse_id,device_time_s\na,0\nb,1\nc,2\nd,3.0002\ne,4\nf,5\ng,6\nh,7\n",
  )
  let calibration = calibrate(reference, device)
  assert_eq(calibration.rejected_ids, [])
  assert_eq(calibration.outlier_cutoff_ms, Some(1.0))
}
