///|
// Test-only reference: compare every pair in integer milliseconds. No floating
// point windowing, sweeping, refinement, or production predicates are reused.
fn tick_subset(mask : Int32, span : Int32) -> Array[Int32] {
  let ticks = [0]
  for bit, tick in [1, 4, 8, 9, 10].iter2() {
    if (mask & (1 << bit)) != 0 {
      ticks.push(tick)
    }
  }
  ticks.push(span)
  ticks
}

///|
fn check_tick_matching(
  reference : Array[Int32],
  device : Array[Int32],
  bounded : Bool,
) -> Unit raise {
  let nr = reference.length()
  let nd = device.length()
  let sr = reference[nr - 1]
  let sd = device[nd - 1]
  let ref_count = Array::make(nr, 0)
  let dev_count = Array::make(nd, 0)
  let partner = Array::make(nd, 0)
  for d in 1..<(nd - 1) {
    for r in 1..<(nr - 1) {
      let x = device[d]
      let y = reference[r]
      let candidate = if bounded {
        // 250,000 ppm around unity, plus 1 ms at each anchor.
        4 * (y - x).abs() <= 4 + x &&
        4 * (sr - y - (sd - x)).abs() <= 4 + sd - x
      } else {
        (y * sd - x * sr).abs() <= sd
      }
      if candidate {
        ref_count[r] += 1
        dev_count[d] += 1
        partner[d] = r
      }
    }
  }
  let trace = (ticks : Array[Int32]) => {
    EdgeTrace::from_pulse_times(ticks.map(ms => ms.to_double() / 1000.0))
  }
  let matched = match_edges_configured(
    trace(reference),
    trace(device),
    [
      { reference_pulse: 1, device_pulse: 1, },
      { reference_pulse: nr, device_pulse: nd, },
    ],
    1.0,
    {
      ..EdgeMatchingOptions::default(),
      max_rate_ppm: if bounded {
        Some(250000.0)
      } else {
        None
      },
    },
  )
  let mut inferred = 0
  for d in 1..<(nd - 1) {
    let r = partner[d]
    if dev_count[d] == 1 && ref_count[r] == 1 {
      if (reference[r] * sd - device[d] * sr).abs() <= sd {
        assert_eq(matched.device[d].pulse_id, "edge-\{r + 1}")
        assert_eq(matched.reference[r].pulse_id, "edge-\{r + 1}")
        inferred += 1
        continue
      }
      dev_count[d] = 0
      ref_count[r] = 0
    }
    assert_eq(matched.device[d].pulse_id, "device-edge-\{d + 1}")
  }
  let check_counts = (counts : Array[Int32], actual : EdgeMatchCounts) => {
    let missing = counts.filter(n => n == 0).length() - 2
    assert_eq(actual.no_candidate, missing)
    assert_eq(actual.ambiguous, counts.length() - 2 - inferred - missing)
    assert_eq(actual.outside_anchor_span, 0)
  }
  assert_eq(matched.report.inferred_pairs, inferred)
  check_counts(ref_count, matched.report.reference)
  check_counts(dev_count, matched.report.device)
}

///|
test "4096 small edge logs agree with exhaustive integer matching" {
  for reference_span in [12, 15] {
    for bounded in [false, true] {
      for r in 0..<32 {
        for d in 0..<32 {
          let reference = tick_subset(r, reference_span)
          let device = tick_subset(d, 12)
          check_tick_matching(reference, device, bounded) catch {
            error =>
              fail(
                "reference mask=\{r}, device mask=\{d}, span=\{reference_span}, bounded=\{bounded}: \{error}",
              )
          }
        }
      }
    }
  }
}

///|
// Two anchors 13 ms apart. Mirror each set of exterior pulses around the
// anchors. Only the inner 8 ms are eligible, but all pulses compete for IDs.
fn exterior_ticks(mask : Int32) -> Array[Int32] {
  let ticks : Array[Int32] = []
  for i, t in [4, 7, 8, 9, 12].iter2() {
    if (mask & (1 << i)) != 0 {
      ticks.push(t)
    }
  }
  ticks
}

///|
fn mirrored_trace(ticks : Array[Int32]) -> EdgeTrace raise ClockError {
  let times = ticks.map(t => -t.to_double() / 1000.0)
  times.rev_in_place()
  times.push(0.0)
  times.push(0.013)
  for tick in ticks {
    times.push((13 + tick).to_double() / 1000.0)
  }
  EdgeTrace::from_pulse_times(times)
}

