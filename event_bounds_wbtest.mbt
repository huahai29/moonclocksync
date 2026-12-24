///|
fn adjacent_float(x : Double, up : Bool) -> Double {
  if x == 0.0 {
    let least = 1UL.reinterpret_as_double()
    return if up { least } else { -least }
  }
  let raw = x.reinterpret_as_uint64()
  (if (x > 0.0) == up { raw + 1UL } else { raw - 1UL }).reinterpret_as_double()
}

///|
fn gap_policy() -> AuditPolicy {
  { ..AuditPolicy::new(1.0, independent=true), max_rate_ppm: Some(50.0), }
}

///|
fn measure(t : Double) -> Event {
  { pulse_id: "", time_s: t, label: "sample", }
}

///|
test "event audit distinguishes closed boundary, gap interior and both extrapolation directions" {
  let anchors = audit_points([0, 1, 2, 100, 101, 102])
  let events = [
    measure(51),
    measure(22),
    measure(3),
    measure(100),
    measure(-21),
    measure(105),
  ]
  let result = audit_events(
    audit_identity(),
    anchors,
    anchors,
    events,
    gap_policy(),
    session_id="S",
  )
  assert_eq(result.report.status, Insufficient)
  assert_eq(result.report.events.total, 6)
  assert_eq(result.report.events.passed, 4)
  assert_eq(result.report.events.insufficient, 2)
  assert_eq(result.report.events.worst.unwrap().number, 1)
  assert_eq(result.report.events.first_issue.unwrap().session_id, Some("S"))
  let checks = result.events
  assert_eq(checks[0].gap_s, Some(98))
  assert_eq(checks[0].position, "between")
  assert_eq(checks[0].left.unwrap().pulse_id, "P2")
  assert_eq(checks[0].right.unwrap().pulse_id, "P3")
  assert_eq(checks[0].reason, "bound_crosses_limit")
  assert_eq(checks[1].status, Passed)
  assert_eq(checks[1].bounds.unwrap().worst_error_ms, 1.0)
  assert_eq(checks[3].position, "marker")
  assert_eq(checks[4].position, "before")
  assert_eq(checks[4].extrapolation_s, Some(21.0))
  assert_eq(checks[5].position, "after")
  assert_eq(checks[5].extrapolation_s, Some(3.0))
  for i, expected in [2.45, 1.0, 0.05, 0.0, 1.05, 0.15].iter2() {
    let limits = checks[i].bounds.unwrap()
    assert_true((limits.worst_error_ms - expected).abs() < 1.0e-12)
    assert_eq(limits.best_error_ms, 0.0)
    assert_true(limits.earliest_s <= events[i].time_s - expected / 1000.0)
    assert_true(limits.latest_s >= events[i].time_s + expected / 1000.0)
  }
  let below = { ..gap_policy(), max_error_ms: adjacent_float(1.0, false), }
  assert_eq(
    audit_events(audit_identity(), anchors, anchors, [measure(22)], below).report.status,
    Insufficient,
  )
}

///|
test "several individually plausible noisy steps can be jointly impossible" {
  let m = audit_identity()
  let p = {
    ..gap_policy(),
    max_rate_ppm: Some(0.0),
    anchor_error_ms: 1.0,
    max_error_ms: 5.0,
  }
  let device = audit_points([0, 1, 2])
  let r = audit_points([0, 1.001953125, 2.00390625])
  let impossible = audit_model(m, r, device, p)
  assert_eq(impossible.continuity.breaks, 0)
  assert_eq(impossible.reasons, ["inconsistent_markers"])
  let feasible = audit_points([0, 1.0009765625, 2.001953125])
  let obs = audit_events(
    m,
    feasible,
    device,
    [measure(-1), measure(0.5), measure(3)],
    p,
  )
  assert_eq(obs.report.status, Passed)
  for event in obs.events {
    assert_eq(event.bounds.unwrap().best_error_ms, 0.953125)
    assert_eq(event.bounds.unwrap().worst_error_ms, 1.0)
  }
}

///|
test "a physically impossible prediction exceeds the limit in either direction" {
  let m = audit_identity()
  let a = audit_points([0, 1, 2])
  for shift in [0.125, -0.125] {
    let bad = { ..m, reference_origin_s: shift, }
    let report = audit_events(bad, a, a, [measure(1)], gap_policy())
    assert_eq(report.events[0].status, Exceeded)
    assert_eq(report.events[0].bounds.unwrap().best_error_ms, 125.0)
    assert_eq(report.report.events.exceeded, 1)
    assert_true(report.report.reasons.contains("event_limit_exceeded"))
  }
  let p = AuditPolicy::new(1.0, independent=true)
  let no_bound = audit_model(m, a, a + [measure(0.25)], p)
  assert_eq(no_bound.status, Insufficient)
  assert_eq(no_bound.events.first_issue.unwrap().reason, "rate_bound_missing")
  let zero = audit_events(m, [], [], [measure(1)], gap_policy())
  assert_eq(zero.events[0].position, "unsupported")
  assert_true(zero.events[0].bounds is None)
}

