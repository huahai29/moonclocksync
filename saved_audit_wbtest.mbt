///|
test "read saved clock diagnostics and explain one-based ordinary events" {
  let m = audit_identity()
  let a = audit_points([0, 1, 2])
  let only_markers = read_audit_source(Json(m)).audit(a, a, a, gap_policy())
  assert_true(fails_clock_error(() => ignore(only_markers.explain(1))))
  let rows = [measure(1.5), a[0], measure(0.25)]
  let result = read_audit_source(Json(m)).audit(a, a, rows, gap_policy())
  assert_eq(result.explain(1).device_time_s, 1.5)
  assert_eq(result.explain(2).device_time_s, 0.25)
  assert_true(fails_clock_error(() => ignore(result.explain(0))))
  assert_true(fails_clock_error(() => ignore(result.explain(3))))
  let source = read_audit_source({
    "calibration": { "model": Json(m), "continuity": { "breaks": 1 } },
  })
  let blocked = source.audit(a, a, rows, gap_policy())
  assert_eq(blocked.report.status, Insufficient)
  assert_eq(blocked.report.reported_training_breaks, Some(1))
  assert_true(
    blocked.report.reasons.contains("reported_training_discontinuity"),
  )
  assert_true(blocked.explain(1).bounds is None)
  let source = read_audit_source(Json(calibrate(a, a)))
  assert_eq(source.reported_breaks, Some(0))
  for
    bad in (
      [
        { "model": Json(m), "calibration": false },
        { "model": Json(m), "continuity": {} },
        { "model": Json(m), "continuity": { "breaks": -1 } },
        { "model": Json(m), "continuity": null },
      ] : Array[Json]) {
    assert_true(fails_clock_error(() => ignore(read_audit_source(bad))))
  }
}

///|
test "saved session audits cannot silently drop a model, label or event file" {
  let a = audit_points([0, 1, 2])
  let m = Json(calibrate(a, a))
  let record : Json = { "session_id": "s", "calibration": m }
  for
    invalid in (
      [
        {},
        { "sessions": [] },
        { "sessions": [{}] },
        { "sessions": [record, record] },
      ] : Array[Json]) {
    assert_true(fails_clock_error(() => ignore(read_session_sources(invalid))))
  }
  let sources = read_session_sources({ "sessions": [record] })
  let rows = SessionLog::new(a.map(e => ("s", e)))
  let wrong = SessionLog::new(a.map(e => ("s2", e)))
  let missing = SessionLog::new([])
  let p = gap_policy()
  let event_file = SessionLog::new([("s", measure(0.125))])
  let ok = audit_sessions(sources, rows, rows, p, events=event_file)
  assert_eq(ok.status, Passed)
  assert_eq(ok.sessions[0].events.worst.unwrap().session_id, Some("s"))
  assert_eq(audit_sessions(sources, missing, rows, p).status, Insufficient)
  let late = SessionLog::new(audit_points([1, 2, 3]).map(e => ("s", e)))
  assert_eq(audit_sessions(sources, rows, late, p).status, Exceeded)
  assert_true(
    fails_clock_error(() => ignore(audit_sessions(Map([]), rows, rows, p))),
  )
  assert_true(
    fails_clock_error(() => ignore(audit_sessions(sources, wrong, rows, p))),
  )
  assert_true(
    fails_clock_error(() => {
      ignore(audit_sessions(sources, rows, rows, p, events=wrong))
    }),
  )
  assert_true(
    fails_clock_error(() => {
      ignore(audit_sessions(sources, rows, rows, p, events=rows))
    }),
  )
}

///|
test "model comparisons preserve all counts, repeated labels and bounded change details" {
  let base = audit_identity()
  let old = AuditSource::new(base)
  let moved = AuditSource::new({ ..base, reference_origin_s: 0.00390625, })
  let a = audit_points([0, 1, 2])
  let rows = Array::makei(110, i => measure(i.to_double() / 128.0))
  let p = gap_policy()
  let d = diff_models(old, moved, a, a, rows, p, max_changes=3)
  assert_eq(d.events_compared, 110)
  assert_eq(d.decisions_changed, 110)
  assert_eq(d.newly_exceeded, 110)
  assert_eq(d.moved, 110)
  assert_eq(d.max_abs_shift_ms, 3.90625)
  assert_eq(d.changes.length(), 3)
  assert_true(d.truncated)
  assert_eq(d.changes[2].number, 3)
  assert_eq(d.largest_shift.unwrap().number, 1)
  assert_eq(diff_models(moved, old, a, a, rows, p).newly_passed, 110)
  let edge = AuditSource::new({ ..base, reference_origin_s: 0.0009765625, })
  let unclear = diff_models(old, edge, a, a, [measure(1.5)], p)
  assert_eq(unclear.newly_insufficient, 1)
  assert_eq(unclear.current.status, Insufficient)
  let stable = diff_models(old, old, a, a, rows, p)
  assert_eq(stable.moved, 0)
  assert_true(!stable.truncated && stable.largest_shift is None)
  assert_true(
    fails_clock_error(() => ignore(diff_models(old, old, a, a, a, p))),
  )
  assert_true(
    fails_clock_error(() => {
      ignore(diff_models(old, old, a, a, rows, p, max_changes=-1))
    }),
  )
  let huge = AuditSource::new({ ..base, rate: 2.0, })
  assert_true(
    fails_clock_error(() => {
      ignore(diff_models(old, huge, [], [], [measure(1.0e307)], p))
    }),
  )
}

