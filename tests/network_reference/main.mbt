///|
#derive(ToJson)
priv struct Stats {
  mut conflicts : Int32
  mut passed : Int32
  mut exceeded : Int32
  mut overlaps : Int32
  mut disconnected : Int32
  mut paths : Int32
}

///|
// Replay the public witness against the original observations. Check every
// pulse incidence, adjacency on the local time axis, and the signed sum.
fn witness(
  t : Trial,
  nodes : Array[@clock.NetworkNode],
  path : Array[Int32],
) -> Int32 raise {
  assert_true(path.length() > 0 && path.length() <= nodes.length() + 1)
  let mut total = 0
  for i in 1..<path.length() {
    let a = nodes[path[i - 1]]
    let b = nodes[path[i]]
    if a.clock is Some(name) && b.clock == Some(name) {
      let x = a.time_s.unwrap()
      let y = b.time_s.unwrap()
      assert_true(x != y)
      for other in nodes {
        if other.clock == Some(name) {
          let z = other.time_s.unwrap()
          assert_true(z <= x.min(y) || z >= x.max(y))
        }
      }
      total += cost(x, y, t.ppm)
    } else {
      let (p, r) = if a.pulse_id is Some(_) { (a, b) } else { (b, a) }
      assert_true(
        t.marks
        .iter()
        .any(m => {
          p.pulse_id == Some(m.pulse_id) &&
          r.clock == Some(m.clock) &&
          r.time_s == Some(m.time_s)
        }),
      )
      total += t.jitter
    }
  }
  total
}

///|
fn query_path(
  t : Trial,
  nodes : Array[@clock.NetworkNode],
  path : Array[Int32],
  a : String,
  x : Double,
  b : String,
  y : Double,
  expected : Int32,
) -> Unit raise {
  assert_eq(witness(t, nodes, path), expected)
  let start = nodes[path[0]]
  let end = nodes[path[path.length() - 1]]
  assert_eq(start.clock, Some(a))
  assert_eq(start.time_s, Some(x))
  assert_eq(end.clock, Some(b))
  assert_eq(end.time_s, Some(y))
}

///|
fn compare(t : Trial, s : Stats) -> Unit raise {
  let r = @clock.bound_delays(
    t.marks[:],
    t.queries[:],
    t.ppm.to_double(),
    anchor_error_ms=t.jitter.to_double() / 1000.0,
  )
  guard closure(t) is Some(d) else {
    assert_eq(r.status, Insufficient)
    assert_eq(r.reason, "inconsistent_clocks")
    assert_true(r.delays.is_empty())
    let p = r.conflict_cycle
    assert_true(witness(t, r.nodes, p) < 0)
    assert_eq(p[0], p[p.length() - 1])
    s.conflicts += 1
    return
  }
  assert_true(r.conflict_cycle.is_empty())
  assert_eq(r.delays.length(), t.queries.length())
  let mut failed = false
  let mut unclear = false
  for i, q in t.queries.iter2() {
    let a = t.marks.length() + 2 * i
    let b = a + 1
    let got = r.delays[i]
    assert_eq(got.query.id, q.id)
    if d[a][b] == UNREACHABLE {
      s.disconnected += 1
      unclear = true
      assert_eq(got.status, Insufficient)
      assert_eq(got.reason, "disconnected")
      assert_true(
        got.lower_ms is None &&
        got.upper_ms is None &&
        got.lower_path.is_empty() &&
        got.upper_path.is_empty(),
      )
      continue
    }
    let lo = -d[b][a]
    let hi = d[a][b]
    assert_eq(got.lower_ms, Some(outward(lo, false)))
    assert_eq(got.upper_ms, Some(outward(hi, true)))
    query_path(
      t,
      r.nodes,
      got.upper_path,
      q.from_clock,
      q.from_s,
      q.to_clock,
      q.to_s,
      hi,
    )
    query_path(
      t,
      r.nodes,
      got.lower_path,
      q.to_clock,
      q.to_s,
      q.from_clock,
      q.from_s,
      -lo,
    )
    s.paths += 2
    let min = (q.min_ms * 1000).to_int()
    let max = (q.max_ms * 1000).to_int()
    if lo > max || hi < min {
      failed = true
      s.exceeded += 1
      assert_eq(got.status, Exceeded)
      assert_eq(
        got.reason,
        if lo > max {
          "above_maximum"
        } else {
          "below_minimum"
        },
      )
    } else if lo < min || hi > max {
      unclear = true
      s.overlaps += 1
      assert_eq(got.status, Insufficient)
      assert_eq(got.reason, "overlaps_limit")
    } else {
      s.passed += 1
      assert_eq(got.status, Passed)
      assert_eq(got.reason, "within_limits")
    }
  }
  assert_eq(
    r.reason,
    if failed {
      "outside_limits"
    } else if unclear {
      "unresolved_delays"
    } else {
      "within_limits"
    },
  )
  assert_eq(
    r.status,
    if failed {
      Exceeded
    } else if unclear {
      Insufficient
    } else {
      Passed
    },
  )
}

///|
fn main {
  let stats : Stats = {
    conflicts: 0,
    passed: 0,
    exceeded: 0,
    overlaps: 0,
    disconnected: 0,
    paths: 0,
  }
  let count = 2048
  for seed in 0..<count {
    compare(trial(seed), stats) catch {
      e => abort("network seed \{seed}: \{e}")
    }
  }
  let result : Json = {
    "cases": Json(count),
    "queries": Json((count - stats.conflicts) * 8),
    "checks": Json(stats),
    "discrepancies": 0,
  }
  println(result.stringify(indent=2))
}
