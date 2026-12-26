///|
fn ce(clock : String, t : Double) -> ClockEvent {
  { id: clock, clock, time_s: t, }
}

///|
test "joint relay, extrapolation on either side and CSV order" {
  let r = sync_clocks_csv(
    "clock,pulse_id,device_time_s\nR,x,100\nD,x,0\nD,y,4\nB,y,10\n",
    "id,clock,device_time_s\nz,B,11\na,R,105\n\"l,t\",D,-1\nm,D,2\n",
    "R",
    125,
    1.125,
    anchor_error_ms=0.125,
  )
  assert_eq(r.status, Passed)
  assert_eq(r.devices[2].diagnosis, "relay")
  assert_eq(r.events[0].aligned_time_s, 99)
  assert_eq(r.events[0].worst_error_ms, 0.375)
  assert_eq(r.events[1].worst_error_ms, 0.5)
  assert_eq(r.events[2].id, "a")
  assert_eq(r.events[2].worst_error_ms, 0)
  assert_eq(r.events[3].worst_error_ms, 1.125)
  assert_true(collect_csv(r.timeline_chunks()).contains("\n\"l,t\",D,-1,99,"))
}

///|
test "reference exact and two noisy endpoint pairs cost 4J" {
  let m = [
    clock_mark("R", "x", 0),
    clock_mark("R", "y", 10),
    clock_mark("D", "x", 1),
    clock_mark("D", "y", 11.5),
  ]
  let r = sync_clocks(m, [ce("D", 3)], "R", 0, 0, anchor_error_ms=125)
  assert_eq(r.status, Passed)
  assert_eq(r.events[0].aligned_time_s, 1.75)
  assert_eq(r.faults.length(), 0)
  let bad = sync_clocks(
    m,
    [ce("D", 3)],
    "R",
    0,
    0,
    anchor_error_ms=adjacent_float(125, false),
  )
  assert_eq(bad.reason, "inconsistent_clocks")
  assert_eq(bad.events.length(), 0)
  assert_eq(bad.devices[1].diagnosis, "rate_conflict")
  assert_eq(bad.repair_candidates, ["D"])
  assert_true(bad.faults[0].excess_ms.unwrap() > 0)
  assert_true(fails_clock_error(() => ignore(bad.timeline_chunks())))
}

///|
test "do not hide timestamp resets, repeats, or disconnected devices" {
  let m = [
    clock_mark("R", "x", 0),
    clock_mark("D", "x", 10),
    clock_mark("D", "y", 9),
    clock_mark("D", "z", 9),
  ]
  let r = sync_clocks(m, [ce("R", 1)], "R", 100, 100)
  assert_eq(r.reason, "clock_discontinuity")
  assert_eq(r.faults[0].reason, "suspected_reset")
  assert_eq(r.faults[1].reason, "stalled_or_quantized")
  let d = sync_clocks([m[0], m[2]], [ce("R", 1)], "R", 100, 100)
  assert_eq(d.reason, "disconnected")
  assert_eq(d.devices[1].diagnosis, "disconnected")
  assert_eq(d.events.length(), 0)
}

///|
test "detect jumps, persistent drift, and opposed local conflicts" {
  for
    sample in [
      (11.0, 21.0, "step_or_bad_mark"),
      (11.0, 22.0, "sustained_rate_conflict"),
      (9.0, 20.0, "inconsistent_intervals"),
    ] {
    let m = [
      clock_mark("R", "x", 0),
      clock_mark("R", "y", 10),
      clock_mark("R", "z", 20),
      clock_mark("D", "x", 0),
      clock_mark("D", "y", sample.0),
      clock_mark("D", "z", sample.1),
    ]
    let r = sync_clocks(m, [ce("R", 1)], "R", 0, 0)
    assert_eq(r.devices[1].diagnosis, sample.2)
    assert_eq(r.faults[0].excess_ms, Some(1000.0))
  }
}

///|
test "a contradiction can require a cycle with no individually bad direct pair" {
  let m = [
    clock_mark("R", "x", 0),
    clock_mark("D", "x", 0),
    clock_mark("D", "y", 1),
    clock_mark("C", "y", 1),
    clock_mark("C", "z", 2),
    clock_mark("R", "z", 3),
  ]
  let r = sync_clocks(m, [ce("D", 1)], "R", 0, 0)
  assert_eq(r.repair_candidates, ["C", "D"])
  assert_true(!r.conflict.is_empty() && r.faults.is_empty())
  let two = m +
    [clock_mark("R", "w", 4), clock_mark("B", "x", 0), clock_mark("B", "w", 5)]
  assert_true(
    sync_clocks(two, [ce("D", 1)], "R", 0, 0).repair_candidates.is_empty(),
  )
}

