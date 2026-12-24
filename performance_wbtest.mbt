///|
/// Scale and complexity guards ensuring large recordings stay fast and bounded
/// across all MoonBit backends without quadratic blowups.
test "performance guard 16000-pulse auto calibration, verify, and CSV export" {
  let count = 16_000
  let reference : Array[Event] = Array::makei(count, i => {
    let t = i.to_double()
    let r = 100.0 + t * 1.00003 + t * t * 1.0e-10
    { pulse_id: "p\{i}", time_s: r, label: "", }
  })
  let device : Array[Event] = Array::makei(count, i => {
    let t = i.to_double() + (if i == 7777 { 0.05 } else { 0.0 })
    { pulse_id: "p\{i}", time_s: t, label: "", }
  })
  let cal = calibrate_auto(reference, device)
  assert_eq(cal.matched_pulses, count)
  assert_eq(cal.rejected_ids, ["p7777"])
  // Smooth drift below the refinement trigger keeps the 24-knot base grid.
  assert_eq(cal.model.correction_knots.length(), 24)
  assert_eq(
    cal.auto_selection.map(selection => selection.selected_model),
    Some("piecewise"),
  )
  let csv = timeline_csv(reference, device, cal.model)
  assert_true(csv.length() > count * 20)
}

///|
test "performance guard 20000-pulse edge matching with refinement and extrapolation" {
  let count = 20_000
  let ref_times = Array::makei(count, i => 50.0 + i.to_double() * 1.000025)
  let dev_times = Array::makei(count, i => i.to_double())
  let ref_trace = EdgeTrace::from_pulse_times(ref_times)
  let dev_trace = EdgeTrace::from_pulse_times(dev_times)
  let anchors = [
    { reference_pulse: 50, device_pulse: 50, },
    { reference_pulse: count - 49, device_pulse: count - 49, },
  ]
  let matched = match_edges_configured(ref_trace, dev_trace, anchors, 5.0, {
    refine: true,
    extrapolate_s: 60.0,
    max_rate_ppm: Some(100.0),
  })
  assert_eq(matched.report.trusted_pairs, 2)
  assert_eq(matched.report.inferred_pairs, count - 2)
  assert_eq(matched.report.extrapolated_pairs, 98)
  assert_eq(matched.report.reference.ambiguous, 0)
  assert_eq(matched.report.device.ambiguous, 0)
}