///|
fn check_exterior_ticks(rs : Array[Int32], ds : Array[Int32]) -> Unit raise {
  let nr = rs.length()
  let nd = ds.length()
  let matched = match_edges_configured(
    mirrored_trace(rs),
    mirrored_trace(ds),
    [
      { reference_pulse: nr + 1, device_pulse: nd + 1, },
      { reference_pulse: nr + 2, device_pulse: nd + 2, },
    ],
    1.0,
    { max_rate_ppm: Some(250000.0), extrapolate_s: 0.008, refine: false, },
  )
  let competes = (x : Int32, y : Int32) => 4 * (x - y).abs() <= 4 + x
  let mut inferred = 0
  for i, x in ds.iter2() {
    let candidates = rs.filter(y => competes(x, y))
    let mut accepted = false
    if candidates is [y] &&
      x <= 8 &&
      y <= 8 &&
      (x - y).abs() <= 1 &&
      ds.filter(t => competes(t, y)).length() == 1 {
      for j, t in rs.iter2() {
        if t == y {
          assert_eq(matched.device[nd - 1 - i].pulse_id, "edge-\{nr - j}")
          assert_eq(matched.device[nd + 2 + i].pulse_id, "edge-\{nr + 3 + j}")
        }
      }
      accepted = true
      inferred += 2
    }
    if !accepted {
      assert_eq(matched.device[nd - 1 - i].pulse_id, "device-edge-\{nd - i}")
      assert_eq(
        matched.device[nd + 2 + i].pulse_id,
        "device-edge-\{nd + 3 + i}",
      )
    }
  }
  assert_eq(matched.report.inferred_pairs, inferred)
  assert_eq(matched.report.extrapolated_pairs, inferred)
  let check_side = (ticks : Array[Int32], side : EdgeMatchCounts) => {
    assert_eq(side.outside_anchor_span, 2 * ticks.filter(t => t > 8).length())
    assert_eq(
      side.outside_anchor_span +
      side.ambiguous +
      side.no_candidate +
      inferred +
      2,
      side.pulses,
    )
  }
  check_side(rs, matched.report.reference)
  check_side(ds, matched.report.device)
}

///|
test "1024 mirrored outer windows keep competitors beyond the horizon" {
  for r in 0..<32 {
    for d in 0..<32 {
      check_exterior_ticks(exterior_ticks(r), exterior_ticks(d)) catch {
        error => fail("reference mask=\{r}, device mask=\{d}: \{error}")
      }
    }
  }
}

///|
// Either interior reading fits y = x + 0.0008, including the anchor
// errors. The witness works in both directions and for both clock drifts.
test "noisy trusted endpoints do not hide a second admissible pulse" {
  for refine in [false, true] {
    let options = {
      ..EdgeMatchingOptions::default(),
      max_rate_ppm: Some(10),
      refine,
    }
    for sign in [1.0, -1.0] {
      let end = 10.0 + sign * 0.0016
      let center = 5.0 + sign * 0.0008
      let other = 5.0 + sign * 0.0014
      for dev_duel in [false, true] {
        let rs = if dev_duel {
          [0.0, center, end]
        } else {
          [0.0, center.min(other), center.max(other), end]
        }
        let shifted = 5.0 - sign * 0.0006
        let ds = if dev_duel {
          [0.0, shifted.min(5), shifted.max(5), 10]
        } else {
          [0.0, 5, 10]
        }
        let result = match_edges_configured(
          EdgeTrace::from_pulse_times(rs),
          EdgeTrace::from_pulse_times(ds),
          [
            { reference_pulse: 1, device_pulse: 1, },
            { reference_pulse: rs.length(), device_pulse: ds.length(), },
          ],
          1,
          options,
        )
        assert_eq(result.report.inferred_pairs, 0)
        assert_eq(result.report.reference.ambiguous, rs.length() - 2)
        assert_eq(result.report.device.ambiguous, ds.length() - 2)
        assert_eq(result.report.max_inferred_residual_ms, None)
      }
      let sole = match_edges_configured(
        EdgeTrace::from_pulse_times([0, other, end]),
        EdgeTrace::from_pulse_times([0, 5, 10]),
        [
          { reference_pulse: 1, device_pulse: 1, },
          { reference_pulse: 3, device_pulse: 3, },
        ],
        1,
        options,
      )
      assert_eq(sole.report.inferred_pairs, 1)
      assert_eq(sole.device[1].pulse_id, "edge-2")
    }
  }
}

