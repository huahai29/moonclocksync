///|
test "edge matching retains rows and distinguishes missed, ambiguous and outside pulses" {
  let reference = read_edge_log(
    (
      #|device_time_s,kind,event
      #|99,pulse,
      #|100,pulse,
      #|101,pulse,
      #|102,pulse,
      #|103,pulse,
      #|104,pulse,
      #|105,pulse,
      #|106,pulse,
      #|107,pulse,
      #|103.5,event,control command
    ),
  )
  let device = read_edge_log(
    (
      #|device_time_s,kind,event
      #|-1,pulse,
      #|0,pulse,
      #|1,pulse,
      #|1.45,pulse,
      #|3,pulse,
      #|4,pulse,
      #|4.001,pulse,
      #|5,pulse,
      #|6,pulse,
      #|7,pulse,
      #|3.6,event,"current rose, channel A"
    ),
  )
  let anchors = read_pulse_anchors("reference_pulse,device_pulse\n2,2\n8,9\n")
  let matched = match_edges(reference, device, anchors, 5.0)
  assert_eq(matched.report.inferred_pairs, 3)
  assert_eq(matched.report.trusted_pairs, 2)
  assert_eq(matched.report.max_inferred_residual_ms, Some(0.0))
  assert_eq(matched.report.reference.ambiguous, 1)
  assert_eq(matched.report.device.ambiguous, 2)
  assert_eq(matched.report.reference.outside_anchor_span, 2)
  assert_eq(matched.report.device.outside_anchor_span, 2)
  assert_eq(matched.report.reference.no_candidate, 1)
  assert_eq(matched.report.device.no_candidate, 1)
  assert_eq(matched.reference[3].pulse_id, "reference-edge-4")
  assert_eq(matched.device[5].pulse_id, "device-edge-6")
  assert_eq(matched.device[2].pulse_id, "edge-3")
  assert_eq(matched.device[10].pulse_id, "")
  assert_eq(matched.device[10].label, "current rose, channel A")
  assert_eq(calibrate(matched.reference, matched.device).matched_pulses, 5)
}

///|
test "one device edge with two candidates is not silently resolved" {
  let reference = read_edge_log("device_time_s\n0\n1\n1.5\n3\n")
  let device = read_edge_log("device_time_s\n10\n11.25\n13\n")
  let anchors = read_pulse_anchors("reference_pulse,device_pulse\n1,1\n4,3\n")
  let report = match_edges(reference, device, anchors, 250.0).report
  assert_eq(report.trusted_pairs, 2)
  assert_eq(report.inferred_pairs, 0)
  assert_true(report.max_inferred_residual_ms is None)
  assert_eq(report.device.ambiguous, 1)
  assert_eq(report.reference.ambiguous, 2)
}

///|
test "multiple anchor intervals match independently at epoch-scale timestamps" {
  let reference = read_edge_log(
    "device_time_s\n1700000000\n1700000001\n1700000002\n1700000004\n1700000006\n",
  )
  let device = read_edge_log("device_time_s\n0\n1\n2\n3\n4\n")
  let anchors = read_pulse_anchors(
    "device_pulse,reference_pulse\n1,1\n3,3\n5,5\n",
  )
  let matched = match_edges(reference, device, anchors, 1.0)
  assert_eq(matched.report.trusted_pairs, 3)
  assert_eq(matched.report.inferred_pairs, 2)
  assert_eq(matched.report.max_inferred_residual_ms, Some(0.0))
  assert_eq(matched.device[3].pulse_id, "edge-4")
}

///|
test "edge files reject nonmonotone pulse order and anchors outside the trace" {
  let invalid = [
    "device_time_s\n0\n0\n", "device_time_s\n1\n0\n", "device_time_s,kind,event\n0,event,\n",
    "device_time_s,kind\n0,rise\n",
  ]
  for text in invalid {
    let rejected = try {
      ignore(read_edge_log(text))
      false
    } catch {
      InvalidInput(_, _) => true
      _ => false
    }
    assert_true(rejected)
  }
  let trace = read_edge_log("device_time_s\n0\n1\n2\n")
  for
    anchors in [
      [{ reference_pulse: 1, device_pulse: 1, }],
      [
        { reference_pulse: 1, device_pulse: 2, },
        { reference_pulse: 3, device_pulse: 2, },
      ],
      [
        { reference_pulse: 1, device_pulse: 1, },
        { reference_pulse: 3, device_pulse: 4, },
      ],
      [
        { reference_pulse: 0, device_pulse: 1, },
        { reference_pulse: 3, device_pulse: 3, },
      ],
    ] {
    let rejected = try {
      ignore(match_edges(trace, trace, anchors, 1.0))
      false
    } catch {
      InvalidInput(_, _) => true
      _ => false
    }
    assert_true(rejected)
  }
  let anchors = [
    { reference_pulse: 1, device_pulse: 1, },
    { reference_pulse: 3, device_pulse: 3, },
  ]
  let rejected = try {
    ignore(match_edges(trace, trace, anchors, 0.0))
    false
  } catch {
    InvalidInput(_, _) => true
    _ => false
  }
  assert_true(rejected)
}