///|
test "audit reports retain tighter raw training breaks in all saved shapes" {
  let markers = audit_points([0, 1, 2])
  let normal = Json(calibrate(markers, markers))
  let check : Json = { "training_continuity": { "breaks": 2 } }
  let wrapped : Json = { "calibration": normal, "audit": check }
  let direct : Json = { "model": Json(audit_identity()), "audit": check }
  let sessions = read_session_sources({
    "sessions": [{ "session_id": "s", "calibration": normal, "audit": check }],
  })
  for
    source in [
      read_audit_source(wrapped),
      read_audit_source(direct),
      sessions["s"],
    ] {
    assert_eq(source.reported_breaks, Some(2))
    let result = source.audit(markers, markers, [measure(1.5)], gap_policy())
    assert_eq(result.report.status, Insufficient)
    assert_true(
      result.report.reasons.contains("reported_training_discontinuity"),
    )
  }
  for
    bad in (
      [
        false,
        { "calibration": normal, "audit": false },
        { "calibration": normal, "audit": { "training_continuity": {} } },
      ] : Array[Json]) {
    assert_true(fails_clock_error(() => ignore(read_audit_source(bad))))
  }
}

///|
test "training audits reject missing sessions and incomplete paired logs" {
  let a = audit_points([0, 1, 2])
  let checks = SessionLog::new(a.map(row => ("s", row)))
  let sources = Map([("s", AuditSource::new(audit_identity()))])
  let short = SessionLog::new(
    audit_points([0.5, 1.5], prefix="T").map(row => ("s", row)),
  )
  let empty = SessionLog::new([])
  let p = gap_policy()
  let result = audit_sessions(
    sources,
    checks,
    checks,
    p,
    training=(short, short),
  )
  assert_eq(result.status, Insufficient)
  assert_true(result.sessions[0].training_checked)
  assert_true(result.sessions[0].reasons.contains("training_incomplete"))
  for pair in [(short, empty), (empty, short)] {
    assert_true(
      fails_clock_error(() => {
        ignore(audit_sessions(sources, checks, checks, p, training=pair))
      }),
    )
  }
}

///|
test "anchor uncertainty requires a physical rate bound" {
  let a = audit_points([1, 2, 3])
  let policy = {
    ..AuditPolicy::new(1.0, independent=true),
    anchor_error_ms: 0.05,
  }
  assert_true(
    fails_clock_error(() => ignore(audit_model(audit_identity(), a, a, policy))),
  )
}

///|
test "reloading a conflicting joint timeline cannot silently drop its known contradiction" {
  let train = audit_points([0, 1, 2])
  let fit = calibrate(train, train)
  let r = audit_points([0.5, 1.0001, 1.5], prefix="C")
  let d = audit_points([0.5, 0.9999, 1.5], prefix="C")
  let p = AuditPolicy::new(1.0, independent=true)
  let original = fit.audit(r, d, p, training=(train, train))
  assert_eq(original.status, Insufficient)
  assert_eq(original.training_continuity.unwrap().breaks, 0)
  let saved = read_audit_source({
    "calibration": Json(fit),
    "audit": Json(original),
  })
  let replay = saved.audit(r, d, [], p)
  assert_eq(replay.report.status, Insufficient)
  assert_true(replay.report.reasons.contains("training_recheck_required"))
  assert_eq(
    saved.audit(r, d, [], p, training=(train, train)).report.status,
    Insufficient,
  )
  assert_eq(
    saved.audit(r, r, [], p, training=(train, train)).report.status,
    Passed,
  )
  let overlap = fit.audit(train, train, p, training=(train, train))
  let leaked = read_audit_source({
    "calibration": Json(fit),
    "audit": Json(overlap),
  })
  assert_eq(leaked.audit(train, train, [], p).report.status, Insufficient)
  for invalid in ([{ "reasons": "ok" }, { "reasons": [false] }] : Array[Json]) {
    assert_true(
      fails_clock_error(() => {
        ignore(
          read_audit_source({ "calibration": Json(fit), "audit": invalid }),
        )
      }),
    )
  }
}

