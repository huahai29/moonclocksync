///|
test "saved models are evaluated without fitting or censoring any shared pulse" {
  let model = read_clock_model(
    @json.parse(
      (
        #|{"calibration":{"model":{"device_origin_s":0,"reference_origin_s":12,"rate":1.00005}}}
      ),
    ),
  )
  let reference = read_log(
    (
      #|pulse_id,device_time_s
      #|v1,17.00015
      #|v2,27.00095
      #|v3,37.00125
      #|v4,47.00475
      #|v5,57.0021
      #|reference-only,60
    ),
  )
  let device = read_log(
    (
      #|pulse_id,device_time_s,event
      #|v3,25,
      #|v4,35,
      #|,31.07,current rose
      #|v1,5,
      #|v5,45,
      #|v2,15,
      #|device-only,55,
    ),
  )
  let checked = check_model(model, reference, device, max_error_ms=1.0)
  assert_eq(checked.matched_pulses, 5)
  assert_eq(checked.reference_only_pulses, 1)
  assert_eq(checked.device_only_pulses, 1)
  assert_true((checked.errors.median_ms - 0.15).abs() < 1.0e-9)
  assert_true((checked.errors.p95_ms - 3.0).abs() < 1.0e-9)
  assert_eq(checked.errors.max_ms, checked.errors.p95_ms)
  assert_eq(checked.worst_pulse.pulse_id, "v4")
  assert_eq(checked.worst_pulse.device_time_s, 35.0)
  assert_eq(checked.worst_pulse.reference_time_s, 47.00475)
  assert_eq(checked.worst_pulse.aligned_time_s, model.apply(35.0))
  assert_true((checked.worst_pulse.signed_error_ms + 3.0).abs() < 1.0e-9)
  assert_eq(checked.passed, Some(false))
  assert_eq(checked.exceeded_pulses, Some(1))
  let boundary = check_model(model, reference, device, max_error_ms=3.0)
  assert_eq(boundary.passed, Some(true))
  assert_eq(boundary.exceeded_pulses, Some(0))
  let stricter = check_model(model, reference, device, max_error_ms=2.999999)
  assert_eq(stricter.passed, Some(false))
}

///|
test "a fixed model can be checked on one pulse, with an optional exact limit" {
  let full = read_log("pulse_id,device_time_s\np,1\nq,2\nr,3\n")
  let model = calibrate(full, full).model
  let one = [Event::new(1.0, pulse_id="p")]
  let scored = check_model(model, one, one)
  assert_eq(scored.errors.max_ms, 0.0)
  assert_eq(scored.worst_pulse.pulse_id, "p")
  assert_eq(scored.passed, None)
  assert_eq(scored.exceeded_pulses, None)
  let exact = check_model(model, one, one, max_error_ms=0.0)
  assert_eq(exact.passed, Some(true))
  let late = [Event::new(1.125, pulse_id="p")]
  let rejected = check_model(model, one, late, max_error_ms=0.0)
  assert_eq(rejected.worst_pulse.signed_error_ms, 125.0)
  assert_eq(rejected.passed, Some(false))
  assert_true(fails_clock_error(() => ignore(check_model(model, one, []))))
  assert_true(
    fails_clock_error(() => ignore(check_model(model, one, one + one))),
  )
  for limit in [-1.0, 0.0 / 0.0, 1.0 / 0.0] {
    assert_true(
      fails_clock_error(() => {
        ignore(check_model(model, one, one, max_error_ms=limit))
      }),
    )
  }
  let invalid = { ..model, rate: -1.0, }
  assert_true(fails_clock_error(() => ignore(check_model(invalid, one, one))))
  let huge = [Event::new(1.0e308, pulse_id="p")]
  assert_true(fails_clock_error(() => ignore(check_model(model, one, huge))))
}

///|
test "reloaded piecewise model gives the same scores as an independent last fifth" {
  let (reference, device) = changing_clock_logs()
  let training = calibrate_piecewise(
    reference[:384].to_owned(),
    device[:384].to_owned(),
  )
  let saved = read_clock_model(@json.parse(Json(training).stringify()))
  let held_out = check_model(
    saved,
    reference[384:].to_owned(),
    device[384:].to_owned(),
  )
  let fold = verify(reference, device).final_fifth
  assert_eq(held_out.matched_pulses, fold.test_count)
  assert_eq(Json(held_out.errors), Json(fold.piecewise.unwrap()))
}