///|
test "single-column edge CSV rejects explicit quoted empty timestamps with line number" {
  let bad_line = try {
    ignore(read_edge_log("device_time_s\n0\n\"\"\n1\n2\n", source="edges.csv"))
    ""
  } catch {
    InvalidInput(source, _) => source
    _ => ""
  }
  assert_true(bad_line.contains("line 3"))
  let with_blank_line = read_edge_log("device_time_s\n0\n\n1\n2\n")
  assert_eq(with_blank_line.pulse_times.length(), 3)
}

///|
test "both ends of a millisecond window retain competing decimal timestamps" {
  for competitor in [0.999, 1.001] {
    let single = EdgeTrace::from_pulse_times([0.0, 1.0, 10.0])
    let two = EdgeTrace::from_pulse_times([
      0.0,
      competitor.min(1.0),
      competitor.max(1.0),
      10.0,
    ])
    for swap in [false, true] {
      let (reference, device) = if swap { (single, two) } else { (two, single) }
      let report = match_edges(
          reference,
          device,
          [
            { reference_pulse: 1, device_pulse: 1, },
            {
              reference_pulse: reference.pulse_times.length(),
              device_pulse: device.pulse_times.length(),
            },
          ],
          1.0,
        ).report
      assert_eq(report.inferred_pairs, 0)
      assert_eq(report.reference.ambiguous, reference.pulse_times.length() - 2)
      assert_eq(report.device.ambiguous, device.pulse_times.length() - 2)
    }
  }
}

///|
test "tolerance comparisons admit endpoints but not clearly distant candidates" {
  let device = EdgeTrace::from_pulse_times([0.0, 1.0, 10.0])
  let anchors = [
    { reference_pulse: 1, device_pulse: 1, },
    { reference_pulse: 3, device_pulse: 3, },
  ]
  for t in [0.998999, 0.999, 1.001, 1.001001] {
    let reference = EdgeTrace::from_pulse_times([0.0, t, 10.0])
    let expected = if t >= 0.999 && t <= 1.001 { 1 } else { 0 }
    for ppm in [None, Some(50.0)] {
      let report = match_edges_configured(reference, device, anchors, 1.0, {
          ..EdgeMatchingOptions::default(),
          max_rate_ppm: ppm,
        }).report
      assert_eq(report.inferred_pairs, expected)
      assert_eq(report.device.no_candidate, 1 - expected)
    }
  }
}

///|
test "epoch rounding can create a competitor but cannot authorize an excess residual" {
  let epoch = 1700000000.0
  let relative = EdgeTrace::from_pulse_times([0.0, 1.0, 10.0])
  let shifted = EdgeTrace::from_pulse_times([
    epoch,
    epoch + 1.0,
    epoch + 1.0004,
    epoch + 10.0,
  ])
  for swap in [false, true] {
    let (reference, device) = if swap {
      (shifted, relative)
    } else {
      (relative, shifted)
    }
    let result = match_edges(
      reference,
      device,
      [
        { reference_pulse: 1, device_pulse: 1, },
        {
          reference_pulse: reference.pulse_times.length(),
          device_pulse: device.pulse_times.length(),
        },
      ],
      0.4,
    )
    assert_eq(result.report.inferred_pairs, 0)
    assert_true(result.report.device.ambiguous > 0)
  }
  // The excess is smaller than the epoch quantization guard. It must not
  // produce a new match when the guard candidate is the only one present.
  let excess = EdgeTrace::from_pulse_times([epoch, epoch + 1.0004, epoch + 10.0])
  let checked = match_edges(
    excess,
    relative,
    [
      { reference_pulse: 1, device_pulse: 1, },
      { reference_pulse: 3, device_pulse: 3, },
    ],
    0.4,
  )
  assert_eq(checked.report.inferred_pairs, 0)
  assert_eq(checked.report.reference.no_candidate, 1)
}

