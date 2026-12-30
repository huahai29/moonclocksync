///|
test "device gap alone can exceed the limit" {
  let p = { ..AuditPolicy::new(100, independent=true), max_gap_s: Some(1), }
  let a = audit_points([0, 0.99, 1.98])
  let b = audit_points([0, 1.01, 2.02])
  for (r, d) in [(a, b), (b, a)] {
    let report = audit_model(audit_identity(), r, d, p)
    assert_eq(report.status, Insufficient)
    assert_eq(report.reasons, ["long_gap"])
  }
}

///|
test "either clock may have inadequate time span" {
  let p = { ..AuditPolicy::new(100, independent=true), min_span_s: 2, }
  let a = audit_points([0, 0.99, 1.98])
  let b = audit_points([0, 1.01, 2.02])
  for (r, d) in [(a, b), (b, a)] {
    let report = audit_model(audit_identity(), r, d, p)
    assert_eq(report.status, Insufficient)
    assert_eq(report.reasons, ["short_span"])
  }
}

///|
test "unpaired training rows on either side still veto reused evidence" {
  let p = AuditPolicy::new(1, independent=true)
  let evidence = audit_points([1, 3, 5])
  let clean = audit_points([0, 2, 4], prefix="T")
  assert_eq(
    audit_model(
      audit_identity(),
      evidence,
      evidence,
      p,
      training=(clean, clean),
    ).status,
    Passed,
  )
  for extra in [Event::new(6, pulse_id="P2"), Event::new(5, pulse_id="alias")] {
    let changed = clean + [extra]
    for pair in [(changed, clean), (clean, changed)] {
      let report = audit_model(
        audit_identity(),
        evidence,
        evidence,
        p,
        training=pair,
      )
      assert_eq(report.status, Insufficient)
      assert_true(report.reasons.contains("evidence_reused"))
    }
  }
}
