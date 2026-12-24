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
