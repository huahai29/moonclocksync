///|
// Independent definition: choose subsets on each side, zip in time order,
// and check every pair of offsets in integer eighth-seconds. Compare with
// the recursive continuous-time search, including interior fixed anchors.
fn pick_ticks(values : Array[Int32], mask : Int32) -> Array[Int32] {
  let out = []
  for i, x in values.iter2() {
    if (mask & (1 << i)) != 0 {
      out.push(x)
    }
  }
  out
}

///|
fn trial_counts(
  rs : Array[Int32],
  ds : Array[Int32],
  fixed : Bool,
  noisy : Bool,
) -> (Int32, Int32, Int32) {
  let mut count = 0
  let mut maximum = 0
  let mut ties = 0
  for a in 1..<(1 << rs.length()) {
    let ri = pick_ticks([0, 1, 2, 3], a)
    if ri.length() < 2 {
      continue
    }
    for b in 1..<(1 << ds.length()) {
      let di = pick_ticks([0, 1, 2, 3], b)
      if ri.length() != di.length() {
        continue
      }
      let mut valid = true
      let mut anchor = false
      for i, x in ri.iter2() {
        if x == 1 && di[i] == 1 {
          anchor = true
        }
        for j in 0..<i {
          let dt = ds[di[i]] - ds[di[j]]
          let dr = rs[x] - rs[ri[j]]
          let budget = if noisy { dt + 8 } else { 0 }
          if (dr - dt).abs() * 8 > budget {
            valid = false
          }
        }
      }
      if valid && (!fixed || anchor) {
        count += 1
        if ri.length() > maximum {
          maximum = ri.length()
          ties = 0
        }
        if ri.length() == maximum {
          ties += 1
        }
      }
    }
  }
  (count, maximum, ties)
}

///|
test "every matching subset agrees with the independent all-pairs definition" {
  let trace = (ticks : Array[Int32]) => {
    EdgeTrace::from_pulse_times(ticks.map(x => x.to_double() / 8.0))
  }
  for rm in 1..<16 {
    for dm in 1..<16 {
      let rs = pick_ticks([0, 2, 5, 6], rm)
      let ds = pick_ticks([0, 1, 3, 6], dm)
      for fixed in [false, true] {
        if fixed && (rs.length() < 2 || ds.length() < 2) {
          continue
        }
        let required : Array[PulseAnchor] = if fixed {
          [{ reference_pulse: 2, device_pulse: 2, }]
        } else {
          []
        }
        for noisy in [false, true] {
          let (count, maximum, ties) = trial_counts(rs, ds, fixed, noisy)
          let result = probe_edges(
            trace(rs),
            trace(ds),
            if noisy {
              125000.0
            } else {
              0.0
            },
            anchor_error_ms=if noisy { 62.5 } else { 0.0 },
            min_shared=2,
            required~,
          )
          assert_eq(result.feasible_count, count)
          assert_eq(result.maximum_pairs, maximum)
          assert_eq(result.maximum_count, ties)
          assert_eq(result.witness is Some(_), count > 0)
          assert_eq(result.alternative is Some(_), count > 1)
          if result.witness is Some(w) {
            assert_eq(w.length(), maximum)
          }
          if result.alternative is Some(other) {
            assert_false(Json(other) == Json(result.witness.unwrap()))
          }
        }
      }
    }
  }
}

///|
test "small traces can have a unique longest alignment and shorter competing explanations" {
  let a = EdgeTrace::from_pulse_times(Array::makei(10, i => i.to_double()))
  let all = probe_edges(a, a, 0.0, min_shared=2, anchor_error_ms=10000)
  // Vandermonde's identity, omitting the empty and single-pair assignments.
  assert_eq(all.feasible_count, 184655)
  assert_eq(all.maximum_pairs, 10)
  assert_eq(all.maximum_count, 1)
  assert_eq(all.status, "ambiguous")
  assert_eq(all.alternative.unwrap().length(), 9)
  let fixed : Array[PulseAnchor] = [
    { reference_pulse: 1, device_pulse: 1, },
    { reference_pulse: 3, device_pulse: 3, },
    { reference_pulse: 10, device_pulse: 10, },
  ]
  assert_eq(
    probe_edges(a, a, 0.0, required=fixed, min_shared=10).status,
    "unique",
  )
  let conflict : Array[PulseAnchor] = [
    { reference_pulse: 1, device_pulse: 1, },
    { reference_pulse: 2, device_pulse: 3, },
  ]
  assert_eq(probe_edges(a, a, 0.0, required=conflict).status, "impossible")
  assert_true(
    fails_clock_error(() => {
      ignore(probe_edges(a, a, 1.0, required=fixed + fixed))
    }),
  )
  assert_true(fails_clock_error(() => ignore(probe_edges(a, a, -1.0))))
  assert_true(
    fails_clock_error(() => ignore(probe_edges(a, a, 1.0, min_shared=11))),
  )
}
