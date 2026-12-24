///|
test "design with a protected start and end, an existing hardware rate and a loss burst" {
  let p = plan_sync(7200, 50, 1, anchor_error_ms=0.05, markers=190)
  assert_eq(p.reason, "feasible")
  assert_eq(p.recommended.unwrap().markers, 191)
  assert_true(p.recommended.unwrap().within_budget)
  assert_true(!p.candidate.unwrap().within_budget)
  // The binary64 value of 0.05 lies just above 1/20.
  assert_eq(p.max_gap_s, Some(adjacent_float(38, false)))
  let thirds = plan_sync(10, 600, 1).recommended.unwrap()
  assert_eq(thirds.markers, 4)
  assert_eq(thirds.period_floor_s, adjacent_float(10.0 / 3.0, false))
  assert_eq(thirds.period_upper_s, 10.0 / 3.0)
  assert_eq(thirds.worst_error_ms, 1.0)
  let lost = plan_sync(
    7200,
    50,
    1,
    anchor_error_ms=0.05,
    max_consecutive_losses=1,
    markers=191,
  )
  assert_eq(lost.recommended.unwrap().markers, 380)
  assert_eq(lost.recommended.unwrap().min_retained, 191)
  assert_true(!lost.candidate.unwrap().within_budget)
  let tight = plan_sync(80, 50, 1, markers=3)
  assert_eq(tight.candidate.unwrap().worst_error_ms, 1.0)
  assert_eq(tight.recommended.unwrap().markers, 3)
  let above = plan_sync(adjacent_float(80, true), 50, 1, markers=3)
  assert_eq(above.recommended.unwrap().markers, 4)
  assert_true(!above.candidate.unwrap().within_budget)
  let reserved = plan_sync(80, 50, 1, model_margin_ms=0.5)
  assert_eq(reserved.recommended.unwrap().markers, 5)
}

///|
test "zero rate, zero budget, protected endpoints, and explicit capacity failures" {
  let zero = plan_sync(7200, 0, 0, min_shared=2, max_consecutive_losses=99998)
  assert_eq(zero.recommended.unwrap().markers, 2)
  assert_eq(zero.max_gap_s, Some(7200))
  let count = plan_sync(
    1,
    1,
    1,
    min_shared=4,
    max_consecutive_losses=2,
    markers=7,
  )
  assert_eq(count.recommended.unwrap().markers, 8)
  assert_eq(count.candidate.unwrap().min_retained, 3)
  assert_true(!count.candidate.unwrap().enough_markers)
  let noise = plan_sync(1, 1, 0, anchor_error_ms=0.125, markers=3)
  assert_eq(noise.reason, "fixed_error_exceeds_limit")
  assert_true(noise.max_gap_s is None && noise.recommended is None)
  assert_true(!noise.candidate.unwrap().within_budget)
  assert_eq(plan_sync(1, 1, 1, anchor_error_ms=1).reason, "no_drift_budget")
  assert_eq(plan_sync(1, 0, 1, anchor_error_ms=1).reason, "feasible")
  assert_eq(
    plan_sync(1, 0, 1, min_shared=100000, max_consecutive_losses=1).reason,
    "marker_limit_exceeded",
  )
  assert_eq(plan_sync(99999, 2000, 1).recommended.unwrap().markers, 100000)
  assert_eq(plan_sync(100000, 2000, 1).reason, "marker_limit_exceeded")
  let tiny = adjacent_float(0, true)
  assert_eq(plan_sync(1.0e308, 999999, tiny).max_gap_s, Some(0.0))
  assert_eq(
    plan_sync(tiny, tiny, tiny).recommended.unwrap().period_upper_s,
    tiny,
  )
  assert_eq(
    plan_sync(1.0e308, 0, 0, min_shared=2).recommended.unwrap().worst_gap_upper_s,
    1.0e308,
  )
  assert_true(fails_clock_error(() => ignore(plan_sync(0, 1, 1))))
  assert_true(fails_clock_error(() => ignore(plan_sync(1, 1, 1, markers=1))))
  assert_true(
    fails_clock_error(() => ignore(plan_sync(1, 1, 1, model_margin_ms=-1))),
  )
  assert_true(fails_clock_error(() => ignore(plan_sync(1, 1000000, 1))))
  assert_true(
    fails_clock_error(() => {
      ignore(plan_sync(1, 1, 1, max_consecutive_losses=99999))
    }),
  )
  assert_true(
    fails_clock_error(() => ignore(plan_sync(1.0e308, 999999, 1, markers=2))),
  )
}

