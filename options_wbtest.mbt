///|
test "model round trips legacy and local endpoint models" {
  let legacy : ClockModel = @json.from_json(
    @json.parse("{\"device_origin_s\":10,\"reference_origin_s\":20,\"rate\":2}"),
  )
  assert_eq(legacy.invert(24.0), 12.0)
  let fixture = Array::makei(240, i => i.to_double())
  let reference = fixture.map(t => {
    Event::new(10.0 + t + t * t * 0.000001, pulse_id=t.to_string())
  })
  let device = fixture.map(t => Event::new(t, pulse_id=t.to_string()))
  let options = {
    ..CalibrationOptions::default(),
    local_end_rates: true,
    window_count: Some(6),
  }
  let calibrated = calibrate_configured(reference, device, Piecewise, options)
  let loaded = read_clock_model(Json(calibrated))
  assert_eq(loaded.correction_knots.length(), 6)
  assert_true(
    loaded.start_rate is Some(start) &&
    loaded.end_rate is Some(end) &&
    start < end,
  )
  for t in [-30.0, 0.0, 15.5, 25.0, 150.0, 200.0, 239.0, 300.0] {
    assert_true((loaded.invert(loaded.apply(t)) - t).abs() < 0.000000001)
  }
}

///|
test "model import rejects reversed knots and nonfinite rates" {
  for
    source in [
      "{\"device_origin_s\":0,\"reference_origin_s\":0,\"rate\":0}", "{\"device_origin_s\":0,\"reference_origin_s\":0,\"rate\":\"Infinity\"}",
      "{\"device_origin_s\":0,\"reference_origin_s\":0,\"rate\":1,\"correction_knots\":[{\"device_time_s\":0,\"correction_s\":0},{\"device_time_s\":1,\"correction_s\":-2}]}",
    ] {
    let failed = try {
      ignore(read_clock_model(@json.parse(source)))
      false
    } catch {
      _ => true
    }
    assert_true(failed)
  }
}

///|
test "explicit options can reject submillisecond outliers without changing defaults" {
  let (reference, device) = audit_logs(80, i => i.to_double(), i => {
    if i == 36 {
      36.0005
    } else {
      i.to_double()
    }
  })
  assert_true(calibrate(reference, device).rejected_ids.is_empty())
  let options = read_calibration_options(
    @json.parse("{\"outlier_floor_ms\":0.15,\"long_gap_multiplier\":1.5}"),
  )
  let result = calibrate_configured(reference, device, Linear, options)
  assert_eq(result.rejected_ids, ["36"])
  assert_eq(result.coverage.long_gaps, 1)
}

///|
test "projected CSV validates discarded fields and preserves selected data" {
  let events = read_log(
    "noise,event,device_time_s,aux,pulse_id\n\"unused\nquote\",\"a,b\",4,hi,p4\n",
  )
  assert_eq(events[0].pulse_id, "p4")
  assert_eq(events[0].label, "a,b")
  let rejected = try {
    ignore(read_log("noise,event,device_time_s,pulse_id\nba\"d,useful,1,p1\n"))
    false
  } catch {
    _ => true
  }
  assert_true(rejected)
}

///|
test "edge refinement uses physical bounds and preserves all first-pass links" {
  let expected = Array::makei(30, i => i.to_double())
  let reference = EdgeTrace::from_pulse_times(expected)
  let device = EdgeTrace::from_pulse_times(expected.map(t => t + 5.0))
  let anchors = [
    { reference_pulse: 1, device_pulse: 1, },
    { reference_pulse: 30, device_pulse: 30, },
  ]
  let options = {
    ..EdgeMatchingOptions::default(),
    max_rate_ppm: Some(100000.0),
  }
  let coarse = match_edges_configured(reference, device, anchors, 5.0, options)
  let refined = match_edges_configured(reference, device, anchors, 5.0, {
    ..options,
    refine: true,
  })
  assert_true(refined.report.inferred_pairs > coarse.report.inferred_pairs)
  assert_eq(refined.report.inferred_pairs, 28)
  assert_eq(refined.report.intervals[0].rate_ppm, Some(0.0))
  for i, event in refined.reference.iter2() {
    assert_eq(event.pulse_id, refined.device[i].pulse_id)
  }
}

///|
test "bounded edge extrapolation leaves farther pulses unpaired" {
  let reference = EdgeTrace::from_pulse_times([
    0.0, 1.0, 2.0, 3.0, 4.0, 5.0, 6.0,
  ])
  let device = EdgeTrace::from_pulse_times([
    10.0, 11.0, 12.0, 13.0, 14.0, 15.0, 16.0,
  ])
  let anchors = [
    { reference_pulse: 3, device_pulse: 3, },
    { reference_pulse: 5, device_pulse: 5, },
  ]
  let options = {
    ..EdgeMatchingOptions::default(),
    extrapolate_s: 1.1,
    max_rate_ppm: Some(50.0),
  }
  let result = match_edges_configured(reference, device, anchors, 5.0, options)
  assert_eq(result.report.inferred_pairs, 3)
  assert_eq(result.report.extrapolated_pairs, 2)
  assert_eq(result.report.reference.outside_anchor_span, 2)
  assert_eq(result.reference[0].pulse_id, "reference-edge-1")
  assert_eq(result.reference[1].pulse_id, result.device[1].pulse_id)
  assert_eq(result.reference[5].pulse_id, result.device[5].pulse_id)
}