///|
test "a chord boundary still admits two noisy readings within the two-endpoint bound" {
  let tick = 1.0 / 4096.0
  for sign in [-1.0, 1.0] {
    let end = 8.0 + sign * 6.0 * tick
    let chord = 4.0 + sign * 3.0 * tick
    // One point lies on the chord, one exactly one full tolerance away.
    // At the farther point the old single-error cone stops too soon.
    let other = chord + sign * 4.0 * tick
    let matched = match_edges_configured(
      EdgeTrace::from_pulse_times([0, chord.min(other), chord.max(other), end]),
      EdgeTrace::from_pulse_times([0, 4, 8]),
      [
        { reference_pulse: 1, device_pulse: 1, },
        { reference_pulse: 4, device_pulse: 3, },
      ],
      tick * 4000,
      { ..EdgeMatchingOptions::default(), max_rate_ppm: Some(1), },
    )
    assert_eq(matched.report.inferred_pairs, 0)
    assert_eq(matched.report.device.ambiguous, 1)
  }
}

///|
test "noisy exterior anchors preserve competitors on both sides" {
  for refine in [false, true] {
    let opts = { max_rate_ppm: Some(10), extrapolate_s: 6, refine, }
    for sign in [-1.0, 1.0] {
      let mut rs = [-5.00115, -5.0003, 0.0, 10.0006]
      let mut ds = [-5.0, 0.0, 10.0]
      let after = sign < 0
      if after {
        rs = rs.map(t => -t)
        ds = ds.map(t => -t)
        rs.rev_in_place()
        ds.rev_in_place()
      }
      for sole in [false, true] {
        let times = if sole { rs.filter(t => t.abs() != 5.0003) } else { rs }
        let r = if after { 1 } else { times.length() - 1 }
        let d = if after { 1 } else { 2 }
        let result = match_edges_configured(
          EdgeTrace::from_pulse_times(times),
          EdgeTrace::from_pulse_times(ds),
          [
            { reference_pulse: r, device_pulse: d, },
            { reference_pulse: r + 1, device_pulse: d + 1, },
          ],
          1,
          opts,
        )
        assert_eq(result.report.extrapolated_pairs, if sole { 1 } else { 0 })
        assert_eq(result.report.device.ambiguous, if sole { 0 } else { 1 })
      }
    }
  }
}

///|
test "outer sweep counts a rounded competitor beyond a very wide tolerance" {
  let r = -4.3347146413441024e17
  let d = 1.9815838360430182e17
  let result = match_edges_configured(
    EdgeTrace::from_pulse_times([r - 2048, r, r + 1280, 5.665285358655915e17]),
    EdgeTrace::from_pulse_times([d - 2048, d, d + 1280]),
    [
      { reference_pulse: 1, device_pulse: 1, },
      { reference_pulse: 2, device_pulse: 2, },
    ],
    1.0e21,
    { max_rate_ppm: Some(250000), extrapolate_s: 1800, refine: false, },
  )
  assert_eq(result.report.inferred_pairs, 0)
  assert_eq(result.report.device.ambiguous, 1)
}

///|
test "shifted phase can be exact even when the endpoint differences overflow" {
  let tick = 0x7fb0000000000000UL.reinterpret_as_double()
  let a = MatchSide::new([-13.0 * tick, -10.0 * tick, 0, 10.0 * tick])
  let b = MatchSide::new([-10.0 * tick, 0, 10.0 * tick, 13.0 * tick])
  for i in 0..<4 {
    set_pair(a, b, i, i)
  }
  for rate in [None, Some(0.00001)] {
    let result = adjacent_phases(a, b, 0.001, rate)
    assert_eq(result.length(), 1)
    assert_eq(result[0].reference_shift, 1)
    assert_eq(result[0].max_residual_ms, 0.0)
  }
}

