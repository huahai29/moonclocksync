///|
// Independent small-system oracle. Use integer eighths of a second.
// Eliminate the unobserved pulse instant by pairing its readings directly.
// Put every event into the dense system, including extrapolated events.
fn check_case(
  mask : Int32,
  shift : Int32,
  drift : Bool,
  jitter : Int32,
) -> (String, Int32) raise {
  let names = ["A", "B", "C"]
  let rows : Array[(Int32, Int32, String)] = [
    (0, 0, "a"),
    (1, -8, "b"),
    (2, 8, "c"),
  ]
  let offsets = [0, -8, 8]
  for k in 0..<6 {
    if (mask & (1 << k)) == 0 {
      continue
    }
    let a = k % 3
    let b = (k + 1) % 3
    let t = 32 * (k + 1)
    rows.push((a, t + offsets[a], k.to_string()))
    rows.push(
      (b, t + offsets[b] + (if k < 3 { shift } else { 0 }), k.to_string()),
    )
  }
  let marks : Array[@clock.ClockMark] = rows.map(row => {
    clock: names[row.0],
    pulse_id: row.2,
    time_s: row.1.to_double() / 8,
  })
  let events : Array[@clock.ClockEvent] = []
  for device in 0..<3 {
    for t in [-16, 0, 52, 98, 224] {
      let id = rows.length().to_string()
      rows.push((device, t, id + "event"))
      events.push({ clock: names[device], id, time_s: t.to_double() / 8, })
    }
  }
  let n = rows.length()
  let inf = 1000000
  let d = Array::makei(n, _ => Array::make(n, inf))
  for i, (a, x, p) in rows.iter2() {
    for j, (b, y, q) in rows.iter2() {
      if a == b {
        d[i][j] = y - x + (if drift && a != 0 { (y - x).abs() / 2 } else { 0 })
      } else if p == q {
        d[i][j] = 2 * jitter
      }
    }
  }
  let mut conflict = false
  for k in 0..<n {
    for i in 0..<n {
      if d[i][k] == inf {
        continue
      }
      for j in 0..<n {
        if d[k][j] != inf {
          d[i][j] = d[i][j].min(d[i][k] + d[k][j])
        }
      }
      if d[i][i] < 0 {
        conflict = true
        break
      }
    }
    if conflict {
      break
    }
  }
  let snapshot = @clock.SyncPolicy::new(
    "A",
    max_rate_ppm=if drift { 500000.0 } else { 0.0 },
    max_error_ms=5000,
    anchor_error_ms=jitter.to_double() * 125,
  ).fit(marks)
  let result = @clock.sync_clocks(
    marks,
    events,
    "A",
    if drift {
      500000.0
    } else {
      0.0
    },
    5000,
    anchor_error_ms=jitter.to_double() * 125,
  )
  assert_eq(Json(snapshot.align(events)), Json(result))
  if conflict || d[0][1] == inf || d[0][2] == inf {
    assert_eq(result.status, Insufficient)
    let refused = snapshot.explain(events[0])
    assert_eq(refused.report.status, Insufficient)
    assert_eq(refused.report.reason, result.reason)
    assert_true(refused.lower_path.is_empty() && refused.upper_path.is_empty())
    assert_eq(
      result.reason,
      if conflict {
        "inconsistent_clocks"
      } else {
        "disconnected"
      },
    )
    assert_eq(result.events.length(), 0)
    return (result.reason, 0)
  }
  assert_eq(result.events.length(), events.length())
  let mut passed = true
  let by_id = Map([])
  for i, e in result.events.iter2() {
    if i > 0 {
      let prev = result.events[i - 1]
      assert_true((prev.aligned_time_s, prev.id) < (e.aligned_time_s, e.id))
    }
    by_id.set(e.id, e)
  }
  for i in marks.length()..<n {
    let e = by_id[i.to_string()]
    let lo = -d[i][0].to_double() / 8
    let hi = d[0][i].to_double() / 8
    let query = events[i - marks.length()]
    let proof = snapshot.explain(query)
    assert_eq(Json(proof.report.events[0]), Json(e))
    // Each displayed path independently reconstructs the dense optimum.
    // A mark-to-pulse edge costs one jitter allowance on that device.
    for (path, upper) in [(proof.lower_path, false), (proof.upper_path, true)] {
      let start = path[0]
      let end = path[path.length() - 1]
      let (event, reference) = if upper { (end, start) } else { (start, end) }
      assert_eq(event.clock, Some(query.clock))
      assert_eq(event.time_s, Some(query.time_s))
      assert_eq(reference.clock, Some("A"))
      let mut weight = 0
      for j in 1..<path.length() {
        let a = path[j - 1]
        let b = path[j]
        if a.time_s is Some(x) && b.time_s is Some(y) {
          assert_eq(a.clock, b.clock)
          // Internal time edges join neighboring readings, never skip a mark.
          if j > 1 && j < path.length() - 1 {
            assert_false(
              marks
              .iter()
              .any(m => {
                Some(m.clock) == a.clock &&
                m.time_s > x.min(y) &&
                m.time_s < x.max(y)
              }),
            )
          }
          let diff = ((y - x) * 8).to_int()
          weight += diff +
            (if drift && a.clock != Some("A") { diff.abs() / 2 } else { 0 })
        } else {
          let (pulse, mark) = if a.pulse_id is Some(_) {
            (a, b)
          } else {
            (b, a)
          }
          assert_true(
            marks
            .iter()
            .any(m => {
              Some(m.clock) == mark.clock &&
              Some(m.time_s) == mark.time_s &&
              Some(m.pulse_id) == pulse.pulse_id
            }),
          )
          weight += jitter
        }
      }
      let bound = reference.time_s.unwrap() +
        (if upper { weight } else { -weight }).to_double() / 8
      assert_eq(bound, if upper { hi } else { lo })
    }
    assert_eq(e.earliest_s, lo)
    assert_eq(e.latest_s, hi)
    assert_eq(e.aligned_time_s, (lo + hi) / 2)
    assert_eq(e.worst_error_ms, (hi - lo) * 500)
    let ok = hi - lo <= 10
    assert_eq(e.status == Passed, ok)
    passed = passed && ok
  }
  assert_eq(result.status == Passed, passed)
  (result.reason, events.length())
}

///|
fn run_checks() -> Json raise {
  let totals : Map[String, Int32] = Map([])
  let mut events = 0
  for mask in 0..<64 {
    for shift in [-12, -4, 0, 4, 12] {
      for drift in [false, true] {
        for noise in [0, 1] {
          let (reason, count) = check_case(mask, shift, drift, noise)
          totals.set(reason, totals.get(reason).unwrap_or(0) + 1)
          events += count
        }
      }
    }
  }
  { "cases": 1280, "events": Json(events), "outcomes": Json(totals) }
}

///|
fn main {
  println(run_checks().stringify()) catch {
    e => abort("Joint reference failed: \{e}")
  }
}