///|
test "guard-only candidates count as unavailable on both sides" {
  let active = EdgeTrace::from_pulse_times([-10.0, 0.0, 4.0])
  let outside = EdgeTrace::from_pulse_times([-10.0, 0.0, 5.0, 6.0])
  let anchors = [
    { reference_pulse: 1, device_pulse: 1, },
    { reference_pulse: 2, device_pulse: 2, },
  ]
  let options = {
    ..EdgeMatchingOptions::default(),
    extrapolate_s: 4.0,
    max_rate_ppm: Some(250000.0),
  }
  let left = match_edges_configured(active, outside, anchors, 1000.0, options)
  let right = match_edges_configured(outside, active, anchors, 1000.0, options)
  assert_eq(left.report.reference.no_candidate, 1)
  assert_eq(right.report.device.no_candidate, 1)
  assert_eq(left.report.device.outside_anchor_span, 2)
  assert_eq(right.report.reference.outside_anchor_span, 2)
}

///|
test "refinement cannot displace an accepted neighbouring pair" {
  // Promoting 4 -> 4.2 moves the prediction at 7 to 7.1. That puts 6.05
  // outside the 1 s tolerance, so the entire second pass must be discarded.
  let reference = EdgeTrace::from_pulse_times([0.0, 1.0, 4.2, 6.05, 10.0])
  let device = EdgeTrace::from_pulse_times([0.0, 4.0, 7.0, 9.8, 10.0])
  let anchors = [
    { reference_pulse: 1, device_pulse: 1, },
    { reference_pulse: 5, device_pulse: 5, },
  ]
  let options = {
    ..EdgeMatchingOptions::default(),
    max_rate_ppm: Some(100000.0),
  }
  let first = match_edges_configured(
    reference, device, anchors, 1000.0, options,
  )
  let refined = match_edges_configured(reference, device, anchors, 1000.0, {
    ..options,
    refine: true,
  })
  assert_eq(first.report.inferred_pairs, 2)
  assert_eq(refined.device[1].pulse_id, "edge-3")
  assert_eq(refined.device[2].pulse_id, "edge-4")
  assert_eq(Json(refined.report), Json(first.report))
}

///|
test "an apparently exact edge after subtracting a long origin can actually miss" {
  let anchors = [
    { reference_pulse: 1, device_pulse: 1, },
    { reference_pulse: 3, device_pulse: 3, },
  ]
  for
    (origin, r, d, end, tolerance) in [
      (-86400.0, 0.0000010000001, 0.0, 1.0, 0.001),
      (-1.0e18, 10.0, 11.0, 1024.0, 1.0),
    ] {
    let device = EdgeTrace::from_pulse_times([origin, d, end])
    for ppm in [None, Some(50.0)] {
      let options = { ..EdgeMatchingOptions::default(), max_rate_ppm: ppm, }
      let mismatch = EdgeTrace::from_pulse_times([origin, r, end])
      let result = match_edges_configured(
        mismatch, device, anchors, tolerance, options,
      )
      assert_eq(result.report.inferred_pairs, 0)
      assert_eq(result.report.reference.no_candidate, 1)
      assert_eq(result.report.device.no_candidate, 1)
      let same = match_edges_configured(
        device, device, anchors, tolerance, options,
      )
      assert_eq(same.report.inferred_pairs, 1)
    }
  }
}

///|
test "pairwise acceptable anchors can be jointly infeasible" {
  let anchors = [
    { reference_pulse: 1, device_pulse: 1, },
    { reference_pulse: 2, device_pulse: 2, },
    { reference_pulse: 3, device_pulse: 3, },
  ]
  let device = EdgeTrace::from_pulse_times([0, 1, 2])
  let reference = EdgeTrace::from_pulse_times([0, 1.0015, 2.003])
  let opts = { ..EdgeMatchingOptions::default(), max_rate_ppm: Some(50.0), }
  let probe = probe_edges(
    reference,
    device,
    50,
    anchor_error_ms=1.0,
    required=anchors,
  )
  assert_eq(probe.status, "impossible")
  assert_true(
    fails_clock_error(() => {
      ignore(match_edges_configured(reference, device, anchors, 1, opts))
    }),
  )
  // The net drift can use two endpoint error budgets exactly once.
  let exact = EdgeTrace::from_pulse_times([0, 1.00105, 2.0021])
  let ok = match_edges_configured(exact, device, anchors, 1.0, opts)
  assert_eq(ok.report.trusted_pairs, 3)
}

