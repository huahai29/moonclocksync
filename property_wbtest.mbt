///|
/// Randomized property tests for MoonClockSync.
///
/// Uses a fixed-seed xorshift32 stream so every property reproduces identically
/// across js, wasm-gc, wasm, and native targets.
priv struct PropertyRng {
  state : Array[UInt32]
}

///|
fn property_rng(seed : UInt32) -> PropertyRng {
  { state: [seed], }
}

///|
fn PropertyRng::next_uint(self : PropertyRng) -> UInt32 {
  let mut x = self.state[0]
  x = x ^ (x << 13)
  x = x ^ (x >> 17)
  x = x ^ (x << 5)
  self.state[0] = x
  x
}

///|
fn PropertyRng::unit(self : PropertyRng) -> Double {
  (self.next_uint() >> 8).to_double() / 16777216.0
}

///|
fn PropertyRng::between(
  self : PropertyRng,
  low : Double,
  high : Double,
) -> Double {
  low + (high - low) * self.unit()
}

///|
fn PropertyRng::shuffle_events(
  self : PropertyRng,
  events : Array[Event],
) -> Array[Event] {
  let out = events.copy()
  let mut i = out.length() - 1
  while i > 0 {
    let j = (self.next_uint() % (i + 1).reinterpret_as_uint()).reinterpret_as_int()
    let tmp = out[i]
    out[i] = out[j]
    out[j] = tmp
    i -= 1
  }
  out
}

///|
test "P1 reference and device time shift invariance for linear and piecewise fits" {
  let rng = property_rng(0x20261221U)
  for round in 0..<12 {
    let n = 120
    let base_rate = 1.0 + rng.between(-200.0, 200.0) * 1.0e-6
    let quad = rng.between(-3.0e-7, 3.0e-7)
    let ref_shift = rng.between(-10_000.0, 10_000.0)
    let dev_shift = rng.between(-5_000.0, 5_000.0)
    let reference : Array[Event] = []
    let device : Array[Event] = []
    let shifted_ref : Array[Event] = []
    let shifted_dev : Array[Event] = []
    let mut t = 0.0
    for i in 0..<n {
      t += rng.between(0.4, 1.8)
      let r = 15.0 + t * base_rate + t * t * quad
      let id = "p\{i}"
      let jitter = if i == 30 + round { 0.02 } else { 0.0 }
      reference.push(Event::new(r, pulse_id=id))
      device.push(Event::new(t + jitter, pulse_id=id))
      shifted_ref.push(Event::new(r + ref_shift, pulse_id=id))
      shifted_dev.push(Event::new(t + jitter + dev_shift, pulse_id=id))
    }
    let options = {
      ..CalibrationOptions::default(),
      window_count: Some(6),
      local_end_rates: round % 2 == 1,
    }
    for mode in [Linear, Piecewise] {
      let base = calibrate_configured(reference, device, mode, options)
      let moved = calibrate_configured(shifted_ref, shifted_dev, mode, options)
      assert_eq(base.rejected_ids, moved.rejected_ids)
      assert_true((base.model.rate - moved.model.rate).abs() < 1.0e-12)
      assert_true((base.drift_ppm - moved.drift_ppm).abs() < 1.0e-6)
      assert_eq(
        base.model.correction_knots.length(),
        moved.model.correction_knots.length(),
      )
      for probe in [-20.0, 0.0, 45.5, t * 0.5, t, t + 25.0] {
        let expected = base.model.apply(probe) + ref_shift
        let actual = moved.model.apply(probe + dev_shift)
        assert_true((actual - expected).abs() < 1.0e-8)
      }
    }
  }
}