///|
test "rounded timestamp itself must be certifiable at large epochs" {
  let m = [clock_mark("R", "p", 1.0e18), clock_mark("D", "p", 0)]
  let r = sync_clocks(m, [ce("D", 1)], "R", 0, 999)
  assert_eq(r.reason, "uncertainty_exceeds_budget")
  assert_eq(r.events[0].worst_error_ms, 1000)
  assert_eq(r.events[0].latest_s, 1.0e18 + 128)
  assert_true(fails_clock_error(() => ignore(r.timeline_chunks())))
  let tiny = sync_clocks(
    [clock_mark("R", "x", 0), clock_mark("D", "x", 0)],
    [ce("D", 5.0e-324)],
    "R",
    0,
    0,
  )
  assert_eq(tiny.events[0].aligned_time_s, 5.0e-324)
}

///|
test "reject malformed joint inputs and session mixing" {
  let a = clock_mark("A", "x", 1)
  let e = ce("A", 1)
  assert_true(fails_clock_error(() => ignore(sync_clocks([], [e], "A", 0, 0))))
  assert_true(
    fails_clock_error(() => ignore(sync_clocks([a, a], [e], "A", 0, 0))),
  )
  assert_true(
    fails_clock_error(() => ignore(sync_clocks([a], [e, e], "A", 0, 0))),
  )
  assert_true(
    fails_clock_error(() => ignore(sync_clocks([a], [e], "A", 1000000, 0))),
  )
  assert_true(fails_clock_error(() => ignore(sync_clocks([a], [e], "B", 0, 0))))
  assert_true(
    fails_clock_error(() => ignore(sync_clocks([a], [ce("D", 1)], "A", 0, 0))),
  )
  assert_true(
    fails_clock_error(() => {
      ignore(
        sync_clocks_csv(
          "clock,pulse_id,device_time_s\nA,p,0", "clock,device_time_s,id,session_id\nA,0,e,1",
          "A", 0, 1,
        ),
      )
    }),
  )
}

///|
test "reference resets invalidate cross-segment rates but keep local evidence" {
  let marks = [
    clock_mark("D", "p", 10),
    clock_mark("R", "p", 10),
    clock_mark("D", "q", 11),
    clock_mark("D", "r", 13),
    clock_mark("R", "q", 0),
    clock_mark("R", "r", 2),
    clock_mark("C", "q", 1),
    clock_mark("C", "r", 3),
    clock_mark("U", "none", 1),
  ]
  let r = sync_clocks(marks, [ce("D", 1)], "R", 0, 1)
  assert_eq(r.reason, "clock_discontinuity")
  assert_eq(r.faults.length(), 1)
  assert_eq(r.faults[0].clock, "R")
  assert_eq(r.devices[0].diagnosis, "direct")
  assert_eq(r.devices[0].correction_ppm, None)
  assert_eq(r.devices[2].correction_ppm, Some(0.0))
  assert_eq(r.devices[3].diagnosis, "disconnected")
  marks[3] = clock_mark("D", "r", 14)
  let conflict = sync_clocks(marks, [ce("D", 1)], "R", 0, 1)
  assert_eq(conflict.faults.length(), 2)
  // Only one interval remains after the reset, so there is no evidence
  // to distinguish a single step from a persistent rate error.
  assert_eq(conflict.devices[0].diagnosis, "rate_conflict")
  assert_eq(conflict.faults[0].from_pulse, "q")
  assert_eq(conflict.faults[0].to_pulse, "r")
}

///|
test "disconnected components are not relays during a contradiction" {
  let marks = [
    clock_mark("R", "p", 0),
    clock_mark("R", "q", 1),
    clock_mark("D", "p", 0),
    clock_mark("D", "q", 2),
    clock_mark("D", "r", 3),
    clock_mark("C", "z", 0),
    clock_mark("B", "z", 0),
    clock_mark("A", "r", 0),
  ]
  let r = sync_clocks(marks, [ce("D", 1)], "R", 0, 1)
  assert_eq(r.reason, "inconsistent_clocks")
  assert_eq(r.devices[2].diagnosis, "disconnected")
  assert_eq(r.devices[3].diagnosis, "disconnected")
  assert_eq(r.devices[4].diagnosis, "relay")
  assert_true(r.events.is_empty())
}