///|
test "an alternative phase cannot use a rounded-away mismatch" {
  let r = MatchSide::new([-1.1e18, -1.0e18, 10, 1024])
  let d = MatchSide::new([-1.0e18, 11, 1024])
  for i in 0..<3 {
    set_pair(r, d, i, i)
  }
  assert_true(adjacent_phases(r, d, 0.001, None).is_empty())
}

///|
test "a rounded projection must not discard a sub-microsecond competitor" {
  let device = EdgeTrace::from_pulse_times([0, 7000.4, 10000])
  let start = PulseAnchor::{ reference_pulse: 1, device_pulse: 1, }
  let sole = EdgeTrace::from_pulse_times([0, 7000.7500199, 10000.5])
  let both = EdgeTrace::from_pulse_times([0, 7000.7500199, 7000.75002, 10000.5])
  let result = match_edges(
    both,
    device,
    [start, { reference_pulse: 4, device_pulse: 3, }],
    0.0001,
  )
  assert_eq(result.report.inferred_pairs, 0)
  assert_eq(result.report.device.ambiguous, 1)
  let matched = match_edges(
    sole,
    device,
    [start, { reference_pulse: 3, device_pulse: 3, }],
    0.0001,
  )
  assert_eq(matched.report.inferred_pairs, 1)
}

///|
test "a distant cone endpoint must keep a close competing edge in the window" {
  let device = EdgeTrace::from_pulse_times([0, 0.1, 10000])
  let start = PulseAnchor::{ reference_pulse: 1, device_pulse: 1, }
  let opts = { ..EdgeMatchingOptions::default(), max_rate_ppm: Some(50.0), }
  for
    (competitor, center, end) in [
      (0.1000049000001, 0.100005, 10000.5),
      (0.0999950999999, 0.099995, 9999.5),
    ] {
    let times = [0.0, competitor, center, end]
    times.sort()
    let both = EdgeTrace::from_pulse_times(times)
    let result = match_edges_configured(
      both,
      device,
      [start, { reference_pulse: 4, device_pulse: 3, }],
      0.0001,
      opts,
    )
    assert_eq(result.report.inferred_pairs, 0)
    assert_eq(result.report.device.ambiguous, 1)
    let sole = EdgeTrace::from_pulse_times([0, competitor, end])
    let matched = match_edges_configured(
      sole,
      device,
      [start, { reference_pulse: 3, device_pulse: 3, }],
      0.0001,
      opts,
    )
    assert_eq(matched.report.inferred_pairs, 1)
  }
}

///|
test "two anchors and adjacent phases retain a one-second span mismatch at a large origin" {
  let r = EdgeTrace::from_pulse_times([-1.0e18, 1])
  let d = EdgeTrace::from_pulse_times([-1.0e18, 0])
  let a = [
    { reference_pulse: 1, device_pulse: 1, },
    { reference_pulse: 2, device_pulse: 2, },
  ]
  let opts = { ..EdgeMatchingOptions::default(), max_rate_ppm: Some(1.0e-15), }
  assert_true(
    fails_clock_error(() => ignore(match_edges_configured(r, d, a, 1.0, opts))),
  )
  let free = match_edges(r, d, a, 1.0)
  assert_eq(free.report.intervals[0].rate_ppm, Some(1.0e-12))
  let rs = MatchSide::new([-1.1e18, -1.0e18, -5.0e17, 1])
  let dev = MatchSide::new([-1.0e18, -5.0e17, 0])
  for i in 0..<3 {
    set_pair(rs, dev, i, i)
  }
  assert_true(adjacent_phases(rs, dev, 2.0, Some(1.0e-21)).is_empty())
}