///|
test "rate conversion and relative allowance stay inside physical bounds" {
  let opts = EdgeMatchingOptions::default()
  assert_true(
    fails_clock_error(() => {
      ignore(EdgePolicy::new(1, { ..opts, max_rate_ppm: Some(3.0e-318), }))
    }),
  )
  let high = 999999.9999999999
  let policy = EdgePolicy::new(1, { ..opts, max_rate_ppm: Some(high), })
  assert_eq(policy.joint_limits(high).0, high)
}

///|
test "noisy phase alternatives never weaken observed-slope reports or change IDs" {
  let opts = { ..EdgeMatchingOptions::default(), max_rate_ppm: Some(10.0), }
  let device = EdgeTrace::from_pulse_times([0, 1, 2])
  let anchors : Array[PulseAnchor] = Array::makei(3, i => {
    reference_pulse: i + 1,
    device_pulse: i + 1,
  })
  let reference = EdgeTrace::from_pulse_times([0, 1, 2, 3.001])
  let (result, extra) = match_edges_with_phase_checks(
    reference, device, anchors, 1, opts,
  )
  assert_eq(
    Json(result.report),
    Json(match_edges_configured(reference, device, anchors, 1, opts).report),
  )
  assert_true(result.report.phase_alternatives.is_empty())
  assert_eq(extra.length(), 1)
  assert_eq(extra[0].reference_shift, 1)
  assert_true((extra[0].max_residual_ms - 0.5).abs() < 1.0e-10)
  let (free, more) = match_edges_with_phase_checks(
    reference,
    device,
    anchors,
    1,
    EdgeMatchingOptions::default(),
  )
  assert_eq(free.report.phase_alternatives.length(), 1)
  assert_true(more.is_empty())
  // The middle of this alternative lies exactly on its chord but its
  // endpoint difference alone exceeds both measurement budgets.
  let r = EdgeTrace::from_pulse_times([0.0, 1, 2.0015, 3.003])
  let (_, impossible) = match_edges_with_phase_checks(
    r, device, anchors, 1, opts,
  )
  assert_true(impossible.is_empty())
}

///|
test "phase slack respects both rounding caps even near double max" {
  let big = 0x7fefffffffffffffUL.reinterpret_as_double()
  let near_one = (1.0.reinterpret_as_uint64() - 1UL).reinterpret_as_double()
  assert_true(phase_rate_allowed((0, 0), (1, big), near_one))
  assert_false(phase_rate_allowed((0, 0), (1, big), 0.99999999999999))
  assert_false(phase_rate_allowed((0, 0), (1.0 + 1.0e-12, 1.0), 1.0e-20))
  assert_true(phase_rate_allowed((0, 0), (1.0 + 0.00001, 1.0), 0.00001))
  // An accepted residual may still be impossible to express in milliseconds.
  let q = 0x7fe0000000000000UL.reinterpret_as_double()
  let t = big / 1000.0
  let rs = MatchSide::new([-q, 0.0, 0.5 * q + t * (1.0 + 1.0e-13), q])
  let ds = MatchSide::new([0, 0.5 * q, q])
  for i in 0..<3 {
    set_pair(rs, ds, i, i)
  }
  assert_true(fails_clock_error(() => ignore(adjacent_phases(rs, ds, t, None))))
}

///|
test "a midpoint on a trusted chord survives the joint rounding margin" {
  let d = EdgeTrace::from_pulse_times([0, 5, 10])
  let ends : Array[PulseAnchor] = [
    { reference_pulse: 1, device_pulse: 1, },
    { reference_pulse: 3, device_pulse: 3, },
  ]
  let opts = { ..EdgeMatchingOptions::default(), max_rate_ppm: Some(250000), }
  for sign in [-1.0, 1.0] {
    let x = 10.0 + sign * 2.5 * (1.0 + 5.0e-10)
    let r = EdgeTrace::from_pulse_times([0, x / 2, x])
    let result = match_edges_configured(r, d, ends, 1.0e-9, opts)
    assert_eq(result.report.inferred_pairs, 1)
    assert_eq(result.report.max_inferred_residual_ms, Some(0.0))
    let invalid = 10.0 + sign * 2.5 * (1.0 + 2.0e-9)
    assert_true(
      fails_clock_error(() => {
        let bad = EdgeTrace::from_pulse_times([0, invalid / 2, invalid])
        ignore(match_edges_configured(bad, d, ends, 1.0e-9, opts))
      }),
    )
  }
}
