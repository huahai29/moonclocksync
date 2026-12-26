///|
// Keep this harness compatible with 0.13.0 to permit paired measurements.
fn network_bench(n : Int32) -> Int32 raise {
  let marks : Array[@clock.ClockMark] = [
    { clock: "A", pulse_id: "x", time_s: 0, },
    { clock: "D", pulse_id: "x", time_s: 0, },
    { clock: "D", pulse_id: "y", time_s: 4, },
    { clock: "B", pulse_id: "y", time_s: 10, },
  ]
  let qs : Array[@clock.DelayQuery] = Array::makei(n, i => {
    id: i.to_string(),
    from_clock: "A",
    from_s: 0,
    to_clock: "B",
    to_s: 10 + i.to_double() / 128,
    min_ms: 3999,
    max_ms: 5002,
  })
  let result = @clock.bound_delays(marks, qs, 125, anchor_error_ms=0.125)
  assert_eq(result.status, Passed)
  for i, row in result.delays.iter2() {
    let t = i.to_double() / 128
    let mid = 4000.0 + 1000.0 * t
    let spread = 1.0 + 0.125 * t
    assert_eq(row.lower_ms, Some(mid - spread))
    assert_eq(row.upper_ms, Some(mid + spread))
    assert_eq(row.query.id, i.to_string())
  }
  result.delays.length()
}

///|
fn joint_bench(n : Int32) -> Int32 raise {
  let marks : Array[@clock.ClockMark] = []
  for d in 0..<16 {
    for i in 0..<32 {
      marks.push({
        clock: "d\{d}",
        pulse_id: i.to_string(),
        time_s: (i + d).to_double(),
      })
    }
  }
  let events : Array[@clock.ClockEvent] = Array::makei(n, k => {
    let i = n - 1 - k
    let d = i % 16
    {
      id: i.to_string(),
      clock: "d\{d}",
      time_s: i.to_double() / 4096 + d.to_double(),
    }
  })
  let report = @clock.sync_clocks(
    marks,
    events,
    "d0",
    125,
    0.3125,
    anchor_error_ms=0.125,
  )
  assert_eq(report.status, Passed)
  for i, e in report.events.iter2() {
    let distance = (i % 4096).min(4096 - i % 4096).to_double() / 4096
    assert_eq(e.id, i.to_string())
    assert_eq(e.aligned_time_s, i.to_double() / 4096)
    assert_eq(
      e.worst_error_ms,
      if i % 16 == 0 {
        0.0
      } else {
        0.25 + distance * 0.125
      },
    )
  }
  report.events.length()
}

///|
fn conflict_bench(n : Int32) -> Int32 raise {
  let marks : Array[@clock.ClockMark] = []
  for i in 0..<(n / 2) {
    let t = i.to_double()
    marks.push({ clock: "R", pulse_id: i.to_string(), time_s: t, })
    marks.push({
      clock: "D",
      pulse_id: i.to_string(),
      time_s: if i == n / 4 {
        t + 0.25
      } else {
        t
      },
    })
  }
  let result = @clock.sync_clocks(
    marks,
    [{ id: "e", clock: "D", time_s: 0, }],
    "R",
    100,
    1,
  )
  assert_eq(result.reason, "inconsistent_clocks")
  assert_eq(result.repair_candidates, ["D"])
  assert_eq(result.faults.length(), 2)
  assert_eq(result.faults[0].to_pulse, (n / 4).to_string())
  assert_true(result.events.is_empty() && !result.conflict.is_empty())
  result.devices[0].marks + result.devices[1].marks
}