///|
test "typed event arrays enforce unique pulse identifiers during calibration" {
  let a = Event::new(0.0, pulse_id="a")
  let b = Event::new(1.0, pulse_id="b")
  let c = Event::new(2.0, pulse_id="c")
  let duplicate = Event::new(3.0, pulse_id="b")
  let rejected = try {
    ignore(calibrate([a, b, c], [a, b, c, duplicate]))
    false
  } catch {
    InvalidInput(_, reason) => reason.contains("Duplicate pulse_id")
    _ => false
  }
  assert_true(rejected)
}

///|
test "extrapolation guard zone keeps competing pulses outside the active horizon" {
  let options = {
    ..EdgeMatchingOptions::default(),
    extrapolate_s: 10.0,
    max_rate_ppm: Some(1000.0),
  }
  // Reference partner just outside the 10s horizon plus an active decoy inside.
  let ref1 = EdgeTrace::from_pulse_times([9.999, 10.004, 20.0, 40.0])
  let dev1 = EdgeTrace::from_pulse_times([10.001, 20.0, 40.0])
  let anchors1 = [
    { reference_pulse: 3, device_pulse: 2, },
    { reference_pulse: 4, device_pulse: 3, },
  ]
  let m1 = match_edges_configured(ref1, dev1, anchors1, 5.0, options)
  assert_eq(m1.report.extrapolated_pairs, 0)
  assert_eq(m1.report.device.ambiguous, 1)
  assert_eq(m1.report.device.outside_anchor_span, 0)
  assert_eq(m1.report.reference.ambiguous, 1)
  assert_eq(m1.report.reference.outside_anchor_span, 1)

  // Symmetric: device partner just outside the 10s horizon plus an active decoy inside.
  let ref2 = EdgeTrace::from_pulse_times([10.001, 20.0, 40.0])
  let dev2 = EdgeTrace::from_pulse_times([9.999, 10.004, 20.0, 40.0])
  let anchors2 = [
    { reference_pulse: 2, device_pulse: 3, },
    { reference_pulse: 3, device_pulse: 4, },
  ]
  let m2 = match_edges_configured(ref2, dev2, anchors2, 5.0, options)
  assert_eq(m2.report.extrapolated_pairs, 0)
  assert_eq(m2.report.reference.ambiguous, 1)
  assert_eq(m2.report.reference.outside_anchor_span, 0)
  assert_eq(m2.report.device.ambiguous, 1)
  assert_eq(m2.report.device.outside_anchor_span, 1)
}

///|
test "out-of-tolerance single edge candidate is classified as no_candidate" {
  let reference = EdgeTrace::from_pulse_times([0.0, 1.010, 10.0])
  let device = EdgeTrace::from_pulse_times([0.0, 1.000, 10.0])
  let anchors = [
    { reference_pulse: 1, device_pulse: 1, },
    { reference_pulse: 3, device_pulse: 3, },
  ]
  let options = {
    ..EdgeMatchingOptions::default(),
    max_rate_ppm: Some(50000.0),
  }
  let report = match_edges_configured(reference, device, anchors, 2.0, options).report
  assert_eq(report.inferred_pairs, 0)
  assert_eq(report.reference.no_candidate, 1)
  assert_eq(report.device.no_candidate, 1)
  assert_eq(report.reference.ambiguous, 0)
  assert_eq(report.device.ambiguous, 0)
}

///|
test "multi-pass edge refinement converges across long intervals" {
  let times = Array::makei(100, i => i.to_double())
  let reference = EdgeTrace::from_pulse_times(times)
  let device = EdgeTrace::from_pulse_times(times)
  let anchors = [
    { reference_pulse: 1, device_pulse: 1, },
    { reference_pulse: 100, device_pulse: 100, },
  ]
  let options = {
    ..EdgeMatchingOptions::default(),
    max_rate_ppm: Some(100000.0),
  }
  let coarse = match_edges_configured(reference, device, anchors, 5.0, options)
  let refined = match_edges_configured(reference, device, anchors, 5.0, {
    ..options,
    refine: true,
  })
  assert_true(coarse.report.inferred_pairs < 30)
  assert_eq(refined.report.inferred_pairs, 98)
}

///|
test "read_device_log accepts event-only CSVs and requires pulse_id or event" {
  let events = read_device_log("device_time_s,event\n10,start\n20,stop\n")
  assert_eq(events.length(), 2)
  assert_eq(events[0].pulse_id, "")
  assert_eq(events[0].label, "start")
  let rejected = try {
    ignore(read_device_log("device_time_s,other\n10,x\n"))
    false
  } catch {
    InvalidInput(_, _) => true
    _ => false
  }
  assert_true(rejected)
}

