///|
// A model can agree with all three checked pulses but extrapolate too fast.
test "an event alone can make the full audit exceed the budget" {
  let model = { ..audit_identity(), rate: 1.0001, }
  let e = audit_points([0, 1, 2])
  let p = { ..AuditPolicy::new(0.5, independent=true), max_rate_ppm: Some(0), }
  let result = audit_events(model, e, e, [Event::new(100, label="test")], p)
  assert_eq(result.report.check.unwrap().exceeded_pulses, Some(0))
  assert_eq(result.report.events.exceeded, 1)
  assert_eq(result.report.status, Exceeded)
  assert_eq(result.report.reasons, ["event_limit_exceeded"])
}

///|
// Independent rational oracle: take max(lower) and min(upper) of all
// marker cones. For t=7, markers at 4 and 10 bind opposite sides.
// The decimal constants come from rounding exact binary64 fractions.
test "different markers bind the two endpoints with nonzero best error" {
  let model = { ..audit_identity(), reference_origin_s: 0.00025, }
  let r = audit_points([0, 4.0001, 9.9999])
  let d = audit_points([0, 4, 10])
  let p = {
    ..AuditPolicy::new(0.5, independent=true),
    max_rate_ppm: Some(33.333),
    anchor_error_ms: 0.05,
  }
  let result = audit_events(
    model,
    r,
    d,
    [Event::new(7, label="inside"), Event::new(100, label="after")],
    p,
  )
  let b = result.events[0].bounds.unwrap()
  assert_eq(b.earliest_s, 6.999950000999999)
  assert_eq(b.latest_s, 7.000049999000001)
  assert_eq(b.minimax_error_ms, 0.04999900000023306)
  assert_eq(b.best_error_ms, 0.20000100000007245)
  assert_eq(b.worst_error_ms, 0.29999900000053864)
  assert_eq(result.events[0].status, Passed)
  assert_eq(result.events[1].status, Insufficient)
  let g = result.guidance(2)
  assert_eq(g.action, "seek_independent_marker")
  assert_eq(g.target_device_s, Some(100))
  assert_eq(g.search_from_s, Some(86.49986499865))
  assert_eq(g.search_to_s, Some(113.50013500135))
  assert_eq(g.max_distance_s, Some(13.500135001350014))
  assert_eq(g.max_offset_mismatch_at_target_ms, Some(0.44999999999999996))
}

///|
test "refinement must make progress beyond the first two edge proposals" {
  let t = EdgeTrace::from_pulse_times(Array::makei(13, i => i.to_double()))
  let a : Array[PulseAnchor] = [
    { reference_pulse: 1, device_pulse: 1, },
    { reference_pulse: 13, device_pulse: 13, },
  ]
  let opts = { ..EdgeMatchingOptions::default(), max_rate_ppm: Some(250000), }
  let first = match_edges_configured(t, t, a, 250, opts)
  let later = match_edges_configured(t, t, a, 250, { ..opts, refine: true, })
  assert_eq(first.report.inferred_pairs, 2)
  assert_eq(later.report.inferred_pairs, 11)
  for i in 0..<13 {
    assert_eq(later.device[i].pulse_id, "edge-\{i+1}")
    assert_eq(later.reference[i].pulse_id, later.device[i].pulse_id)
  }
}