///|
test "exhaust all interior loss masks on small grids" {
  for n in 1..<=9 {
    for k in 0..<=n {
      let mut longest = 0
      let mut least = n + 1
      for mask in 0..<(1 << (n - 1)) {
        let mut last = 0
        let mut count = 1
        let mut gap = 0
        for i in 1..<=n {
          if i == n || (mask & (1 << (i - 1))) == 0 {
            gap = gap.max(i - last)
            last = i
            count += 1
          }
        }
        if gap - 1 <= k {
          longest = longest.max(gap)
          least = least.min(count)
        }
      }
      let plan = plan_sync(
        n.to_double(),
        500,
        1,
        markers=n + 1,
        max_consecutive_losses=k,
      )
      let grid = plan.candidate.unwrap()
      assert_eq(grid.worst_gap_upper_s, longest.to_double())
      assert_eq(grid.min_retained, least)
      assert_eq(grid.worst_error_ms, longest.to_double() / 4.0)
      assert_eq(grid.within_budget, longest <= 4)
      assert_eq(grid.enough_markers, least >= 3)
      assert_eq(
        plan.recommended.unwrap().markers <= n + 1,
        grid.within_budget && grid.enough_markers,
      )
    }
  }
}

///|
test "guidance distinguishes missing evidence, bad pairing, fixed noise and a repairable gap" {
  let a = audit_points([0, 1, 2])
  let m = audit_identity()
  let e = [measure(51)]
  let p = gap_policy()
  let checked = audit_events(m, a, a, e, p)
  let g = checked.guidance(1)
  assert_eq(g.action, "seek_independent_marker")
  assert_eq(g.target_device_s, Some(51))
  assert_eq(g.search_from_s, Some(31))
  assert_eq(g.search_to_s, Some(71))
  assert_eq(checked.events[0].bounds.unwrap().minimax_error_ms, 2.45)
  let mirrored = audit_events(m, a, a, [measure(-51)], p).guidance(1)
  assert_eq(mirrored.search_from_s, Some(-71))
  assert_eq(mirrored.search_to_s, Some(-31))
  let thirds = audit_events(m, a, a, [measure(10)], {
    ..p,
    max_rate_ppm: Some(300),
  }).guidance(1)
  assert_eq(thirds.search_from_s, Some(20.0 / 3.0))
  assert_eq(thirds.search_to_s, Some(adjacent_float(40.0 / 3.0, false)))
  assert_eq(g.max_distance_s, Some(20))
  assert_eq(g.max_offset_mismatch_at_target_ms, Some(1))
  assert_eq(checked.report.status, Insufficient)
  assert_true(fails_clock_error(() => ignore(checked.guidance(0))))
  let next = audit_points([0, 1, 2, 31])
  let fixed = audit_events(m, next, next, e, p)
  assert_eq(fixed.guidance(1).action, "event_within_limit")
  assert_eq(fixed.report.status, Passed)
  let missing = audit_events(m, a, a, e, { ..p, max_rate_ppm: None, })
  assert_eq(missing.guidance(1).action, "establish_rate_bound")
  let sparse = audit_events(m, a, a, e, { ..p, min_shared: 4, })
  assert_eq(sparse.guidance(1).action, "restore_coverage")
  let reuse = audit_events(m, a, a, e, { ..p, independent: false, })
  assert_eq(reuse.guidance(1).action, "review_evidence")
  let bad = audit_events(m, audit_points([1, 2, 3]), a, e, p)
  assert_eq(bad.guidance(1).action, "review_model_and_pairing")
  let noisy = audit_events(m, a, a, e, { ..p, anchor_error_ms: 2.0, })
  assert_eq(noisy.guidance(1).action, "improve_marker_precision")
  let b = audit_points([0.0009765625, 1.0009765625, 2.0009765625])
  for ppm in [0.0, adjacent_float(0.0, true)] {
    let r = audit_events(m, b, a, e, {
      ..p,
      anchor_error_ms: 0.5,
      max_rate_ppm: Some(ppm),
    })
    assert_eq(
      r.guidance(1).max_distance_s,
      if ppm == 0.0 {
        None
      } else {
        Some(0x7fefffffffffffffUL.reinterpret_as_double())
      },
    )
  }
}

///|
test "tight directed projection at a real-world epoch and its negative mirror" {
  let tick = 1.0 / 4194304.0
  let t = 1700000000.0
  let d = [t + 2000000 * tick, t + 20000000 * tick]
  let r = d.map(x => x + 281211.0 * tick)
  let p = {
    ..gap_policy(),
    min_shared: 2,
    anchor_error_ms: 504000.0 * tick,
    max_error_ms: 12518000.0 * tick,
    max_rate_ppm: Some(801.0),
  }
  let event = t + 11000000.0 * tick
  let exact = event + (281211.0 - 504.0 - 7209.0) * tick
  let m = audit_identity()
  let positive = audit_events(
    m,
    audit_points(r),
    audit_points(d),
    [measure(event)],
    p,
  )
  assert_eq(positive.events[0].bounds.unwrap().earliest_s, exact)
  let negative = audit_events(
    m,
    audit_points([-r[1], -r[0]]),
    audit_points([-d[1], -d[0]]),
    [measure(-event)],
    p,
  )
  assert_eq(negative.events[0].bounds.unwrap().latest_s, -exact)
}