///|
test "extrapolation guard zone matches candidate_bounds at floating-point boundaries" {
  let anchors = [
    { reference_pulse: 1, device_pulse: 1, },
    { reference_pulse: 2, device_pulse: 2, },
  ]
  let ref1 = EdgeTrace::from_pulse_times([-20.0, 0.0, 0.54, 0.54050054])
  let dev1 = EdgeTrace::from_pulse_times([-20.0, 0.0, 0.54])
  for horizon in [0.54, 0.5400000000000001] {
    let matched = match_edges_configured(ref1, dev1, anchors, 0.5, {
      ..EdgeMatchingOptions::default(),
      extrapolate_s: horizon,
      max_rate_ppm: Some(1.0),
    })
    assert_eq(matched.report.extrapolated_pairs, 0)
    assert_eq(matched.report.device.ambiguous, 1)
    assert_eq(matched.report.reference.ambiguous, 1)
  }

  let ref2 = EdgeTrace::from_pulse_times([-20.0, 0.0, 0.54])
  let dev2 = EdgeTrace::from_pulse_times([-20.0, 0.0, 0.54, 0.54050054])
  let symmetric = match_edges_configured(ref2, dev2, anchors, 0.5, {
    ..EdgeMatchingOptions::default(),
    extrapolate_s: 0.54,
    max_rate_ppm: Some(1.0),
  })
  assert_eq(symmetric.report.extrapolated_pairs, 0)
  assert_eq(symmetric.report.reference.ambiguous, 1)
  assert_eq(symmetric.report.device.ambiguous, 1)
}

///|
test "extrapolation guard band remains safe when candidate bounds overflow near Double max" {
  let reference = EdgeTrace::from_pulse_times([-1.3e308, 0.0, 1.3e308, 1.35e308])
  let device = EdgeTrace::from_pulse_times([-1.3e308, 0.0, 1.3e308])
  let anchors = [
    { reference_pulse: 1, device_pulse: 1, },
    { reference_pulse: 2, device_pulse: 2, },
  ]
  let report = match_edges_configured(reference, device, anchors, 1.0, {
      ..EdgeMatchingOptions::default(),
      extrapolate_s: 1.3e308,
      max_rate_ppm: Some(500000.0),
    }).report
  assert_eq(report.extrapolated_pairs, 0)
  assert_eq(report.device.ambiguous, 1)
}

///|
test "guard competitors survive overflowing elapsed times in both directions" {
  for before in [true, false] {
    let (rt, dt, a, b) = if before {
      ([1.0e307, 9.0e307, 1.7e308], [-1.0e308, 1.0e307, 9.0e307, 1.7e308], 2, 3)
    } else {
      (
        [-1.7e308, -9.0e307, -1.0e307],
        [-1.7e308, -9.0e307, -1.0e307, 1.0e308],
        1,
        1,
      )
    }
    // The guard pulse is 1.9e308 s from the origin. The observed 8e307 s
    // is inside its 60% cone, but strictly outside the 50% cone.
    for rate in [500000.0, 600000.0] {
      let report = match_edges_configured(
          EdgeTrace::from_pulse_times(rt),
          EdgeTrace::from_pulse_times(dt),
          [
            { reference_pulse: a, device_pulse: b, },
            { reference_pulse: a + 1, device_pulse: b + 1, },
          ],
          1.0,
          {
            ..EdgeMatchingOptions::default(),
            extrapolate_s: 8.1e307,
            max_rate_ppm: Some(rate),
          },
        ).report
      let disputed = if rate == 600000.0 { 1 } else { 0 }
      assert_eq(report.extrapolated_pairs, 1 - disputed)
      assert_eq(report.reference.ambiguous, disputed)
      assert_eq(report.device.ambiguous, disputed)
    }
  }
}

///|
test "the maximum finite horizon never activates an infinite elapsed time" {
  let times = [-1.7e308, 0.0, 1.7e308]
  let largest = 0x7fefffffffffffffUL.reinterpret_as_double()
  assert_eq(active_horizon(times, 3, largest, before=true), 1)
  assert_eq(active_horizon(times, 1, largest, before=false), 2)
}

///|
test "a nonfinite guard vetoes uniqueness on either boundary" {
  let trace = MatchSide::new([1.9, 1.9000000000000001])
  let area = bracket(
    MatchSide::new([0.0, 1.7e308]),
    trace,
    { reference_pulse: 1, device_pulse: 1, },
    { reference_pulse: 2, device_pulse: 2, },
  )
  let (limit, margin) = matching_precision(area, 0.001)
  assert_false(margin.is_finite())
  let bounds = candidate_bounds(1.9, area, limit, None)
  assert_false(bounds.before_boundary(0.0, margin, upper=false))
  assert_true(bounds.before_boundary(0.0, margin, upper=true))
}
