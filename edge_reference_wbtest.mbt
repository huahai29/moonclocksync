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
