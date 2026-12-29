///|
test "finite OLS centroids survive cancellation across the time origin" {
  let r = audit_points([-1.0e18, 1.0, 1.0e18])
  let d = audit_points([-1.0e18, 0.0, 1.0e18])
  let fit = calibrate(r, d)
  assert_eq(fit.model.rate, 1.0)
  assert_eq(fit.model.apply(0.0), 1.0 / 3.0)
}

///|
test "ordered finite OLS observations survive overflowing second moments" {
  let huge = audit_points([0.0, 1.0e170, 2.0e170])
  let fit = calibrate(huge, huge)
  assert_eq(fit.model.rate, 1.0)
  assert_eq(fit.model.apply(1.0), 1.0)
}

///|
test "ordered finite OLS observations survive vanishing second moments" {
  let tiny = audit_points([0.0, 1.0e-180, 2.0e-180])
  let fit = calibrate(tiny, tiny)
  assert_eq(fit.model.rate, 1.0)
  assert_eq(fit.model.apply(1.0), 1.0)
}

///|
test "piecewise support follows true boundary when binary64 thirds round down" {
  let log = audit_points([
    0.0,
    0.05,
    0.10,
    0.15,
    0.20,
    0.25,
    0.30,
    1.0 / 3.0,
    0.35,
    0.39,
    0.42,
    0.46,
    0.50,
    0.54,
    0.58,
    2.0 / 3.0,
    0.70,
    0.75,
    0.80,
    0.85,
    0.90,
    0.94,
    0.97,
    1.0,
  ])
  let fit = calibrate_piecewise(log, log)
  assert_eq(fit.model.correction_knots.length(), 3)
}

///|
test "unrepresentable positive slopes are rejected in exact fits" {
  let tiny = audit_points([0.0, 1.0e-180, 2.0e-180])
  let huge = audit_points([0.0, 1.0e170, 2.0e170])
  assert_true(fails_clock_error(() => ignore(calibrate(huge, tiny))))
  assert_true(fails_clock_error(() => ignore(calibrate(tiny, huge))))
}

///|
test "piecewise medians round only once for subnormal clocks" {
  let tick = 5.0e-324
  let log = audit_points(Array::makei(24, i => tick * (i + 2).to_double()))
  let fit = calibrate_piecewise(log, log)
  for i, knot in fit.model.correction_knots.iter2() {
    assert_eq(knot.device_time_s / tick, (i * 8 + 6).to_double())
  }
}

///|
// All input and test timestamps are exactly representable. The centroid
// or the even-sized windows can still land between two ticks at the epoch.
test "non-unit drift keeps exact 256 Hz observations and independent predictions" {
  for epoch in [1700000000.0, -1700000000.0] {
    for rate in [1.0 - 1.0 / 16384.0, 1.0 + 1.0 / 16384.0, 1.0 + 3.0 / 16384.0] {
      for n in [4, 8, 80, 120] {
        let xs = Array::makei(n, i => i.to_double() / 256.0)
        let ys = xs.map(t => epoch + rate * t)
        let model = calibrate(audit_points(ys), audit_points(xs)).model
        assert_eq(model.rate, rate)
        for i in -3..<(n + 7) {
          let t = i.to_double() / 256.0
          let expected = epoch + rate * t
          assert_eq(model.apply(t), expected)
          assert_eq(model.invert(expected), t)
        }
      }
    }
  }
}

///|
test "zero residual windows preserve an exact line across epoch ticks and JSON replay" {
  for epoch in [1700000000.0, -1700000000.0] {
    for rate in [1.0 - 1.0 / 16384.0, 1.0, 1.0 + 1.0 / 16384.0] {
      let interval = if rate == 1.0 {
        1.0 + 1.0 / 4194304.0
      } else {
        1.0 / 256.0
      }
      let xs = Array::makei(97, i => i.to_double() * interval)
      let ys = xs.map(t => epoch + rate * t)
      let (r, d) = (audit_points(ys), audit_points(xs))
      let linear = calibrate(r, d).model
      let grid = calibrate_piecewise(r, d).model
      assert_eq(grid.correction_knots.length(), 12)
      for knot in grid.correction_knots {
        assert_eq(knot.correction_s, 0.0)
      }
      let replay = read_clock_model(Json(grid))
      for i in -4..<105 {
        let x = i.to_double() * interval
        let y = epoch + rate * x
        assert_eq(linear.apply(x), y)
        assert_eq(grid.apply(x), y)
        assert_eq(replay.apply(x), y)
        assert_eq(replay.invert(y), x)
      }
    }
  }
}
