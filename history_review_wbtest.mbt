///|
fn would_release(history : Json, use_training : Bool) -> Bool raise ClockError {
  let parsed = read_audit_source(history) catch {
    InvalidInput(_, _) => return false
    other => raise other
  }
  let ev = audit_points([1, 3, 5])
  let rows = [Event::new(3, label="sample")]
  let policy = {
    ..AuditPolicy::new(1, independent=true),
    max_rate_ppm: Some(0),
  }
  let train = audit_points([0, 2, 4], prefix="T")
  let result = parsed.audit(
    ev,
    ev,
    rows,
    policy,
    training?=if use_training { Some((train, train)) } else { None },
  )
  result.report.status == Passed
}

///|
test "ordinary saved source and positive break count controls" {
  let m = Json(audit_identity())
  assert_true(would_release({ "model": m }, false))
  assert_false(
    would_release({ "model": m, "continuity": { "breaks": 1 } }, true),
  )
}

///|
test "zero breaks cannot coexist with an explicit first break" {
  let history : Json = {
    "model": Json(audit_identity()),
    "continuity": {
      "breaks": 0,
      "first_break": {
        "before_id": "T0",
        "after_id": "T1",
        "kind": "interval_jump",
        "before_device_s": 0,
        "after_device_s": 2,
        "before_reference_s": 0,
        "after_reference_s": 4,
      },
    },
  }
  assert_false(would_release(history, false))
}

///|
test "session ownership cannot conflict across model and audit" {
  let history : Json = {
    "model": Json(audit_identity()),
    "session_id": "A",
    "audit": { "session_id": "B" },
  }
  assert_false(would_release(history, false))
}

///|
test "unresolved discontinuity should not vanish after unrelated clean training" {
  let history : Json = {
    "model": Json(audit_identity()),
    "audit": {
      "status": "insufficient",
      "reasons": ["reported_training_discontinuity"],
    },
  }
  assert_false(would_release(history, false))
  assert_false(would_release(history, true))
}

///|
test "a single named model requires a matching owner at every level" {
  let m = Json(audit_identity())
  let report : Json = { "model": m, "audit": { "session_id": "s" } }
  assert_true(fails_clock_error(() => ignore(read_audit_source(report))))
  assert_true(fails_clock_error(() => ignore(read_session_source(report, "t"))))
  assert_eq(read_session_source(report, "s").model.rate, 1.0)
  for
    bad in (
      [
        { "model": m, "rate": 1 },
        { "model": m, "audit": { "reasons": ["unknown"] } },
      ] : Array[Json]) {
    assert_true(fails_clock_error(() => ignore(read_audit_source(bad))))
  }
}

///|
test "rank by exact upper error before outward rounding" {
  let points = audit_points([-4, -2, 0])
  let policy = {
    ..AuditPolicy::new(1, independent=true),
    max_rate_ppm: Some(1),
    anchor_error_ms: 0.5,
  }
  let a = read_audit_source(Json(audit_identity())).audit(
    points,
    points,
    [measure(1), measure(1.0000000000000002)],
    policy,
  )
  assert_eq(
    a.events[0].bounds.unwrap().worst_error_ms,
    a.events[1].bounds.unwrap().worst_error_ms,
  )
  assert_eq(a.report.events.worst.unwrap().number, 2)
}

///|
test "unbound or missing identities fail closed" {
  assert_true(
    fails_clock_error(() => {
      ignore(read_session_source(Json(audit_identity()), "s"))
    }),
  )
  assert_true(fails_clock_error(() => validate_support([], 1)))
  assert_true(fails_clock_error(() => validate_support([0, 1], 1)))
  let label = try {
    ignore(read_clock_marks_at("bad", source="fixture.csv"))
    ""
  } catch {
    InvalidInput(where_, _) => where_
    _ => ""
  }
  assert_true(label.has_prefix("fixture.csv"))
}

///|
test "proximity warnings and spreadsheet copies do not change the raw log" {
  let rows = audit_points([1, 2, 3])
  assert_true(
    near_training_pulse(rows, audit_points([2.01]), resolution_s=0.02),
  )
  assert_true(
    near_training_pulse(rows, audit_points([0.99]), resolution_s=0.02),
  )
  assert_false(
    near_training_pulse(
      rows,
      [measure(1), Event::new(5, pulse_id="x")],
      resolution_s=0.01,
    ),
  )
  assert_true(
    fails_clock_error(() => {
      ignore(near_training_pulse(rows, rows, resolution_s=-1))
    }),
  )
  let e = Event::new(0, pulse_id="=sum", label="\t@a")
  assert_eq(e.for_spreadsheet().pulse_id, "'=sum")
  assert_eq(e.for_spreadsheet().label, "'\t@a")
  assert_eq(e.label, "\t@a")
  assert_eq(rows[0].for_spreadsheet(), rows[0])
}

///|
test "generated edge names are local but identical samples remain ineligible" {
  let side = EdgeTrace::from_pulse_times([0, 2, 4])
  let m = match_edges(
    side,
    side,
    [
      { reference_pulse: 1, device_pulse: 1, },
      { reference_pulse: 3, device_pulse: 3, },
    ],
    1,
  )
  let policy = AuditPolicy::new(1, independent=true)
  let different = m.reference.map(e => {
    Event::new(e.time_s + 1, pulse_id=e.pulse_id)
  })
  let clean = m.align(policy~, evidence=(different, different))
  assert_eq(clean.audit.unwrap().status, Passed)
  let same = m.align(policy~, evidence=(m.reference, m.device))
  assert_true(same.audit.unwrap().reasons.contains("evidence_reused"))
  assert_true(same.timeline is None)
}
