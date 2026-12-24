///|
fn audit_identity() -> ClockModel raise ClockError {
  read_clock_model({ "device_origin_s": 0, "reference_origin_s": 0, "rate": 1 })
}

///|
fn audit_points(times : Array[Double], prefix~ : String = "P") -> Array[Event] {
  Array::makei(times.length(), i => {
    time_s: times[i],
    pulse_id: "\{prefix}\{i}",
    label: "",
  })
}

///|
test "strict checks use both denominators, all points, and an explicit independence claim" {
  let m = audit_identity()
  let a = audit_points([1, 2, 3])
  let b = audit_points([1, 2, 3, 4, 5])
  let p = AuditPolicy::new(1.0, independent=true)
  let exact = audit_model(m, a, a, p)
  assert_eq(exact.status, Passed)
  assert_eq(Json(exact.status), Json("passed"))
  assert_eq(exact.support.shared, 3)
  let no = audit_model(m, [], [], p)
  assert_eq(no.status, Insufficient)
  assert_true(no.check is None)
  assert_eq(Json(no.status), Json("insufficient"))
  let weak = audit_model(m, b, a, p)
  assert_eq(weak.support.reference_fraction, 0.6)
  assert_eq(weak.support.device_fraction, 1.0)
  assert_eq(weak.reasons, ["low_reference_coverage"])
  assert_eq(audit_model(m, a, b, p).reasons, ["low_device_coverage"])
  assert_eq(audit_model(m, a, b, { ..p, min_coverage: 0.6, }).status, Passed)
  assert_eq(audit_model(m, a, a, AuditPolicy::new(1)).reasons, [
    "independence_unconfirmed",
  ])
  let fail_result = audit_model(m, a, audit_points([1.25]), p)
  assert_eq(fail_result.status, Exceeded)
  assert_eq(Json(fail_result.status), Json("exceeded"))
  assert_eq(fail_result.check.unwrap().errors.max_ms, 250)
  assert_true(fail_result.reasons.contains("too_few_shared"))
  let _ = @json.parse(Json(fail_result).stringify())
}

///|
test "time support is closed on both limits and gaps cannot be hidden by row order" {
  let m = audit_identity()
  let a = audit_points([1, 2, 100])
  let b = a.copy()
  b.rev_in_place()
  let p = {
    ..AuditPolicy::new(1, independent=true),
    min_span_s: 99.0,
    max_gap_s: Some(98.0),
  }
  assert_eq(audit_model(m, a, b, p).status, Passed)
  let audit = audit_model(m, b, a, {
    ..p,
    min_span_s: 100,
    max_gap_s: Some(97.5),
  })
  assert_eq(audit.reasons, ["short_span", "long_gap"])
  assert_eq(audit.support.largest_gap_s, 98)
  let huge = audit_points([-1.0e308, 1.0e308])
  assert_true(fails_clock_error(() => ignore(audit_model(m, huge, huge, p))))
}

///|
test "faulty training stays visible after screening and evidence cannot certify itself" {
  let m = audit_identity()
  let p = AuditPolicy::new(1, independent=true)
  let times = Array::makei(120, i => i.to_double())
  let train = audit_points(times)
  let reset = audit_points(Array::makei(120, i => (i % 118).to_double()))
  let events = audit_points([0.125, 0.25, 0.75], prefix="V")
  let fit = calibrate_auto(train, reset)
  assert_eq(fit.rejected_ids, ["P118", "P119"])
  assert_eq(fit.continuity.breaks, 1)
  let hit = fit.continuity.first_break.unwrap()
  assert_eq(hit.kind, "device_nonincreasing")
  assert_eq(hit.after_id, "P118")
  assert_eq(
    audit_model(m, events, events, p, training=(train, reset)).reasons,
    ["training_discontinuity"],
  )
  let same_ids = audit_points([0.125, 0.25, 0.75])
  let same_times = audit_points([0, 1, 2], prefix="renamed")
  for input in [train, same_ids, same_times] {
    assert_eq(
      audit_model(m, input, input, p, training=(train, train)).reasons,
      ["evidence_reused"],
    )
  }
  let broken = audit_model(
    m,
    audit_points([0, 1, 1]),
    audit_points([0, 1, 1]),
    p,
  )
  assert_eq(broken.continuity.first_break.unwrap().kind, "reference_tie")
  assert_eq(broken.reasons, ["evidence_discontinuity"])
  let jumped = audit_model(
    m,
    audit_points([0, 1, 2.5]),
    audit_points([0, 1, 2]),
    { ..p, max_rate_ppm: Some(50.0), max_error_ms: 1000, },
  )
  assert_eq(jumped.continuity.first_break.unwrap().kind, "interval_jump")
  assert_eq(jumped.status, Insufficient)
  let extremes = pair_logs(
    audit_points([-1.0e308, 1.0e308]),
    audit_points([1, 2]),
  )
  assert_eq(
    inspect_continuity(extremes.pairs, m, None, None).first_break.unwrap().kind,
    "interval_overflow",
  )
}

///|
test "invalid audit policy cannot enable a fail-open comparison" {
  let m = audit_identity()
  let p = AuditPolicy::new(1.0)
  for
    invalid in [
      { ..p, min_shared: 1, },
      { ..p, min_span_s: -1, },
      { ..p, max_error_ms: 0.0 / 0.0, },
      { ..p, min_coverage: 1.01, },
      { ..p, min_coverage: 0.0 / 0.0, },
      { ..p, max_gap_s: Some(0), },
      { ..p, max_rate_ppm: Some(1000000.0), },
      { ..p, anchor_error_ms: -1, },
    ] {
    assert_true(
      fails_clock_error(() => ignore(audit_model(m, [], [], invalid))),
    )
  }
}

///|
test "moving a regular pulse train by one edge yields a witness, not a correction" {
  let a = EdgeTrace::from_pulse_times([0, 1, 2, 3, 4])
  let b = EdgeTrace::from_pulse_times([1, 2, 3, 4, 5])
  let anchors : Array[PulseAnchor] = [
    { reference_pulse: 1, device_pulse: 1, },
    { reference_pulse: 5, device_pulse: 5, },
  ]
  let match_result = match_edges_configured(a, b, anchors, 1.0, {
    ..EdgeMatchingOptions::default(),
    max_rate_ppm: Some(50),
  })
  let candidates = match_result.report.phase_alternatives
  assert_eq(candidates.length(), 2)
  assert_eq(candidates[1].pairs, 4)
  assert_eq(candidates[1].reference_shift, 1)
  assert_eq(candidates[1].first.reference_pulse, 2)
  assert_eq(candidates[1].last.device_pulse, 4)
  assert_eq(match_result.device[0].pulse_id, "edge-1")
  let varied = EdgeTrace::from_pulse_times([0, 1, 2.1, 3.2, 4.5])
  assert_true(
    match_edges(varied, varied, anchors, 1.0).report.phase_alternatives.is_empty(),
  )
  assert_true(
    match_edges_configured(varied, varied, anchors, 1.0, {
      ..EdgeMatchingOptions::default(),
      max_rate_ppm: Some(50),
    }).report.phase_alternatives.is_empty(),
  )
}
