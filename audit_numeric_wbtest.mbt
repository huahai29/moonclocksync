///|
test "strict pulse comparison agrees with exact event bound at the same device time" {
  let model = audit_identity()
  let r = audit_points([1024, 1025, 1026])
  let d = audit_points([
    1024.0010000000007, 1025.0010000000007, 1026.0010000000007,
  ])
  let policy = { ..gap_policy(), max_rate_ppm: Some(0), }
  let gate = audit_events(model, r, d, [measure(d[0].time_s)], policy)
  assert_eq(gate.events[0].status, Exceeded)
  assert_eq(gate.report.check.unwrap().exceeded_pulses, Some(3))
  assert_eq(audit_model(model, r, d, policy).status, Exceeded)
  assert_eq(audit_model(model, d, r, policy).status, Exceeded)
  // Preserve the documented compatibility window only outside strict mode.
  assert_eq(check_model(model, r, d, max_error_ms=1).passed, Some(true))
  let exact = audit_points([1024.125, 1025.125, 1026.125])
  let closed = { ..policy, max_error_ms: 125.0, }
  assert_eq(audit_model(model, r, exact, closed).status, Passed)
  assert_eq(
    audit_model(model, r, exact, {
      ..closed,
      max_error_ms: adjacent_float(125.0, false),
    }).status,
    Exceeded,
  )
}

///|
test "a half second clock jump survives cancellation over a very long interval" {
  let r = audit_points([-1.0e16, 0.5, 1.5])
  let d = audit_points([-1.0e16, 0, 1])
  let proof = audit_points(
    [-1.0e16 - 104, -1.0e16 - 102, -1.0e16 - 100],
    prefix="E",
  )
  let model = audit_identity()
  let policy = AuditPolicy::new(1, independent=true)
  let result = audit_model(model, proof, proof, policy, training=(r, d))
  assert_eq(result.status, Insufficient)
  assert_eq(result.training_continuity.unwrap().breaks, 1)
  assert_eq(
    result.training_continuity.unwrap().first_break.unwrap().kind,
    "interval_jump",
  )
  assert_eq(
    audit_model(
      model,
      proof,
      proof,
      { ..policy, max_error_ms: 250, },
      training=(r, d),
    ).status,
    Passed,
  )
}

///|
test "strict checks compare before converting seconds to milliseconds" {
  // 1/1000 rounds slightly upward in binary64, but multiplying by 1000 rounds back to 1.
  let model = audit_identity()
  let r = audit_points([0, 1, 2])
  let d = audit_points([0.001, 1, 2])
  let p = AuditPolicy::new(1, independent=true)
  assert_eq(audit_model(model, r, d, p).status, Exceeded)
  let below = audit_points([adjacent_float(0.001, false), 1, 2])
  assert_eq(audit_model(model, r, below, p).status, Passed)
}

///|
test "CSV and parsed JSON reject a nonzero mantissa lost to underflow" {
  for x in ["1e-900", "-1E-500", "0.01e-500"] {
    assert_true(
      fails_clock_error(() => ignore(read_log("device_time_s,pulse_id\n\{x},P"))),
    )
    assert_true(
      fails_clock_error(() => ignore(read_edge_log("device_time_s\n\{x}"))),
    )
    let v = @json.parse(x[:], preserve_number_repr=true)
    assert_true(fails_clock_error(() => ignore(numeric_json(v, "rate"))))
  }
  for x in ["0.00e-500", "-0E+200", "0"] {
    assert_eq(read_timestamp(x, "input"), 0.0)
    assert_eq(
      numeric_json(@json.parse(x[:], preserve_number_repr=true), "value"),
      0.0,
    )
  }
  assert_true(read_timestamp("5e-324", "input") > 0.0)
}

///|
test "replayed warnings survive wrapping, even without fresh training data" {
  let m = Json(audit_identity())
  let alerts : Json = {
    "reported_training_breaks": 2,
    "reasons": ["reported_training_discontinuity"],
  }
  let saved = read_audit_source({ "model": m, "audit": alerts })
  assert_eq(saved.reported_breaks, Some(2))
  let a = audit_points([0, 1, 2])
  assert_eq(saved.audit(a, a, [], gap_policy()).report.status, Insufficient)
  let nested = read_audit_source({
    "calibration": { "model": m, "audit": alerts },
    "audit": { "training_continuity": { "breaks": 1 } },
  })
  assert_eq(nested.reported_breaks, Some(2))
  let warn = read_audit_source({
    "model": m,
    "audit": { "reasons": ["training_discontinuity"] },
  })
  assert_true(warn.needs_training)
  let broken : Json = {
    "model": m,
    "audit": { "reported_training_breaks": -1 },
  }
  assert_true(fails_clock_error(() => ignore(read_audit_source(broken))))
}

///|
test "strict audits reject overflowing predictions and retain nested warnings" {
  let m = audit_identity()
  let huge = audit_points([1.0e308])
  assert_true(
    fails_clock_error(() => {
      ignore(audit_model({ ..m, rate: 2.0, }, huge, huge, gap_policy()))
    }),
  )
  // Bad validation evidence alone must not permanently disqualify training.
  let old : Json = {
    "model": Json(m),
    "audit": { "reasons": ["pulse_limit_exceeded", "too_few_shared"] },
  }
  assert_false(read_audit_source(old).needs_training)
  let report : Json = {
    "model": Json(m),
    "audit": { "reasons": ["evidence_reused"] },
  }
  assert_true(read_audit_source({ "calibration": report }).needs_training)
  let recorded : Json = {
    "model": Json(m),
    "audit": {
      "reasons": ["training_discontinuity"],
      "training_continuity": { "breaks": 3 },
    },
  }
  let source = read_audit_source(recorded)
  assert_false(source.needs_training)
  let a = audit_points([0, 1, 2])
  let replay = source.audit(a, a, [], gap_policy())
  let saved = read_audit_source({
    "model": Json(m),
    "audit": Json(replay.report),
  })
  assert_eq(saved.reported_breaks, Some(3))
  assert_eq(saved.audit(a, a, [], gap_policy()).report.status, Insufficient)
}

///|
test "JSON counts must be integral before rounding to binary64" {
  assert_false(integral_mantissa("1e-2147483649"))
  for
    x in [
      "3.000000000000000001", "29999999999999999999e-19", "3.0000000000000001e0",
    ] {
    let v = @json.parse(x[:], preserve_number_repr=true)
    assert_true(fails_clock_error(() => ignore(json_count(v, "count"))))
  }
  for x in ["3.0", "3", "30e-1", "0.0030e+3", "300.000E-2"] {
    assert_eq(
      json_count(@json.parse(x[:], preserve_number_repr=true), "count"),
      3,
    )
  }
}