///|
test "finite evidence cannot authorize a nonfinite output" {
  let m = audit_identity()
  let a = audit_points([0, 1, 2])
  let p = gap_policy()
  let large = { ..m, rate: 4.0, }
  assert_true(
    fails_clock_error(() => {
      ignore(audit_events(large, a, a, [measure(1.0e308)], p))
    }),
  )
  assert_true(
    fails_clock_error(() => {
      ignore(audit_events(m, a, a, [measure(0.0 / 0.0)], p))
    }),
  )
  let far = audit_points([1.0e308, 1.1e308, 1.2e308])
  assert_true(
    fails_clock_error(() => {
      ignore(audit_events(m, far, far, [measure(-1.0e308)], p))
    }),
  )
  // A finite prediction with a mathematically valid but unrepresentable bound.
  assert_true(
    fails_clock_error(() => {
      ignore(
        audit_events(m, a, a, [measure(1.79e308)], {
          ..p,
          max_rate_ppm: Some(999999.0),
        }),
      )
    }),
  )
}

///|
test "binary tick decisions preserve epoch translations and subnormal rate bounds" {
  let m = audit_identity()
  let p = gap_policy()
  for epoch in [0.0, 1700000000.0, -1700000000.0] {
    let a = audit_points([epoch, epoch + 1, epoch + 2])
    let at = audit_events(m, a, a, [measure(epoch + 22)], p).events[0]
    assert_eq(at.status, Passed)
    assert_eq(at.bounds.unwrap().worst_error_ms, 1.0)
    assert_true(at.bounds.unwrap().earliest_s <= epoch + 21.999)
    assert_true(at.bounds.unwrap().latest_s >= epoch + 22.001)
  }
  let tiny = adjacent_float(0.0, true)
  assert_true(tiny > 0.0 && adjacent_float(0.0, false) < 0.0)
  let a = audit_points([0, 1, 2])
  let point = audit_events(m, a, a, [measure(tiny)], {
      ..p,
      max_rate_ppm: Some(tiny),
      max_error_ms: 0.0,
    }).events[0]
  assert_eq(point.status, Insufficient)
  assert_eq(point.bounds.unwrap().worst_error_ms, tiny)
  assert_eq(point.bounds.unwrap().latest_s, 2.0 * tiny)
  assert_eq(point.bounds.unwrap().earliest_s, 0.0)
}

///|
// Independent oracle: enumerate the three unknown physical offsets, then
// every candidate query value in integer ticks of 1/64 second. No envelope,
// interval propagation, binary conversions or production predicates.
test "343 three-marker groups agree with exhaustive independent clock assignments" {
  let p = {
    ..gap_policy(),
    max_error_ms: 100.0,
    anchor_error_ms: 15.625,
    max_rate_ppm: Some(15625),
  }
  let m = audit_identity()
  let device = audit_points([0, 2, 4])
  let events = Array::makei(7, i => measure((i - 1).to_double()))
  for a in -3..<4 {
    for b in -3..<4 {
      for c in -3..<4 {
        let r = audit_points([
          a.to_double() / 64.0,
          2.0 + b.to_double() / 64.0,
          4.0 + c.to_double() / 64.0,
        ])
        let result = audit_events(m, r, device, events, p)
        for i, event in result.events.iter2() {
          let t = i - 1
          let mut lo = 99
          let mut hi = -99
          for x in (a - 1)..<(a + 2) {
            for y in (b - 1)..<(b + 2) {
              for z in (c - 1)..<(c + 2) {
                if (x - y).abs() > 2 || (z - y).abs() > 2 {
                  continue
                }
                for u in -6..<7 {
                  if (u - x).abs() <= t.abs() &&
                    (u - y).abs() <= (t - 2).abs() &&
                    (u - z).abs() <= (t - 4).abs() {
                    lo = lo.min(u)
                    hi = hi.max(u)
                  }
                }
              }
            }
          }
          if lo > hi {
            assert_true(event.bounds is None)
            assert_eq(result.report.status, Insufficient)
          } else {
            let bounds = event.bounds.unwrap()
            assert_eq(bounds.earliest_s, t.to_double() + lo.to_double() / 64.0)
            assert_eq(bounds.latest_s, t.to_double() + hi.to_double() / 64.0)
            assert_eq(
              bounds.worst_error_ms,
              lo.abs().max(hi.abs()).to_double() * 15.625,
            )
          }
        }
      }
    }
  }
}

///|
test "training may veto a speed assumption even if marker-only audit passes" {
  let m = audit_identity()
  let p = { ..gap_policy(), anchor_error_ms: 0.05, }
  let step = 1.0 / 4096.0
  let rd = audit_points([0, 1, 5 - step, 6 - step], prefix="check")
  let dd = audit_points([0, 1, 5, 6], prefix="check")
  let rt = audit_points([2, 3, 4 - step])
  let dt = audit_points([2, 3, 4])
  let query = [measure(1.5)]
  assert_eq(audit_events(m, rd, dd, query, p).report.status, Passed)
  let guarded = audit_events(m, rd, dd, query, p, training=(rt, dt))
  assert_eq(guarded.report.status, Insufficient)
  assert_eq(
    guarded.report.training_continuity.unwrap().first_break.unwrap().after_id,
    "P2",
  )
  assert_true(guarded.events[0].bounds is None)
}

///|
test "two locally plausible marker streams must also be jointly feasible" {
  let m = audit_identity()
  let p = { ..gap_policy(), anchor_error_ms: 0.05, }
  let a = audit_points([1, 3, 5], prefix="check")
  let r = audit_points([0.0005, 2.0005, 4.0005])
  let d = audit_points([0, 2, 4])
  let res = audit_events(m, a, a, [measure(1.0)], p, training=(r, d))
  assert_eq(res.report.training_continuity.unwrap().breaks, 0)
  assert_eq(res.report.status, Insufficient)
  assert_true(res.report.reasons.contains("inconsistent_training_and_evidence"))
}
