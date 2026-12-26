///|
test "the active constraints are chosen before output rounding" {
  // At this origin a whole ULP spans 128 s. The two supporting observations
  // differ even though both directed display endpoints lose sub-ULP detail.
  let policy = SyncPolicy::new("A", max_rate_ppm=25000, max_error_ms=500)
  let origin = 1.0e18
  let snapshot = policy.fit([
    { clock: "A", pulse_id: "p", time_s: origin, },
    { clock: "B", pulse_id: "p", time_s: 0, },
    { clock: "A", pulse_id: "q", time_s: origin + 1024, },
    { clock: "B", pulse_id: "q", time_s: 1000, },
  ])
  let event : ClockEvent = { id: "e", clock: "B", time_s: 500, }
  let trace = snapshot.explain(event)
  let row = trace.report.events[0]
  assert_eq(row.aligned_time_s, origin + 512)
  assert_eq(row.worst_error_ms, 500)
  assert_eq(row.status, Passed)
  assert_eq(trace.lower_path[1].time_s, Some(1000.0))
  assert_eq(trace.lower_path[2].pulse_id, Some("q"))
  assert_eq(trace.upper_path[1].pulse_id, Some("p"))
  assert_eq(trace.upper_path[2].time_s, Some(0.0))
  let saved = Json(trace).stringify()
  trace.lower_path.clear()
  trace.upper_path.clear()
  trace.report.devices.clear()
  assert_eq(Json(snapshot.explain(event)).stringify(), saved)
  let exact = snapshot.explain({ ..event, time_s: 1000, })
  assert_eq(exact.lower_path[0].time_s, Some(1000.0))
  assert_eq(exact.lower_path[1].pulse_id, Some("q"))
  let reference = snapshot.explain({ ..event, clock: "A", })
  assert_eq(reference.lower_path.length(), 1)
  assert_eq(reference.upper_path.length(), 1)
  assert_eq(reference.report.events[0].worst_error_ms, 0)
}

///|
test "traces through a relay agree with alignment, even for extrapolation and tiny clocks" {
  let policy = SyncPolicy::new(
    "A",
    max_rate_ppm=50,
    max_error_ms=0.6,
    anchor_error_ms=0.05,
  )
  let snapshot = policy.fit_csv(
    "clock,pulse_id,device_time_s\nA,p,100\nB,p,0\nB,q,2\nC,q,50\n",
  )
  for t in [-1.0, 5.0e-324, 50.0, 55.0, 90.0] {
    let event : ClockEvent = { id: "e", clock: "C", time_s: t, }
    let proof = snapshot.explain(event)
    assert_eq(Json(proof.report), Json(snapshot.align([event])))
    assert_eq(proof.lower_path[0].time_s, Some(t))
    assert_eq(proof.upper_path[0].clock, Some("A"))
    assert_eq(proof.lower_path[proof.lower_path.length() - 1].clock, Some("A"))
    assert_eq(proof.upper_path[proof.upper_path.length() - 1].time_s, Some(t))
    assert_eq(proof.lower_path.length(), if t == 50 { 6 } else { 7 })
  }
}

///|
test "a failed calibration has diagnostics but cannot certify even its reference" {
  let policy = SyncPolicy::new("A", max_rate_ppm=0, max_error_ms=1)
  for
    (marks, reason) in [
      ("A,p,0\nB,q,0", "disconnected"),
      ("A,p,0\nA,q,0", "clock_discontinuity"),
      ("A,p,0\nB,p,0\nA,q,1\nB,q,2", "inconsistent_clocks"),
    ] {
    let snapshot = policy.fit_csv("clock,pulse_id,device_time_s\n" + marks)
    let proof = snapshot.explain({ id: "e", clock: "A", time_s: 1, })
    assert_eq(proof.report.reason, reason)
    assert_true(proof.report.events.is_empty())
    assert_true(proof.lower_path.is_empty() && proof.upper_path.is_empty())
    assert_true(
      try {
        ignore(snapshot.explain({ id: "bad", clock: "unknown", time_s: 1, }))
        false
      } catch {
        InvalidInput(_, _) => true
        _ => false
      },
    )
  }
}