///|
test "inferred and promoted pairs respect distant trusted anchors" {
  let d = EdgeTrace::from_pulse_times([0, 1, 2, 3, 4])
  // Local prediction at device t=2 is 2.002. The decoy is closer to
  // that chord than 2.0009, but cannot coexist with the first anchor.
  let a = read_pulse_anchors("reference_pulse,device_pulse\n1,1\n2,2\n5,4\n6,5")
  for decoy in [2.0029, 2.0022] {
    let r = EdgeTrace::from_pulse_times([0, 1.002, 2.0009, decoy, 3.002, 4])
    let search = probe_edges(
      r,
      d,
      1,
      anchor_error_ms=1,
      required=a,
      min_shared=5,
    )
    assert_eq(search.status, "unique")
    assert_eq(search.witness.unwrap()[2].reference_pulse, 3)
    for refine in [false, true] {
      let result = match_edges_configured(r, d, a, 1, {
        ..EdgeMatchingOptions::default(),
        max_rate_ppm: Some(1),
        refine,
      })
      assert_eq(result.report.inferred_pairs, 0)
      assert_eq(result.report.device.no_candidate, 1)
      assert_eq(result.report.reference.no_candidate, 2)
      assert_eq(result.report.max_inferred_residual_ms, None)
      assert_eq(result.device[2].pulse_id, "device-edge-3")
    }
  }
}

///|
test "infeasible extrapolation is rejected at either end without losing the interior" {
  let d = EdgeTrace::from_pulse_times([0.5, 1, 2, 3, 4, 5, 5.5])
  let a = read_pulse_anchors("reference_pulse,device_pulse\n2,2\n3,3\n5,5\n6,6")
  for sign in [-1.0, 1.0] {
    let r = EdgeTrace::from_pulse_times([
      0.5 + sign * 0.0022,
      1 + sign * 0.002,
      2 + sign * 0.002,
      3 + sign * 0.001,
      4,
      5,
      5.5 - sign * 0.0002,
    ])
    let result = match_edges_configured(r, d, a, 1, {
      max_rate_ppm: Some(1),
      refine: true,
      extrapolate_s: 1.1,
    })
    assert_eq(result.report.extrapolated_pairs, 0)
    assert_eq(result.report.inferred_pairs, 1)
    assert_eq(result.report.reference.no_candidate, 2)
    assert_eq(result.report.device.no_candidate, 2)
    assert_eq(result.device[3].pulse_id, "edge-4")
  }
}

///|
test "remote origin does not erase a measurable edge residual" {
  let d = EdgeTrace::from_pulse_times([-1.0e10, 0, 1024])
  let r = EdgeTrace::from_pulse_times([-1.0e10, 0.0000005, 1024])
  let a = read_pulse_anchors("reference_pulse,device_pulse\n1,1\n3,3")
  let m = match_edges(r, d, a, 1)
  assert_eq(m.report.inferred_pairs, 1)
  assert_true(
    (m.report.max_inferred_residual_ms.unwrap() - 0.0005).abs() < 1.0e-16,
  )
}

///|
test "individually feasible proposals can contradict one another across two intervals" {
  // Each new pair is independently within 1.7 ms of every trusted offset.
  // The proposals differ by 2.6 ms, exceeding their joint 2.003 ms budget.
  let reference = EdgeTrace::from_pulse_times([
    0.0004, 1.0013, 2.0004, 2.9996, 3.9987, 4.9996,
  ])
  let device = EdgeTrace::from_pulse_times([0, 1, 2, 3, 4, 5])
  let anchors = read_pulse_anchors(
    "reference_pulse,device_pulse\n1,1\n3,3\n4,4\n6,6",
  )
  let possible = probe_edges(
    reference,
    device,
    1,
    anchor_error_ms=1,
    min_shared=5,
    required=anchors,
  )
  assert_eq(possible.maximum_pairs, 5)
  assert_eq(possible.maximum_count, 2)
  let report = match_edges_configured(reference, device, anchors, 1, {
      ..EdgeMatchingOptions::default(),
      max_rate_ppm: Some(1),
    }).report
  assert_eq(report.inferred_pairs, 0)
  assert_eq(report.reference.no_candidate, 2)
  assert_eq(report.device.no_candidate, 2)
}