///|
test "saved sources reject competing models including session and nested wrappers" {
  let m = Json(audit_identity())
  let calibration : Json = { "model": m }
  let session : Json = { "session_id": "A", "calibration": calibration }
  for
    mixed in (
      [
        { "model": m, "sessions": [session] },
        { "calibration": calibration, "sessions": [session] },
        {
          "device_origin_s": 0,
          "reference_origin_s": 0,
          "rate": 1,
          "sessions": [session],
        },
      ] : Array[Json]) {
    assert_true(fails_clock_error(() => ignore(read_clock_model(mixed))))
    assert_true(fails_clock_error(() => ignore(read_session_sources(mixed))))
  }
  for
    nested in (
      [
        { "calibration": { "model": m, "sessions": [session] } },
        { "calibration": { "model": m, "calibration": calibration } },
        { "model": m, "sessions": null },
      ] : Array[Json]) {
    assert_true(fails_clock_error(() => ignore(read_audit_source(nested))))
  }
}

///|
test "saved warnings at report level survive wrapping and re-evaluation" {
  let m = Json(audit_identity())
  let rows = audit_points([1, 2, 3])
  let p = gap_policy()
  for
    report in (
      [
        { "model": m, "reported_training_breaks": 2 },
        {
          "model": m,
          "training_continuity": { "breaks": 2 },
          "audit": { "reported_training_breaks": 1 },
        },
        {
          "calibration": { "model": m, "reported_training_breaks": 2 },
          "continuity": { "breaks": 1 },
        },
      ] : Array[Json]) {
    let source = read_audit_source(report)
    assert_eq(source.reported_breaks, Some(2))
    assert_eq(source.audit(rows, rows, [], p).report.status, Insufficient)
  }
  let saved = read_audit_source({ "model": m, "reasons": ["evidence_reused"] })
  assert_true(saved.needs_training)
  assert_eq(saved.audit(rows, rows, [], p).report.status, Insufficient)
  assert_eq(
    saved.audit(
      rows,
      rows,
      [],
      p,
      training=(
        audit_points([4, 5, 6], prefix="T"),
        audit_points([4, 5, 6], prefix="T"),
      ),
    ).report.status,
    Passed,
  )
}

///|
test "rank pulse errors and shifts by unrounded differences on millisecond ties" {
  let model = audit_identity()
  let r = audit_points([-1.0e-18, 0, 1])
  let d = audit_points([-1, 1, 1.1])
  let p = AuditPolicy::new(1000, independent=true)
  let plain = check_model(model, r, d)
  let strict = audit_model(model, r, d, p).check.unwrap()
  for check in [plain, strict] {
    assert_eq(check.worst_pulse.pulse_id, r[1].pulse_id)
    assert_eq(check.worst_pulse.signed_error_ms, 1000.0)
  }
  let a = AuditSource::new(model)
  let b = AuditSource::new({ ..model, reference_origin_s: 1, rate: 0.5, })
  let events = [measure(1.0e-18), measure(0), measure(0)]
  let diff = diff_models(a, b, r, r, events, p)
  assert_eq(diff.largest_shift.unwrap().number, 2)
  let reverse = diff_models(b, a, r, r, events, p)
  assert_eq(reverse.largest_shift.unwrap().number, 2)
}

///|
test "do not assign orphaned history or one session's evidence to a different session" {
  let model = Json(audit_identity())
  let cal : Json = { "model": model }
  let a : Json = { "session_id": "a", "calibration": cal }
  let b : Json = { "session_id": "b" }
  for
    bad in (
      [
        { "sessions": [a], "audit": { "reported_training_breaks": 1 } },
        { "sessions": [a], "reasons": ["evidence_reused"] },
        { "sessions": [{ "session_id": "a", "calibration": cal, "audit": b }] },
        {
          "sessions": [
            { "session_id": "a", "calibration": { "model": model, "audit": b } },
          ],
        },
        {
          "sessions": [
            {
              "session_id": "a",
              "calibration": { "model": model, "session_id": "b" },
            },
          ],
        },
        {
          "sessions": [
            {
              "session_id": "a",
              "calibration": cal,
              "audit": { "session_id": 1 },
            },
          ],
        },
      ] : Array[Json]) {
    assert_true(fails_clock_error(() => ignore(read_session_sources(bad))))
  }
  let valid = read_session_sources({
    "sessions": [
      {
        "session_id": " a ",
        "calibration": cal,
        "audit": { "session_id": "a" },
      },
    ],
  })
  assert_true(valid.contains("a"))
}

///|
test "historical break counts use nonnegative Int32 independently of bin size limits" {
  let model : Json = {
    "device_origin_s": 0,
    "reference_origin_s": 0,
    "rate": 1,
  }
  for count in [100001, 2147483647] {
    let raw = read_audit_source({
      "model": model,
      "continuity": { "breaks": Json(count) },
    })
    let previous = read_audit_source({
      "model": model,
      "reported_training_breaks": Json(count),
    })
    assert_eq(raw.reported_breaks, Some(count))
    assert_eq(previous.reported_breaks, raw.reported_breaks)
  }
  for count in [-1.0, 0.5, 2147483648.0] {
    assert_true(
      fails_clock_error(() => {
        ignore(
          read_audit_source({
            "model": model,
            "reported_training_breaks": Json(count),
          }),
        )
      }),
    )
  }
}
