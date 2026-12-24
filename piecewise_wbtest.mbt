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
test "uneven sampling can support five windows even when six leave only one knot" {
  let stamp = (i : Int32) => {
    if i < 35 {
      10.0 * i.to_double()
    } else {
      350.0 + (i - 34).to_double() * 68.0 / 13.0
    }
  }
  let (reference, device) = audit_logs(48, i => curved_time(stamp(i)), stamp)
  let fitted = calibrate_piecewise(reference, device)
  let knots = fitted.model.correction_knots
  assert_eq(knots.length(), 5)
  assert_eq(knots[0].device_time_s, 40.0)
  assert_eq(knots[1].device_time_s, 125.0)
  let auto = calibrate_auto(reference, device).auto_selection.unwrap()
  assert_eq(auto.selected_model, "piecewise")
  let capped = calibrate_configured(reference, device, Piecewise, {
    ..CalibrationOptions::default(),
    window_count: Some(4),
  })
  assert_eq(capped.model.correction_knots.length(), 4)
}

///|
test "exact bin boundaries go to the right window at all supported grid sizes" {
  for count in 3..<97 {
    let inliers : Array[Pair] = Array::makei(count * 8 + 1, i => {
      id: i.to_string(),
      device_s: 1_700_000_000.0 + i.to_double(),
      reference_s: i.to_double(),
    })
    let bins = supported_windows(inliers, (count * 8).to_double(), count, 8)
    assert_eq(bins.length(), count)
    for i, window in bins.iter2() {
      let (first, end) = window
      assert_eq(first, i * 8)
      assert_eq(end, (i + 1) * 8 + (if i + 1 == count { 1 } else { 0 }))
    }
  }
  let extremes : Array[Pair] = Array::makei(25, i => {
    id: i.to_string(),
    device_s: i.to_double() * 6.0e306,
    reference_s: i.to_double(),
  })
  let huge = supported_windows(extremes, extremes[24].device_s, 3, 8)
  assert_eq(huge.length(), 3)
  assert_eq(huge[2].1, 25)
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

///|
test "sub-microsecond device events never reverse at epoch-scale reference times" {
  let model = read_clock_model(
    @json.parse(
      (
        #|{"device_origin_s":0,"reference_origin_s":1700000000,"rate":1,
        #| "correction_knots":[{"device_time_s":0,"correction_s":0},
        #|                     {"device_time_s":10,"correction_s":-0.001}]}
      ),
    ),
  )
  let first = Event::new(0.00119205, label="first")
  let second = Event::new(0.00119214, label="second")
  assert_true(model.apply(first.time_s) <= model.apply(second.time_s))
  let rows = parse_csv(timeline_csv([], [second, first], model), "timeline")
  assert_eq(rows[1].fields[4], "first")
  assert_eq(rows[2].fields[4], "second")
  let tied = parse_csv(
    timeline_csv(
      [],
      [
        Event::new(0.00000002, label="later"),
        Event::new(0.00000001, label="earlier"),
      ],
      model,
    ),
    "tied",
  )
  assert_eq(tied[1].fields[0], tied[2].fields[0])
  assert_eq(tied[1].fields[4], "earlier")
  assert_eq(tied[2].fields[4], "later")
  let mut previous = model.apply(-0.00000005)
  for i in 0..<50_000 {
    let t = i.to_double() * 0.00000005
    let reference = model.apply(t)
    assert_true(reference >= previous)
    assert_true((model.invert(reference) - t).abs() < 0.00000013)
    previous = reference
  }
}

///|
test "apply and invert share the exact corrected knot images and extrapolation origins" {
  let model : ClockModel = {
    device_origin_s: 0.0,
    reference_origin_s: 1.0e16,
    rate: 1.0,
    correction_knots: [
      { device_time_s: 0.0, correction_s: -1.0e16, },
      { device_time_s: 10.0, correction_s: -1.0e16, },
      { device_time_s: 20.0, correction_s: -1.0e16, },
    ],
    start_rate: None,
    end_rate: None,
  }
  let valid = read_clock_model(Json(model))
  for t in [-1.0, 0.0, 1.0, 9.0, 10.0, 11.0, 20.0, 21.0] {
    assert_eq(valid.apply(t), t)
    assert_eq(valid.invert(t), t)
  }
}