///|
// Independent all-pairs definition, using sixteenth-second integer ticks.
// Even after a contradiction, a later unrelated pair must remain untouched.
test "global physical conflict sweep agrees with all pairs on 625 traces" {
  let shifts = [-4, -2, 0, 1, 5]
  let policy = EdgePolicy::new(62.5, {
    ..EdgeMatchingOptions::default(),
    max_rate_ppm: Some(125000),
  })
  for pattern in 0..<625 {
    let mut bits = pattern
    let offsets = [0]
    for _ in 0..<4 {
      offsets.push(shifts[bits % 5])
      bits /= 5
    }
    let r = MatchSide::new(
      Array::makei(5, i => i.to_double() + offsets[i].to_double() / 16),
    )
    let d = MatchSide::new(Array::makei(5, i => i.to_double()))
    let conflict = Array::make(5, false)
    for i in 0..<5 {
      set_pair(r, d, i, i)
      for j in 0..<i {
        if (offsets[i] - offsets[j]).abs() > 2 + 2 * (i - j) {
          conflict[i] = true
          conflict[j] = true
        }
      }
    }
    let actual = Array::make(5, false)
    mark_edge_conflicts(r, d, policy, 125000, actual)
    assert_eq(actual, conflict)
  }
}

///|
test "a rounded span cannot invalidate physically feasible trusted anchors" {
  // At 1e18 the elapsed spans round to adjacent doubles 128 seconds apart,
  // yet the exact span difference is two seconds within the 3 s allowance.
  let reference = EdgeTrace::from_pulse_times([-1.0e18, 65])
  let device = EdgeTrace::from_pulse_times([-1.0e18, 63])
  let anchors = read_pulse_anchors("reference_pulse,device_pulse\n1,1\n2,2")
  let probe = probe_edges(
    reference,
    device,
    1.0e-12,
    min_shared=2,
    anchor_error_ms=1000,
    required=anchors,
  )
  assert_eq(probe.status, "unique")
  let matched = match_edges_configured(reference, device, anchors, 1000, {
    ..EdgeMatchingOptions::default(),
    max_rate_ppm: Some(1.0e-12),
  })
  assert_eq(matched.report.trusted_pairs, 2)
}

///|
test "physical conflict checks reject an unordered internal proposal" {
  let r = MatchSide::new([0, 1])
  let d = MatchSide::new([0, 1])
  set_pair(r, d, 0, 1)
  set_pair(r, d, 1, 0)
  let p = EdgePolicy::new(1, {
    ..EdgeMatchingOptions::default(),
    max_rate_ppm: Some(1),
  })
  assert_true(
    fails_clock_error(() => mark_edge_conflicts(r, d, p, 1, [false, false])),
  )
}

///|
test "edge diagnostics preserve residuals inside the floating point margin" {
  let anchors = read_pulse_anchors("reference_pulse,device_pulse\n1,1\n3,3")
  let device = EdgeTrace::from_pulse_times([0.0, 1.0, 100000.0])
  let t = 1.0010000000005
  let reference = EdgeTrace::from_pulse_times([0.0, t, 100000.0])
  let report = match_edges(reference, device, anchors, 1.0).report
  assert_eq(report.inferred_pairs, 1)
  assert_true((t - 1.0) * 1000.0 > report.tolerance_ms)
  assert_eq(report.max_inferred_residual_ms, Some((t - 1.0) * 1000.0))
  let outside = EdgeTrace::from_pulse_times([0.0, 1.0010000002, 100000.0])
  assert_eq(match_edges(outside, device, anchors, 1.0).report.inferred_pairs, 0)
}

///|
test "edge tolerance may not round up to a subnormal tick in seconds" {
  let anchors = read_pulse_anchors("reference_pulse,device_pulse\n1,1\n3,3")
  let device = EdgeTrace::from_pulse_times([0.0, 5.0e-324, 2.0e-323])
  let reference = EdgeTrace::from_pulse_times([0.0, 1.0e-323, 2.0e-323])
  let refused = try {
    ignore(match_edges(reference, device, anchors, 2.5e-321))
    false
  } catch {
    InvalidInput("tolerance_ms", _) => true
    _ => false
  }
  assert_true(refused)
}

///|
test "edge residuals that overflow milliseconds fail before reporting" {
  let anchors = read_pulse_anchors("reference_pulse,device_pulse\n1,1\n3,3")
  let largest = 0x7fefffffffffffffUL.reinterpret_as_double()
  let x = 3.0e305 - largest / 1000.0 - 1.0e290
  let device = EdgeTrace::from_pulse_times([0.0, x, 9.0e305])
  let reference = EdgeTrace::from_pulse_times([0.0, 3.0e305, 9.0e305])
  let refused = try {
    ignore(match_edges(reference, device, anchors, largest))
    false
  } catch {
    CalibrationError("Inferred edge residual overflowed") => true
    _ => false
  }
  assert_true(refused)
}
