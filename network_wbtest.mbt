///|
fn clock_mark(clock : String, id : String, t : Double) -> ClockMark {
  { clock, pulse_id: id, time_s: t, }
}

///|
fn latency_query() -> DelayQuery {
  {
    id: "link",
    from_clock: "A",
    from_s: 0,
    to_clock: "B",
    to_s: 0,
    min_ms: 0,
    max_ms: 0,
  }
}

///|
test "a relay constrains delays with no common endpoint marker" {
  let marks = [
    clock_mark("A", "x", 1.0e18),
    clock_mark("C", "x", 9),
    clock_mark("C", "y", 10),
    clock_mark("B", "y", -1.0e18),
  ]
  let q = {
    ..latency_query(),
    from_s: 1.0e18,
    to_s: -1.0e18,
    min_ms: 999.375,
    max_ms: 1000.625,
  }
  let report = bound_delays(marks, [q], 125, anchor_error_ms=0.125)
  let d = report.delays[0]
  assert_eq(d.status, Passed)
  assert_eq(d.lower_ms, Some(999.375))
  assert_eq(d.upper_ms, Some(1000.625))
  assert_eq(d.upper_path.length(), 6)
  assert_eq(d.lower_path, d.upper_path.rev())
  let tight = { ..q, min_ms: adjacent_float(q.min_ms, true), }
  assert_eq(
    bound_delays(marks, [tight], 125, anchor_error_ms=0.125).status,
    Insufficient,
  )
  let negative = {
    ..q,
    from_clock: "B",
    from_s: q.to_s,
    to_clock: "A",
    to_s: q.from_s,
  }
  let early = bound_delays(marks, [negative], 125, anchor_error_ms=0.125).delays[0]
  assert_eq(early.reason, "below_minimum")
  assert_eq(early.upper_ms, Some(-999.375))
  assert_eq(early.lower_ms, Some(-1000.625))
  let bad = { ..q, id: "late", min_ms: 0, max_ms: 999.25, }
  let mix = bound_delays(marks, [bad, q], 125, anchor_error_ms=0.125)
  assert_eq(mix.status, Exceeded)
  assert_eq(mix.delays[0].reason, "above_maximum")
  assert_true(Json(mix).stringify().contains("lower_path"))
}

///|
test "inconsistent evidence never grants an answer even for a self query" {
  let marks = [
    clock_mark("A", "x", 0),
    clock_mark("B", "x", 0),
    clock_mark("B", "y", 1),
    clock_mark("C", "y", 5),
    clock_mark("C", "z", 6),
    clock_mark("A", "z", 3),
  ]
  let r = bound_delays(marks, [{ ..latency_query(), to_clock: "A", }], 0)
  assert_eq(r.reason, "inconsistent_clocks")
  assert_eq(r.status, Insufficient)
  assert_true(r.delays.is_empty())
  let cycle = r.conflict_cycle
  assert_eq(cycle.length(), 10)
  assert_eq(cycle[0], cycle[cycle.length() - 1])
  // Sum the reported witness in independent, whole seconds.
  let mut cost = 0.0
  for i in 1..<cycle.length() {
    let a = r.nodes[cycle[i - 1]]
    let b = r.nodes[cycle[i]]
    if a.time_s is Some(x) && b.time_s is Some(y) {
      assert_eq(a.clock, b.clock)
      cost += y - x
    }
  }
  assert_eq(cost, -1.0)
}

///|
test "no path is different from simultaneous; shared jitter cancels on one clock" {
  let marks = [clock_mark("A", "a", -0.0), clock_mark("B", "b", 1)]
  let q = latency_query()
  let same = { ..q, id: "same", to_clock: "A", }
  let r = bound_delays(marks, [q, same], 10, anchor_error_ms=100)
  assert_eq(r.status, Insufficient)
  assert_eq(r.delays[0].reason, "disconnected")
  assert_eq(r.delays[0].upper_ms, None)
  assert_eq(r.delays[1].lower_ms, Some(0.0))
  assert_eq(r.delays[1].upper_path.length(), 1)
  let exact = bound_delays(
      marks,
      [{ ..same, to_s: 1, }],
      1,
      anchor_error_ms=100,
    ).delays[0]
  // 999.999 and 1000.001 are not binary64 grid points.
  assert_true(exact.lower_ms.unwrap() <= 999.999)
  assert_true(exact.upper_ms.unwrap() >= 1000.001)
}

///|
test "all evidence tightens both ends and decisions precede rounding" {
  let rows = [
    clock_mark("A", "a", 0),
    clock_mark("B", "a", 0),
    clock_mark("B", "b", 2),
    clock_mark("A", "b", 2),
  ]
  let q = {
    ..latency_query(),
    from_s: 1,
    to_s: 1,
    min_ms: -0.002,
    max_ms: 0.002,
  }
  let r = bound_delays(rows, [q], 1)
  assert_eq(r.status, Passed)
  assert_eq(r.delays[0].upper_ms, Some(0.002))
  let t = { ..q, max_ms: adjacent_float(0.002, false), }
  assert_eq(bound_delays(rows, [t], 1).status, Insufficient)
  // Nonuniform cost gives a shorter path after an earlier queue entry.
  let units = ClockUnits::new(0, 0, 0, 0)
  let isolated = ["A", "B", "C", "D"].map(c => clock_mark(c, c, 0))
  let g = ClockGraph::build(isolated, [latency_query()], units)
  g.link(0, 2, 0N, 50N)
  g.link(0, 4, 0N, 1N)
  g.link(4, 2, 0N, 2N)
  let h = Array::make(g.nodes.length(), 0N)
  assert_eq(g.shortest(0, 6, h), None)
  assert_eq(g.shortest(0, 2, h).unwrap().0, 3N)
}

///|
test "network CSV projection accepts quotes and enforces observation / query budgets" {
  let header = "pulse_id,clock,other,device_time_s\n"
  let data = header + "p,A,ignored,0\np,B,ignored,1"
  let h = "id,from_clock,from_s,to_clock,to_s,min_ms,max_ms\n"
  let q = h + "\"q,1\",A,0,B,1,0,0"
  let report = bound_delays_csv(data, q, 0)
  assert_eq(report.delays[0].query.id, "q,1")
  assert_eq(report.status, Passed)
  for
    (m, d) in [
      (data, h),
      (header, q),
      ("session_id,clock\n0,A", q),
      ("x\n0", q),
      (data, h + "q,A,1e-999,B,0,0,1"),
      (data, h + "q,A,0,B,1,1,0"),
      (data, h + "q,A,0,C,1,0,1"),
      (data + "\np,A,z,0", q),
      (data, q + "\n\"q,1\",A,0,B,0,0,1"),
    ] {
    assert_true(fails_clock_error(() => ignore(bound_delays_csv(m, d, 0))))
  }
  let ms = StringBuilder()
  ms.write_string(data)
  for i in 0..<511 {
    ms.write_string("\na\{i},A,,\{i}")
  }
  assert_true(
    fails_clock_error(() => ignore(bound_delays_csv(ms.to_string(), q, 0))),
  )
  let qs = StringBuilder()
  qs.write_string(h)
  for i in 0..<129 {
    qs.write_string("q\{i},A,0,B,0,0,1\n")
  }
  assert_true(
    fails_clock_error(() => ignore(bound_delays_csv(data, qs.to_string(), 0))),
  )
  assert_true(
    fails_clock_error(() => ignore(bound_delays_csv(data, q, 1000000))),
  )
  assert_true(
    fails_clock_error(() => {
      ignore(bound_delays_csv(data, q, 1, anchor_error_ms=-1))
    }),
  )
}
