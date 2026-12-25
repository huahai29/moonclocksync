///|
test "per-session calibration uses the label even when timestamps coincide and rows interleave" {
  let r = read_session_log(
    (
      #|session_id,pulse_id,device_time_s,event
      #|A,p0,0,
      #|B,p0,118,
      #|A,p1,1,
      #|B,p1,119,
      #|A,p2,2,
      #|B,p2,120,
      #|B,,119.25,sample
    ),
  )
  let points = audit_points([0, 1, 2], prefix="p")
  let d = SessionLog::new(
    [("B", measure(1.25)), ("A", measure(1.25))] +
    points.map(x => ("A", x)) +
    points.map(x => ("B", x)),
  )
  assert_eq(r.ids(), ["A", "B"])
  let copy = r.events("B")
  copy.clear()
  assert_eq(r.events("B").length(), 4)
  assert_true(fails_clock_error(() => ignore(r.events("C"))))
  let aligned = align_sessions(r, d, mode=Auto)
  assert_true(aligned.report.status is None)
  let csv = aligned.timeline_csv.unwrap()
  assert_true(csv.contains("1.25,device,1.25,,sample,A\n"))
  assert_true(csv.contains("119.25,device,1.25,,sample,B\n"))
  let rows = parse_csv(csv, "timeline")
  assert_eq(rows.length(), 16)
  let a = audit_points([0.5, 1.5, 2.5], prefix="C")
  let b = audit_points([118.5, 119.5, 120.5], prefix="C")
  let cr = SessionLog::new(a.map(x => ("A", x)) + b.map(x => ("B", x)))
  let cd = SessionLog::new(a.map(x => ("A", x)) + a.map(x => ("B", x)))
  let good = align_sessions(r, d, policy=gap_policy(), evidence=(cr, cd))
  assert_eq(good.report.status, Some(Passed))
  assert_eq(good.timeline_csv, Some(csv))
  let incomplete = align_sessions(r, d, policy=gap_policy())
  assert_eq(incomplete.report.status, Some(Insufficient))
  assert_true(incomplete.timeline_csv is None)
  let shifted = align_sessions(r, d, policy=gap_policy(), evidence=(cd, cd))
  assert_eq(shifted.report.status, Some(Exceeded))
  assert_true(shifted.timeline_csv is None)
  let only_a = SessionLog::new(a.map(x => ("A", x)))
  let missing = align_sessions(
    r,
    d,
    policy=gap_policy(),
    evidence=(only_a, only_a),
  )
  assert_eq(missing.report.status, Some(Insufficient))
  assert_true(missing.timeline_csv is None)
  let unknown = SessionLog::new(a.map(x => ("wrong", x)))
  assert_true(
    fails_clock_error(() => {
      ignore(align_sessions(r, d, policy=gap_policy(), evidence=(unknown, cd)))
    }),
  )
  assert_true(
    fails_clock_error(() => ignore(align_sessions(r, d, evidence=(cr, cd)))),
  )
  assert_true(fails_clock_error(() => ignore(align_sessions(r, only_a))))
  let short = SessionLog::new([("A", a[0])])
  assert_true(fails_clock_error(() => ignore(align_sessions(only_a, short))))
  assert_true(
    fails_clock_error(() => {
      ignore(
        align_sessions(r, d, options={
          ..CalibrationOptions::default(),
          min_window_pulses: 0,
        }),
      )
    }),
  )
}

///|
test "no silent mixing of explicit sessions, blank keys, or duplicate IDs" {
  for
    csv in [
      "session_id,pulse_id,device_time_s\n ,x,1", "session_id,pulse_id,device_time_s\nA,x,1\n A ,x,2",
      "pulse_id,device_time_s\nx,1",
    ] {
    assert_true(fails_clock_error(() => ignore(read_session_log(csv))))
  }
  let one = "session_id,pulse_id,device_time_s\nA,x,1"
  assert_true(fails_clock_error(() => ignore(read_log(one))))
  assert_true(fails_clock_error(() => ignore(read_edge_log(one))))
  let both = read_session_log("session_id,pulse_id,device_time_s\nA,x,1\nB,x,1")
  let combined = []
  for side in ["B", "A"] {
    add_timeline(
      combined,
      both.events(side),
      both.events(side),
      audit_identity(),
      side,
    )
  }
  let rows = parse_csv(collect_csv(encode_timeline(combined, true)), "timeline")
  assert_eq(rows[1].fields[1], "reference")
  assert_eq(rows[1].fields[5], "A")
  assert_eq(rows[4].fields[5], "B")
}

///|
test "tied event times retain the input order within a session" {
  let rows = [Event::new(1, label="first"), Event::new(1, label="next")]
  let timeline = parse_csv(timeline_csv([], rows, audit_identity()), "timeline")
  assert_eq(timeline[1].fields[4], "first")
  assert_eq(timeline[2].fields[4], "next")
  let a = audit_points([0, 1, 2])
  let observations = audit_events(audit_identity(), a, a, rows, {
    ..gap_policy(),
    independent: false,
  })
  assert_eq(observations.events[0].reason, "unqualified_evidence")
  assert_true(observations.events[0].bounds is None)
}

///|
test "strict alignment respects the fit's original discontinuity diagnostic" {
  let reference = audit_points(Array::makei(20, i => i.to_double()))
  let device = reference.copy()
  device[5] = { ..device[5], time_s: 5.005, }
  let evidence = audit_points([0.5, 1.5, 2.5], prefix="C")
  let r = SessionLog::new(reference.map(x => ("A", x)))
  let d = SessionLog::new(device.map(x => ("A", x)))
  let e = SessionLog::new(evidence.map(x => ("A", x)))
  let policy = AuditPolicy::new(10, independent=true)
  let aligned = align_sessions(r, d, policy~, evidence=(e, e))
  assert_eq(aligned.report.sessions[0].calibration.continuity.breaks, 2)
  assert_eq(aligned.report.status, Some(Insufficient))
  assert_true(aligned.timeline_csv is None)
  let saved = audit_sessions(
    read_session_sources(Json(aligned.report)),
    e,
    e,
    policy,
    training=(r, d),
  )
  assert_eq(saved.status, aligned.report.status.unwrap())
}

///|
test "anchor CSV cannot combine distinct named sessions" {
  let csv = "session_id,reference_pulse,device_pulse\nA,1,1\nB,2,2"
  assert_true(fails_clock_error(() => ignore(read_pulse_anchors(csv))))
}
