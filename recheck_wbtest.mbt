///|
test "translation of a perfect unit-rate clock does not create outliers" {
  let m = 4503599627370496.0
  let times = [0.0, 1.0, m, m + 1, m + 2, m + 3]
  let dev = audit_points(times)
  let refs = audit_points(times.map(t => t - m))
  let plain = calibrate(dev, dev)
  let shifted = calibrate(refs, dev)
  assert_eq(plain.rejected_ids, [])
  assert_eq(shifted.continuity.breaks, 0)
  assert_eq(shifted.model.rate, 1.0)
  assert_eq(shifted.rejected_ids, [])
}

///|
test "exactly aligned data retain full coverage in a high precision setting" {
  let m = 1073741824.0
  let dx = 0.0000002384185791015625
  let times = [0.0, m / 2, m, m + dx, m + dx * 2, m + dx * 3]
  let dev = audit_points(times)
  let refs = audit_points(times.map(t => t - m))
  let opts = { ..CalibrationOptions::default(), outlier_floor_ms: 0.00001, }
  let fitted = calibrate_configured(refs, dev, Linear, opts)
  assert_eq(fitted.coverage.max_before_s, 0.0)
}

///|
test "cumulative direct clock conflict should also have a clock fault entry" {
  let run = fn(marks : String) -> JointReport raise ClockError {
    sync_clocks_csv(
      "clock,pulse_id,device_time_s\n" + marks,
      "id,clock,device_time_s\nx,B,1\n",
      "A",
      0,
      5,
      anchor_error_ms=1,
    )
  }
  let ends = run("A,p,0\nA,r,2\nB,p,0\nB,r,1.994\n")
  let full = run("A,p,0\nA,q,1\nA,r,2\nB,p,0\nB,q,0.997\nB,r,1.994\n")
  for obj in [ends, full] {
    assert_eq(obj.status, Insufficient)
    assert_eq(obj.reason, "inconsistent_clocks")
    assert_eq(obj.repair_candidates, ["B"])
    assert_true(obj.events.is_empty())
    assert_true(!obj.faults.is_empty())
  }
}

///|
test "input complexity limits return errors without producing results" {
  let huge = "a".repeat(65537)
  assert_true(
    fails_clock_error(() => {
      ignore(read_log("pulse_id,device_time_s," + huge + "\na,1,x"))
    }),
  )
  assert_true(
    fails_clock_error(() => {
      ignore(
        read_log("pulse_id,device_time_s,event\na,1," + "x".repeat(4194305)),
      )
    }),
  )
  let g = ClockGraph::build(
    [{ clock: "A", pulse_id: "p", time_s: 0, }],
    [],
    ClockUnits::new(0, 0, 0, 0),
  )
  g.relaxations_left = 0
  assert_true(fails_clock_error(() => ignore(g.potentials())))
}
