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
