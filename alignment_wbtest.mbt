///|
test "align_logs preserves existing model, audit and sorted output for each fit mode" {
  let seconds = Array::makei(96, i => i.to_double())
  let r = audit_points(seconds.map(t => t + 12.0))
  let d = audit_points(seconds)
  d.push(Event::new(2.5, label="quoted,\nframe"))
  d.push(Event::new(10.0, label="second"))
  r.push(Event::new(22.0, label="reference row"))
  let cr = audit_points([12.5, 16.5, 22.5], prefix="V")
  let cd = audit_points([0.5, 4.5, 10.5], prefix="V")
  // This row must neither be assessed nor included in the timeline.
  cd.push(Event::new(90000, label="check_only"))
  let policy = {
    ..AuditPolicy::new(1, independent=true),
    max_rate_ppm: Some(50.0),
  }
  let options = { ..CalibrationOptions::default(), window_count: Some(4), }
  for mode in [Linear, Piecewise, Auto] {
    let fitted = calibrate_configured(r, d, mode, options)
    let csv = timeline_csv(r, d, fitted.model)
    let expected = fitted.audit(cr, cd, policy, training=(r, d))
    assert_eq(expected.status, Passed)
    let plain = align_logs(r, d, mode~, options~)
    assert_eq(Json(plain.calibration), Json(fitted))
    assert_true(plain.audit is None)
    assert_eq(collect_csv(plain.timeline.unwrap()), csv)
    let checked = align_logs(r, d, mode~, options~, policy~, evidence=(cr, cd))
    assert_eq(Json(checked.calibration), Json(fitted))
    assert_eq(checked.audit.unwrap().events.total, 2)
    assert_eq(Json(checked.audit.unwrap()), Json(expected))
    assert_eq(collect_csv(checked.timeline.unwrap()), csv)
    assert_false(csv.contains("check_only"))
  }
}

///|
test "align_logs keeps strict failure diagnostics without yielding even a header" {
  let rows = audit_points([0, 10, 20])
  let events = rows + [Event::new(5.0, label="inside")]
  let checks = audit_points([1, 9, 19], prefix="V")
  let evidence = (checks, checks)
  let policy = {
    ..AuditPolicy::new(0.2, independent=true),
    max_rate_ppm: Some(50.0),
  }
  let at_limit = align_logs(rows, events, policy~, evidence~)
  assert_eq(at_limit.audit.unwrap().status, Passed)
  assert_true(at_limit.timeline is Some(_))
  let missing = align_logs(rows, events, policy~)
  assert_true(missing.timeline is None)
  assert_eq(missing.audit.unwrap().status, Insufficient)
  assert_true(missing.audit.unwrap().reasons.contains("too_few_shared"))
  let reused = audit_points([0, 10, 20], prefix="V")
  let unconfirmed = { ..policy, independent: false, }
  let no_rate = { ..policy, max_rate_ppm: None, }
  let tighter = { ..policy, max_error_ms: 0.199, }
  for
    (gate, validation, reason) in [
      (unconfirmed, evidence, "independence_unconfirmed"),
      (policy, (reused, reused), "evidence_reused"),
      (no_rate, evidence, "rate_bound_missing"),
      (tighter, evidence, "unverified_events"),
    ] {
    let result = align_logs(rows, events, policy=gate, evidence=validation)
    assert_true(result.timeline is None)
    let audit = result.audit.unwrap()
    assert_eq(audit.status, Insufficient)
    assert_true(audit.reasons.contains(reason))
    assert_eq(audit.events.first_issue.unwrap().label, "inside")
  }
  let shifted = audit_points([1.01, 9.01, 19.01], prefix="V")
  let failed = align_logs(rows, events, policy~, evidence=(shifted, checks))
  assert_eq(failed.audit.unwrap().status, Exceeded)
  assert_true(failed.audit.unwrap().reasons.contains("pulse_limit_exceeded"))
  assert_true(failed.timeline is None)
}

///|
test "align_logs freezes the successful stream before the caller can change arrays" {
  let rows = audit_points([0, 10, 20])
  let events = rows + [Event::new(5.0, label="valid")]
  let checks = audit_points([1, 9, 19], prefix="C")
  let policy = {
    ..AuditPolicy::new(1.0, independent=true),
    max_rate_ppm: Some(50.0),
  }
  let result = align_logs(rows, events, policy~, evidence=(checks, checks))
  let csv = timeline_csv(rows, events, result.calibration.model)
  let audit = result.audit.unwrap()
  assert_eq(audit.status, Passed)
  rows.clear()
  events[3] = Event::new(1000000, label="unchecked")
  checks.clear()
  assert_eq(audit.support.shared, 3)
  assert_eq(audit.events.worst.unwrap().label, "valid")
  let chunks = result.timeline.unwrap()
  assert_eq(collect_csv(chunks), csv)
  assert_true(chunks.next() is None)
}

///|
test "align_logs rejects misconfiguration and never drops a training warning" {
  let r = audit_points(Array::makei(20, i => i.to_double()))
  let d = r.copy()
  d[5] = Event::new(5.005, pulse_id="P5")
  let evidence = audit_points([0.5, 1.5, 2.5], prefix="check")
  let policy = AuditPolicy::new(10, independent=true)
  let result = align_logs(r, d, policy~, evidence=(evidence, evidence))
  assert_eq(result.calibration.rejected_ids, ["P5"])
  let audit = result.audit.unwrap()
  assert_eq(audit.status, Insufficient)
  assert_true(audit.training_checked)
  assert_true(audit.reasons.contains("reported_training_discontinuity"))
  assert_eq(audit.reported_training_breaks, Some(2))
  assert_true(result.timeline is None)
  assert_true(
    fails_clock_error(() => {
      ignore(align_logs(r, r, evidence=(evidence, evidence)))
    }),
  )
  assert_true(
    fails_clock_error(() => {
      ignore(align_logs(r, r, policy=AuditPolicy::new(-1)))
    }),
  )
  assert_true(
    fails_clock_error(() => {
      ignore(
        align_logs(r, r, options={
          ..CalibrationOptions::default(),
          min_window_pulses: 0,
        }),
      )
    }),
  )
  assert_true(fails_clock_error(() => ignore(align_logs(r, []))))
}