///|
test "P2 input log row order permutation invariance" {
  let rng = property_rng(0x5A17C0DEU)
  let reference : Array[Event] = []
  let device : Array[Event] = []
  for i in 0..<180 {
    let t = i.to_double() * 1.1
    let r = 42.0 + t * 1.00005 + t * t * 0.0000002
    let id = "k\{i}"
    let outlier = if i == 55 { 0.018 } else { 0.0 }
    reference.push(Event::new(r, pulse_id=id))
    device.push(Event::new(t + outlier, pulse_id=id))
  }
  device.push(Event::new(60.25, label="sensor trigger"))
  reference.push(Event::new(102.5, label="command start"))

  let baseline_cal = calibrate_auto(reference, device)
  let baseline_ver = verify(reference, device)
  for _ in 0..<8 {
    let ref_perm = rng.shuffle_events(reference)
    let dev_perm = rng.shuffle_events(device)
    let cal = calibrate_auto(ref_perm, dev_perm)
    let ver = verify(ref_perm, dev_perm)
    assert_eq(cal.rejected_ids, baseline_cal.rejected_ids)
    assert_true((cal.model.rate - baseline_cal.model.rate).abs() < 1.0e-13)
    assert_eq(
      cal.auto_selection.map(s => s.selected_model),
      baseline_cal.auto_selection.map(s => s.selected_model),
    )
    assert_eq(
      cal.model.correction_knots.length(),
      baseline_cal.model.correction_knots.length(),
    )
    assert_eq(cal.coverage.usable_pulses, baseline_cal.coverage.usable_pulses)
    assert_eq(
      cal.coverage.device_rows_before,
      baseline_cal.coverage.device_rows_before,
    )
    assert_eq(
      cal.coverage.device_rows_after,
      baseline_cal.coverage.device_rows_after,
    )
    assert_true(
      (ver.interleaved.piecewise.unwrap().p95_ms -
      baseline_ver.interleaved.piecewise.unwrap().p95_ms).abs() <
      1.0e-12,
    )
  }
}

///|
test "P3 ClockModel strict monotonicity, invert bijection, and JSON round-trip" {
  let rng = property_rng(0x9E3779B9U)
  for round in 0..<16 {
    let rate = rng.between(0.999, 1.001)
    let dev_origin = rng.between(-1000.0, 1.0e7)
    let ref_origin = rng.between(-1000.0, 1.0e7)
    let knot_count = if round % 4 == 0 { 0 } else { 3 + round % 10 }
    let knots : Array[CorrectionKnot] = []
    let mut t = dev_origin - 100.0
    for _ in 0..<knot_count {
      t += rng.between(5.0, 40.0)
      knots.push({ device_time_s: t, correction_s: rng.between(-0.02, 0.02), })
    }
    let local_ends = knot_count >= 2 && round % 2 == 1
    let model : ClockModel = {
      device_origin_s: dev_origin,
      reference_origin_s: ref_origin,
      rate,
      correction_knots: ReadOnlyArray::from_array(knots[:]),
      start_rate: if local_ends {
        Some(rate * rng.between(0.9995, 1.0005))
      } else {
        None
      },
      end_rate: if local_ends {
        Some(rate * rng.between(0.9995, 1.0005))
      } else {
        None
      },
    }
    let reloaded : ClockModel = @json.from_json(Json(model))
    let mut prev = -1.0e300
    let probes = Array::makei(40, i => dev_origin - 200.0 + i.to_double() * 20.0)
    for x in probes {
      let y = model.apply(x)
      let y2 = reloaded.apply(x)
      assert_true((y - y2).abs() < 1.0e-9)
      assert_true(y > prev)
      prev = y
      let inv = reloaded.invert(y)
      assert_true((inv - x).abs() < 1.0e-6)
      let fwd = reloaded.apply(inv)
      assert_true((fwd - y).abs() < 1.0e-6)
    }
  }
}

///|
test "P4 CSV timeline export and re-parse preserves arbitrary labels" {
  let labels = [
    "plain", "with, comma", "with \"quotes\" inside", "line1\nline2", "中文事件, \"阶段A\"\n下一行",
    "  leading and trailing  ",
  ]
  let model : ClockModel = {
    device_origin_s: 0.0,
    reference_origin_s: 10.0,
    rate: 1.00005,
    correction_knots: [],
    start_rate: None,
    end_rate: None,
  }
  let device : Array[Event] = []
  for i, label in labels.iter2() {
    device.push(Event::new(i.to_double() + 0.5, label~))
  }
  let csv = timeline_csv([], device, model)
  let rows = parse_csv(csv, "roundtrip")
  assert_eq(rows.length(), labels.length() + 1)
  for i, expected in labels.iter2() {
    assert_eq(rows[i + 1].fields[4], expected)
  }
}

///|
test "P5 smooth thermal cycles with noise do not trigger wide-window rejection" {
  let rng = property_rng(0x6a60d3U)
  let reference : Array[Event] = []
  let device : Array[Event] = []
  for i in 0..<1440 {
    let u = (i % 144).to_double()
    let sign = if i / 144 % 2 == 0 { 1.0 } else { -1.0 }
    // Continuous time and rate at every join. Peak rate error is 202 ppm.
    let offset = sign * 0.000007 * u * (144.0 - u)
    let t = i.to_double() * 5.0
    let jitter = rng.between(-0.00025, 0.00025)
    let id = i.to_string()
    reference.push(Event::new(t + offset + jitter, pulse_id=id))
    device.push(Event::new(t, pulse_id=id))
  }
  assert_eq(calibrate(reference, device).rejected_ids.length(), 0)
}