///|
test "a fault too large for milliseconds keeps the conflict and omits its excess" {
  let marks = [
    clock_mark("R", "p", 1),
    clock_mark("R", "q", 2),
    clock_mark("D", "p", 1),
    clock_mark("D", "q", 1.0e308),
  ]
  let r = sync_clocks(marks, [ce("D", 1)], "R", 0, 1)
  assert_eq(r.reason, "inconsistent_clocks")
  assert_eq(r.faults[0].reason, "device_ahead")
  assert_eq(r.faults[0].excess_ms, None)
  assert_true(!r.conflict.is_empty())
  assert_true(!Json(r).stringify().contains("excess_ms"))
}

///|
test "negative witnesses preserve a one-subnormal discrepancy across extreme epochs" {
  let tiny = 5.0e-324
  let rows = [
    clock_mark("R", "a", tiny),
    clock_mark("R", "b", 1.0e308),
    clock_mark("D", "a", 0),
    clock_mark("D", "b", 1.0e308),
  ]
  let u = ClockUnits::new(clock_precision(tiny), 0, 0, 0)
  let r = sync_clocks(rows, [ce("R", tiny)], "R", 0, 0)
  assert_eq(r.reason, "inconsistent_clocks")
  assert_eq(r.repair_candidates, ["D"])
  let path = r.conflict
  assert_true(path.length() >= 2 && path.length() <= 7)
  let mut cost = 0N
  for i in 1..<path.length() {
    let a = path[i - 1]
    let b = path[i]
    if a.time_s is Some(x) && b.time_s is Some(y) {
      assert_eq(a.clock, b.clock)
      cost += u.micros(y) - u.micros(x)
    } else {
      let (p, m) = if a.pulse_id is Some(_) { (a, b) } else { (b, a) }
      assert_true(
        rows
        .iter()
        .any(row => {
          p.pulse_id == Some(row.pulse_id) &&
          m.clock == Some(row.clock) &&
          m.time_s == Some(row.time_s)
        }),
      )
    }
  }
  assert_eq(path[0].clock, path[path.length() - 1].clock)
  assert_eq(path[0].time_s, path[path.length() - 1].time_s)
  assert_eq(path[0].pulse_id, path[path.length() - 1].pulse_id)
  assert_eq(cost, -u.micros(tiny))
}

///|
test "overlapping and disjoint conflicts agree with exhaustive graph reconstruction" {
  let shared = [
    clock_mark("R", "x", 0),
    clock_mark("L", "x", 0),
    clock_mark("L", "y", 1),
    clock_mark("C", "x", 0),
    clock_mark("C", "y", 2),
    clock_mark("C", "p", 3),
    clock_mark("C", "q", 5),
    clock_mark("C", "private", 6),
    clock_mark("H", "p", 0),
    clock_mark("H", "q", 1),
  ]
  let disjoint = shared + [clock_mark("F", "p", 0), clock_mark("F", "q", 3)]
  let u = ClockUnits::new(52, 0, 0, 0)
  for (rows, expected) in [(shared, ["C"]), (disjoint, [])] {
    let report = sync_clocks(rows, [ce("R", 0)], "R", 0, 0)
    assert_eq(report.repair_candidates, expected)
    let rebuilt = []
    for name in ["C", "F", "H", "L"] {
      let rest = rows.filter(m => m.clock != name)
      if reference_graph(rest, "R", u).potentials() is Feasible(_) {
        rebuilt.push(name)
      }
    }
    assert_eq(report.repair_candidates, rebuilt)
  }
}

///|
test "predecessor scans distinguish merged paths from cycles and handle the pass bound" {
  assert_eq(cycle_start([1, -1, 1, 2]), None)
  assert_eq(cycle_start([1, -1, 3, 4, 5, 4]), Some(4))
  // Two vertices force the final-pass extraction before a periodic scan.
  let u = ClockUnits::new(0, 0, 0, 0)
  let graph = ClockGraph::build([clock_mark("R", "x", 0)], [], u)
  graph.link(0, 1, 1N, 0N)
  guard graph.potentials() is Inconsistent(path) else {
    fail("missing negative cycle")
  }
  assert_eq(path.length(), 3)
  assert_eq(path[0], path[2])
  assert_true(path[0] != path[1])
}
