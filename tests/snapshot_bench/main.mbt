// Calibration and validation use the public API. Only the host measurements
// depend on JS, and neither counter is used in the correctness decisions.

///|
extern "js" fn now_ms() -> Double = "() => performance.now()"

///|
extern "js" fn peak_kib() -> Int32 = "() => process.resourceUsage().maxRSS"

///|
// At physical time t, device d reads t + offset(d). Clock d1 sees both
// pulse trains and is the only bridge between d0 and d5 through d7.
fn offset(d : Int32) -> Double {
  match d {
    0 => 0
    1 => 8
    2 => -8
    3 => 1048576
    4 => 1700000000
    5 => 16
    6 => -32
    _ => 64
  }
}

///|
fn marks(groups : Int32) -> Array[@clock.ClockMark] {
  let rows : Array[@clock.ClockMark] = []
  for g in 0..<groups {
    for d in 0..<8 {
      let t = (g * 4).to_double() + offset(d)
      if d < 5 {
        rows.push({ clock: "d\{d}", pulse_id: "a\{g}", time_s: t, })
      }
      if d == 1 || d >= 5 {
        rows.push({ clock: "d\{d}", pulse_id: "b\{g}", time_s: t + 2, })
      }
    }
  }
  rows
}

///|
// Consecutive pairs are tied in reference time, except for one deliberately
// out-of-budget extrapolation in every fifth batch. All inputs are dyadic.
fn instant(batch : Int32, i : Int32, groups : Int32) -> Double {
  if batch % 5 == 4 && i == 31 {
    return (4 * groups + 16).to_double()
  }
  let t = (batch * 7 % (4 * groups - 19) + i / 2).to_double()
  match i / 2 % 4 {
    0 => t
    1 => t + 0.5
    2 => t + 1.0 / 65536
    _ => t + 1.0 / 4294967296
  }
}

///|
fn events(batch : Int32, groups : Int32) -> Array[@clock.ClockEvent] {
  Array::makei(32, k => {
    let i = match batch % 3 {
      0 => (13 * k + 7) % 32
      1 => 31 - k
      _ => k
    }
    let d = i % 8
    {
      id: "e\{100 + i}",
      clock: "d\{d}",
      time_s: instant(batch, i, groups) + offset(d),
    }
  })
}

///|
// Compute the tight radius independently of the graph implementation.
// Direct: two readings plus rate uncertainty from the nearest A pulse.
// Relay: four readings, two seconds on d1 and the nearest B distance.
fn expected_ms(d : Int32, t : Double, groups : Int32) -> Double {
  if d == 0 {
    return 0
  }
  let relay = d >= 5
  let origin = if relay { 2.0 } else { 0.0 }
  let mut distance = (t - origin).abs()
  for g in 1..<groups {
    distance = distance.min((t - (origin + (4 * g).to_double())).abs())
  }
  if relay {
    0.5 + 0.125 * distance
  } else {
    0.125 + 0.125 * distance
  }
}

///|
// Check that the emitted endpoint encloses the exact bound and moving a
// single ULP inward would lose coverage. All nonzero event times are >= 1 s,
// so the endpoint differs by < 0.003 s and subtraction is exact (Sterbenz).
// At t = 0 the only nonzero radius is 0.125 ms (endpoints near 2^-13 s).
// Scale the gaps by 2^53 or 2^65 respectively, using 1000 = 8 * 125 to
// keep the final exact integer comparison well within signed 64-bit range.
fn check_endpoint(t : Double, radius : Double, edge : Double) -> Unit raise {
  if radius == 0 {
    assert_eq(edge, t)
    return
  }
  let scale = if t == 0 { 36893488147419103232.0 } else { 9007199254740992.0 }
  let raw = edge.reinterpret_as_uint64()
  let inward = if edge < t && edge > 0 { raw + 1UL } else { raw - 1UL }
  fn gap(x : Double) -> Int64 {
    let delta = (x - t).abs() * scale
    delta.to_int64() * 125L
  }
  let target = (radius * (scale / 8)).to_int64()
  assert_true(gap(edge) >= target)
  assert_true(gap(inward.reinterpret_as_double()) < target)
}

///|
fn validate(
  batch : Int32,
  groups : Int32,
  report : @clock.JointReport,
) -> Unit raise {
  let outside = batch % 5 == 4
  assert_eq(report.status, if outside { Insufficient } else { Passed })
  assert_eq(
    report.reason,
    if outside {
      "uncertainty_exceeds_budget"
    } else {
      "within_budget"
    },
  )
  assert_eq(report.devices.length(), 8)
  assert_eq(report.events.length(), 32)
  for i, row in report.events.iter2() {
    let d = i % 8
    let t = instant(batch, i, groups)
    let bound = expected_ms(d, t, groups)
    assert_eq(row.id, "e\{100 + i}")
    assert_eq(row.clock, "d\{d}")
    assert_eq(row.device_time_s, t + offset(d))
    assert_eq(row.aligned_time_s, t)
    assert_eq(row.worst_error_ms, bound)
    assert_true(row.earliest_s <= t && t <= row.latest_s)
    check_endpoint(t, bound, row.earliest_s)
    check_endpoint(t, bound, row.latest_s)
    assert_eq(row.status, if bound <= 1 { Passed } else { Insufficient })
  }
}

///|
fn measure(reuse : Bool, count : Int32, groups : Int32) -> Json raise {
  let policy = @clock.SyncPolicy::new(
    "d0",
    max_error_ms=1,
    max_rate_ppm=125,
    anchor_error_ms=0.0625,
  )
  let rows = marks(groups)
  let batches = Array::makei(count, b => events(b, groups))
  let reports = []
  // Include the first fit on both paths. Retain the same results until the
  // counters have been sampled so checks and serialization do not skew them.
  let start = now_ms()
  if reuse {
    let snapshot = policy.fit(rows)
    for batch in batches {
      reports.push(snapshot.align(batch))
    }
  } else {
    for batch in batches {
      reports.push(policy.align(rows, batch))
    }
  }
  let elapsed = now_ms() - start
  let peak = peak_kib()
  for batch, report in reports.iter2() {
    validate(batch, groups, report)
  }
  {
    "generator": @clock.provenance_json(),
    "reuse": Json(reuse),
    "marks": Json(rows.length()),
    "ms": Json(elapsed),
    "maxRSS_KiB": Json(peak),
    "reports": Json(reports),
  }
}

///|
fn main {
  guard @env.args()[:] is [.., strategy, size, mode] &&
    strategy is ("reuse" | "refit") &&
    mode is ("quick" | "full") else {
    abort("Expected {reuse,refit} {1,10,100} {quick,full}")
  }
  let count = match size {
    "1" => 1
    "10" => 10
    "100" => 100
    _ => abort("Expected 1, 10 or 100 batches")
  }
  let groups = if mode == "quick" { 8 } else { 32 }
  println(measure(strategy == "reuse", count, groups).stringify()) catch {
    e => abort("Snapshot benchmark failed: \{e}")
  }
}