///|
test "P6 short plateaus in either clock remain visible above the configured floor" {
  let rng = property_rng(0x20261224U)
  for on_device in [true, false] {
    for floor_ms in [0.2, 1.0] {
      let reference : Array[Event] = []
      let device : Array[Event] = []
      let faults : Array[String] = []
      let floor_s = floor_ms / 1000.0
      for i in 0..<(128 * 24) {
        let t = i.to_double() + rng.between(-0.02, 0.02)
        let id = i.to_string()
        let run = i / 128
        let offset = i % 128 - 48
        let shift = if offset >= 0 && offset <= run {
          faults.push(id)
          if run % 2 == 0 {
            1.5 * floor_s
          } else {
            -1.5 * floor_s
          }
        } else {
          0.0
        }
        let jitter = rng.between(-0.02, 0.02) * floor_s
        let observed = 30.0 + 1.00001 * t + t * t * 1.0e-8 + jitter
        reference.push(
          Event::new(
            observed + (if on_device { 0.0 } else { shift }),
            pulse_id=id,
          ),
        )
        device.push(
          Event::new(t + (if on_device { shift } else { 0.0 }), pulse_id=id),
        )
      }
      let fitted = calibrate_configured(reference, device, Linear, {
        ..CalibrationOptions::default(),
        outlier_floor_ms: floor_ms,
      })
      assert_eq(fitted.rejected_ids.length(), faults.length())
      assert_eq(fitted.rejected_ids, faults)
    }
  }
}

///|
test "P7 bounded edge matching with random drops and noise yields zero false pairs" {
  let rng = property_rng(0xC10C57C1U)
  for round in 0..<10 {
    let drift_ppm = rng.between(-40.0, 40.0)
    let rate = 1.0 + drift_ppm * 1.0e-6
    let offset = rng.between(-500.0, 500.0)
    let ref_times : Array[Double] = []
    let dev_times : Array[Double] = []
    let ref_truth : Array[Int32] = []
    let dev_truth : Array[Int32] = []
    let mut t = 0.0
    for i in 0..<80 {
      t += rng.between(0.6, 1.4)
      let is_endpoint = i == 0 || i == 79
      let drop_ref = !is_endpoint && rng.unit() < 0.08
      let drop_dev = !is_endpoint && rng.unit() < 0.08
      let jitter = if is_endpoint { 0.0 } else { rng.between(-0.0003, 0.0003) }
      if !drop_ref {
        ref_times.push(offset + t * rate)
        ref_truth.push(i)
      }
      if !drop_dev {
        dev_times.push(t + jitter)
        dev_truth.push(i)
      }
      // Inject occasional far-away false trigger on one side
      if !is_endpoint && round % 2 == 0 && i == 25 {
        dev_times.push(t + 0.23)
        dev_truth.push(-1)
      }
    }
    let ref_trace = EdgeTrace::from_pulse_times(ref_times)
    let dev_trace = EdgeTrace::from_pulse_times(dev_times)
    let anchors = [
      { reference_pulse: 1, device_pulse: 1, },
      { reference_pulse: ref_times.length(), device_pulse: dev_times.length(), },
    ]
    let matched = match_edges_configured(ref_trace, dev_trace, anchors, 3.0, {
      refine: true,
      extrapolate_s: 0.0,
      max_rate_ppm: Some(100.0),
    })
    let ref_id_to_truth : Map[String, Int32] = Map([])
    for i, ev in matched.reference.iter2() {
      if ev.pulse_id.has_prefix("edge-") {
        ref_id_to_truth.set(ev.pulse_id, ref_truth[i])
      }
    }
    let mut verified_pairs = 0
    for i, ev in matched.device.iter2() {
      if ev.pulse_id.has_prefix("edge-") {
        assert_eq(ref_id_to_truth.get(ev.pulse_id), Some(dev_truth[i]))
        assert_true(dev_truth[i] >= 0)
        verified_pairs += 1
      }
    }
    assert_eq(
      verified_pairs,
      matched.report.trusted_pairs + matched.report.inferred_pairs,
    )
    assert_true(matched.report.inferred_pairs >= 50)
  }
}
